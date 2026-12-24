import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart' show ListSkeleton;

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库三个页签的常驻与筛选：切走之后内容不重建、隐藏期间不因别的页面的
/// 写入重读；标签（目标）与题目行内的标签、掌握度、到期筛选可以叠加，选中的
/// 目标被暂停之后筛选回到全部标签。矮窗口（手机横屏）把页签并进标题栏，行内
/// 筛选接在标签条后面，长列表照样能滚到最后一条。
void main() {
  registerWorkspaceTests();

  final fixedNow = DateTime(2026, 12, 17, 10);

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

  Future<void> openLibrary(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
  }

  /// 切到学习库的某个页签；只认可点的页签分段，正文里的同名文字不算。
  Future<void> selectTab(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable());
    await settle(tester);
  }

  Finder goalChip(String id) => find.byKey(ValueKey('records-goal-chip-$id'));

  /// 选中一项筛选面板里的选项；面板退场时仍会挡住下面的控件，等它收完。
  Future<void> pick(WidgetTester tester, Key trigger, Key option) async {
    await tester.tap(find.byKey(trigger));
    await settle(tester);
    await tester.tap(find.byKey(option));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
  }

  /// 用替身替换页面看到的服务；其余服务保持原样。
  void replaceServices({LearningService? learning}) {
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: current.chat.discussion,
          learning: learning ?? current.chat.learning,
          context: current.chat.context,
        ),
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
  }

  testWidgets('三个页签常驻：材料栏第一次切过去才建，切走之后列表与内容都还在', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.chat.learning.capture(stem: '常驻页签的题目');
      await scope!.testing.materials.create(title: '常驻页签的讲义');
      final id = await scope!.chat.discussion.createConversation(
        title: '常驻页签的讨论',
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '常驻页签的一条消息',
      );
    });
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('常驻页签的讨论'));

    // 材料栏还没进过：这一栏还没有建出列表，跳过隐藏层的查找同样找不到。
    expect(
      find.byKey(const ValueKey('records-materials-list'), skipOffstage: false),
      findsNothing,
    );

    await selectTab(tester, recordsTabMaterials);
    await pumpUntil(tester, find.text('常驻页签的讲义'));
    expect(
      find.byKey(const ValueKey('records-materials-list'), skipOffstage: false),
      findsOneWidget,
    );

    // 切到题目：换过去的第一帧直接是已经预读的内容，不再摆骨架。
    await tester.tap(find.text(recordsTabQuestions).hitTestable());
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    await settle(tester);
    await pumpUntil(tester, find.text('常驻页签的题目'));

    // 切回讨论：三栏都还在树里，已经读到的内容没有重建也没有重读。
    await tester.tap(find.text(recordsTabDiscussions).hitTestable());
    await tester.pump();
    expect(find.byType(ListSkeleton), findsNothing);
    await settle(tester);
    expect(find.text('常驻页签的讨论'), findsOneWidget);
    for (final key in [
      'records-discussions-list',
      'records-materials-list',
      'records-questions-list',
    ]) {
      expect(
        find.byKey(ValueKey(key), skipOffstage: false),
        findsOneWidget,
        reason: key,
      );
    }
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('切走的页签在隐藏期间只为失效标记，切回来补读一次才显示新写入', (tester) async {
    await openApp(tester);
    final goalId = (await tester.runAsync(() async {
      final goal = await scope!.testing.tasks.createGoal(title: '隐藏页签的目标');
      final id = await scope!.chat.discussion.createConversation(
        title: '替身装上之前的讨论',
        goalId: goal,
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '替身装上之前的一条消息',
      );
      return goal;
    }))!;
    await settle(tester);
    await openLibrary(tester);

    // 订阅在预读时已经建好，计数替身要等页面换条件重建订阅之后才生效：
    // 选中一门标签会让三个页签各自换一条新流。
    final counting = _CountingLearningService(scope!.chat.learning);
    replaceServices(learning: counting);
    await selectTab(tester, recordsTabQuestions);
    await tester.tap(goalChip(goalId));
    await settle(tester);
    await selectTab(tester, recordsTabDiscussions);
    await pumpUntil(tester, find.text('替身装上之前的讨论'));
    final before = counting.discussionReads;
    expect(before, greaterThan(0), reason: '讨论第一页应当读过至少一次');

    // 讨论页签切走之后写入一条新讨论：讨论那一路只记失效，不再读库。
    await selectTab(tester, recordsTabQuestions);
    await tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(
        title: '隐藏期间写下的讨论',
        goalId: goalId,
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '隐藏期间写下的一条消息',
      );
    });
    await settle(tester);
    expect(counting.discussionReads, before, reason: '隐藏期间不因写入重读讨论');

    // 切回来补读一次：新写入的讨论出现，读库次数只多这一次。
    await selectTab(tester, recordsTabDiscussions);
    await pumpUntil(tester, find.text('隐藏期间写下的讨论'));
    expect(counting.discussionReads, before + 1);
    expect(find.text('替身装上之前的讨论'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('换标签等待首屏时不显示旧题目或提前判定讨论为空', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goal = (await tester.runAsync(() async {
      final goal = await scope!.testing.tasks.createGoal(title: '力学');
      await scope!.chat.learning.capture(stem: '其他标签下的题目');
      await scope!.chat.learning.capture(stem: '力学题目', goalId: goal);
      final id = await scope!.chat.discussion.createConversation(
        title: '力学讨论',
        goalId: goal,
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '受力分析',
      );
      return goal;
    }))!;
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('力学讨论'));
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('其他标签下的题目'));

    late Completer<void> release;
    late Future<void> lock;
    await tester.runAsync(() async {
      final entered = Completer<void>();
      release = Completer<void>();
      lock = scope!.testing.gate.exclusive(() {
        entered.complete();
        return release.future;
      });
      await entered.future;
    });
    try {
      await tester.tap(goalChip(goal));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('其他标签下的题目'), findsNothing);
      expect(find.byType(ListSkeleton), findsWidgets);
      await tester.tap(find.text(recordsTabDiscussions).hitTestable());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('这个标签下还没有讨论'), findsNothing);
      expect(find.byType(ListSkeleton), findsWidgets);
    } finally {
      release.complete();
      await tester.runAsync(() => lock);
    }
    await pumpUntil(tester, find.text('力学讨论'));
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('力学题目'));
    expect(find.text('其他标签下的题目'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('标签与题目标签筛选可以叠加，行内清除只清行内条件、保留选中的标签', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = (await tester.runAsync(() async {
      final goalA = await scope!.testing.tasks.createGoal(title: '概率论期末');
      final goalB = await scope!.testing.tasks.createGoal(title: '线性代数作业');
      await scope!.chat.learning.capture(
        stem: '甲目标里带极限标签的题',
        goalId: goalA,
        tagNames: ['极限'],
      );
      await scope!.chat.learning.capture(stem: '甲目标里没有标签的题', goalId: goalA);
      await scope!.chat.learning.capture(
        stem: '乙目标里带极限标签的题',
        goalId: goalB,
        tagNames: ['极限'],
      );
      return (goalA: goalA, goalB: goalB);
    }))!;
    await settle(tester);
    await openLibrary(tester);
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('甲目标里带极限标签的题'));

    // 先按标签收窄：只剩甲目标的两道题。
    await tester.tap(goalChip(seeded.goalA));
    await settle(tester);
    await pumpUntil(tester, find.text('甲目标里没有标签的题'));
    expect(find.text('乙目标里带极限标签的题'), findsNothing);

    // 再叠一层题目标签：只剩带“极限”的那一道。
    await pick(
      tester,
      const ValueKey('records-filter-tag'),
      const ValueKey('records-filter-tag-极限'),
    );
    await pumpUntil(tester, find.text('甲目标里带极限标签的题'));
    expect(find.text('甲目标里没有标签的题'), findsNothing);
    expect(find.text('乙目标里带极限标签的题'), findsNothing);
    // 竖屏的行内筛选单独占一行，不接在标签条里。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('records-goal-bar')),
        matching: find.byKey(const ValueKey('records-filter-tag')),
      ),
      findsNothing,
    );

    // 清除行内条件：题目标签放掉，共享的标签仍停在甲目标上。
    await tester.tap(find.byKey(const ValueKey('records-filter-clear')));
    await settle(tester);
    await pumpUntil(tester, find.text('甲目标里没有标签的题'));
    expect(find.text('乙目标里带极限标签的题'), findsNothing);
    final chipDecoration =
        tester
                .widget<Container>(
                  find.descendant(
                    of: goalChip(seeded.goalA),
                    matching: find.byType(Container),
                  ),
                )
                .decoration!
            as ShapeDecoration;
    expect(
      chipDecoration.color,
      tester.element(goalChip(seeded.goalA)).zhixin.colors.primarySoft,
      reason: '清除行内筛选不改变选中的标签',
    );

    // 回到全部标签：两道甲目标与乙目标的那道题都回来。
    await tester.tap(find.byKey(const ValueKey('records-goal-chip-all')));
    await settle(tester);
    await pumpUntil(tester, find.text('乙目标里带极限标签的题'));
    expect(find.text('甲目标里带极限标签的题'), findsOneWidget);
    expect(find.text('甲目标里没有标签的题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('选中的标签被取消常用之后，筛选自动回到全部标签', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = (await tester.runAsync(() async {
      final goalA = await scope!.testing.tasks.createGoal(title: '会被取消常用的标签');
      final goalB = await scope!.testing.tasks.createGoal(title: '留下来的标签');
      await scope!.chat.learning.capture(stem: '被取消标签的题目', goalId: goalA);
      await scope!.chat.learning.capture(stem: '另一个标签的题目', goalId: goalB);
      return (goalA: goalA, goalB: goalB);
    }))!;
    await settle(tester);
    await openLibrary(tester);
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('被取消标签的题目'));

    await tester.tap(goalChip(seeded.goalA));
    await settle(tester);
    await pumpUntil(tester, find.text('被取消标签的题目'));
    expect(find.text('另一个标签的题目'), findsNothing);

    // 标签本身不删除，只取消常用：它离开筛选条，筛选不能再指着一个看不见的
    // 标签，页面因此回到全部标签，而不是留下一张空列表。
    await tester.runAsync(
      () => scope!.study.plan.setGoalPinned(seeded.goalA, false),
    );
    await settle(tester);
    await pumpUntil(tester, find.text('另一个标签的题目'));
    expect(goalChip(seeded.goalA), findsNothing);
    expect(find.text('被取消标签的题目'), findsOneWidget);
    expect(find.text('没有符合筛选的题目'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('掌握度与到期的组合筛出空结果，空态里的清除筛选放掉全部条件', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() async {
      Future<String> question(String stem) =>
          scope!.chat.learning.capture(stem: stem);
      Future<void> schedule(
        String id, {
        required QuestionMastery mastery,
        DateTime? nextReviewAt,
        int intervalDays = 1,
      }) => scope!.chat.learning.questions.applySchedule(
        id,
        MasteryTransition(
          mastery: mastery,
          intervalDays: intervalDays,
          nextReviewAt: nextReviewAt,
        ),
      );

      final overdue = await question('已经过期的题');
      await schedule(
        overdue,
        mastery: QuestionMastery.vague,
        nextReviewAt: fixedNow.subtract(const Duration(days: 1)),
      );
      final today = await question('今天到期的题');
      await schedule(
        today,
        mastery: QuestionMastery.basic,
        nextReviewAt: fixedNow.add(const Duration(hours: 2)),
      );
      final mastered = await question('已经掌握的题');
      await schedule(
        mastered,
        mastery: QuestionMastery.mastered,
        nextReviewAt: null,
        intervalDays: 15,
      );
    });
    await settle(tester);
    await openLibrary(tester);
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('今天到期的题'));

    // 一门标签都没有时，管理入口只给一句“请先新建标签”，不打开空面板。
    await tester.tap(find.byKey(const ValueKey('records-manage-tags')));
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('请先新建标签'), findsOneWidget);
    await clearToasts(tester);

    // 按掌握度（类型）：只剩基本掌握的那一道。
    await pick(
      tester,
      const ValueKey('records-filter-mastery'),
      const ValueKey('records-filter-mastery-basic'),
    );
    await pumpUntil(tester, find.text('今天到期的题'));
    expect(find.text('已经过期的题'), findsNothing);
    expect(find.text('已经掌握的题'), findsNothing);

    // 再按到期（时间）叠加：三天内仍然只有今天到期的那一道。
    await pick(
      tester,
      const ValueKey('records-filter-due'),
      const ValueKey('records-filter-due-threeDays'),
    );
    await pumpUntil(tester, find.text('今天到期的题'));
    expect(find.text('已经过期的题'), findsNothing);

    // 掌握度换成模糊，与三天内没有交集：空结果给清除出口。
    await pick(
      tester,
      const ValueKey('records-filter-mastery'),
      const ValueKey('records-filter-mastery-vague'),
    );
    await pumpUntil(tester, find.text('没有符合筛选的题目'));
    expect(find.text('可以调整筛选条件，或清除筛选查看全部题目。'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await settle(tester);
    await pumpUntil(tester, find.text('已经过期的题'));
    expect(find.text('今天到期的题'), findsOneWidget);
    expect(find.text('已经掌握的题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('手机横屏把页签并进标题栏、行内筛选接在标签条后，长列表能滚到最后一条', (tester) async {
    await openApp(tester, size: const Size(844, 360), clock: () => fixedNow);
    await tester.runAsync(() async {
      for (var index = 1; index <= 25; index++) {
        await scope!.chat.learning.capture(stem: '横屏第 $index 道题');
      }
    });
    await settle(tester);

    // 宽而矮的窗口用左侧竖排导航，学习库仍是单栏。
    await tester.tap(find.byKey(const ValueKey('side-rail-1')));
    await settle(tester);
    await selectTab(tester, recordsTabQuestions);
    // 新写的排在最前，最早的一道在列表末尾，要靠滚动才看得到。
    await pumpUntil(tester, find.text('横屏第 25 道题'));

    // 页签并进标题栏，省下的那一行留给列表。
    expect(
      find.descendant(
        of: find.byType(ZhixinHeader),
        matching: find.byType(ZhixinSegmented<RecordsTab>),
      ),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('records-filter-tag')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('records-goal-bar')),
        matching: find.byKey(const ValueKey('records-filter-tag')),
      ),
      findsOneWidget,
      reason: '矮窗口的行内筛选接在标签条后面',
    );
    // 矮窗口由页框扣掉底栏与安全区，列表末行不再重复预留底部留白。
    final list = tester.widget<ListView>(
      find.byKey(const ValueKey('records-questions-list')),
    );
    expect((list.padding! as EdgeInsets).bottom, 0);

    // 25 道题超出一屏，滚到最后一条仍然可点，横屏的页框没有把列表截断。
    final last = find.text('横屏第 1 道题');
    await tester.scrollUntilVisible(
      last,
      200,
      scrollable: find
          .descendant(
            of: find.byKey(const ValueKey('records-questions-list')),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await settle(tester);
    expect(last, findsOneWidget);
    expect(list.controller!.offset, greaterThan(0), reason: '列表已经滚过首屏');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

/// 记录读库次数的学习服务替身：只统计讨论第一页的读取。
///
/// 讨论第一页按 30 条读、题目第一页多读一条用来判断还有没有下一页，两者靠
/// 条数区分；续读页带游标，同样不计。其余访问照常转发。
class _CountingLearningService extends LearningService {
  _CountingLearningService(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  /// 讨论第一页读了几次。
  int discussionReads = 0;

  @override
  Future<RecordsView> recordsView({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    RecordsDueFilter? dueFilter,
    ({String updatedAt, String id})? after,
  }) {
    if (after == null && limit == 30) discussionReads++;
    return super.recordsView(
      filter: filter,
      limit: limit,
      dueFilter: dueFilter,
      after: after,
    );
  }
}
