// 账号摘要读取本机登录态后再刷新设备名册；名册接口失败只记录诊断，
// 不能把已经登录的账号摘要整体抛掉，否则“我的”页会把账号画成未登录。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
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

    transport.offline = true;
    await expectLater(sync.syncNow(), throwsA(isA<ServerProblem>()));
    final failed = await sync.status();
    expect(failed.lastError, '无法连接服务端，请检查网络与服务地址');
    expect(failed.lastError, isNot(contains('ServerProblem')));

    transport.offline = false;
    await sync.syncNow();
    expect((await sync.status()).lastError, isNull);
  });
}

class _SwitchableClient extends http.BaseClient {
  _SwitchableClient(this._inner);

  final http.Client _inner;
  bool offline = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (offline) {
      return Future<http.StreamedResponse>.error(
        http.ClientException('Network unreachable', request.url),
      );
    }
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}
