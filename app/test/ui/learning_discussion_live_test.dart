import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/ui/shared/live_view.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 讨论页与学习页改成订阅之后，页面之外的写入由数据层重读（ADR-0014）。
///
/// 这里不返回记录页重进，也不点任何刷新入口：写入发生在页面之外，界面只靠
/// 订阅更新；原来的实现在这些地方要自己调用一次读取。
void main() {
  registerWorkspaceTests();

  /// 轮询到目标控件出现：读取与回填都在后台完成，不能依赖 pumpAndSettle 收尾。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  /// 等后台读取与转圈收尾：数据库访问在应用根里排队，读没有结束就写库会等独占。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
  }

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  Future<void> pushPage(WidgetTester tester, Widget page) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  testWidgets('讨论页跟随订阅显示页面之外追加的消息', (tester) async {
    await openApp(tester);
    final conversationId = (await tester.runAsync(() async {
      final result = await scope!.chat.discussion.reply(text: '订阅里的第一条消息');
      return result.userMessage.conversationId;
    }))!;
    await pushPage(tester, DiscussionPage(conversationId: conversationId));
    await pumpUntil(
      tester,
      find.textContaining('订阅里的第一条消息', findRichText: true),
    );

    // 页面之外再写一轮问答：消息列表由订阅重读，不需要返回记录页重进。
    await tester.runAsync(
      () => scope!.chat.discussion.reply(
        conversationId: conversationId,
        text: '页面之外追加的问题',
      ),
    );
    await pumpUntil(
      tester,
      find.textContaining('页面之外追加的问题', findRichText: true),
    );
    expect(tester.takeException(), isNull);
    await finishLiveReads(tester, scope!.testing.gate);
  });

  testWidgets('题目刷新失败时保留草稿位置且不提示不存在的重试按钮', (tester) async {
    await openApp(tester);
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '刷新失败时的题目'),
    ))!;
    await pushPage(tester, LearningPage(questionId: id));
    await pumpUntil(tester, find.text('添加作答'));
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final draft = find.byKey(const ValueKey('learning-answer-draft'));
    await pumpUntil(tester, draft);
    final before = tester.getRect(draft);
    final page = tester.widget<LiveView<QuestionView>>(
      find.byType(LiveView<QuestionView>),
    );
    page.onError!(StateError('refresh'), StackTrace.current);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getRect(draft), before);
    expect(find.textContaining('请重新打开'), findsOneWidget);
    expect(find.textContaining('可以点重试'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
  });

  testWidgets('学习页跟随订阅显示页面之外的提交', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '订阅里的题目'),
    ))!;
    await pushPage(tester, LearningPage(questionId: questionId));
    await pumpUntil(tester, find.text('添加作答'));
    expect(find.textContaining('上次作答：'), findsNothing);

    // 页面之外提交这次作答：题卡上的上次作答与草稿由订阅重读，页面不自己重新读取。
    await tester.runAsync(() async {
      final attempt = await scope!.chat.learning.openAttempt(questionId);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '外部写下的答案',
        isCorrect: true,
      );
    });
    await pumpUntil(tester, find.textContaining('上次作答：独立完成'));
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final field = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('learning-answer-draft')),
        matching: find.byType(EditableText),
      ),
    );
    expect(field.controller.text, isEmpty);
    expect(find.text('未提交草稿'), findsNothing);
    expect(tester.takeException(), isNull);
    await finishLiveReads(tester, scope!.testing.gate);
  });
}
