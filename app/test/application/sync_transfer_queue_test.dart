import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

class _Client extends ServerClient {
  _Client(String url, FakeServer server)
    : super(baseUrl: url, httpClient: server.client);
  int peak = 0, active = 0;
  final started = Completer<void>();
  final release = Completer<void>();
  bool hold = false;

  @override
  Future<void> blobUploadFile(
    String token,
    String hash,
    File file, {
    void Function(int, int)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    if (!hold) {
      return super.blobUploadFile(
        token,
        hash,
        file,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    active++;
    if (active > peak) peak = active;
    if (!started.isCompleted) started.complete();
    try {
      await Future.any([
        release.future,
        if (cancelToken != null) cancelToken.whenCancelled,
      ]);
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
    } finally {
      active--;
    }
  }
}

Future<void> _until(bool Function() predicate) async {
  final timer = Stopwatch()..start();
  while (!predicate()) {
    if (timer.elapsed > const Duration(seconds: 5)) fail('未等到预期的同步状态');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  late FakeServer server;
  late String user;
  late TestRig rig;
  late SyncService sync;
  late _Client client;

  Future<SyncService> device(TestRig db, {bool first = false}) async {
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: db.filesDir),
      syncPreferences: SyncPreferencesStore(filesDir: db.filesDir),
      clientFactory: (url) {
        final c = _Client(url, server);
        if (first) client = c;
        return c;
      },
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    const email = 'sync-queue@example.com';
    const password = 'password123';
    if (first) {
      user = (await account.register(
        identifier: email,
        password: password,
        code: '123456',
      )).session!.userId;
    } else {
      expect(
        (await account.login(
          identifier: email,
          password: password,
        )).session!.userId,
        user,
      );
    }
    await account.setAutoSync(true);
    final service = SyncService(
      account: account,
      database: db.db,
      assets: db.assets,
      cache: db.cache,
      clock: systemClock,
      recordFailure: (e, st, {required kind}) => fail('$kind $e $st'),
    );
    addTearDown(service.close);
    await service.syncNow(confirmBaseline: true);
    return service;
  }

  setUp(() async {
    server = FakeServer();
    rig = await openTestRig();
    addTearDown(rig.close);
    sync = await device(rig, first: true);
  });

  Future<String> doc(String id, int size, {bool save = true}) async {
    final data = Uint8List(size)..[0] = size;
    final hash = AssetStore.hashBytes(data);
    if (save) await rig.assets.putBytes(rig.db, hash, data);
    await rig.transactions.run((txn) async {
      await txn.insertValues('material', {
        'id': id,
        'source_kind': 'pdf',
        'title': id,
        'source_file_hash': hash,
      });
      await txn.insertValues('material_page', {
        'id': 'page-$id',
        'material_id': id,
        'page_no': 1,
      });
    });
    return hash;
  }

  Future<void> todo(String id) => rig.transactions.run((txn) async {
    await txn.insertValues('plan_item', {'id': id, 'title': id});
  });

  test('两库同步时慢教材及其页面等待上传，已有和新写入的待办可先到达另一端', () async {
    final other = await openTestRig();
    addTearDown(other.close);
    final peer = await device(other);
    final gate = Completer<void>();
    server.delayBlobUpload = gate.future;
    final hash = await doc('slow', 40);
    await todo('first');
    final started = sync.syncNow();
    try {
      await _until(() => server.blobUploadAttempts == 1);
      expect(server.v2Rows[user]!.keys, ['plan_item|first']);
      await todo('second');
      await sync.schedule(delay: Duration.zero);
      await _until(() => server.v2Rows[user]!.containsKey('plan_item|second'));
      final done = peer.progressEvents.firstWhere((e) => e == null);
      await peer.onCloudChange(generation: 1, head: server.v2HeadOf(user));
      await done.timeout(const Duration(seconds: 5));
      expect(await peer.repo.rowPayload('plan_item', 'second'), isNotNull);
      expect(await peer.repo.rowPayload('material_page', 'page-slow'), isNull);
      expect(await sync.repo.pendingCount(), 2);
    } finally {
      gate.complete();
      await started;
    }
    expect((await peer.syncNow()).downloadedAssets, 1);
    expect(await other.assets.verify(other.db, hash), isTrue);
    expect(await peer.repo.rowPayload('material_page', 'page-slow'), isNotNull);
    expect(await sync.repo.pendingCount(), 0);
  });

  test('损坏原件只保留其依赖，其他文件和记录继续提交', () async {
    await doc('bad', 2, save: false);
    await doc('good', 3);
    await todo('independent');
    await expectLater(sync.syncNow(), throwsStateError);
    expect(
      server.v2Rows[user]!.keys,
      unorderedEquals([
        'material|good',
        'material_page|page-good',
        'plan_item|independent',
      ]),
    );
    expect(await sync.repo.pendingCount(), 2);
    expect((await sync.status()).lastError, contains('附件'));
  });

  test('四个大文件仅占两个分片会话，排队时可取消并释放名额', () async {
    client.hold = true;
    final file = File('${rig.filesDir}/sample');
    final output = await file.open(mode: FileMode.write);
    await output.truncate(ServerClient.resumableUploadThreshold + 1);
    await output.close();
    final cancel = RequestCancelToken();
    final jobs = List.generate(
      4,
      (i) => sync.account.ensureBlobUploaded(
        'id$i',
        file,
        checkExistsFirst: false,
        cancelToken: cancel,
      ),
    );
    final completed = Future.wait(
      jobs.map(
        (job) => expectLater(
          job,
          throwsA(
            isA<ServerProblem>().having((e) => e.isCancelled, 'cancel', true),
          ),
        ),
      ),
    );
    await _until(() => client.active == 2);
    cancel.cancel();
    await completed.timeout(const Duration(seconds: 2));
    expect(client.peak, 2);
    expect(client.active, 0);
    client.release.complete();
    await sync.account.ensureBlobUploaded('id1', file, checkExistsFirst: false);
  });

  test('关闭空间中断未完成的附件，待推记录不出队', () async {
    client.hold = true;
    await doc('cancel', 10);
    final result = expectLater(
      sync.syncNow(),
      throwsA(isA<SyncIdentityChanged>()),
    );
    await client.started.future.timeout(const Duration(seconds: 5));
    await sync.close().timeout(const Duration(seconds: 2));
    await result;
    expect(client.active, 0);
    expect(await sync.repo.pendingCount(), 2);
  });

  test('并发上传显示累计总量，本机回执不再次写入相同行', () async {
    await doc('one', 300);
    await doc('two', 200);
    final updates = <SyncProgress>[];
    final sub = sync.progressEvents.listen((event) {
      if (event?.phase == SyncPhase.uploading) updates.add(event!);
    });
    addTearDown(sub.cancel);
    final changed = <String>{};
    rig.db.onCommitted = (tables) => changed.addAll(tables);
    expect((await sync.syncNow()).pushedCommits, 4);
    expect(changed, isNot(contains('material')));
    expect(updates.last.bytes, 500);
    expect(updates.last.size, 500);
    expect(updates.last.completed, 2);
    expect(await sync.repo.pendingAssets(), isEmpty);
  });
  test('下载限流只重试失败的文件，等待 Retry-After 后恢复，优先处理正在阅读的材料', () async {
    final hashes = <String>[];
    for (var i = 1; i <= 7; i++) {
      hashes.add(await doc('m$i', i));
    }
    await sync.syncNow();
    final other = await openTestRig();
    addTearDown(other.close);
    final peer = await device(other);
    for (final hash in hashes) {
      await (await other.assets.fileFor(other.db, hash)).delete();
      await other.db.writeGenerated(
        (db) => db.saveAppMetadata(
          'sync_asset_$hash',
          hash,
          DateTime.now().toUtc().toIso8601String(),
        ),
      );
    }
    final preferred = hashes.last;
    peer.prioritizeAssets([preferred]);
    final watch = Stopwatch()..start();
    final requests = <String, List<int>>{};
    server.onBlobDownload = (hash) async {
      final log = requests[hash] ??= [];
      log.add(watch.elapsedMilliseconds);
      if (hash == preferred && log.length == 1) {
        throw const ServerProblem(
          code: 'rate_limited',
          status: 429,
          retryAfterSeconds: 1,
        );
      }
    };
    expect((await peer.syncNow()).downloadedAssets, hashes.length);
    expect(requests.keys.take(4), contains(preferred));
    expect(requests[preferred], hasLength(2));
    expect(
      requests[preferred]!.last - requests[preferred]!.first,
      greaterThanOrEqualTo(990),
    );
    expect(requests.values.expand((v) => v), hasLength(8));
    expect(await peer.repo.pendingAssets(), isEmpty);
  });

  test('回收原件时保留同步临时目录和断点，临时文件不算正式原件', () async {
    final root = await rig.assets.directoryFor(rig.db);
    final staging = await Directory('${root.path}/.staging/zhixin-sync-current')
        .create(recursive: true);
    final resume = await Directory('${root.path}/.resume')
        .create(recursive: true);
    final hash = AssetStore.hashBytes([1, 2, 3]);
    final part = await File('${resume.path}/$hash.part').writeAsBytes([1]);
    await part.setLastModified(DateTime.utc(2020));
    await rig.assets.collectGarbage(rig.db, keep: {});
    expect(await staging.exists(), isTrue);
    expect(await part.exists(), isTrue);
    await File('${staging.path}/$hash').writeAsBytes([1]);
    expect(await rig.assets.objectHashes(rig.db), isEmpty);
    await sync.verifyAssets();
    expect(await part.exists(), isFalse);
  });
}
