// 登录与注册流程的错误提示：哪些失败是“输入不合规”，哪些要保留原始错误。
//
// 表单只留输入与进行中状态，校验顺序与失败分类都在 AccountLoginFlow 里。发验证码
// 之前只要求邮箱填对；服务端说这个邮箱还没有注册时换成一句更贴近“去注册”的说明；
// 格式错误与意料之外的失败分开：前者直接在表单上提示，后者保留原始错误与调用栈，
// 由界面写进本机诊断记录之后再显示统一说明。

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/account_login_flow.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/server_models.dart';

import '../support/fake_server.dart';

/// 把账号服务的五个入口换成可编排的结果，逐步核对流程如何分类失败。
class _ScriptedAccount extends AccountService {
  _ScriptedAccount(String dir)
    : super(
        store: AccountStore(MemorySecretStore()),
        devicePreferences: DevicePreferencesStore(filesDir: dir),
        syncPreferences: SyncPreferencesStore(filesDir: dir),
      );

  final List<String> calls = [];
  Object? failure;
  StackTrace? failureStack;
  String? registerCode;

  Future<void> _run(String call) async {
    calls.add(call);
    final error = failure;
    if (error != null) Error.throwWithStackTrace(error, failureStack!);
  }

  AccountSnapshot get _snapshot => const AccountSnapshot(
    serverBaseUrl: 'http://server.test',
    session: null,
    autoSync: false,
  );

  @override
  Future<void> requestRegisterVerification(String identifier) =>
      _run('register-code:$identifier');

  @override
  Future<void> requestLoginVerification(String identifier) =>
      _run('login-code:$identifier');

  @override
  Future<AccountSnapshot> loginWithCode({
    required String identifier,
    required String code,
  }) async {
    await _run('login-with-code:$identifier:$code');
    return _snapshot;
  }

  @override
  Future<AccountSnapshot> register({
    required String identifier,
    required String password,
    required String code,
  }) async {
    registerCode = code;
    await _run('register:$identifier');
    return _snapshot;
  }

  @override
  Future<AccountSnapshot> login({
    required String identifier,
    required String password,
  }) async {
    await _run('login:$identifier');
    return _snapshot;
  }
}

void main() {
  late Directory dir;
  late _ScriptedAccount account;
  late AccountLoginFlow flow;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_login_flow');
    account = _ScriptedAccount(dir.path);
    addTearDown(account.dispose);
    flow = AccountLoginFlow(account: account);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('发验证码之前只要求邮箱填对，邮箱没填就不发请求', () async {
    final blank = await flow.sendRegisterCode(identifier: ' ');
    expect(blank, isA<AccountCodeRejected>());
    expect((blank as AccountCodeRejected).message, '先填写要注册的邮箱');

    final malformed = await flow.sendLoginCode(identifier: 'student.edu');
    expect((malformed as AccountCodeRejected).message, contains('邮箱格式不对'));
    expect(account.calls, isEmpty);
  });

  test('验证码发出之后带回填写的邮箱；密码与确认密码这时还不要求', () async {
    final sent = await flow.sendRegisterCode(identifier: ' new@bupt.cn ');
    expect(sent, isA<AccountCodeSent>());
    expect((sent as AccountCodeSent).message, contains('new@bupt.cn'));
    expect(account.calls.single, startsWith('register-code:'));
    expect(account.calls.single, contains('new@bupt.cn'));

    final loginCode = await flow.sendLoginCode(identifier: 'old@bupt.cn');
    expect(
      (loginCode as AccountCodeSent).message,
      contains('验证码已经发到 old@bupt.cn'),
    );
  });

  test('登录验证码遇到还没有注册的邮箱时换成去注册的说明', () async {
    account.failure = const ServerProblem(code: 'not_found', status: 404);
    account.failureStack = StackTrace.current;

    final result = await flow.sendLoginCode(identifier: 'nobody@bupt.cn');
    expect(result, isA<AccountCodeRejected>());
    expect((result as AccountCodeRejected).message, '这枚邮箱还没有注册，换一个或先注册');
  });

  test('格式错误直接提示，其余失败保留原始错误与调用栈', () async {
    account.failure = const FormatException('Unexpected token: private');
    account.failureStack = StackTrace.current;
    final rejected = await flow.sendRegisterCode(identifier: 'a@b.cn');
    expect((rejected as AccountCodeRejected).message, '无法读取服务返回的内容，请稍后重试');
    final loginRejected = await flow.sendLoginCode(identifier: 'a@b.cn');
    expect(
      (loginRejected as AccountCodeRejected).message,
      '无法读取服务返回的内容，请稍后重试',
      reason: '发登录验证码时格式错误同样就地提示',
    );

    final unexpected = const ServerProblem(code: 'unavailable', status: 503);
    account.failure = unexpected;
    account.failureStack = StackTrace.current;
    final failed = await flow.sendRegisterCode(identifier: 'a@b.cn');
    expect(failed, isA<AccountCodeFailed>());
    expect((failed as AccountCodeFailed).error, same(unexpected));
    expect(failed.stack, isNotNull);

    account.failure = const ServerProblem(code: 'unauthorized', status: 401);
    final loginCode = await flow.sendLoginCode(identifier: 'a@b.cn');
    expect((loginCode as AccountCodeFailed).error, same(account.failure));
  });

  test('用验证码登录前核对邮箱与六位数字，校验没过不调用服务端', () async {
    final blankCode = await flow.submitWithCode(identifier: 'a@b.cn', code: '');
    expect((blankCode as AccountInputRejected).message, contains('获取验证码'));

    final malformed = await flow.submitWithCode(
      identifier: 'a@b.cn',
      code: '12345',
    );
    expect((malformed as AccountInputRejected).message, '验证码是邮件里的六位数字');

    final signedIn = await flow.submitWithCode(
      identifier: 'a@b.cn',
      code: '123456',
    );
    expect(signedIn, isA<AccountSignedIn>());
    expect(account.calls, ['login-with-code:a@b.cn:123456']);
  });

  test('用验证码登录的失败同样分成格式错误与意外失败', () async {
    account.failure = const FormatException('Unexpected token: private');
    account.failureStack = StackTrace.current;
    expect(
      (await flow.submitWithCode(
        identifier: 'a@b.cn',
        code: '123456',
      ) as AccountInputRejected).message,
      '无法读取服务返回的内容，请稍后重试',
    );

    final problem = const ServerProblem(code: 'invalid_code', status: 400);
    account.failure = problem;
    account.failureStack = StackTrace.current;
    final failed = await flow.submitWithCode(
      identifier: 'a@b.cn',
      code: '123456',
    );
    expect((failed as AccountLoginFailed).error, same(problem));
  });

  test('注册必须填验证码，登录不传确认密码与验证码', () async {
    final missingCode = await flow.submit(
      identifier: 'a@b.cn',
      password: 'password123',
      register: true,
      confirmation: 'password123',
      code: '',
    );
    expect((missingCode as AccountInputRejected).message, contains('获取验证码'));

    final mismatch = await flow.submit(
      identifier: 'a@b.cn',
      password: 'password123',
      register: true,
      confirmation: 'password124',
      code: '123456',
    );
    expect((mismatch as AccountInputRejected).message, '两次输入的密码不一致');

    final registered = await flow.submit(
      identifier: 'a@b.cn',
      password: 'password123',
      register: true,
      confirmation: 'password123',
      code: '123456',
    );
    expect(registered, isA<AccountSignedIn>());
    expect(account.registerCode, '123456');

    account.calls.clear();
    final loggedIn = await flow.submit(
      identifier: 'a@b.cn',
      password: 'password123',
      register: false,
    );
    expect(loggedIn, isA<AccountSignedIn>());
    expect(account.calls, ['login:a@b.cn']);
  });

  test('提交时的格式错误就地提示，意外失败保留原始错误与调用栈', () async {
    account.failure = const FormatException('Unexpected token: private');
    account.failureStack = StackTrace.current;
    final rejected = await flow.submit(
      identifier: 'a@b.cn',
      password: 'password123',
      register: false,
    );
    expect((rejected as AccountInputRejected).message, '无法读取服务返回的内容，请稍后重试');

    final problem = const ServerProblem(code: 'offline', status: 0);
    account.failure = problem;
    account.failureStack = StackTrace.current;
    final failed = await flow.submit(
      identifier: 'a@b.cn',
      password: 'password123',
      register: true,
      confirmation: 'password123',
      code: '123456',
    );
    expect(failed, isA<AccountLoginFailed>());
    expect((failed as AccountLoginFailed).error, same(problem));
    expect(failed.stack, isNotNull);
  });
}
