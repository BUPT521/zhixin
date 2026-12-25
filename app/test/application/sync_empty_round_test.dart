// 本机提交只在新增待推变更时继续排期，回到页面可以按需拉取。
//
// 同步自己写下的游标与回执也会经过提交回调；如果每轮结束都因为这几张表的
// 提交再排一轮，两端静止时就会每五秒发一次空同步。用例给 SyncService 注入
// 可手动触发的定时器，用假服务端统计请求数，核对完成一轮后推进多个五秒
// 周期不再产生请求。

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:zhixin/app_maintenance.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

/// 记录每个请求的路径，用请求数判断是否真的又发起了同步。
class _CountingClient extends http.BaseClient {
  _CountingClient(this._inner);

  final http.Client _inner;
  final List<String> requests = [];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    requests.add('${request.method} ${request.url.path}');
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

/// 不自行到期的手动定时器：用例决定什么时候触发，也能读到排期时长。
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

Future<void> _waitForRound(
  SyncService sync,
  bool Function() started, {
  Duration timeout = const Duration(seconds: 15),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
    if (!started()) continue;
    if (sync.syncing) continue;
    if (await sync.repo.pendingCount() != 0) continue;
    // 一轮结束后留一点时间，确认没有紧接着再排一轮。
    await Future<void>.delayed(const Duration(milliseconds: 50));
    if (!sync.syncing && await sync.repo.pendingCount() == 0) return;
  }
  fail('等待同步完成超时');
}

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(deadline)) {
    if (condition()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('等待条件成立超时');
}

void main() {
  test('两端静止时完成一轮后推进多个五秒周期不再产生同步请求', () async {
    final server = FakeServer();
    final counting = _CountingClient(server.client);
    final dir = await Directory.systemTemp.createTemp('zhixin_empty_sync_');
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
      identifier: 'schedule@example.com',
      password: 'password123',
      code: '123456',
    );
    await account.setAutoSync(true);

    final timers = <_ManualTimer>[];
    Timer timerFactory(Duration delay, void Function() callback) {
      final timer = _ManualTimer(delay, callback);
      timers.add(timer);
      return timer;
    }

    final rig = await openTestRig();
    addTearDown(rig.close);
    var now = systemClock();
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: () => now,
      recordFailure: (_, _, {required kind}) {},
      timerFactory: timerFactory,
    );
    addTearDown(sync.close);

    var scheduled = 0;
    rig.db.onCommitted = (tables) {
      if (!AppMaintenance.shouldScheduleSync(tables)) return;
      scheduled++;
      unawaited(sync.schedule());
    };

    // 空库先确认首连，建立世代与游标；这一步不该留下定时器。
    await sync.refreshIfStale();
    expect(timers, isEmpty, reason: '不抢启动流程的首轮排期');
    await sync.syncNow(confirmBaseline: true);
    expect(timers, isEmpty);

    // 本机新增一行待推：提交回调按五秒延后排一轮。
    await rig.transactions.run(
      (txn) => txn.insertValues('tag', {'id': 'g1', 'name': '目标'}),
    );
    await _waitUntil(() => timers.isNotEmpty);
    expect(scheduled, 1);
    expect(timers, hasLength(1));
    expect(timers.single.delay, const Duration(seconds: 5));
    now = now.add(const Duration(minutes: 1));
    await sync.refreshIfStale();
    expect(timers.single.isActive, isTrue, reason: '不挤掉本机写入的延迟推送');

    final beforeRound = counting.requests.length;
    timers.single.fire();
    await _waitForRound(sync, () => counting.requests.length > beforeRound);

    final afterRound = counting.requests.length;
    expect(afterRound, greaterThan(beforeRound), reason: '第一轮应真的发出同步请求');
    expect(await sync.repo.pendingCount(), 0);
    expect(scheduled, 1, reason: '同步自己写下的游标与回执不应再次触发调度');
    expect(
      timers.where((timer) => timer.isActive),
      isEmpty,
      reason: '成功完成一轮后不应留下重试定时器',
    );

    // 两端静止：每多推进一个五秒周期，都只排期、不发请求。
    for (var period = 0; period < 3; period++) {
      await sync.schedule();
      expect(timers.last.isActive, isTrue);
      expect(timers.last.delay, const Duration(seconds: 5));
      timers.last.fire();
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    expect(
      counting.requests.length,
      afterRound,
      reason: '没有新的本机待推变更时，空同步不应反复发请求',
    );
    expect(await sync.repo.pendingCount(), 0);
    expect(scheduled, 1);

    server.putSyncedTag((await account.snapshot()).session!.userId);
    final beforeRefresh = timers.length;
    now = now.add(const Duration(seconds: 29));
    await sync.refreshIfStale();
    expect(timers, hasLength(beforeRefresh));
    now = now.add(const Duration(seconds: 1));
    await sync.refreshIfStale();
    await sync.refreshIfStale();
    expect(timers, hasLength(beforeRefresh + 1));
    expect(timers.last.delay, Duration.zero);
    timers.last.fire();
    await _waitForRound(sync, () => counting.requests.length > afterRound);
    expect(
      counting.requests.skip(afterRound),
      equals(['GET /v2/sync/state', 'GET /v2/sync/pull']),
    );
    final afterPull = counting.requests.length;
    await sync.refreshIfStale();
    expect(timers.last.isActive, isFalse);

    await sync.scheduleEdit();
    expect(timers.last.delay, const Duration(milliseconds: 750));
    now = now.add(const Duration(milliseconds: 9600));
    await sync.scheduleEdit();
    expect(timers.last.delay, const Duration(milliseconds: 400));
    await sync.refreshIfStale(online: true);
    expect(timers.last.delay, Duration.zero);
    timers.last.fire();
    await _waitForRound(sync, () => counting.requests.length > afterPull);
    expect(counting.requests.skip(afterPull), equals(['GET /v2/sync/state']));
    final afterOnline = timers.length;
    await account.setAutoSync(false);
    now = now.add(const Duration(minutes: 1));
    await sync.refreshIfStale();
    expect(timers, hasLength(afterOnline), reason: '关闭自动同步后不再排期');
  });

  test('同步成功时刻落库，服务重建后仍可显示且重置游标时清除', () async {
    final server = FakeServer();
    final dir = await Directory.systemTemp.createTemp('zhixin_last_sync_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });

    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'last-sync@example.com',
      password: 'password123',
      code: '123456',
    );

    final rig = await openTestRig();
    addTearDown(rig.close);
    final syncedAt = DateTime.utc(2026, 12, 18, 20, 15);
    SyncService build() => SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: () => syncedAt,
      recordFailure: (_, _, {required kind}) {},
    );

    final first = build();
    addTearDown(first.close);
    await first.syncNow(confirmBaseline: true);
    expect((await first.status()).lastSyncedAt, syncedAt);

    // 新进程的 SyncService 内存中没有上一时刻，账号卡仍应读到持久化的值。
    final restarted = build();
    addTearDown(restarted.close);
    expect((await restarted.status()).lastSyncedAt, syncedAt);

    await restarted.clearState(forgetPosition: true);
    expect((await restarted.status()).lastSyncedAt, isNull);
  });
}
