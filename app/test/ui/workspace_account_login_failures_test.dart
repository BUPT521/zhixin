// 登录与注册表单在联网之后遇到的几类失败：发码时邮箱没有注册过、发码时断网、
// 发码被服务端限流、提交时验证码不对、注册时邮箱已被占用。失败说明写在表单里，
// 不离开当前形态；发码冷却按服务端给的秒数继续禁用按钮。
//
// 断网与限流由包在假服务端前面的一个开关模拟：假服务端本身没有限流，这里只关心
// 表单拿到这两类应答之后的说法与按钮状态。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/design/theme.dart' show AnimatedLabel;
import 'package:zhixin/ui/features/account_login_form.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 假服务端前面的开关：断网时请求在发出之前就断开，限流时发码请求回 429 带
/// `Retry-After`。用例按阶段切换这一份状态，不必为每一种失败各起一个应用根。
class _ToggleClient extends http.BaseClient {
  _ToggleClient(this.inner);

  final http.Client inner;

  bool offline = false;

  /// 大于 0 时发码请求回 429，并带上这个秒数的 `Retry-After`。
  int rateLimitSeconds = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline) throw http.ClientException('测试注入：网络断开', request.url);
    if (rateLimitSeconds > 0 && request.url.path.endsWith('/verification')) {
      return http.StreamedResponse(
        Stream.value(
          utf8.encode(
            jsonEncode({
              'type': 'urn:zhixin:problem:rate_limited',
              'title': 'rate_limited',
              'status': 429,
              'code': 'rate_limited',
              'extra': const <String, Object?>{},
            }),
          ),
        ),
        429,
        headers: {
          'content-type': 'application/problem+json',
          'retry-after': '$rateLimitSeconds',
        },
        request: request,
      );
    }
    return inner.send(request);
  }
}

void main() {
  registerWorkspaceTests();

  const registered = 'code-login@example.com';

  late FakeServer server;
  late _ToggleClient client;
  late TextEditingController identifier;

  setUp(() async {
    // 会话与设备标识写在安全存储里：注册与登录都要读得回来。
    useFakeSecureStorage();
    server = FakeServer();
    client = _ToggleClient(server.client);
    identifier = TextEditingController();
    addTearDown(identifier.dispose);
  });

  /// 把表单装进应用根里：发码与提交都走装配出来的账号服务与假服务端。
  Future<void> pumpForm(WidgetTester tester) async {
    final appScope = await pumpAppScope(
      tester,
      size: const Size(390, 1600),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
      home: Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: AccountLoginForm(
            identifier: identifier,
            onForgotPassword: () {},
          ),
        ),
      ),
    );
    scope = appScope;
    await tester.pump();
  }

  /// 用一个独立客户端在假服务端上先建好账号：应用本身仍然是未登录状态。
  Future<void> seedAccount(WidgetTester tester) async {
    await tester.runAsync(() async {
      final other = ServerClient(
        baseUrl: 'http://server.test',
        httpClient: server.client,
      );
      await other.register(
        identifier: registered,
        password: 'password123',
        code: '123456',
      );
      other.dispose();
    });
  }

  Finder fields() => find.byType(EditableText);

  Future<void> tapButton(WidgetTester tester, String label) async {
    final button = find.widgetWithText(forui.FButton, label);
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
  }

  testWidgets('验证码登录：没注册的邮箱不发码，验证码不对时写回验证码一栏', (tester) async {
    await pumpForm(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();

    await tester.enterText(fields().at(0), 'unregistered@example.com');
    await tapButton(tester, '获取验证码');
    await waitFor(tester, find.textContaining('请查收登录验证码'), rounds: 150);
    expect(server.codeFor('unregistered@example.com', 'login'), isNull);
    expect(find.text('60 秒后重发'), findsOneWidget);

    await tester.tap(find.text('还没有账号？注册'));
    await tester.pumpAndSettle();
    expect(find.text('获取验证码'), findsOneWidget, reason: '注册验证码独立冷却');
    await tester.tap(find.text('已经有账号？返回登录'));
    await tester.pumpAndSettle();
    await tapButton(tester, '用邮箱验证码登录');
    await tester.pumpAndSettle();
    expect(find.textContaining('秒后重发'), findsOneWidget);

    // 换成已注册的邮箱：这次真的发出去，按钮进入冷却并显示“重新发送”。
    await seedAccount(tester);
    await tester.enterText(fields().at(0), registered);
    await tester.pumpAndSettle();
    await tapButton(tester, '获取验证码');
    await waitFor(tester, find.textContaining('请查收'), rounds: 150);
    expect(
      find.widgetWithText(forui.FButton, '60 秒后重发'),
      findsOneWidget,
      reason: '发出之后按服务端冷却时间禁用重发',
    );

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('59 秒后重发'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('59 秒后重发'),
        matching: find.byType(AnimatedLabel),
      ),
      findsNothing,
    );

    // 填一枚不对的验证码：服务端拒绝，问题写回验证码一栏，不占表单顶部。
    await tester.enterText(fields().at(1), '000000');
    await tapButton(tester, '登录');
    await waitFor(tester, find.text('验证码不正确或已经过期，可以重新获取'), rounds: 150);
    expect(
      find.text('验证码不正确或已经过期，可以重新获取'),
      findsOneWidget,
      reason: '验证码不对写在验证码一栏',
    );
    expect(find.text('这枚邮箱还没有注册，换一个或先注册'), findsNothing);

    // 提交时断网：不是某一栏的问题，说明写在主按钮上方，停在同一张表单上。
    client.offline = true;
    await tester.enterText(fields().at(1), '111111');
    await tapButton(tester, '登录');
    await waitFor(tester, find.textContaining('无法连接服务端'), rounds: 150);
    expect(find.textContaining('请检查邮箱与网络后重新获取验证码'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '登录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('注册时发码断网留在表单上，重复注册时无有效验证码只提示验证码错误', (tester) async {
    await seedAccount(tester);
    await pumpForm(tester);
    await tester.tap(find.text('还没有账号？注册'));
    await tester.pumpAndSettle();

    await tester.enterText(fields().at(0), registered);
    client.offline = true;
    await tapButton(tester, '获取验证码');
    await waitFor(tester, find.textContaining('无法连接服务端'), rounds: 150);
    expect(find.textContaining('请检查邮箱、密码与网络后重试'), findsOneWidget);
    expect(
      tester.widget<EditableText>(fields().at(0)).controller.text,
      registered,
      reason: '发码失败之后填过的邮箱还在',
    );

    // 恢复网络之后提交注册：已登记的邮箱也先校验验证码。
    client.offline = false;
    await tester.enterText(fields().at(2), 'password123');
    await tester.enterText(fields().at(3), 'password123');
    await tester.enterText(fields().at(1), '123456');
    await tester.pump();
    await tapButton(tester, '注册');
    await waitFor(tester, find.text('验证码不正确或已经过期，可以重新获取'), rounds: 150);
    expect(find.widgetWithText(forui.FButton, '注册'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('发码被限流时按服务端给的秒数继续禁用，到点之后恢复可点', (tester) async {
    await pumpForm(tester);
    await tester.tap(find.widgetWithText(forui.FButton, '用邮箱验证码登录'));
    await tester.pumpAndSettle();
    await tester.enterText(fields().at(0), 'limited@example.com');

    client.rateLimitSeconds = 30;
    await tapButton(tester, '获取验证码');
    await waitFor(tester, find.textContaining('尝试过于频繁'), rounds: 150);
    expect(
      find.textContaining('尝试过于频繁，请 30 秒后再试'),
      findsOneWidget,
      reason: '限流说明带上服务端给的等待时间',
    );

    final cooling = find.widgetWithText(forui.FButton, '30 秒后重发');
    expect(cooling, findsOneWidget, reason: '限流之后按钮写出还要等多久');
    expect(
      tester.widget<forui.FButton>(cooling).onPress,
      isNull,
      reason: '等待期间不能再发',
    );

    await tester.pump(const Duration(seconds: 30));
    await tester.pumpAndSettle();
    final ready = find.widgetWithText(forui.FButton, '获取验证码');
    expect(ready, findsOneWidget, reason: '到点之后可以重新发码');
    expect(tester.widget<forui.FButton>(ready).onPress, isNotNull);
    expect(tester.takeException(), isNull);
  });
}
