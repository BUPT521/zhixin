// 账号操作的结果分类：哪些失败只是重新输入，哪些要保留登录状态。
//
// 登录、清云、删号与改设备名共用一个账号服务，失败之后保留了什么各不相同：
// 密码不对时账号与登录状态都不动，云端还有操作时只提示稍后重试；删号之前读一次
// 积分余额只为提示，读不到按未知处理，不能拦住删除。重发冷却只按服务端给的等待
// 秒数开始，其余失败不动倒计时。

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/account_actions.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/sync_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_policy.dart';

import '../support/fake_server.dart';
import '../support/test_db.dart';

void main() {
  const email = 'account-actions-2@example.com';
  const password = 'password123';

  late FakeServer server;
  late Directory dir;
  late AccountService account;
  late SyncService sync;
  late AccountActions actions;
  late List<String> clearedPasswords;
  late List<String> deletedSpaces;
  late Object? clearFailure;
  late TestRig rig;

  setUp(() async {
    server = FakeServer();
    dir = await Directory.systemTemp.createTemp('zhixin_account_actions_2');
    account = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    addTearDown(account.dispose);
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: email,
      password: password,
      code: '123456',
    );
    rig = await openTestRig();
    addTearDown(rig.close);
    sync = SyncService(
      account: account,
      database: rig.db,
      assets: rig.assets,
      cache: rig.cache,
      clock: systemClock,
      recordFailure: (error, stack, {required String kind}) {},
    );
    addTearDown(sync.close);
    clearedPasswords = [];
    deletedSpaces = [];
    clearFailure = null;
    actions = AccountActions(
      account: account,
      sync: sync,
      clearAllData: (input) async {
        clearedPasswords.add(input);
        final failure = clearFailure;
        if (failure != null) throw failure;
      },
      deleteLocalSpace: (spaceId) async => deletedSpaces.add(spaceId),
    );
    addTearDown(actions.dispose);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('清空数据时云端还有操作只提示稍后重试，密码不对才要求在页面上重填', () async {
    clearFailure = const ServerProblem(
      code: 'conflict',
      status: 409,
      extra: {'head': 3},
    );
    final conflict = await actions.clearData(
      password: password,
      managesSpaces: false,
    );
    expect(conflict, isNotNull);
    expect(conflict!.failed, isFalse, reason: '并发冲突不算输入不合规');
    expect(conflict.message, '该账号还有云端操作在进行，请稍后重试');

    clearFailure = const ServerProblem(
      code: 'invalid_credentials',
      status: 401,
    );
    final rejected = await actions.clearData(
      password: 'wrong-password',
      managesSpaces: false,
    );
    expect(rejected!.failed, isTrue);
    expect(rejected.message, '密码不正确，请重新输入');
    expect((await account.snapshot()).signedIn, isTrue, reason: '失败不动登录状态');

    clearFailure = const ServerProblem(code: 'unavailable', status: 503);
    await expectLater(
      actions.clearData(password: password, managesSpaces: false),
      throwsA(isA<ServerProblem>()),
    );

    clearFailure = null;
    final cleared = await actions.clearData(
      password: password,
      managesSpaces: false,
    );
    expect(cleared!.reload, isTrue);
    expect(cleared.message, '本机与云端数据已清除，登录状态保留');
    expect(clearedPasswords, [password, 'wrong-password', password, password]);

    final switching = await actions.clearData(
      password: password,
      managesSpaces: true,
    );
    expect(switching, isNull, reason: '管理空间的实例清云之后会换空间，本页随之卸载');
  });

  test('删除账号密码不对时账号保持原样，删号成功之后清掉同步状态', () async {
    final rejected = await actions.deleteAccount(
      password: 'wrong-password',
      managesSpaces: false,
    );
    expect(rejected!.failed, isTrue);
    expect(rejected.message, '密码不正确；账号与云端数据没有改动，登录状态保留');
    expect((await account.snapshot()).signedIn, isTrue);
    expect(server.deleteAttempts, 1);

    final deleted = await actions.deleteAccount(
      password: password,
      managesSpaces: false,
    );
    expect(deleted!.reload, isTrue);
    expect(deleted.message, '账号与云端数据已删除；本机记录仍在');
    final status = await sync.status();
    expect(status.signedIn, isFalse);
    expect(status.serverHead, isNull, reason: '删号之后同步位置不再继续推进');
  });

  test('退出登录在管理空间的实例上返回空，普通实例给出保留本机记录的说明', () async {
    final switching = await actions.logout(
      deleteSpace: false,
      managesSpaces: true,
    );
    expect(switching, isNull);
    expect((await account.snapshot()).signedIn, isFalse);

    await account.login(identifier: email, password: password);
    final signedOut = await actions.logout(
      deleteSpace: false,
      managesSpaces: false,
    );
    expect(signedOut!.reload, isTrue);
    expect(signedOut.message, contains('本机记录仍在'));
    expect((await account.snapshot()).signedIn, isFalse);
  });

  test('改设备名去掉首尾空白，空别名表示清除别名', () async {
    // 服务端只改名册里已有的设备：先读一次名册，这台设备随之登记。
    await sync.refreshDevices();
    final renamed = await actions.renameDevice(
      deviceId: (await account.deviceId()),
      alias: '  自习室电脑 ',
    );
    expect(renamed.failed, isFalse);
    expect(renamed.message, '已把设备名改为“自习室电脑”');

    final cleared = await actions.renameDevice(
      deviceId: (await account.deviceId()),
      alias: '   ',
    );
    expect(cleared.message, '已清除这台设备的别名');
    expect(sync.devices.single.alias.trim(), isEmpty);
  });

  test('删除本机空间交给应用根执行，说明里带上空间名称', () async {
    final result = await actions.deleteLocalSpaceById(
      spaceId: 'space-spare',
      label: '备用空间',
    );
    expect(result.message, '已删除本机空间“备用空间”');
    expect(deletedSpaces, ['space-spare']);
  });

  test('删除之前读到余额就带上，余额不可用或读取失败都按未知处理', () async {
    late AccountService quotaAccount;
    void Function()? onPurchase;
    String? purchaseBody;
    final client = MockClient((request) async {
      if (request.url.path == '/v1/me/model-quota-purchases') {
        onPurchase?.call();
        final body = purchaseBody!;
        return http.Response(
          body,
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      return http.Response.fromStream(await server.client.send(forwarded));
    });
    addTearDown(client.close);
    quotaAccount = AccountService(
      store: AccountStore(MemorySecretStore()),
      devicePreferences: DevicePreferencesStore(filesDir: dir.path),
      syncPreferences: SyncPreferencesStore(filesDir: dir.path),
      clientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    addTearDown(quotaAccount.dispose);
    await quotaAccount.setServerBaseUrl('http://server.test');
    await quotaAccount.register(
      identifier: 'quota-before-delete@example.com',
      password: password,
      code: '123456',
    );
    final quotaActions = AccountActions(
      account: quotaAccount,
      sync: sync,
      clearAllData: (_) async {},
      deleteLocalSpace: (_) async {},
    );
    addTearDown(quotaActions.dispose);

    purchaseBody = jsonEncode({
      'balance_points': 240,
      'balance_unavailable': false,
    });
    expect(
      await quotaActions.remainingPointsBeforeDelete(contactVerified: true),
      240,
    );

    purchaseBody = jsonEncode({
      'balance_points': 0,
      'balance_unavailable': true,
    });
    expect(
      await quotaActions.remainingPointsBeforeDelete(contactVerified: true),
      isNull,
      reason: '余额副本还没读到时按未知处理',
    );

    purchaseBody = '<html>bad</html>';
    expect(
      await quotaActions.remainingPointsBeforeDelete(contactVerified: true),
      isNull,
      reason: '读不到余额只影响提示，删除流程照常继续',
    );

    // 读取期间换了账号：这份余额不属于要删除的账号。dispose 推进身份代次，
    // 用它模拟读余额途中退出登录。
    purchaseBody = jsonEncode({
      'balance_points': 240,
      'balance_unavailable': false,
    });
    onPurchase = () => quotaAccount.dispose();
    expect(
      await quotaActions.remainingPointsBeforeDelete(contactVerified: true),
      isNull,
    );
  });

  test('重发冷却只按服务端给出的等待秒数开始，其余失败不动倒计时', () async {
    actions.cooldownFrom(
      const ServerProblem(
        code: 'rate_limited',
        status: 429,
        retryAfterSeconds: 30,
      ),
    );
    expect(actions.state.resendWait, 30);
    expect(actions.state.cooling, isTrue);

    actions.cooldownFrom(
      const ServerProblem(code: 'rate_limited', status: 429),
    );
    expect(actions.state.resendWait, 30, reason: '没有等待时长时保留原来的倒计时');

    actions.cooldownFrom(
      const ServerProblem(
        code: 'rate_limited',
        status: 429,
        retryAfterSeconds: 0,
      ),
    );
    expect(actions.state.resendWait, 30);

    actions.cooldownFrom(StateError('不是服务端拒绝'));
    expect(actions.state.resendWait, 30);

    await actions.sendIdentityCode(
      identityId:
          (await account.refreshAccount()).profile!.identities.single.id,
      identifier: email,
    );
    expect(actions.state.resendWait, AccountActions.resendCooldownSeconds);

    actions.clearCooldown();
    expect(actions.state.cooling, isFalse);
    expect(
      actions.state.codeSentFor(AccountAction.sendIdentityCode),
      isTrue,
      reason: '只清冷却，不清验证码已经发出的标记',
    );
  });

  test('重发倒计时到点之后自动放开，长等待不再按秒唤醒页面', () async {
    // 短等待按秒递减：2 秒之后按钮可以再发。
    actions.cooldownFrom(
      const ServerProblem(
        code: 'rate_limited',
        status: 429,
        retryAfterSeconds: 2,
      ),
    );
    expect(actions.state.resendWait, 2);
    await Future<void>.delayed(const Duration(milliseconds: 2300));
    expect(actions.state.resendWait, 0);
    expect(actions.state.cooling, isFalse);

    // 收信预算用完要等几个小时：按半分钟刷新，不会每秒唤醒一次。
    actions.cooldownFrom(
      const ServerProblem(
        code: 'rate_limited',
        status: 429,
        retryAfterSeconds: 300,
      ),
    );
    expect(actions.state.resendWait, 300);
    await Future<void>.delayed(const Duration(milliseconds: 1200));
    expect(actions.state.resendWait, 300);
  });

  test('重设密码之前逐项核对邮箱、验证码与密码长度，成功之后本机登录状态一并清掉', () async {
    final emptyIdentifier = await actions.resetPassword(
      identifier: '',
      code: '123456',
      password: 'new-password-1',
    );
    expect(emptyIdentifier.failed, isTrue);
    expect(emptyIdentifier.message, '先填写注册用的邮箱');

    final emptyReset = await actions.sendResetCode(identifier: '');
    expect(emptyReset.failed, isTrue);
    expect(emptyReset.message, '先填写注册用的邮箱');

    final sent = await actions.sendResetCode(identifier: email);
    expect(sent.failed, isFalse);
    expect(sent.message, contains('如果这个邮箱注册并验证过'));
    expect(
      actions.state.codeSentFor(AccountAction.sendResetCode),
      isTrue,
      reason: '重设验证码记在重设流程名下，不顶掉登录验证码的标记',
    );
    expect(actions.state.cooling, isTrue);
    final code = server.codeFor(email, 'reset_password')!;

    final shortPassword = await actions.resetPassword(
      identifier: email,
      code: code,
      password: 'short',
    );
    expect(shortPassword.failed, isTrue);
    expect(shortPassword.message, '新密码至少 8 位');
    expect((await account.snapshot()).signedIn, isTrue, reason: '校验没过不动登录状态');

    final done = await actions.resetPassword(
      identifier: email,
      code: code,
      password: 'new-password-1',
    );
    expect(done.failed, isFalse);
    expect(done.reload, isTrue);
    expect(done.message, contains('密码已经重设'));
    expect(actions.state, AccountActionState.idle, reason: '成功之后验证码与冷却一起复位');
    expect((await account.snapshot()).signedIn, isFalse);

    final signedIn = await account.login(
      identifier: email,
      password: 'new-password-1',
    );
    expect(signedIn.signedIn, isTrue, reason: '新密码可以登录，旧密码不再有效');
  });

  test('确认登录方式的验证码必须是六位，否则只给一句提示', () async {
    final identityId =
        (await account.refreshAccount()).profile!.identities.single.id;
    final rejected = await actions.confirmIdentity(
      identityId: identityId,
      kindLabel: '邮箱',
      code: '123',
    );
    expect(rejected.failed, isTrue);
    expect(rejected.message, '填写邮件里的六位验证码');
    expect((await account.snapshot()).signedIn, isTrue);
  });

  test('操作状态按三个字段判断相等，并给出可读的状态说明', () {
    const state = AccountActionState(
      running: AccountAction.sync,
      codeSent: AccountAction.sendResetCode,
      resendWait: 3,
    );
    const same = AccountActionState(
      running: AccountAction.sync,
      codeSent: AccountAction.sendResetCode,
      resendWait: 3,
    );
    expect(state, same);
    expect(state.hashCode, same.hashCode);
    expect(state == AccountActionState.idle, isFalse);
    expect(state.toString(), contains('AccountAction.sync'));
    expect(state.toString(), contains('resendWait: 3'));
    expect(state.busy, isTrue);
    expect(state.cooling, isTrue);
    expect(state.codeSentFor(AccountAction.sendIdentityCode), isFalse);
    expect(AccountActionState.idle.toString(), contains('running: null'));
  });
}
