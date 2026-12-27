// 连续瞬时失败后的退避要跨暂停保留（B3）。
//
// 暂停（换空间、接收云端、清空数据）会取消自动同步的定时器；恢复时若从
// 五秒重新起算，连续失败后的等待会被重置。用例注入可手动触发的定时器，
// 按排期时长核对暂停再恢复沿用原来的退避档位。

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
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

class _ManualTimer implements Timer {
  _ManualTimer(this.delay, this.callback);

  final Duration delay;
  final void Function() callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _active = false;
    callback();
  }
}

List<_ManualTimer> _activeTimers(List<_ManualTimer> timers) =>
    timers.where((timer) => timer.isActive).toList();

Future<_ManualTimer> _waitActive(
  List<_ManualTimer> timers,
  Duration delay, {
  required String reason,
}) async {
  for (var round = 0; round < 400; round++) {
    final active = _activeTimers(timers);
    if (active.length == 1 && active.single.delay == delay) {
      return active.single;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('等待 $delay 的重试定时器超时：$reason');
}

void main() {
  late FakeServer server;
  late List<_ManualTimer> timers;
  late List<Object> failures;
  late SyncService sync;
  late TestRig rig;
  late DateTime now;

  setUp(() async {
    now = systemClock();
    server = FakeServer();
    final counting = _CountingClient(server.client);
    final dir = await Directory.systemTemp.createTemp('zhixin_backoff_');
    addTearDown(() async {
      counting.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: counting),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'backoff@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.setAutoSync(true);

    timers = [];
    Timer timerFactory(Duration delay, void Function() callback) {
      final timer = _ManualTimer(delay, callback);
      timers.add(timer);
      return timer;
    }

    failures = [];
    rig = await openTestRig();
    addTearDown(rig.close);
    sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: () => now,
      recordFailure: (error, _, {required kind}) => failures.add(error),
      timerFactory: timerFactory,
    );
    addTearDown(sync.close);

    // 先完成首次同步，留下一个可以反复推送失败的待推记录。
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'seed', 'name': '种'}),
    );
    await sync.syncNow(confirmBaseline: true);
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'retry', 'name': '重试'}),
    );
  });

  test('查重后原件被回收，推送不出队，自动重试补传原件再提交', () async {
    final bytes = Uint8List.fromList([2, 3, 5]);
    final hash = AssetStore.hashBytes(bytes);
    await rig.assets.putBytes(rig.raw, hash, bytes);
    await rig.transactions.run(
      (txn) => txn.insertValues('material', {
        'id': 'notes',
        'title': '讲义',
        'source_kind': 'pdf',
        'source_file_hash': hash,
      }),
    );
    final accountId = server.userIdOf('backoff@example.com');
    server.blobs[accountId] = {hash: bytes};
    final before = await sync.repo.cursor();
    var pushes = 0;
    server.onPush = () async {
      if (++pushes == 1) {
        server.blobs[accountId]!.remove(hash);
        throw const ServerProblem(
          code: 'conflict',
          status: 409,
          extra: {'resource': 'sync', 'reason': 'attachment_not_ready'},
        );
      }
      // 第二次请求可以先提交不依赖附件的标签。
      if (pushes == 3) expect(server.blobs[accountId]![hash], bytes);
    };
    await sync.schedule();
    _activeTimers(timers).single.fire();
    final retry = await _waitActive(
      timers,
      const Duration(seconds: 5),
      reason: '云端原件已失效',
    );
    expect((await sync.status()).lastError, contains('补传原件'));
    expect(await sync.repo.cursor(), before);
    expect(await sync.repo.pendingCount(), 2);
    final done = sync.progressEvents.firstWhere((event) => event == null);
    retry.fire();
    await done.timeout(const Duration(seconds: 5));
    expect(server.blobExistsRequests, 2);
    expect(pushes, 3);
    expect(server.blobs[accountId]![hash], bytes);
    expect(server.v2Rows[accountId], contains('material|notes'));
    expect(await sync.repo.pendingCount(), 0);
    expect((await sync.status()).lastError, isNull);
    expect(failures, isEmpty);
  });

  test('编辑和重新联网不能提前触发服务端要求等待的重试', () async {
    var pushes = 0;
    server.onPush = () async {
      if (++pushes == 1) {
        throw const ServerProblem(
          code: 'rate_limited',
          status: 429,
          retryAfterSeconds: 40,
        );
      }
    };
    await sync.schedule();
    _activeTimers(timers).single.fire();
    final retry = await _waitActive(
      timers,
      const Duration(seconds: 40),
      reason: '服务端限流',
    );
    now = now.add(const Duration(seconds: 10));
    await sync.scheduleEdit();
    await sync.refreshIfStale(online: true);
    expect(_activeTimers(timers).single, same(retry));
    expect(pushes, 1);
    now = now.add(const Duration(seconds: 30));
    final done = sync.progressEvents.firstWhere((event) => event == null);
    retry.fire();
    await done.timeout(const Duration(seconds: 5));
    expect(pushes, 2);
    expect(await sync.repo.pendingCount(), 0);
  });

  test('每日额度恢复前不因前台通知或网络切换重复请求，待推记录保留', () async {
    server.onPush = () async => throw const ServerProblem(
      code: 'rate_limited',
      status: 429,
      retryAfterSeconds: 600,
      extra: {'reason': 'transfer_daily_limit', 'resource': 'upload'},
    );
    await expectLater(sync.syncNow(), throwsA(isA<ServerProblem>()));
    await sync.onCloudChange(generation: 1, head: 5);
    await sync.refreshIfStale(online: true);
    await sync.scheduleEdit();
    expect(_activeTimers(timers), isEmpty);
    expect(await sync.repo.pendingCount(), 1);
    server.onPush = null;
    now = now.add(const Duration(seconds: 600));
    await sync.refreshIfStale(online: true);
    final done = sync.progressEvents.firstWhere((event) => event == null);
    _activeTimers(timers).single.fire();
    await done.timeout(const Duration(seconds: 5));
    expect(await sync.repo.pendingCount(), 0);
    expect((await sync.status()).lastError, isNull);
  });

  test('推送已出队但拉取中断时，暂停恢复后仍按原档位拉取', () async {
    final before = await sync.repo.cursor();
    var pulls = 0;
    server.onPull = () async {
      if (++pulls <= 2) {
        throw const ServerProblem(code: 'unavailable', status: 503);
      }
    };
    await sync.schedule();
    _activeTimers(timers).single.fire();
    final retry = await _waitActive(
      timers,
      const Duration(seconds: 5),
      reason: '推送成功但拉取失败',
    );
    expect(await sync.repo.pendingCount(), 0);
    expect(await sync.repo.pendingAssets(), isEmpty);
    expect(await sync.repo.cursor(), before);
    retry.fire();
    final pending = await _waitActive(
      timers,
      const Duration(seconds: 10),
      reason: '没有待推记录时仍需重试拉取',
    );
    await sync.withSyncPaused(() async => expect(pending.isActive, isFalse));
    final resumed = await _waitActive(
      timers,
      const Duration(seconds: 10),
      reason: '暂停后恢复拉取',
    );
    final done = sync.progressEvents.firstWhere((event) => event == null);
    resumed.fire();
    await done.timeout(const Duration(seconds: 5));
    expect(pulls, 3);
    expect((await sync.repo.cursor()).lastSeq, before.lastSeq + 1);
    expect((await sync.status()).lastError, isNull);
    expect(_activeTimers(timers), isEmpty);
    expect(failures, isEmpty);
  });

  test('暂停等待在途拉取时断网，恢复后继续退避并补完已出队的推送', () async {
    final before = await sync.repo.cursor();
    final entered = Completer<void>();
    final disconnect = Completer<void>();
    var pulls = 0;
    server.onPull = () async {
      pulls++;
      if (pulls == 2) {
        entered.complete();
        await disconnect.future;
      }
      if (pulls <= 2) throw const SocketException('断网');
    };
    await sync.schedule();
    _activeTimers(timers).single.fire();
    final first = await _waitActive(
      timers,
      const Duration(seconds: 5),
      reason: '首次拉取中断',
    );
    first.fire();
    await entered.future.timeout(const Duration(seconds: 5));
    final pause = sync.withSyncPaused(() async {
      expect(_activeTimers(timers), isEmpty);
      expect(await sync.repo.pendingCount(), 0);
      expect(await sync.repo.cursor(), before);
    });
    disconnect.complete();
    await pause;

    final resumed = await _waitActive(
      timers,
      const Duration(seconds: 10),
      reason: '在途拉取中断后保留下一档重试',
    );
    final done = sync.progressEvents.firstWhere((event) => event == null);
    resumed.fire();
    await done.timeout(const Duration(seconds: 5));
    expect(pulls, 3);
    expect((await sync.repo.cursor()).lastSeq, before.lastSeq + 1);
    expect((await sync.status()).lastError, isNull);
    expect(_activeTimers(timers), isEmpty);
    expect(failures, isEmpty);
  });

  test('连续瞬时失败后暂停再恢复，不会把退避重置回五秒', () async {
    server.pushFailures = 20;

    // 第一次失败之后按五秒重试，第二次按十秒。
    await sync.schedule();
    expect(_activeTimers(timers).single.delay, const Duration(seconds: 5));
    _activeTimers(timers).single.fire();
    await _waitActive(timers, const Duration(seconds: 5), reason: '第一次重试');
    _activeTimers(timers).single.fire();
    final pending = await _waitActive(
      timers,
      const Duration(seconds: 10),
      reason: '第二次重试',
    );

    // 暂停取消的是这个十秒定时器；恢复后应按十秒补排，而不是回到五秒。
    await sync.withSyncPaused(() async {
      expect(pending.isActive, isFalse, reason: '暂停应取消待执行的重试');
    });
    final resumed = await _waitActive(
      timers,
      const Duration(seconds: 10),
      reason: '暂停恢复后的补排',
    );
    expect(resumed.delay, isNot(const Duration(seconds: 5)));

    // 接着失败时继续往后一档，用完后交给失败记录，不再排期。
    resumed.fire();
    final last = await _waitActive(
      timers,
      const Duration(seconds: 20),
      reason: '第三次重试',
    );
    last.fire();
    for (var round = 0; round < 200 && failures.isEmpty; round++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(failures, isNotEmpty);
    expect(_activeTimers(timers), isEmpty, reason: '三次重试后不再排期');
  });
}

class _CountingClient extends http.BaseClient {
  _CountingClient(this._inner);

  final http.Client _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() => _inner.close();
}
