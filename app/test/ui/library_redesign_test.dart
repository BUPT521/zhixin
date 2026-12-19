import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/all_items_page.dart';
import 'package:zhixin/ui/features/goal_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库（题目 / 材料 / 讨论）、目标页与全部事项的界面用例。
void main() {
  registerWorkspaceTests();

  /// 等读取、写入与过渡都放完，但不提前收掉提示条：撤销类用例要先看到回执。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  /// 轮询到目标控件出现；读取与回填都在后台完成。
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

  Future<String> createGoal(String title, {String? targetDate}) async {
    final id = await scope!.testing.tasks.createGoal(
      title: title,
      targetDate: targetDate,
    );
    return id;
  }

  Future<String> createQuestion(
    String stem, {
    String? goalId,
    List<String> tagNames = const [],
  }) => scope!.chat.learning.capture(
    stem: stem,
    goalId: goalId,
    tagNames: tagNames,
  );

  Future<void> schedule(
    String questionId, {
    required QuestionMastery mastery,
    DateTime? nextReviewAt,
    int intervalDays = 1,
    int reviewCount = 1,
  }) async {
    await scope!.chat.learning.questions.applySchedule(
      questionId,
      MasteryTransition(
        mastery: mastery,
        intervalDays: intervalDays,
        reviewCount: reviewCount,
        nextReviewAt: nextReviewAt,
      ),
    );
  }

  final fixedNow = DateTime(2026, 12, 17, 10);

  testWidgets('学习库默认题目页签，三页签与目标筛选条共享且切换保留状态', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final goalA = await createGoal('高等数学', targetDate: '2026-12-31');
      final goalB = await createGoal('线性代数');
      final questionA = await createQuestion(
        '求极限',
        goalId: goalA,
        tagNames: ['极限'],
      );
      final questionB = await createQuestion('矩阵的秩', goalId: goalB);
      final materialA = await scope!.testing.materials.create(
        title: '高数讲义',
        kind: MaterialSourceKind.text,
        goalId: goalA,
        totalPages: 5,
      );
      await scope!.library.material.addPage(
        materialId: materialA,
        pageNo: 1,
        content: '第一页',
      );
      await scope!.library.material.markRead(materialA, 2);
      await scope!.testing.materials.create(
        title: '线代讲义',
        kind: MaterialSourceKind.text,
        goalId: goalB,
      );
      final discussionA = await scope!.chat.discussion.createConversation(
        title: '极限的直观理解',
        goalId: goalA,
      );
      await scope!.testing.conversations.append(
        discussionA,
        role: MessageRole.user,
        content: '为什么极限要写成任意小？',
      );
      final discussionB = await scope!.chat.discussion.createConversation(
        title: '矩阵秩的讨论',
        goalId: goalB,
      );
      await scope!.testing.conversations.append(
        discussionB,
        role: MessageRole.user,
        content: '秩和方程组解的关系是什么？',
      );
      return (
        goalA: goalA,
        goalB: goalB,
        questionA: questionA,
        questionB: questionB,
      );
    });
    await settle(tester);

    await openLibrary(tester);
    // 标题是“学习库”，右侧只有查找与新增；默认落在题目页签。
    expect(find.text(tabLearning), findsWidgets);
    expect(find.byKey(const ValueKey('records-search-entry')), findsOneWidget);
    expect(find.byKey(const ValueKey('records-add-entry')), findsOneWidget);
    expect(find.text(recordsTabQuestions), findsOneWidget);
    expect(find.text(recordsTabMaterials), findsOneWidget);
    expect(find.text(recordsTabDiscussions), findsOneWidget);
    expect(
      tester
          .widget<ZhixinSegmented<RecordsTab>>(
            find.byType(ZhixinSegmented<RecordsTab>),
          )
          .selected,
      RecordsTab.questions,
    );
    // 目标筛选条只列进行中的目标，加“全部”与新建目标。
    expect(find.byKey(const ValueKey('records-goal-chip-all')), findsOneWidget);
    expect(
      find.byKey(ValueKey('records-goal-chip-${seeded!.goalA}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('records-goal-chip-${seeded.goalB}')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('records-goal-chip-add')), findsOneWidget);
    // 目标胶囊的选中态与查找范围、讨论胶囊和题目选项一致：主色浅底配主色文字，
    // 未选中项回到页面底与描边，不再用黑底白字。
    BoxDecoration goalChipDecoration(String key) =>
        tester
                .widget<Container>(
                  find.descendant(
                    of: find.byKey(ValueKey(key)),
                    matching: find.byType(Container),
                  ),
                )
                .decoration!
            as BoxDecoration;
    Color? goalChipLabelColor(String key, String label) => tester
        .widget<Text>(
          find.descendant(
            of: find.byKey(ValueKey(key)),
            matching: find.text(label),
          ),
        )
        .style
        ?.color;
    final chipColors = tester
        .element(find.byKey(const ValueKey('records-goal-chip-all')))
        .zhixin
        .colors;
    expect(
      goalChipDecoration('records-goal-chip-all').color,
      chipColors.primarySoft,
    );
    expect(
      goalChipLabelColor('records-goal-chip-all', '全部'),
      chipColors.primary,
    );
    expect(
      goalChipDecoration('records-goal-chip-${seeded.goalB}').color,
      chipColors.surface,
    );
    expect(
      goalChipLabelColor('records-goal-chip-${seeded.goalB}', '线性代数'),
      chipColors.onSurface,
    );
    // 题目行：题干、知识点标签、掌握度四格与文字。
    expect(find.text('求极限'), findsOneWidget);
    expect(find.text('矩阵的秩'), findsOneWidget);
    expect(find.byType(ZhixinMasteryTicks), findsNWidgets(2));
    expect(find.text('未掌握'), findsNWidgets(2));
    expect(find.textContaining('极限'), findsWidgets);

    // 选第一个目标：题目只留这个目标的。
    await tester.tap(find.byKey(ValueKey('records-goal-chip-${seeded.goalA}')));
    await settle(tester);
    await pumpUntil(tester, find.text('求极限'));
    expect(find.text('求极限'), findsOneWidget);
    expect(find.text('矩阵的秩'), findsNothing);

    // 切到材料页签：目标筛选仍然生效，材料行有进度线、页码与解析状态。
    await tester.tap(find.text(recordsTabMaterials).first);
    await settle(tester);
    await pumpUntil(tester, find.text('高数讲义'));
    expect(find.text('高数讲义'), findsOneWidget);
    expect(find.text('线代讲义'), findsNothing);
    expect(find.textContaining('第 2 / 5 页'), findsOneWidget);
    expect(find.textContaining('纯文本 · 5 页'), findsOneWidget);

    // 切到讨论页签：只留这个目标的讨论，按日期分组并显示关联题目数。
    await tester.tap(find.text(recordsTabDiscussions).first);
    await settle(tester);
    await pumpUntil(tester, find.text('极限的直观理解'));
    expect(find.text('极限的直观理解'), findsOneWidget);
    expect(find.text('矩阵秩的讨论'), findsNothing);
    expect(find.textContaining('为什么极限要写成任意小？'), findsOneWidget);
    expect(find.textContaining('今天 · '), findsOneWidget);

    // 切回题目：目标选择仍在，列表没有回到全部。
    await tester.tap(find.text(recordsTabQuestions).first);
    await settle(tester);
    expect(find.text('求极限'), findsOneWidget);
    expect(find.text('矩阵的秩'), findsNothing);

    // 再点一次已选中的目标：进入目标页。
    await tester.tap(find.byKey(ValueKey('records-goal-chip-${seeded.goalA}')));
    await settle(tester);
    expect(find.byType(GoalPage), findsOneWidget);
    expect(find.text('高等数学'), findsOneWidget);
    expect(find.textContaining('进行中 · 12月31日截止，还有 14 天'), findsOneWidget);
    expect(find.text('抽查 1 道'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(GoalPage), findsNothing);
    expect(find.byType(RecordsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('长按目标胶囊也进入目标页，长按未选中的目标不改变筛选', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goal = await tester.runAsync(() async {
      final id = await createGoal('概率论');
      await createQuestion('条件概率', goalId: id);
      return id;
    });
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('条件概率'));

    await tester.longPress(find.byKey(ValueKey('records-goal-chip-$goal')));
    await settle(tester);
    expect(find.byType(GoalPage), findsOneWidget);
    expect(find.text('概率论'), findsOneWidget);
    expect(find.text('抽查 1 道'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('新建目标后目标条刷新并选中新目标，目标筛选空态给出清除出口', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() => createQuestion('已有的一道题'));
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('已有的一道题'));

    await tester.tap(find.byKey(const ValueKey('records-goal-chip-add')));
    await settle(tester);
    expect(find.text('新建学习目标'), findsOneWidget);
    await tester.enterText(editableFields().first, '线代复习');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('线代复习'));

    // 新目标出现在筛选条并被选中；这个目标里还没有题目。
    final chip = find.byKey(
      ValueKey(
        'records-goal-chip-${(await tester.runAsync(() => scope!.testing.tasks.goals()))!.single.id}',
      ),
    );
    expect(chip, findsOneWidget);
    expect(find.text('没有符合筛选的题目'), findsOneWidget);
    expect(find.text('已有的一道题'), findsNothing);

    // 清除筛选回到全部。
    await tester.tap(find.text('清除筛选'));
    await settle(tester);
    await pumpUntil(tester, find.text('已有的一道题'));
    expect(find.text('已有的一道题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('题目行内筛选只作用于题目：掌握度、知识点与到期', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final overdue = await createQuestion('已到期的一道', tagNames: ['极限']);
      await schedule(
        overdue,
        mastery: QuestionMastery.vague,
        nextReviewAt: fixedNow.subtract(const Duration(days: 1)),
      );
      final today = await createQuestion('今天到期的一道', tagNames: ['积分']);
      await schedule(
        today,
        mastery: QuestionMastery.basic,
        nextReviewAt: fixedNow.add(const Duration(hours: 2)),
      );
      final later = await createQuestion('以后才复习的一道', tagNames: ['极限']);
      await schedule(
        later,
        mastery: QuestionMastery.unmastered,
        nextReviewAt: fixedNow.add(const Duration(days: 10)),
      );
      final mastered = await createQuestion('已经掌握的一道');
      await schedule(
        mastered,
        mastery: QuestionMastery.mastered,
        nextReviewAt: null,
        intervalDays: 15,
      );
      final tags = await scope!.testing.tags.list();
      return (
        overdue: overdue,
        today: today,
        later: later,
        mastered: mastered,
        tagId: tags.singleWhere((tag) => tag.name == '积分').id,
      );
    });
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('已到期的一道'));
    expect(find.text('已到期的一道'), findsOneWidget);
    expect(find.text('今天到期的一道'), findsOneWidget);
    expect(find.text('以后才复习的一道'), findsOneWidget);
    expect(find.text('已经掌握的一道'), findsOneWidget);
    // 到期文案与掌握度文字都在辅助行与右侧。
    expect(find.text('草稿未提交 · 极限 · 已到期'), findsOneWidget);
    expect(find.text('草稿未提交 · 积分 · 今天到期'), findsOneWidget);
    expect(find.text('已掌握'), findsOneWidget);

    // 知识点：只留“积分”的那一道。
    await tester.tap(find.byKey(const ValueKey('records-filter-tag')));
    await settle(tester);
    expect(
      find.byKey(const ValueKey('records-filter-tag-all')),
      findsOneWidget,
    );
    await tester.tap(
      find.byKey(ValueKey('records-filter-tag-${seeded!.tagId}')),
    );
    await settle(tester);
    await pumpUntil(tester, find.text('今天到期的一道'));
    expect(find.text('今天到期的一道'), findsOneWidget);
    expect(find.text('已到期的一道'), findsNothing);
    // 清除行内筛选。
    await tester.tap(find.byKey(const ValueKey('records-filter-clear')));
    await settle(tester);
    await pumpUntil(tester, find.text('已到期的一道'));

    // 掌握度：选“已掌握”。
    await tester.tap(find.byKey(const ValueKey('records-filter-mastery')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    await settle(tester);
    await pumpUntil(tester, find.text('已经掌握的一道'));
    expect(find.text('已经掌握的一道'), findsOneWidget);
    expect(find.text('已到期的一道'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('records-filter-clear')));
    await settle(tester);

    // 到期：已到期只留逾期的那一道；三天内含今天与明天。
    await tester.tap(find.byKey(const ValueKey('records-filter-due')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('records-filter-due-overdue')));
    await settle(tester);
    await pumpUntil(tester, find.text('已到期的一道'));
    expect(find.text('已到期的一道'), findsOneWidget);
    expect(find.text('今天到期的一道'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('records-filter-due')));
    await settle(tester);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-due-threeDays')),
    );
    await settle(tester);
    await pumpUntil(tester, find.text('今天到期的一道'));
    expect(find.text('今天到期的一道'), findsOneWidget);
    expect(find.text('以后才复习的一道'), findsNothing);
    expect(find.text('已到期的一道'), findsNothing);
    expect(seeded, isNotNull);

    // 到期筛选不影响讨论：切到讨论页签仍按目标筛选而不是到期。
    await tester.tap(find.text(recordsTabDiscussions).first);
    await settle(tester);
    expect(find.byType(RecordsPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('材料页签显示进度、解析中与失败原因，导入入口仍在', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() async {
      final ready = await scope!.testing.materials.create(
        title: '概率论第 12 讲',
        kind: MaterialSourceKind.pdf,
        totalPages: 120,
      );
      for (var page = 1; page <= 3; page++) {
        await scope!.library.material.addPage(
          materialId: ready,
          pageNo: page,
          content: '第 $page 页',
        );
      }
      await scope!.library.material.markRead(ready, 41);
      await scope!.testing.materials.create(
        title: '正在解析的讲义',
        kind: MaterialSourceKind.pdf,
        parseStatus: MaterialParseStatus.pending,
      );
      await scope!.testing.materials.create(
        title: '解析失败的讲义',
        kind: MaterialSourceKind.pdf,
        parseStatus: MaterialParseStatus.failed,
      );
    });
    await settle(tester);
    await openLibrary(tester);
    await tester.tap(find.text(recordsTabMaterials).first);
    await settle(tester);
    await pumpUntil(tester, find.text('概率论第 12 讲'));

    expect(find.text('概率论第 12 讲'), findsOneWidget);
    expect(find.text('第 41 / 120 页'), findsOneWidget);
    expect(find.text('正在解析的讲义'), findsOneWidget);
    expect(find.textContaining('解析中（读取本地文件）'), findsOneWidget);
    expect(find.text('解析失败'), findsOneWidget);
    expect(find.textContaining('解析失败：'), findsOneWidget);

    // 标题栏加号打开导入菜单，粘贴原文仍是原来的导入对话框。
    await tester.tap(find.byKey(const ValueKey('records-add-entry')));
    await settle(tester);
    expect(find.text('粘贴原文'), findsOneWidget);
    await tester.tap(find.text('粘贴原文'));
    await settle(tester);
    expect(find.text('材料名称'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('全部事项按截止分五组，完成可撤销，新建与开始专注从面板进入', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final goal = await createGoal('高等数学');
      final overdue = await scope!.testing.tasks.createItem(
        title: '已过期事项',
        goalId: goal,
        dueAt: fixedNow.subtract(const Duration(days: 2)),
        estimatedMinutes: 40,
      );
      final soon = await scope!.testing.tasks.createItem(
        title: '明天到期事项',
        goalId: goal,
        dueAt: fixedNow.add(const Duration(days: 1)),
      );
      final later = await scope!.testing.tasks.createItem(
        title: '以后的事项',
        dueAt: fixedNow.add(const Duration(days: 10)),
      );
      final undated = await scope!.testing.tasks.createItem(title: '不设截止事项');
      final done = await scope!.testing.tasks.createItem(title: '刚完成的事项');
      await scope!.study.plan.setStatus(done, PlanItemStatus.done);
      final oldDone = await scope!.testing.tasks.createItem(title: '早些完成的事项');
      await scope!.study.plan.setStatus(oldDone, PlanItemStatus.done);
      await scope!.chat.learning.transactions.run((txn) async {
        await scope!.testing.tasks.setItemStatus(
          oldDone,
          PlanItemStatus.done,
          completedAt: fixedNow.subtract(const Duration(days: 9)),
          transaction: txn,
        );
      });
      return (
        goal: goal,
        overdue: overdue,
        soon: soon,
        later: later,
        undated: undated,
        done: done,
      );
    });
    await settle(tester);

    // 从今天页的“全部事项”入口进入。
    await pumpUntil(tester, find.byKey(const ValueKey('now-all-items')));
    await tester.tap(find.byKey(const ValueKey('now-all-items')));
    await settle(tester);
    expect(find.byType(AllItemsPage), findsOneWidget);
    expect(find.text('全部事项'), findsWidgets);
    expect(find.text('已过期'), findsOneWidget);
    expect(find.text('三天内'), findsOneWidget);
    expect(find.text('以后'), findsOneWidget);
    expect(find.text('不设截止'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('已过期事项'), findsOneWidget);
    expect(find.text('明天到期事项'), findsOneWidget);
    expect(find.text('以后的事项'), findsOneWidget);
    expect(find.text('不设截止事项'), findsOneWidget);
    expect(find.text('刚完成的事项'), findsOneWidget);
    expect(find.text('早些完成的事项'), findsNothing);
    expect(find.textContaining('预计 40 分钟'), findsOneWidget);
    // 已过期的日期用正文色加粗。
    final overdueDate = tester.widget<Text>(find.text('12月15日'));
    expect(overdueDate.style?.fontWeight, FontWeight.w600);
    expect(
      tester.getTopLeft(find.text('已过期事项')).dy,
      lessThan(tester.getTopLeft(find.text('明天到期事项')).dy),
    );

    // 点圆圈完成：“已完成事项”回执与撤销；事项移到已完成组。
    await tester.tap(find.byKey(ValueKey('plan-item-toggle-${seeded!.soon}')));
    await settle(tester);
    expect(find.text('已完成事项'), findsWidgets);
    expect(find.text('撤销'), findsOneWidget);
    await pumpUntil(tester, find.text('撤销'));
    await tester.tap(find.text('撤销').last);
    await settle(tester);
    final restored = await tester.runAsync(
      () => scope!.testing.tasks.byId(seeded.soon),
    );
    expect(restored!.status, PlanItemStatus.todo);
    await clearToasts(tester);

    // 点行打开面板：可以编辑事项，也可以开始专注。
    await tester.tap(find.text('明天到期事项'));
    await settle(tester);
    expect(find.text('开始专注'), findsOneWidget);
    await tester.tap(find.text('编辑事项'));
    await settle(tester);
    expect(find.text('修改学习事项'), findsOneWidget);
    await tester.enterText(editableFields().first, '改好的事项');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('改好的事项'));
    expect(find.text('改好的事项'), findsOneWidget);
    await clearToasts(tester);

    await tester.tap(find.text('改好的事项'));
    await settle(tester);
    await tester.tap(find.text('开始专注'));
    await settle(tester);
    expect(find.text('专注计时'), findsOneWidget);
    // 关闭专注面板，回到列表。
    await tester.binding.handlePopRoute();
    await settle(tester);
    await clearToasts(tester);

    // 右上角加号新建一项，落在“不设截止”。
    await tester.tap(find.byKey(const ValueKey('all-items-add-entry')));
    await settle(tester);
    expect(find.text('新建学习事项'), findsOneWidget);
    await tester.enterText(editableFields().first, '新加的事项');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('新加的事项'));
    expect(find.text('新加的事项'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('目标页展示分布、事项、材料与讨论；知识点筛选保留并用于抽查', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final goal = await createGoal('高等数学', targetDate: '2026-12-31');
      final first = await createQuestion('极限题', goalId: goal, tagNames: ['极限']);
      await schedule(
        first,
        mastery: QuestionMastery.vague,
        nextReviewAt: fixedNow.add(const Duration(days: 1)),
      );
      final second = await createQuestion(
        '积分题',
        goalId: goal,
        tagNames: ['积分'],
      );
      await schedule(
        second,
        mastery: QuestionMastery.mastered,
        nextReviewAt: null,
        intervalDays: 15,
      );
      await scope!.testing.tasks.createItem(
        title: '复习第三章',
        goalId: goal,
        dueAt: fixedNow.add(const Duration(days: 1)),
        estimatedMinutes: 30,
      );
      final material = await scope!.testing.materials.create(
        title: '高数讲义',
        goalId: goal,
        totalPages: 10,
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 1,
        content: '第一页',
      );
      await scope!.library.material.markRead(material, 3);
      final discussion = await scope!.chat.discussion.createConversation(
        title: '极限为什么重要',
        goalId: goal,
      );
      await scope!.testing.conversations.append(
        discussion,
        role: MessageRole.user,
        content: '极限是微积分的基础吗？',
      );
      final tags = await scope!.testing.tags.list(goalId: goal);
      return (
        goal: goal,
        first: first,
        second: second,
        material: material,
        tagId: tags.singleWhere((tag) => tag.name == '极限').id,
      );
    });
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('高等数学'));

    await tester.tap(find.byKey(ValueKey('records-goal-chip-${seeded!.goal}')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('records-goal-chip-${seeded.goal}')));
    await settle(tester);
    await pumpUntil(tester, find.byType(GoalPage));
    expect(find.byType(GoalPage), findsOneWidget);
    expect(find.text('高等数学'), findsOneWidget);
    expect(find.textContaining('进行中 · 12月31日截止，还有 14 天'), findsOneWidget);
    // 掌握度分布：未掌握 0、模糊 1、基本掌握 0、已掌握 1。
    expect(find.byType(ZhixinMasteryDistribution), findsOneWidget);
    expect(find.text('模糊'), findsOneWidget);
    expect(find.text('已掌握'), findsOneWidget);
    // 事项、材料与最近讨论。
    expect(find.text('事项'), findsOneWidget);
    expect(find.text('复习第三章'), findsOneWidget);
    expect(find.text('材料'), findsOneWidget);
    expect(find.text('1 份'), findsOneWidget);
    expect(find.text('第 3 / 10 页'), findsOneWidget);
    expect(find.text('最近讨论'), findsOneWidget);
    expect(find.text('极限为什么重要'), findsOneWidget);

    // 知识点筛选：选“极限”后保留在页面上，抽查题数随之收窄。
    await tester.tap(find.byKey(const ValueKey('goal-tag-filter')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('goal-tag-${seeded.tagId}')));
    await settle(tester);
    expect(find.text('当前知识点：极限'), findsOneWidget);
    expect(find.text('知识点：极限'), findsOneWidget);
    expect(find.text('抽查 1 道'), findsOneWidget);

    // 抽查：进入主动复习题页。
    await tester.tap(find.byKey(const ValueKey('goal-review-button')));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('极限题'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(GoalPage), findsOneWidget);
    expect(find.text('当前知识点：极限'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('目标页暂停、恢复与结束沿用 PlanActions；结束后回到学习库可用且目标未删除', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goal = await tester.runAsync(() async {
      final id = await createGoal('线代复习');
      await createQuestion('线代题', goalId: id);
      return id;
    });
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('线代复习'));

    await tester.tap(find.byKey(ValueKey('records-goal-chip-$goal')));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('records-goal-chip-$goal')));
    await settle(tester);
    await pumpUntil(tester, find.byType(GoalPage));
    expect(find.text('抽查 1 道'), findsOneWidget);

    // 暂停：成功后回到学习库，列表订阅把暂停的目标移出筛选条并回到全部。
    await tester.tap(find.byKey(const ValueKey('goal-more-entry')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('goal-menu-pause')));
    await settle(tester);
    expect(find.byType(GoalPage), findsNothing);
    expect(find.byType(RecordsPage), findsOneWidget);
    await pumpUntil(tester, find.text('线代题'));
    expect(find.byKey(ValueKey('records-goal-chip-$goal')), findsNothing);
    await clearToasts(tester);

    // 再打开目标页：状态写在标题下，按钮与新建不可用，提示怎么恢复。
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<void>(builder: (_) => GoalPage(goalId: goal!)));
    await settle(tester);
    await pumpUntil(tester, find.byType(GoalPage));
    await pumpUntil(tester, find.textContaining('已暂停 · '));
    expect(find.textContaining('已暂停 · '), findsOneWidget);
    expect(find.textContaining('目标已暂停，恢复后可以继续抽查与新建事项。'), findsOneWidget);
    expect(
      tester
          .widget<forui.FButton>(
            find.byKey(const ValueKey('goal-review-button')),
          )
          .onPress,
      isNull,
    );
    expect(find.byKey(const ValueKey('goal-add-item')), findsNothing);

    // 恢复：进行中，按钮回来。
    await tester.tap(find.byKey(const ValueKey('goal-more-entry')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('goal-menu-resume')));
    await settle(tester);
    await pumpUntil(tester, find.textContaining('进行中 · '));
    expect(find.textContaining('进行中 · '), findsOneWidget);
    expect(find.byKey(const ValueKey('goal-add-item')), findsOneWidget);

    // 结束：先确认；成功后回到学习库，目标保留但不再出现在筛选条。
    await tester.tap(find.byKey(const ValueKey('goal-more-entry')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('goal-menu-close')));
    await settle(tester);
    expect(find.textContaining('结束「线代复习」'), findsOneWidget);
    await tester.tap(find.text('结束').last);
    await settle(tester);
    expect(find.byType(GoalPage), findsNothing);
    await pumpUntil(tester, find.text('线代题'));
    expect(find.byKey(ValueKey('records-goal-chip-$goal')), findsNothing);
    expect(find.text('线代题'), findsOneWidget);
    final goals = await tester.runAsync(() => scope!.testing.tasks.goals());
    expect(goals!.single.status, LearningGoalStatus.done);
    expect(goals.single.deleted, isFalse);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('目标下没有题目时抽查给出提示，不打开题目页', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goal = await tester.runAsync(() => createGoal('空目标'));
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('空目标'));
    await tester.longPress(find.byKey(ValueKey('records-goal-chip-$goal')));
    await settle(tester);
    await pumpUntil(tester, find.byType(GoalPage));
    expect(find.text('开始抽查'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('goal-review-button')));
    await settle(tester);
    await pumpUntil(tester, find.text('这个目标下还没有可抽查的题目。'));
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
