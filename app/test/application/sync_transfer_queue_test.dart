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
  int sample = 0;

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
    if (sample > 0) onProgress?.call(sample, await file.length());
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
  var unmetered = true;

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
      isUnmetered: () async => unmetered,
      recordFailure: (e, st, {required kind}) => fail('$kind $e $st'),
    );
    addTearDown(service.close);
    await service.syncNow(confirmBaseline: true);
    return service;
  }

  setUp(() async {
    unmetered = true;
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

  test('暂停、取消和重新开始只影响指定附件，重启后可以恢复', () async {
    await sync.account.setAutoSync(false);
    client.hold = true;
    final hash = await doc('chapter', 20);
    await todo('independent');
    final running = sync.syncNow();
    await client.started.future.timeout(const Duration(seconds: 5));
    await sync.transfers.pause(hash);
    await running;
    expect(sync.transfers.item(hash)?.state, AttachmentState.paused);
    expect(await sync.repo.pendingCount(), 2);
    expect(server.v2Rows[user]!.keys, ['plan_item|independent']);
    final reopened = SyncService(
      account: sync.account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: systemClock,
      recordFailure: (e, st, {required kind}) => fail('$kind $e $st'),
    );
    addTearDown(reopened.close);
    final manager = reopened.transfers;
    await manager.refresh();
    expect(manager.item(hash)?.state, AttachmentState.paused);
    expect(manager.item(hash)?.name, 'chapter');
    await manager.cancel(hash);
    await reopened.syncNow();
    expect(manager.item(hash)?.state, AttachmentState.cancelled);
    expect(await rig.assets.verify(rig.db, hash), isTrue);
    expect(await reopened.repo.pendingCount(), 2);
    client.hold = false;
    await manager.resume(hash);
    expect(await reopened.repo.pendingCount(), 0);
    expect(manager.item(hash)?.state, AttachmentState.complete);
  });

  test('按需下载先同步目录，再按打开的材料下载，关闭后自动补齐原件', () async {
    final other = await openTestRig();
    addTearDown(other.close);
    final peer = await device(other);
    await peer.account.setAutoSync(false);
    await peer.transfers.configure(onDemand: true);
    final a = await doc('first', 32);
    final b = await doc('second', 33);
    await sync.syncNow();
    expect((await peer.syncNow()).downloadedAssets, 0);
    expect(await peer.repo.rowPayload('material', 'first'), isNotNull);
    expect(await other.assets.verify(other.db, a), isFalse);
    expect(peer.transfers.item(a)?.state, AttachmentState.waiting);
    await peer.account.setAutoSync(true);
    final done = peer.progressEvents.firstWhere((e) => e == null);
    peer.prioritizeAssets([a]);
    await done.timeout(const Duration(seconds: 5));
    expect(await other.assets.verify(other.db, a), isTrue);
    expect(await other.assets.verify(other.db, b), isFalse);
    expect(await peer.transfers.presence(a), '本机已有原件 · 云端已有原件');
    await peer.account.setAutoSync(false);
    await peer.transfers.configure(onDemand: false);
    await peer.syncNow();
    expect(await other.assets.verify(other.db, b), isTrue);
    expect(await peer.repo.pendingAssets(), isEmpty);
  });

  test('计费网络限制仅阻止附件，切回非计费网络后继续', () async {
    await sync.account.setAutoSync(false);
    unmetered = false;
    await sync.transfers.configure(wifiOnly: true);
    final hash = await doc('limited', 42);
    await todo('independent');
    await sync.syncNow();
    expect(sync.transfers.item(hash)?.state, AttachmentState.waiting);
    expect(server.blobUploadAttempts, 0);
    expect(server.v2Rows[user]!.keys, ['plan_item|independent']);
    unmetered = true;
    await sync.networkChanged();
    await sync.syncNow();
    expect(await sync.repo.pendingCount(), 0);
    expect(sync.transfers.item(hash)?.state, AttachmentState.complete);
  });

  test('整库接收在临时库遵守原账号的网络限制，用量计入原账号', () async {
    await doc('restore', 42);
    await sync.syncNow();
    await sync.account.setAutoSync(false);
    unmetered = false;
    await sync.transfers.configure(wifiOnly: true, onDemand: true);
    final staged = await openTestRig();
    addTearDown(staged.close);
    final receiver = SyncService(
      account: sync.account,
      database: staged.db,
      assets: staged.assets,
      cache: staged.cache,
      clock: systemClock,
      isUnmetered: () async => unmetered,
      progressTarget: sync,
      pullOnly: true,
      recordFailure: (e, st, {required kind}) => fail('$kind $e $st'),
    );
    addTearDown(receiver.close);
    await expectLater(
      receiver.syncNow(),
      throwsA(isA<StateError>().having((e) => e.message, '原因', contains('网络'))),
    );
    expect(server.blobDownloadAttempts, 0);
    expect(await receiver.repo.pendingAssets(), hasLength(1));
    unmetered = true;
    server.onBlobDownload = (_) async {
      unmetered = false;
      await sync.networkChanged();
    };
    await expectLater(receiver.syncNow(), throwsStateError);
    expect(await receiver.repo.pendingAssets(), hasLength(1));
    server.onBlobDownload = null;
    await sync.transfers.configure(wifiOnly: false, limit: 42);
    expect((await receiver.syncNow()).downloadedAssets, 1);
    expect(sync.transfers.used, 42);
    expect(await receiver.repo.pendingAssets(), isEmpty);
  });

  test('达到计费网络上限暂停活动任务，切换网络保留当日用量', () async {
    await sync.account.setAutoSync(false);
    unmetered = false;
    await sync.transfers.configure(limit: 10);
    final hash = await doc('limited', 60);
    client.hold = true;
    client.sample = 12;
    await sync.syncNow().timeout(const Duration(seconds: 5));
    expect(sync.transfers.item(hash)?.state, AttachmentState.waiting);
    expect(sync.transfers.used, 12);
    expect(await sync.repo.pendingCount(), 2);
    unmetered = true;
    await sync.networkChanged();
    client.hold = false;
    await sync.syncNow();
    expect(sync.transfers.used, 12);
    expect(await sync.repo.pendingCount(), 0);
  });

  test('单文件重试预算耗尽时同步队列和自动排期不重复请求', () {
    expect(
      SyncService.isTransientFailure(
        const ServerProblem(
          code: 'upstream_failed',
          status: 503,
          extra: {'transfer_retry_exhausted': true},
        ),
      ),
      isFalse,
    );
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
  test('长时间限流立即结束本轮并保留待下载原件，不占用手动同步', () async {
    final other = await openTestRig();
    addTearDown(other.close);
    final peer = await device(other);
    final hash = await doc('chapter', 20);
    await sync.syncNow();
    var requests = 0;
    server.onBlobDownload = (_) async {
      requests++;
      throw const ServerProblem(
        code: 'unavailable',
        status: 503,
        retryAfterSeconds: 120,
      );
    };
    await expectLater(
      peer.syncNow().timeout(const Duration(seconds: 5)),
      throwsA(
        isA<ServerProblem>().having(
          (e) => e.retryAfterSeconds,
          'retryAfter',
          120,
        ),
      ),
    );
    expect(requests, 1);
    expect(peer.syncing, isFalse);
    expect(await peer.repo.pendingAssets(), {hash});
    expect(await other.assets.verify(other.db, hash), isFalse);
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
