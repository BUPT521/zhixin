import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

/// 安排页事项面板上的每个命令：状态命令真正落库，跳转命令真正打开目标页面。
void main() {
  registerWorkspaceTests();

  Future<void> openPlanItems(WidgetTester tester) async {
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);
  }

  testWidgets('普通事项录题、提交并安排复习，复习仍打开原题', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() => scope!.study.plan.addItem(title: '练习加法'));
    await settle(tester);
    await openPlanItems(tester);
    Future<void> tap(String label) async {
      final target = find.text(label).first;
      await tester.ensureVisible(target);
      await tester.tap(target);
      await settle(tester);
    }

    await tap('练习加法');
    await tap('贴一道题');
    await tester.enterText(editableFields().first, '一加一等于几');
    await tap('保存');
    final page = find.byType(LearningPage);
    final id = tester.widget<LearningPage>(page).questionId;
    await tester.enterText(
      find.descendant(of: page, matching: editableFields()).first,
      '二',
    );
    await tap('提交作答');
    await tap('安排复习');
    await tap('保存');
    final items = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(items, hasLength(2));
    for (final item in items!) {
      expect(item.questionId, id);
      expect(item.status, PlanItemStatus.todo);
    }
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tap('复习：一加一等于几');
    await tap('回到原题');
    expect(tester.widget<LearningPage>(page).questionId, id);
    final view = await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    );
    expect(view!.attempts.single.answerText, '二');
    expect(view.attempts.single.submitted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录关联已有待办，从较早的事项独立复查', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final question = await learning.capture(stem: '计算平方');
      final attempt = await learning.openAttempt(question);
      await learning.submit(
        attemptId: attempt.id,
        answerText: '旧答案',
        isCorrect: true,
      );
      await scope!.study.plan.addItem(title: '周一复习');
      await scope!.study.plan.addItem(title: '周二复习', questionId: question);
      return question;
    }))!;
    Future<void> tap(String label) async {
      await tester.tap(find.text(label).first);
      await settle(tester);
    }

    await tap(tabLearning);
    await tap(recordsTabQuestions);
    await tester.tap(find.byIcon(FLucideIcons.ellipsis).first);
    await settle(tester);
    await tap('关联已有事项');
    expect(find.text('周二复习'), findsNothing);
    await tap('周一复习');
    final items = await tester.runAsync(() => scope!.testing.tasks.items());
    final monday = items!.singleWhere((item) => item.title == '周一复习');
    expect(monday.questionId, id);
    await openPlanItems(tester);
    await tap('周一复习');
    await tap('复查（先不看上次）');
    final learningScroll = find.descendant(
      of: find.byType(LearningPage),
      matching: find.byType(Scrollable),
    );
    for (var i = 0; i < 60 && learningScroll.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
    expect(find.textContaining('旧答案'), findsNothing);
    await tester.scrollUntilVisible(
      find.textContaining('独立重做：'),
      300,
      scrollable: learningScroll.first,
    );
    expect(find.textContaining('独立重做：'), findsOneWidget);
    final page = find.byType(LearningPage);
    await tester.enterText(
      find.descendant(of: page, matching: editableFields()).first,
      '新答案',
    );
    await tap('提交作答');
    await tester.runAsync(() async {
      final view = await scope!.chat.learning.loadQuestion(id);
      expect(view.attempts, hasLength(2));
      final redo = view.attempts.singleWhere((a) => a.answerText == '新答案');
      expect(redo.redoOfAttemptId, isNotNull);
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('事项面板的状态命令把事项改成进行中与已完成', (tester) async {
    await openApp(tester);
    final itemId = await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题'),
    );
    await settle(tester);
    await openPlanItems(tester);

    await tester.tap(find.text('整理错题'));
    await settle(tester);
    await tester.tap(find.text('标记进行中'));
    await settle(tester);
    var stored = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(stored!.single.status, PlanItemStatus.doing);

    await tester.tap(find.text('整理错题'));
    await settle(tester);
    await tester.tap(find.text('完成事项'));
    await settle(tester);
    stored = await tester.runAsync(
      () => scope!.testing.tasks.items(includeDone: true),
    );
    expect(stored!.single.status, PlanItemStatus.done);
    expect(tester.takeException(), isNull);
    expect(itemId, isNotEmpty);
  });

  testWidgets('没有作答的事项从面板回到它的来源讨论', (tester) async {
    await openApp(tester);
    final conversationId = await tester.runAsync(() async {
      final reply = await scope!.chat.discussion.reply(text: '为什么导数是变化率');
      final id = reply.userMessage.conversationId;
      await scope!.testing.tasks.createItem(
        title: '回顾导数讨论',
        conversationId: id,
      );
      await scope!.testing.tasks.createItem(title: '另一次讨论', conversationId: id);
      return id;
    });
    await settle(tester);
    await openPlanItems(tester);

    await tester.tap(find.text('回顾导数讨论'));
    await settle(tester);
    expect(find.text('回到原题'), findsNothing);
    await tester.tap(find.text('打开来源讨论'));
    await settle(tester);

    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      conversationId,
    );
    await tester.tap(find.text('开始作答'));
    await settle(tester);
    final page = tester.widget<LearningPage>(find.byType(LearningPage));
    await tester.runAsync(() async {
      final items = await scope!.testing.tasks.items();
      final source = items.singleWhere((item) => item.title == '回顾导数讨论');
      expect(page.planItemId, source.id);
    });
    expect(tester.takeException(), isNull);
  });
}
