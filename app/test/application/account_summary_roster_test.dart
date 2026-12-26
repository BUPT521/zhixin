// 账号摘要读取本机登录态后再刷新设备名册；名册接口失败只记录诊断，
// 不能把已经登录的账号摘要整体抛掉，否则“我的”页会把账号画成未登录。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/account_summary.dart';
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

void main() {
  test('设备名册读取失败只记诊断，账号摘要仍保留登录态且之后可恢复', () async {
    final server = FakeServer();
    final dir = await Directory.systemTemp.createTemp('zhixin_summary_');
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
      identifier: 'summary@example.com',
      password: 'password123',
      code: '123456',
    );

    final rig = await openTestRig();
    addTearDown(rig.close);
    final failures = <String>[];
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) => failures.add(kind),
    );
    addTearDown(sync.close);
    final reader = AccountSummaryReader(account: account, sync: sync);

    server.deviceListFailures = 1;
    final offlineRoster = await reader.read();
    expect(offlineRoster.signedIn, isTrue);
    expect(offlineRoster.sync.signedIn, isTrue);
    expect(offlineRoster.sync.lastError, isNull);
    expect(offlineRoster.localDeviceId, isNotNull);
    expect(failures, ['sync_roster']);
    expect(sync.devices, isEmpty);

    final recovered = await reader.read();
    expect(recovered.signedIn, isTrue);
    expect(recovered.localDeviceId, isNotNull);
    expect(
      sync.devices.map((device) => device.deviceId),
      contains(recovered.localDeviceId),
    );
    expect(failures, ['sync_roster']);
  });

  test('同步离线失败后账号状态显示可读说明，恢复联网后清除', () async {
    final server = FakeServer();
    final transport = _SwitchableClient(server.client);
    final dir = await Directory.systemTemp.createTemp('zhixin_sync_error_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: transport),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'sync-error@example.com',
      password: 'password123',
      code: '123456',
    );

    final rig = await openTestRig();
    addTearDown(rig.close);
    final failures = <Object>[];
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (error, _, {required kind}) => failures.add(error),
    );
    addTearDown(sync.close);
    await sync.syncNow(confirmBaseline: true);

    transport.failure = http.ClientException('Network unreachable');
    await expectLater(sync.syncNow(), throwsA(isA<ServerProblem>()));
    final failed = await sync.status();
    expect(failed.lastError, '无法连接服务端，请检查网络与服务地址');
    expect(failed.lastError, isNot(contains('ServerProblem')));

    for (final error in [
      TimeoutException('waiting'),
      const ServerProblem(code: 'unavailable', status: 408),
    ]) {
      transport.failure = error;
      await expectLater(
        sync.syncNow(),
        throwsA(
          isA<ServerProblem>().having(
            (e) => SyncService.isTransientFailure(e),
            'retry',
            isTrue,
          ),
        ),
      );
      final timedOut = await sync.status();
      expect(timedOut.offline, isFalse);
      expect(timedOut.lastError, '同步请求超时，本机记录已保留。请稍后重试。');
    }
    transport.failure = null;
    await sync.syncNow();
    expect((await sync.status()).lastError, isNull);
  });

  test('已开通收款但缺少余额副本时补查余额后重读今日额度', () async {
    final server = FakeServer();
    var hasBalanceCopy = false;
    var balanceRequests = 0;
    var quotaRequests = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/llm/quota') {
        quotaRequests++;
        return http.Response(
          jsonEncode({
            'day': '2026-12-24',
            'used_points': 5,
            'free_points': 40,
            'charged_points': 0,
            if (hasBalanceCopy) 'remaining_points': 320,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/v1/me/model-quota-purchases/quota') {
        balanceRequests++;
        hasBalanceCopy = true;
        return http.Response(
          jsonEncode({'remaining': 320, 'total': 320, 'used': 0}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await server.client.send(forwarded));
    });
    final dir = await Directory.systemTemp.createTemp('zhixin_quota_seed_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'quota-seed@example.com',
      password: 'password123',
      code: '123456',
    );
    final rig = await openTestRig();
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);
    final reader = AccountSummaryReader(account: account, sync: sync);

    final quota = await reader.readQuota();
    expect(balanceRequests, 1);
    expect(quotaRequests, 2);
    expect(quota?.chargedPoints, 0);
    expect(quota?.remainingPoints, 320);

    final again = await reader.readQuota();
    expect(balanceRequests, 1);
    expect(quotaRequests, 3);
    expect(again?.remainingPoints, 320);
  });

  test('补查余额失败时保留免费额度，未开通收款时不请求余额接口', () async {
    final server = FakeServer();
    var paidEnabled = true;
    var balanceRequests = 0;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/llm/quota') {
        return http.Response(
          jsonEncode({
            'day': '2026-12-24',
            'used_points': 8,
            'free_points': 40,
            if (paidEnabled) 'charged_points': 0,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/v1/me/model-quota-purchases/quota') {
        balanceRequests++;
        return http.Response(
          jsonEncode({
            'type': 'about:blank',
            'title': 'unavailable',
            'status': 503,
            'code': 'unavailable',
          }),
          503,
          headers: {'content-type': 'application/problem+json'},
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await server.client.send(forwarded));
    });
    final dir = await Directory.systemTemp.createTemp('zhixin_quota_fail_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'quota-fail@example.com',
      password: 'password123',
      code: '123456',
    );
    final rig = await openTestRig();
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);
    final reader = AccountSummaryReader(account: account, sync: sync);

    final unavailable = await reader.readQuota();
    expect(balanceRequests, 1);
    expect(unavailable?.usedPoints, 8);
    expect(unavailable?.freePoints, 40);
    expect(unavailable?.chargedPoints, 0);
    expect(unavailable?.remainingPoints, isNull);

    paidEnabled = false;
    final disabled = await reader.readQuota();
    expect(balanceRequests, 1);
    expect(disabled?.chargedPoints, isNull);
    expect(disabled?.remainingPoints, isNull);
  });

  test('补查余额期间账号退出时不返回旧账号的额度', () async {
    final server = FakeServer();
    final balanceStarted = Completer<void>();
    final balanceRelease = Completer<void>();
    final client = MockClient((request) async {
      if (request.url.path == '/v1/llm/quota') {
        return http.Response(
          jsonEncode({
            'day': '2026-12-24',
            'used_points': 4,
            'free_points': 40,
            'charged_points': 0,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/v1/me/model-quota-purchases/quota') {
        balanceStarted.complete();
        await balanceRelease.future;
        return http.Response(
          jsonEncode({'remaining': 0, 'total': 0, 'used': 0}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await server.client.send(forwarded));
    });
    final dir = await Directory.systemTemp.createTemp('zhixin_quota_out_');
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'quota-out@example.com',
      password: 'password123',
      code: '123456',
    );
    final rig = await openTestRig();
    addTearDown(rig.close);
    final sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: AttachmentCache(filesDir: () => dir.path),
      clock: systemClock,
      recordFailure: (_, _, {required kind}) {},
    );
    addTearDown(sync.close);
    final reader = AccountSummaryReader(account: account, sync: sync);

    final pending = reader.readQuota();
    await balanceStarted.future;
    await account.logout();
    balanceRelease.complete();

    expect(await pending, isNull);
  });
}

class _SwitchableClient extends http.BaseClient {
  _SwitchableClient(this._inner);

  final http.Client _inner;
  Object? failure;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (failure case final error?) return Future.error(error);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
