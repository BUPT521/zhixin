import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/discussion_chat.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/study_surface.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 未登录时只保存提问，用户自行决定是否登录和重新发送。
///
/// 生成提示一直在动，等界面用 waitFor 轮询，不能依赖 pumpAndSettle 收尾。
void main() {
  registerWorkspaceTests();
  late Map<String, String> secrets;

  setUp(() async {
    secrets = useFakeSecureStorage();
  });

  /// 一次性提示浮在页面底部，会挡住下方的恢复入口，先等它自己收掉。
  Future<void> clearToasts(WidgetTester tester) async {
    if (find.byType(forui.FToaster).evaluate().isEmpty) return;
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> openDiscussion(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await waitFor(tester, find.text('输入你的问题'), rounds: 80);
  }

  Finder signIn() => find.descendant(
    of: find.byType(DiscussionChat),
    matching: find.widgetWithText(forui.FButton, '登录后继续使用'),
  );

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(editableFields().first, text);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(
      tester,
      find.descendant(
        of: find.byType(DiscussionChat),
        matching: find.text(text),
      ),
      rounds: 80,
    );
    await waitFor(tester, signIn(), rounds: 80);
    await clearToasts(tester);
  }

  testWidgets('未登录时问题保存在本机，不申请回答通知，也不重复给出登录入口', (tester) async {
    final calls = <MethodCall>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(StudySurface.channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(StudySurface.channel, null),
    );
    await openDiscussion(tester);
    await ask(tester, '解方程 3x+2=8，求 x');

    expect(calls.where((call) => call.method == 'track'), isEmpty);
    expect(find.textContaining('回答失败', findRichText: true), findsNothing);
    expect(find.textContaining('已知量和要求的量', findRichText: true), findsNothing);
    expect(find.textContaining('问题已保存在本机', findRichText: true), findsNothing);
    expect(find.textContaining('登录后不会自动发送', findRichText: true), findsNothing);
    expect(signIn(), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '登录后使用模型'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '重试'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(DiscussionChat),
        matching: find.byType(InlineNotice),
      ),
      findsNothing,
    );
    expect(tester.getSize(signIn()).height, greaterThanOrEqualTo(48));
    expect(
      tester.getTopLeft(signIn()).dx,
      closeTo(
        tester.getTopLeft(find.byType(DiscussionChat)).dx +
            tester.element(signIn()).zhixin.space.page,
        1,
      ),
      reason: '登录入口和搭子回答沿同一条左边线对齐',
    );

    // 取消登录后仍能读到原问题。
    await tester.ensureVisible(signIn());
    await tester.pump();
    await tester.tap(signIn());
    await waitFor(tester, find.text('还没有账号？注册'), rounds: 80);
    expect(secrets[LlmConfigStore.storageKey], isNull);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await waitFor(tester, signIn(), rounds: 80);
    expect(find.textContaining('解方程 3x+2=8', findRichText: true), findsWidgets);
  });

  testWidgets('连续提问后只在末尾显示一个登录按钮，登录返回不会重发', (tester) async {
    final server = FakeServer();
    await openApp(
      tester,
      size: const Size(390, 1600),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    const first = '泰勒展开式中的余项是什么？';
    const second = '余项怎样估计？';
    await ask(tester, first);
    await ask(tester, second);
    expect(signIn(), findsOneWidget);
    expect(
      tester.getTopLeft(signIn()).dy,
      greaterThan(tester.getBottomLeft(find.text(second).first).dy),
    );
    final discussion = scope!.chat.discussion;
    final records = await tester.runAsync(() => discussion.records());
    final id = records!.single.id;
    final before = await tester.runAsync(() => discussion.history(id));
    expect(before!.map((message) => message.content), [first, '', second, '']);

    await tester.tap(signIn());
    await waitFor(tester, find.text('还没有账号？注册'));
    await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'local-questions@example.test',
        password: 'password123',
        code: '123456',
      );
      expect(await scope!.modelReady(), isTrue);
    });
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await waitFor(tester, find.widgetWithText(forui.FButton, '重试'));
    await settle(tester);
    expect(signIn(), findsNothing);
    expect(find.textContaining('还没有登录知新服务'), findsNothing);
    expect(find.textContaining('尚未登录知新服务'), findsNothing);
    final after = await tester.runAsync(() => discussion.history(id));
    expect(
      after!.map((message) => message.id),
      before.map((message) => message.id),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('重新打开纯图片提问时保留原图，不显示空回答或附加操作', (tester) async {
    await openDiscussion(tester);
    final id = await tester.runAsync(() async {
      final photo = await File('${directory.path}/question.jpg')
          .writeAsBytes(img.encodeJpg(img.Image(width: 8, height: 8)));
      final result = await scope!.chat.discussion.reply(
        imagePaths: [photo.path],
      );
      return result.userMessage.conversationId;
    });
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: id),
          ),
        );
    await waitFor(tester, signIn());
    await settle(tester);
    final messages = find.byType(DiscussionMessage);
    expect(messages, findsOneWidget);
    expect(
      tester.widget<DiscussionMessage>(messages).message.hasImages,
      isTrue,
    );
    expect(signIn(), findsOneWidget);
    expect(find.textContaining('图片未发送'), findsNothing);
  });

  testWidgets('本机已有模型名但未登录时仍然只保存问题', (tester) async {
    // 模型配置只记模型名；测试环境里没有登录，模型调用因此失败，走失败分支。
    secrets[LlmConfigStore.storageKey] = jsonEncode({
      'model': 'test-model',
      'allow_images': '1',
      'context_window_tokens': '65536',
    });
    await openDiscussion(tester);
    await ask(tester, '解方程 3x+2=8，求 x');

    expect(signIn(), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重试'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '用模型重新回答'), findsNothing);

    // 首页的记录卡也会显示这个问题；讨论页里保留用户消息本身。
    expect(
      find.descendant(
        of: find.byType(DiscussionChat),
        matching: find.text('解方程 3x+2=8，求 x'),
      ),
      findsWidgets,
    );
  });
}
