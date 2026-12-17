import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/all_items_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 全部事项与学习库上的每个命令：状态命令真正落库，跳转命令真正打开目标页面。
void main() {
  registerWorkspaceTests();

  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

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

  /// 直接推入全部事项页；从今天页入口进入的路径在 workspace_shell_test 覆盖。
  Future<void> openPlanItems(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const AllItemsPage()),
    );
    await settle(tester);
    expect(find.byType(AllItemsPage), findsOneWidget);
  }

  testWidgets('普通事项录题、提交并安排复习，复习仍打开原题', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() => scope!.study.plan.addItem(title: '练习加法'));
    await settle(tester);
    await openPlanItems(tester);
    Future<void> tap(String label) async {
      final target = find.text(label).first;
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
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
    await settle(tester);
    await tap('提交作答');
    // 新订正流程在提交之后先进入订正视图，确认才落库。
    await tap('确认');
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
    await clearToasts(tester);
  });

  testWidgets('学习库长按题目关联已有待办，从较早的事项独立复查', (tester) async {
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
    await settle(tester);

    // 学习库默认题目页签；长按题目给出快捷动作。
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await pumpUntil(tester, find.text('计算平方'));
    await tester.longPress(find.text('计算平方'));
    await settle(tester);
    await tester.tap(find.text('关联已有事项'));
    await settle(tester);
    expect(find.text('周二复习'), findsNothing);
    await tester.tap(find.text('周一复习'));
    await settle(tester);
    final items = await tester.runAsync(() => scope!.testing.tasks.items());
    final monday = items!.singleWhere((item) => item.title == '周一复习');
    expect(monday.questionId, id);

    await openPlanItems(tester);
    await tester.tap(find.text('周一复习'));
    await settle(tester);
    await tester.tap(find.text('复查（先不看上次）'));
    await settle(tester);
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
    // 独立重做先隐藏旧答案与历次作答。
    expect(find.textContaining('旧答案'), findsNothing);
    final page = find.byType(LearningPage);
    await tester.enterText(
      find.descendant(of: page, matching: editableFields()).first,
      '新答案',
    );
    await settle(tester);
    await tester.tap(find.text('提交作答'));
    await settle(tester);
    await tester.tap(find.text('确认'));
    await settle(tester);
    await tester.runAsync(() async {
      final view = await scope!.chat.learning.loadQuestion(id);
      expect(view.attempts, hasLength(2));
      final redo = view.attempts.singleWhere((a) => a.answerText == '新答案');
      expect(redo.redoOfAttemptId, isNotNull);
    });
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('事项面板的状态命令把事项改成进行中与已完成', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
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
    await clearToasts(tester);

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
    await clearToasts(tester);
  });

  testWidgets('没有作答的事项从面板回到它的来源讨论', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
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
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('已完成事项仍可回到关联题目', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final seeded = await tester.runAsync(() async {
      final questionId = await scope!.testing.questions.create(stem: '已完成的关联题');
      final itemId = await scope!.testing.tasks.createItem(
        title: '已完成的复习事项',
        questionId: questionId,
      );
      await scope!.study.plan.setStatus(itemId, PlanItemStatus.done);
      return (itemId: itemId, questionId: questionId);
    });
    await settle(tester);
    await openPlanItems(tester);

    final row = find.byKey(ValueKey('all-item-${seeded!.itemId}'));
    await pumpUntil(tester, row);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await settle(tester);
    expect(find.text('回到原题'), findsOneWidget);
    await tester.tap(find.text('回到原题'));
    await settle(tester);

    final page = find.byType(LearningPage);
    expect(page, findsOneWidget);
    expect(tester.widget<LearningPage>(page).questionId, seeded.questionId);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
