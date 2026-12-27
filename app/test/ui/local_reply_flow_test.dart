import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/ui/features/discussion_chat.dart';
import 'package:zhixin/ui/features/study_surface.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 没有模型时的提问、配置与重试入口走同一条界面流程。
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
    await waitFor(tester, find.text('问点什么，或拍一道题'), rounds: 80);
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(EditableText).first, text);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(
      tester,
      find.textContaining('问题已保存在本机', findRichText: true),
      rounds: 80,
    );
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
    expect(
      find.textContaining('登录后不会自动发送', findRichText: true),
      findsOneWidget,
    );
    expect(find.widgetWithText(forui.FButton, '登录后使用模型'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重试'), findsNothing);
    expect(
      find.ancestor(
        of: find.widgetWithText(forui.FButton, '登录后使用模型'),
        matching: find.byType(InlineNotice),
      ),
      findsOneWidget,
    );

    // 取消登录后仍能读到原问题。
    final signIn = find.widgetWithText(forui.FButton, '登录后使用模型');
    await tester.ensureVisible(signIn);
    await tester.pump();
    await tester.tap(signIn);
    await waitFor(tester, find.text('还没有账号？注册'), rounds: 80);
    expect(secrets[LlmConfigStore.storageKey], isNull);
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await waitFor(tester, find.text('登录后使用模型'), rounds: 80);
    expect(find.textContaining('解方程 3x+2=8', findRichText: true), findsWidgets);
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

    expect(find.widgetWithText(forui.FButton, '登录后使用模型'), findsOneWidget);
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
