import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_segmented.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/records_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库（讨论 / 材料 / 题目）的界面用例：页签顺序与默认页、标签筛选条、
/// 题目行内筛选与材料页签。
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

  /// 轮询到目标控件消失；用于撤销或删除之后等订阅重读。
  Future<void> pumpUntilGone(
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
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面消失超时：$finder');
  }

  Future<void> openLibrary(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
  }

  Future<String> createGoal(String title, {String? targetDate}) =>
      scope!.testing.tasks.createGoal(title: title, targetDate: targetDate);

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
  }) async {
    await scope!.chat.learning.questions.applySchedule(
      questionId,
      MasteryTransition(
        mastery: mastery,
        intervalDays: intervalDays,
        nextReviewAt: nextReviewAt,
      ),
    );
  }

  Future<void> selectTab(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable());
    await settle(tester);
  }

  final fixedNow = DateTime(2026, 12, 17, 10);

  testWidgets('查找沿用学习库常用标签，清除后保留关键词，不影响学习库和全局查找', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goal = await tester.runAsync(() async {
      final math = await createGoal('高等数学');
      final algebra = await createGoal('线性代数');
      await createQuestion('例题求极限', goalId: math);
      await createQuestion('例题求秩', goalId: algebra);
      return math;
    });
    await openLibrary(tester);
    await selectTab(tester, recordsTabQuestions);
    final chip = find.byKey(ValueKey('records-goal-chip-$goal'));
    await pumpUntil(tester, chip);
    await tester.tap(chip);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('records-search-entry')));
    await settle(tester);
    expect(find.text('标签：高等数学'), findsOneWidget);
    final field = find.descendant(
      of: find.byKey(const ValueKey('questions-search-field')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '例题');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(tester, find.text('例题求极限'));
    expect(find.text('例题求秩'), findsNothing);

    final clear = find.byKey(const ValueKey('search-filter-clear'));
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await pumpUntil(tester, find.text('例题求秩'));
    expect(find.text('例题求极限'), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, '例题');
    expect(clear, findsNothing);

    await tester.tap(find.byKey(const ValueKey('search-cancel')));
    await settle(tester);
    expect(find.text('例题求极限'), findsOneWidget);
    expect(find.text('例题求秩'), findsNothing);
    await tester.tap(find.text(tabDialogue).last);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    expect(find.byKey(const ValueKey('all-search-field')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('all-search-clear-records')),
      findsNothing,
    );
  });

  testWidgets('学习库默认讨论页签，页签顺序为讨论、材料、题目，切换保留标签筛选与滚动位置', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final goalA = await createGoal('高等数学', targetDate: '2026-12-31');
      final goalB = await createGoal('线性代数');
      final questionA = await createQuestion(
        '求极限',
        goalId: goalA,
        tagNames: ['极限'],
      );
      await createQuestion('矩阵的秩', goalId: goalB);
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
      for (var page = 2; page <= 5; page++) {
        await scope!.library.material.addPage(
          materialId: materialA,
          pageNo: page,
          content: '第 $page 页',
        );
      }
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
      // 够列表滚动出首屏的题目，用来核对切换页签之后滚动位置还在。
      for (var index = 0; index < 24; index++) {
        await createQuestion(
          '补充的题目 ${index + 1}',
          goalId: goalA,
          tagNames: ['极限'],
        );
      }
      return (goalA: goalA, goalB: goalB, questionA: questionA);
    });
    await settle(tester);

    await openLibrary(tester);
    // 标题是“学习库”，右侧只有查找与新增。
    expect(find.text(tabLearning), findsWidgets);
    expect(find.byKey(const ValueKey('records-search-entry')), findsOneWidget);
    expect(find.byKey(const ValueKey('records-add-entry')), findsOneWidget);
    // 页签顺序就是“讨论 | 材料 | 题目”，默认落在讨论。
    final segmented = tester.widget<ZhixinSegmented<RecordsTab>>(
      find.byType(ZhixinSegmented<RecordsTab>),
    );
    expect(
      [for (final segment in segmented.segments) segment.value],
      [RecordsTab.discussions, RecordsTab.materials, RecordsTab.questions],
    );
    expect(
      [for (final segment in segmented.segments) segment.label],
      [recordsTabDiscussions, recordsTabMaterials, recordsTabQuestions],
    );
    expect(segmented.selected, RecordsTab.discussions);
    // 标签筛选条：全部标签、进行中的标签与新建标签。
    expect(find.byKey(const ValueKey('records-goal-chip-all')), findsOneWidget);
    expect(find.text('全部标签'), findsOneWidget);
    expect(find.text('新建标签'), findsOneWidget);
    expect(
      find.byKey(ValueKey('records-goal-chip-${seeded!.goalA}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('records-goal-chip-${seeded.goalB}')),
      findsOneWidget,
    );
    // 默认讨论页签：只显示讨论，材料与题目不在当前栏。
    await pumpUntil(tester, find.text('极限的直观理解'));
    expect(find.text('极限的直观理解'), findsOneWidget);
    expect(find.text('矩阵秩的讨论'), findsOneWidget);
    expect(find.text('高数讲义'), findsNothing);
    expect(find.text('求极限'), findsNothing);
    await preview(tester, 'library-discussions');
    // 选中的标签胶囊与全应用选中态一致：主色浅底配主色文字。
    ShapeDecoration chipDecoration(String key) =>
        tester
                .widget<AnimatedContainer>(
                  find.descendant(
                    of: find.byKey(ValueKey(key)),
                    matching: find.byType(AnimatedContainer),
                  ),
                )
                .decoration!
            as ShapeDecoration;
    final colors = tester
        .element(find.byKey(const ValueKey('records-goal-chip-all')))
        .zhixin
        .colors;
    expect(chipDecoration('records-goal-chip-all').color, colors.primarySoft);
    expect(
      chipDecoration('records-goal-chip-${seeded.goalB}').color,
      colors.surfaceContainerHigh,
    );

    // 选第一门标签：三个页签同时按这门标签收窄。
    await tester.tap(find.byKey(ValueKey('records-goal-chip-${seeded.goalA}')));
    await settle(tester);
    await pumpUntil(tester, find.text('极限的直观理解'));
    expect(find.text('极限的直观理解'), findsOneWidget);
    expect(find.text('矩阵秩的讨论'), findsNothing);

    await selectTab(tester, recordsTabMaterials);
    await pumpUntil(tester, find.text('高数讲义'));
    expect(find.text('高数讲义'), findsOneWidget);
    expect(find.text('线代讲义'), findsNothing);
    expect(find.textContaining('第 2 / 5 页'), findsOneWidget);
    expect(find.text('纯文本 · 高等数学'), findsOneWidget);
    await preview(tester, 'library-materials');

    await selectTab(tester, recordsTabQuestions);
    // 25 道题超出首屏，滚到最早的一道再核对辅助行；滚动位置留到下一步验证。
    final questionsList = find.byKey(const ValueKey('records-questions-list'));
    await tester.scrollUntilVisible(
      find.text('求极限'),
      240,
      scrollable: find
          .descendant(of: questionsList, matching: find.byType(Scrollable))
          .first,
    );
    await settle(tester);
    expect(find.text('求极限'), findsOneWidget);
    expect(find.text('矩阵的秩'), findsNothing);
    expect(find.text('作答已保存'), findsNothing);
    expect(find.text('高等数学、极限'), findsWidgets);
    expect(find.text('尚未安排复习'), findsNothing);
    expect(find.byType(ZhixinMasteryTicks), findsNothing);

    // 切到材料再切回来，滚动位置仍在。
    final offset = tester.widget<ListView>(questionsList).controller!.offset;
    expect(offset, greaterThan(0));
    await selectTab(tester, recordsTabMaterials);
    await selectTab(tester, recordsTabQuestions);
    expect(
      tester.widget<ListView>(questionsList).controller!.offset,
      closeTo(offset, 1),
    );

    // 再点已选中的标签：打开标签操作面板，不再有主动抽查入口。
    await tester.tap(find.byKey(ValueKey('records-goal-chip-${seeded.goalA}')));
    await settle(tester);
    expect(find.text('修改标签'), findsOneWidget);
    expect(find.text('删除标签'), findsOneWidget);
    expect(find.text('主动抽查'), findsNothing);
    expect(find.textContaining('截止 2026-12-31'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);

    // 长按未选中的标签同样打开面板，且不改变当前筛选。
    await tester.longPress(
      find.byKey(ValueKey('records-goal-chip-${seeded.goalB}')),
    );
    await settle(tester);
    expect(find.text('修改标签'), findsOneWidget);
    expect(find.text('删除标签'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('求极限'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('新建标签后标签条刷新并选中新标签，标签筛选空态给出清除出口', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() => createQuestion('已有的一道题'));
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('新建标签'));

    await tester.tap(find.byKey(const ValueKey('records-goal-chip-add')));
    await settle(tester);
    expect(find.text('新建标签'), findsWidgets);
    await tester.enterText(editableFields().first, '线代复习');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('线代复习'));

    // 新标签出现在筛选条并被选中；默认讨论页签里这门标签还没有讨论。
    final chip = find.byKey(
      ValueKey(
        'records-goal-chip-${(await tester.runAsync(() => scope!.testing.tasks.goals()))!.single.id}',
      ),
    );
    expect(chip, findsOneWidget);
    expect(find.text('这个标签下还没有讨论'), findsOneWidget);

    // 题目页签同样按标签筛空，清除筛选回到全部标签。
    await selectTab(tester, recordsTabQuestions);
    expect(find.text('没有符合筛选的题目'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await settle(tester);
    await pumpUntil(tester, find.text('已有的一道题'));
    expect(find.text('已有的一道题'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('标签面板可以改名与删除，删除标签不清空下属讨论、题目与材料', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final goal = await createGoal('高等数学', targetDate: '2026-12-31');
      await createQuestion('极限题', goalId: goal, tagNames: ['极限']);
      await scope!.testing.materials.create(
        title: '高数讲义',
        kind: MaterialSourceKind.text,
        goalId: goal,
        totalPages: 5,
      );
      final discussion = await scope!.chat.discussion.createConversation(
        title: '极限为什么重要',
        goalId: goal,
      );
      await scope!.testing.conversations.append(
        discussion,
        role: MessageRole.user,
        content: '极限是微积分的基础吗？',
      );
      return (goal: goal);
    });
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('极限为什么重要'));

    // 改名：面板入口与对话框都按标签称呼。
    await tester.longPress(
      find.byKey(ValueKey('records-goal-chip-${seeded!.goal}')),
    );
    await settle(tester);
    await tester.tap(find.text('修改标签'));
    await settle(tester);
    expect(find.text('修改标签'), findsWidgets);
    await tester.enterText(editableFields().first, '高数复习');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('高数复习'));

    // 删除：确认句写明不清空下属内容，标签消失但内容都在。
    await tester.longPress(
      find.byKey(ValueKey('records-goal-chip-${seeded.goal}')),
    );
    await settle(tester);
    await tester.tap(find.text('删除标签'));
    await settle(tester);
    expect(find.text('关联的讨论、题目与材料会保留，仅移除此标签。'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await settle(tester);
    await pumpUntilGone(tester, find.text('高数复习'));

    await selectTab(tester, recordsTabMaterials);
    await pumpUntil(tester, find.text('高数讲义'));
    expect(find.text('高数讲义'), findsOneWidget);
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('极限题'));
    expect(find.text('极限题'), findsOneWidget);
    await selectTab(tester, recordsTabDiscussions);
    await pumpUntil(tester, find.text('极限为什么重要'));
    expect(find.text('极限为什么重要'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('非常用标签可从管理页查看统计并设为常用', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final id = (await tester.runAsync(() async {
      await createQuestion('多重积分', tagNames: ['积分', '数学']);
      return (await scope!.study.plan.allTags())
          .firstWhere((t) => t.title == '积分')
          .id;
    }))!;
    await openLibrary(tester);
    final chip = find.byKey(ValueKey('records-goal-chip-$id'));
    expect(chip, findsNothing);
    final manage = find.byKey(const ValueKey('records-manage-tags'));
    await tester.ensureVisible(manage);
    await settle(tester);
    await tester.tap(manage);
    await settle(tester);
    expect(find.textContaining('未评价 1'), findsNWidgets(2));
    expect(find.textContaining('未掌握'), findsNothing);
    await tester.tap(find.text('积分').last);
    await settle(tester);
    await tester.tap(find.text('设为常用'));
    await settle(tester);
    await pumpUntil(tester, chip);
    expect(chip, findsOneWidget);
    await clearToasts(tester);
  });

  testWidgets('窄屏大字下标签的截止日期与四档掌握度题数全部显示', (tester) async {
    await openApp(tester, size: const Size(320, 1000), clock: () => fixedNow);
    await tester.runAsync(() async {
      final id = await createGoal('高数', targetDate: '2026-12-31');
      await createQuestion('多重积分', goalId: id);
      for (final level in QuestionMastery.rated) {
        final questionId = await createQuestion(
          '练习 ${level.label}',
          goalId: id,
        );
        await schedule(questionId, mastery: level);
      }
    });
    await openLibrary(tester);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await settle(tester);
    final manage = find.byKey(const ValueKey('records-manage-tags'));
    await tester.ensureVisible(manage);
    await settle(tester);
    await tester.tap(manage);
    final stats = find.textContaining('已掌握 1');
    await pumpUntil(tester, stats);
    await settle(tester);
    final paragraph = tester.renderObject<RenderParagraph>(stats);
    expect(paragraph.text.toPlainText(), contains('截止 2026-12-31'));
    expect(paragraph.text.toPlainText(), contains('未评价 1'));
    expect(paragraph.text.toPlainText(), contains('未掌握 1'));
    expect(paragraph.text.toPlainText(), contains('模糊 1'));
    expect(paragraph.text.toPlainText(), contains('基本掌握 1'));
    expect(paragraph.didExceedMaxLines, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('题库滚动到底后可继续读取第 31 道题', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() async {
      for (var i = 0; i < 31; i++) {
        await scope!.testing.questions.create(stem: '题库分页第$i题');
      }
    });
    await openLibrary(tester);
    await selectTab(tester, recordsTabQuestions);
    final scrollable = find
        .descendant(
          of: find.byKey(const ValueKey('records-questions-list')),
          matching: find.byType(Scrollable),
        )
        .first;
    final more = find.text('读取更多题目');
    await tester.scrollUntilVisible(more, 350, scrollable: scrollable);
    await settle(tester);
    await tester.tap(more);
    await settle(tester);
    await pumpUntilGone(tester, more);
    await tester.drag(
      find.byKey(const ValueKey('records-questions-list')),
      const Offset(0, -400),
    );
    await settle(tester);
    expect(find.text('题库分页第0题'), findsOneWidget);
  });

  testWidgets('题目行内筛选只作用于题目：掌握度、标签与到期', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() async {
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
      final draft = await scope!.chat.learning.openAttempt(later);
      await scope!.chat.learning.saveDraft(
        attemptId: draft.id,
        draftText: '未完成的答案',
      );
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
    });
    await settle(tester);
    await openLibrary(tester);
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.text('已到期的一道'));
    expect(find.text('已到期的一道'), findsOneWidget);
    expect(find.text('今天到期的一道'), findsOneWidget);
    expect(find.text('以后才复习的一道'), findsOneWidget);
    expect(find.text('已经掌握的一道'), findsOneWidget);
    // 标签按对象上的标签列表写进辅助行与筛选面板，常用标签排在前面。
    expect(find.text('作答已保存'), findsOneWidget);
    expect(find.text('极限'), findsNWidgets(2));
    expect(find.text('积分'), findsOneWidget);
    expect(find.text('已逾期'), findsNothing);
    expect(find.text('建议12月16日复习'), findsOneWidget);
    expect(find.text('建议今天复习'), findsOneWidget);
    await preview(tester, 'library-questions');
    expect(find.text('已掌握'), findsOneWidget);

    // 标签：只留“积分”的那一道；筛选入口与面板都写“标签”。
    await tester.tap(find.byKey(const ValueKey('records-filter-tag')));
    await settle(tester);
    expect(find.text('标签'), findsWidgets);
    expect(
      find.byKey(const ValueKey('records-filter-tag-all')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('records-filter-tag-积分')));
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

    // 未安排复习只保留下次复习日期为空的题，不限日期则恢复全部。
    await tester.tap(find.byKey(const ValueKey('records-filter-due')));
    await settle(tester);
    await tester.tap(find.text('未安排复习'));
    await settle(tester);
    await pumpUntil(tester, find.text('已经掌握的一道'));
    expect(find.text('今天到期的一道'), findsNothing);
    expect(find.text('已到期的一道'), findsNothing);

    // 到期筛选不影响讨论：切回题目后仍可撤掉原来的日期条件。
    await selectTab(tester, recordsTabDiscussions);
    expect(find.byType(RecordsPage), findsOneWidget);
    await selectTab(tester, recordsTabQuestions);
    expect(find.text('未安排复习'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('records-filter-due')));
    await settle(tester);
    await tester.tap(find.text('不限日期'));
    await settle(tester);
    await pumpUntil(tester, find.text('以后才复习的一道'));
    expect(find.text('已到期的一道'), findsOneWidget);
    expect(find.text('已经掌握的一道'), findsOneWidget);

    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('材料页签显示进度与还没有原文的材料，新建入口含笔记与导入', (tester) async {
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
      await scope!.library.material.addPage(
        materialId: ready,
        pageNo: 120,
        content: '第 120 页',
      );
      await scope!.library.material.markRead(ready, 41);
      await scope!.testing.materials.create(
        title: '待整理讲义',
        kind: MaterialSourceKind.pdf,
      );
      await scope!.testing.materials.create(
        title: '空白讲义',
        kind: MaterialSourceKind.pdf,
      );
    });
    await settle(tester);
    await openLibrary(tester);
    await selectTab(tester, recordsTabMaterials);
    await pumpUntil(tester, find.text('概率论第 12 讲'));

    expect(find.text('概率论第 12 讲'), findsOneWidget);
    expect(find.text('第 41 / 120 页'), findsOneWidget);
    expect(find.text('待整理讲义'), findsOneWidget);
    expect(find.text('空白讲义'), findsOneWidget);
    // 43 起解析状态不再落列，没有页的材料只写“还没有原文”。
    expect(find.textContaining('还没有原文'), findsNWidgets(2));

    // 标题栏加号打开“材料与笔记”菜单：图片、文字与文件入口都在。
    await tester.tap(find.byKey(const ValueKey('records-add-entry')));
    await settle(tester);
    expect(find.text('导入图片'), findsOneWidget);
    expect(find.text('粘贴原文'), findsOneWidget);
    await tester.tap(find.text('粘贴原文'));
    await settle(tester);
    expect(find.text('材料名称'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('讨论页签右上角新增切回对话页提问，不进入独立空讨论页', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await openLibrary(tester);
    final add = find.byKey(const ValueKey('records-add-entry'));
    expect(add, findsOneWidget);
    await tester.tap(add);
    await settle(tester);

    expect(find.byType(DiscussionPage), findsNothing);
    expect(find.byType(NowPage), findsOneWidget);
    expect(find.byKey(const ValueKey('now-composer-input')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
