import 'dart:convert';

import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/llm_config_store.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/ui/features/discussion_chat.dart';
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
    await waitFor(tester, find.text('知新：问点什么，或拍一道题'), rounds: 80);
  }

  Future<void> ask(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(EditableText).first, text);
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    await waitFor(
      tester,
      find.textContaining('这次没有生成回答', findRichText: true),
      rounds: 80,
    );
    await clearToasts(tester);
  }

  testWidgets('未登录时不写本地回答，回答下方给登录与重试两个入口', (tester) async {
    await openDiscussion(tester);
    await ask(tester, '解方程 3x+2=8，求 x');

    // 失败说明与恢复入口在问题下方的那一条提示里；不写出本地规则回答，也没有
    // 回答正文。
    expect(find.textContaining('已知量和要求的量', findRichText: true), findsNothing);
    expect(
      find.textContaining('还没有登录知新服务', findRichText: true),
      findsOneWidget,
    );
    expect(find.widgetWithText(forui.FButton, '登录后使用模型'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重试这次回答'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.widgetWithText(forui.FButton, '登录后使用模型'),
        matching: find.byType(InlineNotice),
      ),
      findsOneWidget,
    );

    // 从提示进入账号页；退出之后回到讨论，问题与失败说明都还在。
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

  testWidgets('模型未登录时保留问题，只给失败说明与两个恢复入口', (tester) async {
    // 模型配置只记模型名；测试环境里没有登录，模型调用因此失败，走失败分支。
    secrets[LlmConfigStore.storageKey] = jsonEncode({
      'model': 'test-model',
      'allow_images': '1',
      'context_window_tokens': '65536',
    });
    await openDiscussion(tester);
    await ask(tester, '解方程 3x+2=8，求 x');

    expect(find.widgetWithText(forui.FButton, '登录后使用模型'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重试这次回答'), findsOneWidget);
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
