// 登录与找回密码在界面上的表现：成功、失败与重试。失败包括网络断开、凭据错误、
// 验证码错误与服务端拒绝；这里关心页面给出哪种说明、停在原来的表单上，以及失败
// 之后能不能继续重试，另外核对验证码登录这条成功路径确实换到已登录状态。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/account_page.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_preference_controller.dart';

import '../support/app_scope_teardown.dart';
import '../support/fake_server.dart';
import '../support/sync_rig.dart';
import '../support/telemetry.dart';

/// 一次账号操作失败的界面表现：说明里点名是哪一步、登录状态与输入是否保留、
/// 是否停在原来的表单上可以重试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late FakeServer server;
  late Map<String, String> secrets;
  late GlobalKey<NavigatorState> navigator;
  AppScopeState? scope;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-account-fail-');
    await disableTelemetryForTests(directory.path);
    secrets = {};
    server = FakeServer();
    navigator = GlobalKey<NavigatorState>();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
    // 会话写在安全存储里：注册、确认登录方式与退出登录都要读得回来。
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (call) async {
        final args = (call.arguments as Map?)?.cast<String, Object?>() ?? {};
        final key = args['key'] as String?;
        switch (call.method) {
          case 'write':
            secrets[key!] = args['value']! as String;
            return null;
          case 'read':
            return secrets[key];
          case 'delete':
            secrets.remove(key);
            return null;
          case 'containsKey':
            return secrets.containsKey(key);
          case 'readAll':
            return secrets;
          case 'deleteAll':
            secrets.clear();
            return null;
        }
        return null;
      },
    );
  });

  tearDown(() async {
    await closeAppScope(scope, directory);
    scope = null;
  });

  /// 装上应用根并等首读完成；[client] 为空时连进程内的假服务端。
  ///
  /// 网络失败用 [MockClient] 模拟：连接在发出之前就断开，与真机上断网时
  /// 客户端收到的 `ClientException` 是同一类。
  Future<void> pumpApp(WidgetTester tester, {http.Client? client}) async {
    tester.view.physicalSize = const Size(390, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigator,
          theme: zhixinTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: zhixinForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeAccent: ThemePreferenceController.accent(),
                themeMode: ThemePreferenceController.mode(),
                serverClientFactory: (baseUrl) => ServerClient(
                  baseUrl: baseUrl,
                  httpClient: client ?? server.client,
                ),
                child: child!,
              ),
            ),
          ),
          home: const SizedBox.shrink(),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();
  }

  /// 推进真实时间与帧，直到界面上出现某个东西；页面首读要过数据库与假服务端。
  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    int rounds = 150,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.runAsync(() async {
        await tester.pump(const Duration(milliseconds: 100));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  /// 打开账号页并等它读完账号状态、排出登录卡或账号卡。
  Future<void> openAccountPage(WidgetTester tester) async {
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text('忘记密码'));
  }

  /// 在账号页的登录卡里填邮箱与密码。
  Future<void> enterLogin(
    WidgetTester tester, {
    required String email,
    String password = 'password123',
  }) async {
    final fields = find.byType(EditableText);
    await tester.enterText(fields.at(0), email);
    await tester.enterText(fields.at(1), password);
    await tester.pump();
  }

  /// 在假服务端建好一个账号：注册验证码已经确认了邮箱，找回密码因此收得到验证码。
  Future<String> registeredAndVerified(
    WidgetTester tester,
    String email,
  ) async {
    late String identityId;
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.register(
        identifier: email,
        password: syncTestPassword,
        code: '123456',
      );
      final snapshot = await account.snapshot();
      identityId = snapshot.profile!.identities.single.id;
    });
    return identityId;
  }

  testWidgets('登录凭据错误时说明原因并停在登录表单', (tester) async {
    await pumpApp(tester);
    await openAccountPage(tester);
    await enterLogin(tester, email: 'nobody@example.com');
    await tester.tap(find.widgetWithText(forui.FButton, '登录'));
    await waitFor(tester, find.textContaining('邮箱或密码不正确'));

    expect(server.loginRequests, 1, reason: '凭据错误来自服务端拒绝');
    expect(
      find.widgetWithText(forui.FButton, '登录'),
      findsOneWidget,
      reason: '失败之后停在登录表单，可以改密码再试',
    );
    expect(find.text('已登录'), findsNothing, reason: '失败不写入登录状态');
    expect(find.textContaining('本机记录没有改动'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('登录遇到网络失败时说明连接问题并保留输入', (tester) async {
    final offline = MockClient(
      (_) async => throw http.ClientException('测试注入：网络断开'),
    );
    await pumpApp(tester, client: offline);
    await openAccountPage(tester);
    await enterLogin(tester, email: 'nobody@example.com');
    await tester.tap(find.widgetWithText(forui.FButton, '登录'));
    await waitFor(tester, find.textContaining('无法连接服务端'));

    expect(
      find.textContaining('本机记录没有改动'),
      findsOneWidget,
      reason: '网络失败时说明保留了什么',
    );
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).at(0))
          .controller
          .text,
      'nobody@example.com',
      reason: '失败之后邮箱输入不丢',
    );
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('验证码登录：发码之后用邮件里的六位数字换成已登录', (tester) async {
    const email = 'code-login@example.com';
    await pumpApp(tester);
    // 假服务端上先有账号：注册走另一个客户端，应用本身仍然是未登录状态。
    await tester.runAsync(() async {
      final other = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      await other.register(
        identifier: email,
        password: syncTestPassword,
        code: '123456',
      );
      other.dispose();
    });
    await openAccountPage(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).at(0), email);
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await waitFor(tester, find.textContaining('验证码已经发到'));

    expect(find.text('密码'), findsNothing, reason: '验证码登录不输入密码');
    await tester.enterText(
      find.byType(EditableText).at(1),
      server.codeFor(email, 'login')!,
    );
    await tester.tap(find.widgetWithText(forui.FButton, '登录'));
    await waitFor(tester, find.text('已登录'));

    expect(find.text('已登录'), findsOneWidget);
    expect(find.textContaining('登录成功'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('发码之后改掉邮箱，已发送提示与验证码输入框一起清掉', (tester) async {
    const email = 'code-stale@example.com';
    await pumpApp(tester);
    // 假服务端上先有账号：注册走另一个客户端，应用本身仍然是未登录状态。
    await tester.runAsync(() async {
      final other = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      await other.register(
        identifier: email,
        password: syncTestPassword,
        code: '123456',
      );
      other.dispose();
    });
    await openAccountPage(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).at(0), email);
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await waitFor(tester, find.textContaining('验证码已经发到'));
    expect(find.text('邮件里的六位验证码'), findsOneWidget, reason: '发出验证码之后才出现输入框');

    // 换成另一个地址：旧地址的验证码已经用不上，提示与输入框都要收起来，
    // 主按钮回到“发送验证码”，避免用户对着新地址填旧地址的验证码。
    await tester.enterText(
      find.byType(EditableText).at(0),
      'changed@example.com',
    );
    await tester.pump();

    expect(
      find.textContaining('验证码已经发到'),
      findsNothing,
      reason: '旧地址的已发送提示不再成立',
    );
    expect(find.text('邮件里的六位验证码'), findsNothing, reason: '旧地址的验证码不再适用，输入框一起收起');
    expect(find.byType(EditableText), findsOneWidget, reason: '只留下邮箱一个输入框');
    expect(
      find.widgetWithText(forui.FButton, '发送验证码'),
      findsOneWidget,
      reason: '主按钮回到发送验证码，可以给新地址再发一枚',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认登录方式的验证码错误时说明原因并允许重新获取', (tester) async {
    const email = 'verify-failure@example.com';
    await pumpApp(tester);
    // 注册验证码已经确认了邮箱，这里模拟还没有确认的旧账号。
    server.verifyEmailOnRegister = false;
    await tester.runAsync(
      () => scope!.accountServices.account.register(
        identifier: email,
        password: syncTestPassword,
        code: '123456',
      ),
    );
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    await waitFor(tester, find.text('确认登录方式'));

    final send = find.widgetWithText(forui.FButton, '发送验证码');
    await tester.ensureVisible(send);
    await tester.tap(send);
    await waitFor(tester, find.widgetWithText(forui.FButton, '确认'));

    await tester.enterText(find.byType(EditableText).last, '000000');
    await tester.tap(find.widgetWithText(forui.FButton, '确认'));
    await waitFor(tester, find.textContaining('验证码不正确或已经过期'));

    expect(
      find.textContaining('登录状态没有改动'),
      findsOneWidget,
      reason: '验证码错误不影响已登录状态',
    );
    expect(
      find.textContaining('秒后可重发'),
      findsOneWidget,
      reason: '验证码发出之后进入冷却，冷却结束可以重新获取',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('重设密码被服务端拒绝时说明验证码问题并停在第二步', (tester) async {
    const email = 'reset-rejected@example.com';
    await pumpApp(tester);
    await registeredAndVerified(tester, email);
    await tester.runAsync(() => scope!.accountServices.account.logout());
    await openAccountPage(tester);

    await tester.tap(find.text('忘记密码'));
    await waitFor(tester, find.widgetWithText(forui.FButton, '发送验证码'));
    await tester.enterText(find.byType(EditableText).first, email);
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await waitFor(tester, find.widgetWithText(forui.FButton, '重设密码'));

    final fields = find.byType(EditableText);
    expect(fields, findsNWidgets(3), reason: '第二步有邮箱、验证码与新密码');
    await tester.enterText(fields.at(1), '000000');
    await tester.enterText(fields.at(2), 'newpassword123');
    await tester.tap(find.widgetWithText(forui.FButton, '重设密码'));
    await waitFor(tester, find.textContaining('验证码不正确或已经过期'));

    expect(
      find.textContaining('密码没有改动'),
      findsOneWidget,
      reason: '服务端拒绝时说明密码没有被改',
    );
    expect(
      find.widgetWithText(forui.FButton, '重设密码'),
      findsOneWidget,
      reason: '停在第二步，输入的内容留着可以重试',
    );
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText).at(2))
          .controller
          .text,
      'newpassword123',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('找回密码遇到网络失败时说明连接问题并停在第一步', (tester) async {
    final offline = MockClient(
      (_) async => throw http.ClientException('测试注入：网络断开'),
    );
    await pumpApp(tester, client: offline);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const AccountPage()),
    );
    // 首读也走网络失败，页面仍要排出登录卡；这里等登录卡出现再切换到找回密码。
    await waitFor(tester, find.text('忘记密码'));
    await tester.tap(find.text('忘记密码'));
    await waitFor(tester, find.widgetWithText(forui.FButton, '发送验证码'));

    await tester.enterText(
      find.byType(EditableText).first,
      'offline@example.com',
    );
    await tester.tap(find.widgetWithText(forui.FButton, '发送验证码'));
    await waitFor(tester, find.textContaining('无法连接服务端'));

    expect(
      find.textContaining('登录状态与密码没有改动'),
      findsOneWidget,
      reason: '发验证码失败不动登录状态与密码',
    );
    expect(
      find.widgetWithText(forui.FButton, '发送验证码'),
      findsOneWidget,
      reason: '停在第一步，可以检查网络后重试',
    );
    expect(find.widgetWithText(forui.FButton, '重设密码'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
