import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/now_widgets.dart';
import 'package:zhixin/ui/features/plan_dialogs.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 对话首屏：问候与引导、待办去重与完成联动、最近讨论条数、空库起步动作。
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

  final fixedNow = DateTime(2026, 12, 17, 10);

  Future<String> captureQuestion(String stem) =>
      scope!.chat.learning.capture(stem: stem);

  Future<void> scheduleDue(String questionId, DateTime dueAt) =>
      scope!.chat.learning.questions.applySchedule(
        questionId,
        MasteryTransition(
          mastery: QuestionMastery.vague,
          intervalDays: 1,
          nextReviewAt: dueAt,
        ),
      );

  testWidgets('底栏三栏为对话、学习库、我的，打开落在对话首屏', (tester) async {
    await openApp(tester);

    final bar = find.byType(ZhixinBottomBar);
    expect(
      find.descendant(of: bar, matching: find.text(tabDialogue)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.text(tabLearning)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bar, matching: find.text(tabMine)),
      findsOneWidget,
    );
    expect(find.text('今天'), findsNothing);
    expect(find.byType(NowPage), findsOneWidget);

    await tester.tap(
      find.descendant(of: bar, matching: find.text(tabLearning)),
    );
    await settle(tester);
    await tester.tap(
      find.descendant(of: bar, matching: find.text(tabDialogue)),
    );
    await settle(tester);
    expect(find.byType(NowPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首屏从上到下是问候、新对话引导、待办与最近讨论', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '整理第三章条件概率例题');
      final conversation = await scope!.chat.discussion.createConversation(
        title: '泰勒展开的余项',
      );
      await scope!.testing.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '余项怎么估？',
      );
    });
    await settle(tester);
    await pumpUntil(tester, find.byKey(const ValueKey('now-recent-section')));

    final greeting = tester.getTopLeft(
      find.byKey(const ValueKey('now-greeting')),
    );
    final guide = tester.getTopLeft(
      find.byKey(const ValueKey('now-dialogue-guide')),
    );
    final todo = tester.getTopLeft(
      find.byKey(const ValueKey('now-todo-section')),
    );
    final recent = tester.getTopLeft(
      find.byKey(const ValueKey('now-recent-section')),
    );
    expect(greeting.dy, lessThan(guide.dy));
    expect(guide.dy, lessThan(todo.dy));
    // 窄屏单栏：最近讨论排在待办下面。
    expect(todo.dy, lessThan(recent.dy));

    // 引导卡的相机与材料入口都在，仍由输入条承担发送。
    expect(find.byKey(const ValueKey('now-guide-photo')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-guide-import')), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-input')), findsOneWidget);
    // 不再有温故大数字、时间条、材料续读混排与人格入口。
    expect(find.text('温故'), findsNothing);
    expect(find.text('接着来'), findsNothing);
    expect(find.text('快到期的事项'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('对话首屏按用户安排和建议分组，窄屏大字与宽屏都能辨认原文', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await preview(tester, 'start');
    final conversationId = await tester.runAsync(() async {
      final id = await scope!.testing.conversations.create(title: '两种解法的适用条件');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '条件改变了，所以不能直接用原来的公式。',
      );
      return id;
    });
    await settle(tester);
    await preview(tester, 'resume');
    final item = await tester.runAsync(() async {
      final id = await scope!.testing.tasks.createItem(
        title: '读讲义里关于条件概率的推导',
        startAt: DateTime(2027, 1, 1, 10),
      );
      for (final title in ['区分独立与互斥', '条件概率的乘法公式', '全概率公式', '贝叶斯公式']) {
        final q = await captureQuestion(title);
        await scheduleDue(q, fixedNow.subtract(const Duration(days: 2)));
      }
      return id;
    });
    await settle(tester);
    final task = find.byKey(ValueKey('now-todo-$item'));
    await pumpUntil(tester, task);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    for (final (size, scale, brightness, name) in [
      (const Size(390, 844), 1.0, Brightness.light, 'mobile'),
      (const Size(320, 740), 2.0, Brightness.dark, 'narrow'),
      (const Size(1024, 768), 1.3, Brightness.light, 'wide'),
    ]) {
      tester.view.physicalSize = size;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      tester.platformDispatcher.platformBrightnessTestValue = brightness;
      await settle(tester);
      expect(task, findsOneWidget);
      expect(find.byKey(const ValueKey('now-review-section')), findsOneWidget);
      expect(
        find.byKey(ValueKey('now-recent-$conversationId')),
        findsOneWidget,
      );
      final quote = find.text('你：条件改变了，所以不能直接用原来的公式。');
      expect(quote, findsOneWidget);
      if (size.width < nowWideBreakpoint) {
        expect(
          tester.getRect(quote).bottom,
          lessThan(
            tester
                .getRect(find.byKey(const ValueKey('now-review-section')))
                .top,
          ),
        );
      }
      await preview(tester, 'home-$name');
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('同一道题既有人工待办又到期时只出现一行', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    final seeded = await tester.runAsync(() async {
      final questionId = await captureQuestion('条件概率的一道题');
      await scheduleDue(questionId, fixedNow.subtract(const Duration(days: 1)));
      final itemId = await scope!.testing.tasks.createItem(
        title: '复习条件概率',
        questionId: questionId,
        startAt: fixedNow,
      );
      return (questionId: questionId, itemId: itemId);
    });
    await settle(tester);
    await pumpUntil(tester, find.byKey(const ValueKey('now-todo-section')));

    expect(find.byKey(ValueKey('now-todo-${seeded!.itemId}')), findsOneWidget);
    expect(
      find.byKey(ValueKey('now-todo-due-${seeded.questionId}')),
      findsNothing,
    );
    // 保留用户安排的时间，不以复习建议的日期代替。
    expect(find.text('复习条件概率'), findsOneWidget);
    expect(find.text('条件概率的一道题'), findsNothing);
    expect(find.text('关联题目'), findsOneWidget);
    expect(find.text('今天 10:00'), findsOneWidget);
    expect(find.text('复习建议'), findsNothing);
    expect(find.textContaining('建议复习日'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('个人安排优先，展开和收起复习建议不改变待办或题目', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(320, 1200));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '整理自己的推导',
        startAt: DateTime(2027, 1, 1, 10),
      );
      for (var i = 1; i <= 4; i++) {
        final id = await captureQuestion('复习题 $i');
        await scheduleDue(id, fixedNow.subtract(Duration(hours: 5 - i)));
      }
    });
    await settle(tester);
    final toggle = find.byKey(const ValueKey('now-toggle-reviews'));
    await pumpUntil(tester, toggle);
    expect(
      tester.getTopLeft(find.text('整理自己的推导')).dy,
      lessThan(tester.getTopLeft(find.text('复习建议')).dy),
    );
    expect(find.text('2027年1月1日 10:00'), findsOneWidget);
    expect(find.text('复习题 3'), findsOneWidget);
    expect(find.text('复习题 4'), findsNothing);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await settle(tester);
    expect(find.text('复习题 4'), findsOneWidget);
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await settle(tester);
    expect(find.text('复习题 4'), findsNothing);
    final activity = await tester.runAsync(
      () => scope!.study.continueLast.loadHome(),
    );
    expect(activity!.activity.todoItems, hasLength(1));
    expect(activity.activity.dueQuestions, hasLength(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('到期复习题单独成行，点按进入题目页', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final id = await captureQuestion('到期的一道题');
      await scheduleDue(id, fixedNow.subtract(const Duration(hours: 2)));
      return id;
    }))!;
    await settle(tester);
    final row = find.byKey(ValueKey('now-todo-due-$questionId'));
    await pumpUntil(tester, row);

    expect(find.text('到期的一道题'), findsOneWidget);
    expect(find.text('复习建议'), findsOneWidget);
    expect(find.text('建议复习日：今天'), findsOneWidget);
    expect(find.text('待办'), findsNothing);
    // 临时行没有完成勾，点按直接进题目页。
    expect(
      find.descendant(of: row, matching: find.text('到期的一道题')),
      findsOneWidget,
    );
    await tester.tap(row);
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('勾选完成后等提示消失，仍能从首页恢复，恢复也能撤销', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    final itemId = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '核对线性代数讲义'),
    ))!;
    await settle(tester);
    final row = find.byKey(ValueKey('now-todo-$itemId'));
    await pumpUntil(tester, row);
    final completed = find.byKey(const ValueKey('now-todo-completed'));
    expect(completed, findsNothing);

    await tester.tap(find.byKey(ValueKey('now-todo-complete-$itemId')));
    await settle(tester);
    final item = await tester.runAsync(() => scope!.testing.tasks.byId(itemId));
    expect(item!.status, PlanItemStatus.done);
    expect(find.byKey(ValueKey('now-todo-$itemId')), findsNothing);
    expect(find.text('已完成待办'), findsWidgets);
    await clearToasts(tester);
    await tester.pumpAndSettle();
    expect(find.text('撤销'), findsNothing);
    expect(find.text('核对线性代数讲义'), findsNothing);
    await tester.tap(completed);
    final restore = find.byKey(ValueKey('restore-todo-$itemId'));
    await pumpUntil(tester, restore);
    await tester.pumpAndSettle();
    await tester.tap(restore);
    await settle(tester);
    await pumpUntil(tester, row);
    expect(completed, findsNothing);
    expect(find.text('已恢复为待办'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    await pumpUntil(tester, completed);
    expect(row, findsNothing);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(itemId)))!.done,
      isTrue,
    );
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('最近讨论最多三条，材料续读不混排', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    await tester.runAsync(() async {
      for (var index = 0; index < 5; index++) {
        final id = await scope!.chat.discussion.createConversation(
          title: '讨论 $index',
        );
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: '第 $index 个问题',
        );
      }
      final material = await scope!.testing.materials.create(
        title: '高数讲义',
        totalPages: 10,
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 1,
        content: '第一页',
      );
      await scope!.library.material.markRead(material, 3);
    });
    await settle(tester);
    await pumpUntil(tester, find.byKey(const ValueKey('now-recent-section')));

    expect(find.byType(NowDiscussionRow), findsNWidgets(3));
    expect(find.text('高数讲义'), findsNothing);
    expect(find.text('第 3 / 10 页'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首屏最近讨论只列自由讨论，求助线程不出现', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final free = await scope!.chat.discussion.createConversation(
        title: '自由讨论',
      );
      await scope!.testing.conversations.append(
        free,
        role: MessageRole.user,
        content: '自由讨论的问题',
      );
      // 求助线程是每次提示或讲解新建的，最后消息更晚，不过滤会挤到最前。
      final questionId = await scope!.chat.learning.capture(stem: '求助线程的题目');
      final attempt = await scope!.chat.learning.openAttempt(questionId);
      final help = await scope!.testing.conversations.create(
        title: '这次作答的求助',
        attemptId: attempt.id,
      );
      await scope!.testing.conversations.append(
        help,
        role: MessageRole.user,
        content: '帮我看一下这道题',
      );
    });
    await settle(tester);
    await pumpUntil(tester, find.byKey(const ValueKey('now-recent-section')));

    expect(find.byType(NowDiscussionRow), findsOneWidget);
    expect(find.text('自由讨论'), findsOneWidget);
    expect(find.textContaining('这次作答的求助'), findsNothing);
    expect(find.textContaining('帮我看一下这道题'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读不到的待办状态按待办显示，不能勾选完成（A2）', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    final itemId = (await tester.runAsync(() async {
      final id = await scope!.testing.tasks.createItem(title: '新版状态的待办');
      // 模拟新版客户端写入本版本不认识的取值。
      await scope!.testing.db.execute(
        "UPDATE plan_item SET status = 'future' WHERE id = '$id'",
      );
      return id;
    }))!;
    await settle(tester);
    await pumpUntil(tester, find.byKey(ValueKey('now-todo-$itemId')));

    expect(find.text('新版状态的待办'), findsOneWidget);
    expect(find.byKey(ValueKey('now-todo-complete-$itemId')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有待办或建议时只保留添加入口，最近讨论为空时整节隐藏', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(
      () => scope!.testing.materials.create(title: '高数讲义', totalPages: 10),
    );
    await settle(tester);
    await pumpUntil(tester, find.byKey(const ValueKey('now-todo-section')));

    expect(find.text('添加待办'), findsOneWidget);
    expect(find.text('待办'), findsNothing);
    expect(find.text('复习建议'), findsNothing);
    expect(find.byKey(const ValueKey('now-recent-section')), findsNothing);
    expect(find.text('最近讨论'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('长按人工待办打开编辑与删除面板', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    final itemId = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '整理错题本'),
    ))!;
    await settle(tester);
    final row = find.byKey(ValueKey('now-todo-$itemId'));
    await pumpUntil(tester, row);

    await tester.longPress(row);
    await settle(tester);
    expect(find.text('编辑待办'), findsOneWidget);
    expect(find.text('删除待办'), findsOneWidget);
    expect(find.text('完成待办'), findsOneWidget);
    await tester.tap(find.text('编辑待办'));
    await settle(tester);
    expect(find.text('修改待办'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('新建待办直接输入，空标题不提交，只填标题可用键盘完成并撤销', (tester) async {
    await openApp(tester, clock: () => fixedNow, size: const Size(390, 1400));
    await tester.runAsync(
      () => scope!.testing.materials.create(title: '高数讲义', totalPages: 10),
    );
    await settle(tester);
    final add = find.byKey(const ValueKey('now-todo-add'));
    await pumpUntil(tester, add);

    await tester.tap(add);
    await settle(tester);
    expect(find.text('新建待办'), findsOneWidget);
    final field = find.descendant(
      of: find.byType(ItemDialog),
      matching: editableFields(),
    );
    expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
    await tester.tap(find.text('保存'));
    await settle(tester);
    expect(find.text('请填写待办名称。'), findsOneWidget);

    await tester.enterText(field, '周五前复习概率');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    await pumpUntil(tester, find.text('周五前复习概率'));
    expect(find.text('周五前复习概率'), findsOneWidget);
    expect(find.text('已添加待办'), findsOneWidget);
    final saved = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(saved!.single.startAt, isNull);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('周五前复习概率'), findsNothing);
    expect(await tester.runAsync(() => scope!.testing.tasks.items()), isEmpty);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
