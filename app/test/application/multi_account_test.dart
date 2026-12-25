import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';

import '../support/fake_server.dart';

void main() {
  const first = 'one@example.com';
  const second = 'two@example.com';
  late Directory dir;
  late FakeServer server;
  late MemorySecretStore secrets;
  late AccountService service;
  late DateTime now;
  var failOpen = false;
  var online = true;

  AccountService open() => AccountService(
    store: AccountStore(secrets),
    devicePreferences: DevicePreferencesStore(filesDir: dir.path),
    syncPreferences: SyncPreferencesStore(filesDir: dir.path),
    now: () => now,
    networkAllowed: () => online,
    clientFactory: (base) =>
        ServerClient(baseUrl: base, httpClient: server.client),
    onSignedIn: (_, _, {required restoring}) async {
      if (failOpen) throw const FileSystemException();
    },
    onSignedOut: (_) async {},
  );

  Future<String> register(String email) async {
    final result = await service.register(
      identifier: email,
      password: 'password123',
      code: '123456',
    );
    return result.session!.spaceId;
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin-multi-account');
    secrets = MemorySecretStore();
    server = FakeServer();
    now = DateTime.now();
    failOpen = false;
    online = true;
    service = open();
    await service.setServerBaseUrl('http://server.test');
  });

  tearDown(() async {
    service.dispose();
    await dir.delete(recursive: true);
  });

  test('重启、离线切换与单独退出都只使用选中的账号', () async {
    final a = await register(first);
    final token = await service.accessTokenOrNull();
    final b = await register(second);
    expect(await service.accessTokenOrNull(), isNot(token));
    service.dispose();
    service = open();
    expect((await service.snapshot()).displayLabel, second);
    online = false;
    await service.switchAccount(a);
    expect((await service.snapshot()).displayLabel, first);
    expect(await service.accessTokenOrNull(), isNull);
    online = true;
    expect(await service.accessTokenOrNull(), token);
    await service.logout();
    expect((await service.snapshot()).signedIn, isFalse);
    expect((await service.savedAccounts()).single.spaceId, b);
    await service.switchAccount(b);
    expect((await service.snapshot()).displayLabel, second);
    expect(await service.savedAccounts(), isEmpty);
  });

  test('登录失败和目标空间打开失败保留原账号，重复登录不增加条目', () async {
    final a = await register(first);
    await register(second);
    await expectLater(
      service.login(identifier: first, password: 'incorrect'),
      throwsA(isA<ServerProblem>()),
    );
    failOpen = true;
    await expectLater(
      service.switchAccount(a),
      throwsA(isA<FileSystemException>()),
    );
    expect((await service.snapshot()).displayLabel, second);
    failOpen = false;
    await service.login(identifier: first, password: 'password123');
    expect((await service.savedAccounts()).single.label, second);
    await service.login(identifier: first, password: 'password123');
    expect((await service.savedAccounts()).single.label, second);
  });

  test('重设非当前账号的密码只移除该账号，移除登录后不能按旧标识切换', () async {
    final a = await register(first);
    await register(second);
    await service.requestPasswordReset(first);
    await service.resetPassword(
      identifier: first,
      code: server.codeFor(first, 'reset_password')!,
      newPassword: 'updated123',
    );
    expect((await service.snapshot()).displayLabel, second);
    expect(await service.savedAccounts(), isEmpty);
    await service.login(identifier: first, password: 'updated123');
    final b = (await service.savedAccounts()).single.spaceId;
    await service.forgetAccount(b);
    await expectLater(
      service.switchAccount(b),
      throwsA(isA<AccountConfigException>()),
    );
    expect((await service.snapshot()).session!.spaceId, a);
  });

  test('刷新已轮换的凭据可切回，超出刷新重试窗口时保留当前账号', () async {
    final a = await register(first);
    final old = await service.accessTokenOrNull();
    now = now.add(const Duration(hours: 2));
    final fresh = await service.accessTokenOrNull();
    expect(fresh, isNotNull);
    expect(fresh, isNot(old));
    now = DateTime.now();
    final b = await register(second);
    await service.switchAccount(a);
    expect(await service.accessTokenOrNull(), fresh);
    final session = (await service.snapshot()).session!;
    await service.store.save(
      session.copyWith(refreshRequestId: 'pending', refreshStartedAt: now),
    );
    await service.switchAccount(b);
    now = now.add(const Duration(minutes: 1));
    expect((await service.savedAccounts()).single.expired, isTrue);
    await expectLater(
      service.switchAccount(a),
      throwsA(isA<AccountConfigException>()),
    );
    expect((await service.snapshot()).displayLabel, second);
  });

  test('更换实例撤下全部旧登录，即使切回原地址也不自动恢复', () async {
    final a = await register(first);
    await register(second);
    await service.setServerBaseUrl('http://other.test');
    expect(await service.savedAccounts(), isEmpty);
    await service.setServerBaseUrl('http://server.test');
    await expectLater(
      service.switchAccount(a),
      throwsA(isA<AccountConfigException>()),
    );
    expect((await service.snapshot()).signedIn, isFalse);
  });
}
