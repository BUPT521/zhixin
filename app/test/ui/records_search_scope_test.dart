import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/design/zhixin_chip.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/embedding_config.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/embedding_settings_page.dart';
import 'package:zhixin/ui/features/records_search_panel.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/search_page_frame.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 记录类查找的范围筛选与分页：题目、材料、讨论三个范围共用“本机全部记录 /
/// 一门标签 / 一份材料”的查找范围筛选；切换范围或在“全部”里看分组都不改检索
/// 口径。防抖、焦点、清空按钮与分页继续覆盖。
void main() {
  registerWorkspaceTests();

  /// 轮询到目标控件出现；查找与列表读取都在后台完成，不能依赖
  /// pumpAndSettle 收尾。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 320,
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

  /// 轮询到目标控件消失；范围变化时先清除旧结果，新结果到达要单独核对。
  Future<void> pumpUntilGone(
    WidgetTester tester,
    Finder finder, {
    int rounds = 320,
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
    fail('等待界面移除超时：$finder');
  }

  /// 直接推入查找页；各入口的默认范围由入口自己给出，这里只验证查找页本身。
  Future<void> openSearch(
    WidgetTester tester,
    SearchRange range, {
    Future<void> Function(String)? onOpenLearning,
    Future<void> Function(String)? onOpenDiscussion,
  }) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => SearchPage(
          initialRange: range,
          onOpenLearning: onOpenLearning ?? (_) async {},
          onOpenDiscussion: onOpenDiscussion ?? (_) async {},
          onOpenFreshAttempt: (_) async {},
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settleFrames(tester, scope);
  }

  /// 当前范围搜索框里的可编辑区。
  Finder fieldIn(SearchRange range) => find.descendant(
    of: find.byKey(
      ValueKey(switch (range) {
        SearchRange.questions => 'questions-search-field',
        SearchRange.materials => 'materials-search-field',
        SearchRange.discussions => 'discussions-search-field',
        SearchRange.memory => 'memory-search-field',
        SearchRange.all => 'all-search-field',
      }),
    ),
    matching: find.byType(EditableText),
  );

  Future<void> searchKeyword(
    WidgetTester tester,
    SearchRange range,
    String text,
  ) async {
    await tester.enterText(fieldIn(range), text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
  }

  /// 选完筛选面板里的选项之后等它收完：退场中的面板仍会挡住下面的范围胶囊。
  Future<void> waitSheetClosed(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('左滑命中只修改当前题目的标签，不改关联讨论，撤销后查找结果刷新', (tester) async {
    await openApp(tester, size: const Size(390, 1100));
    final ids = (await tester.runAsync(() async {
      final tag = await scope!.testing.tasks.createGoal(title: '课后复习');
      final conversation = await scope!.chat.discussion.createConversation(
        title: '函数讨论',
      );
      final question = await scope!.chat.learning.capture(
        stem: '求函数在原点的极限',
        conversationId: conversation,
      );
      return (tag: tag, conversation: conversation, question: question);
    }))!;
    await openSearch(tester, SearchRange.questions);
    await searchKeyword(tester, SearchRange.questions, '原点');
    await pumpUntil(tester, find.text('求函数在原点的极限'));
    final row = find.byType(ZhixinInteractiveRow);
    await tester.tap(
      find.descendant(of: row, matching: find.byType(ZhixinRowMenuButton)),
    );
    await tester.pumpAndSettle();
    expect(find.text('改标签'), findsOneWidget);
    expect(find.text('清空记录'), findsNothing);
    expect(find.text('重做'), findsNothing);
    await preview(tester, 'search-actions');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.drag(row, const Offset(-160, 0));
    await pumpUntil(tester, find.text('这道题的标签'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('tag-picker-option-${ids.tag}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    final tagInRow = find.descendant(of: row, matching: find.text('课后复习'));
    await pumpUntil(tester, tagInRow);
    final conversation = await tester.runAsync(
      () => scope!.chat.discussion.byId(ids.conversation),
    );
    expect(conversation!.tags, isEmpty);
    await tester.tap(find.text('撤销').hitTestable());
    await pumpUntilGone(tester, tagInRow);
    final question = await tester.runAsync(
      () => scope!.chat.learning.questions.byId(ids.question),
    );
    expect(question!.tags, isEmpty);
    await clearToasts(tester);
  });

  testWidgets('按名称缩小范围时不改原话，取消保留光标，下次打开能选刚加入的讲义', (tester) async {
    await openApp(tester, size: const Size(360, 730));
    await tester.runAsync(() async {
      for (var i = 0; i < 10; i++) {
        await scope!.testing.materials.create(title: '习题集 $i');
      }
      final book = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: book,
        pageNo: 1,
        content: '条件概率要先确定样本空间。',
      );
    });
    await openSearch(tester, SearchRange.materials);
    await searchKeyword(tester, SearchRange.materials, '条件概率');
    await pumpUntil(tester, find.text('概率论讲义 · 第 1 页'));
    final outer = tester
        .widget<EditableText>(fieldIn(SearchRange.materials))
        .controller;
    outer.selection = const TextSelection.collapsed(offset: 2);
    final original = outer.value;
    final filter = find.byKey(const ValueKey('records-search-filter-entry'));
    final keyword = find.descendant(
      of: find.byKey(const ValueKey('records-search-filter-query')),
      matching: find.byType(EditableText),
    );
    Future<void> narrow() async {
      await tester.tap(filter);
      await pumpUntil(tester, keyword);
      await tester.pumpAndSettle();
      await tester.enterText(keyword, '讲义');
      await tester.pumpAndSettle();
    }

    await narrow();
    expect(find.text('概率论讲义'), findsOneWidget);
    expect(find.text('习题集 0'), findsNothing);
    await tester.binding.handlePopRoute();
    await waitSheetClosed(tester);
    expect(outer.value, original);
    expect(find.text('概率论讲义 · 第 1 页'), findsOneWidget);

    await tester.runAsync(() async {
      final book = await scope!.testing.materials.create(title: '补充讲义');
      await scope!.testing.materials.addPage(
        materialId: book,
        pageNo: 1,
        content: '条件概率的例题。',
      );
    });
    await narrow();
    await tester.tap(find.text('补充讲义'));
    await waitSheetClosed(tester);
    await pumpUntil(tester, find.text('补充讲义 · 第 1 页'));
    expect(find.text('材料：补充讲义'), findsOneWidget);
    expect(find.text('概率论讲义 · 第 1 页'), findsNothing);
    expect(outer.value, original);
  });

  testWidgets('范围筛选把题目与材料限定在选定的标签或材料里', (tester) async {
    await openApp(tester, size: const Size(390, 1400));

    // 两门标签各一道题、一条讨论与一份材料，同一个词在各处都能命中。
    await tester.runAsync(() async {
      final goalA = await scope!.testing.tasks.createGoal(title: '概率论期末');
      final goalB = await scope!.testing.tasks.createGoal(title: '线性代数作业');
      await scope!.testing.questions.create(
        stem: '条件概率的方法是什么',
        goalId: goalA,
        mastery: QuestionMastery.basic,
        nextReviewAt: DateTime.now().add(const Duration(days: 2)),
      );
      await scope!.testing.questions.create(
        stem: '矩阵的秩的方法是什么',
        goalId: goalB,
        mastery: QuestionMastery.vague,
      );
      final discussionA = await scope!.testing.conversations.create(
        title: '条件概率讨论',
        goalId: goalA,
      );
      await scope!.testing.conversations.append(
        discussionA,
        role: MessageRole.user,
        content: '条件概率这一章的方法有哪些',
      );
      final discussionB = await scope!.testing.conversations.create(
        title: '矩阵的秩',
        goalId: goalB,
      );
      await scope!.testing.conversations.append(
        discussionB,
        role: MessageRole.user,
        content: '矩阵的秩的方法是什么',
      );
      final materialA = await scope!.testing.materials.create(
        title: '概率论讲义',
        goalId: goalA,
      );
      await scope!.testing.materials.addPage(
        materialId: materialA,
        pageNo: 1,
        content: '条件概率的方法：先写出样本空间与事件。',
      );
      final materialB = await scope!.testing.materials.create(
        title: '线性代数讲义',
        goalId: goalB,
      );
      await scope!.testing.materials.addPage(
        materialId: materialB,
        pageNo: 2,
        content: '矩阵秩的方法：化为行阶梯形再数非零行。',
      );
    });

    await openSearch(tester, SearchRange.questions);
    await searchKeyword(tester, SearchRange.questions, '方法');
    await pumpUntil(tester, find.text('条件概率的方法是什么'));
    await pumpUntil(tester, find.text('矩阵的秩的方法是什么'));

    bool filterActive() => tester
        .widget<ZhixinChip>(
          find.byKey(const ValueKey('records-search-filter-entry')),
        )
        .selected;

    // 面板按当前的标签与材料生成，默认落在本机全部记录。
    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);
    expect(find.text('本机全部记录'), findsOneWidget);
    expect(find.text('概率论期末'), findsWidgets);
    expect(find.text('线性代数作业'), findsWidgets);
    expect(find.text('概率论讲义'), findsOneWidget);
    expect(find.text('线性代数讲义'), findsOneWidget);

    // 返回先收起面板，保留当前页面与查询。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('本机全部记录'), findsNothing);
    expect(find.text('条件概率的方法是什么'), findsOneWidget);
    expect(find.text('矩阵的秩的方法是什么'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);

    // 选标签之后面板收起，条件写在筛选胶囊上，结果只留下这门标签的题目。
    await tester.tap(find.text('线性代数作业').last);
    await waitSheetClosed(tester);
    await pumpUntil(tester, find.text('标签：线性代数作业'));
    expect(filterActive(), isTrue);
    await pumpUntil(tester, find.text('矩阵的秩的方法是什么'));
    expect(find.text('条件概率的方法是什么'), findsNothing);
    expect(find.text('矩阵的秩的方法是什么'), findsOneWidget);
    // 题目行带掌握度四格与文字。
    expect(find.text('模糊'), findsOneWidget);

    // 回到本机全部记录：胶囊回到未选中，两道题重新出现。
    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);
    await tester.tap(find.text('本机全部记录'));
    // 等面板收起再切范围：面板还在退场时会挡住范围胶囊。
    await waitSheetClosed(tester);
    await pumpUntilGone(
      tester,
      find.byKey(const ValueKey('search-filter-clear')),
    );
    expect(filterActive(), isFalse);
    await pumpUntil(tester, find.text('条件概率的方法是什么'));

    // 切到材料范围：关键词保留，查找范围重新从本机全部记录开始。
    await tester.tap(find.byKey(const ValueKey('search-range-materials')));
    await tester.pump();
    await pumpUntil(tester, find.text('概率论讲义 · 第 1 页'));
    expect(
      tester
          .widget<EditableText>(fieldIn(SearchRange.materials))
          .controller
          .text,
      '方法',
    );
    await pumpUntil(tester, find.text('线性代数讲义 · 第 2 页'));

    // 材料范围里按标签与材料筛选，结果只留下对应的一份材料页。
    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);
    await tester.tap(find.text('线性代数作业').last);
    await waitSheetClosed(tester);
    await pumpUntil(tester, find.text('标签：线性代数作业'));
    expect(filterActive(), isTrue);
    await pumpUntil(tester, find.text('线性代数讲义 · 第 2 页'));
    expect(find.text('概率论讲义 · 第 1 页'), findsNothing);
    expect(find.text('线性代数讲义 · 第 2 页'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);
    await tester.tap(find.text('概率论讲义').last);
    await waitSheetClosed(tester);
    await pumpUntil(tester, find.text('材料：概率论讲义'));
    await pumpUntil(tester, find.text('概率论讲义 · 第 1 页'));
    expect(find.text('线性代数讲义 · 第 2 页'), findsNothing);
    expect(find.text('概率论讲义 · 第 1 页'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);
    await tester.tap(find.text('本机全部记录'));
    await waitSheetClosed(tester);
    await pumpUntilGone(
      tester,
      find.byKey(const ValueKey('search-filter-clear')),
    );
    expect(filterActive(), isFalse);
    await pumpUntil(tester, find.text('线性代数讲义 · 第 2 页'));
    expect(find.text('概率论讲义 · 第 1 页'), findsOneWidget);

    await tester.drag(find.text('概率论讲义 · 第 1 页'), const Offset(-160, 0));
    await pumpUntil(tester, find.text('这份材料的标签'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    // 从材料命中带入下一次回答：长按菜单里的动作仍可用，清除后通知条消失。
    await tester.longPress(find.text('概率论讲义 · 第 1 页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入本次回答'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '清除'));
    await tester.pumpAndSettle();
    expect(find.textContaining('已加入'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录查找范围在分组与范围切换间保留，并作用于对应分组', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final goals = await tester.runAsync(() async {
      final goalA = await scope!.testing.tasks.createGoal(title: '甲目标');
      final goalB = await scope!.testing.tasks.createGoal(title: '乙目标');
      await scope!.testing.questions.create(stem: '甲目标的题', goalId: goalA);
      await scope!.testing.questions.create(stem: '乙目标的题', goalId: goalB);
      final materialA = await scope!.testing.materials.create(
        title: '甲材料',
        goalId: goalA,
      );
      await scope!.testing.materials.addPage(
        materialId: materialA,
        pageNo: 1,
        content: '题在甲材料里。',
      );
      final materialB = await scope!.testing.materials.create(
        title: '乙材料',
        goalId: goalB,
      );
      await scope!.testing.materials.addPage(
        materialId: materialB,
        pageNo: 1,
        content: '题在乙材料里。',
      );
      final discussions = scope!.testing.conversations;
      final a = await discussions.create(goalId: goalA);
      final b = await discussions.create(goalId: goalB);
      await discussions.append(a, role: MessageRole.user, content: '甲题要先列方程吗？');
      await discussions.append(
        b,
        role: MessageRole.assistant,
        content: '乙题的第一步是画图。',
      );
      return (goalA: goalA, goalB: goalB);
    });

    Future<void> tapRange(SearchRange range) async {
      final chip = find.byKey(ValueKey('search-range-${range.name}'));
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pump();
    }

    Future<void> chooseScope(Key option) async {
      await tester.tap(
        find.byKey(const ValueKey('records-search-filter-entry')),
      );
      await pumpUntil(tester, find.byKey(option));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(option));
      await waitSheetClosed(tester);
    }

    await openSearch(tester, SearchRange.questions);
    await searchKeyword(tester, SearchRange.questions, '题');
    await pumpUntil(tester, find.text('甲目标的题'));
    await pumpUntil(tester, find.text('乙目标的题'));

    // 从题目页选定标签，回到“全部”后，讨论、材料和题目都沿用这个范围。
    await chooseScope(ValueKey('records-search-filter-goal-${goals!.goalA}'));
    await pumpUntil(tester, find.text('标签：甲目标'));
    await pumpUntilGone(tester, find.text('乙目标的题'));
    await tapRange(SearchRange.all);
    await pumpUntil(tester, find.text('题目 · 1'));
    await pumpUntil(tester, find.text('材料 · 1'));
    await pumpUntil(tester, find.text('讨论 · 1'));
    expect(find.text('甲题要先列方程吗？'), findsOneWidget);
    expect(find.text('乙题的第一步是画图。'), findsNothing);
    expect(find.text('标签：甲目标'), findsOneWidget);
    expect(find.text('甲目标的题'), findsOneWidget);
    expect(find.text('乙目标的题'), findsNothing);
    expect(find.textContaining('题在甲材料里'), findsOneWidget);
    expect(find.textContaining('题在乙材料里'), findsNothing);

    await tapRange(SearchRange.discussions);
    await pumpUntil(tester, find.text('甲题要先列方程吗？'));
    expect(find.textContaining('你 · '), findsOneWidget);
    expect(find.text('乙题的第一步是画图。'), findsNothing);
    expect(find.text('标签：甲目标'), findsOneWidget);

    // 再切到材料范围：关键词与标签筛选都还在，不是从头查本机全部记录。
    await tapRange(SearchRange.materials);
    await pumpUntil(tester, find.text('标签：甲目标'));
    await pumpUntil(tester, find.textContaining('题在甲材料里'));
    expect(find.textContaining('题在乙材料里'), findsNothing);
    expect(
      tester
          .widget<EditableText>(fieldIn(SearchRange.materials))
          .controller
          .text,
      '题',
    );

    // 清除查找范围后回到本机全部记录；切回题目范围时条件保持为全部。
    await chooseScope(const ValueKey('records-search-filter-scope-all'));
    await pumpUntilGone(
      tester,
      find.byKey(const ValueKey('search-filter-clear')),
    );
    await pumpUntil(tester, find.textContaining('题在乙材料里'));
    await tapRange(SearchRange.questions);
    await pumpUntil(tester, find.text('甲目标的题'));
    await pumpUntil(tester, find.text('乙目标的题'));
    expect(find.byKey(const ValueKey('search-filter-clear')), findsNothing);

    // 在“全部”中只移除标签，记录三组同步重查，记忆条件与关键词保留。
    await chooseScope(ValueKey('records-search-filter-goal-${goals.goalA}'));
    await tapRange(SearchRange.memory);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('memory-search-filter-entry')),
    );
    await tester.tap(find.byKey(const ValueKey('memory-search-filter-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('memory-filter-pinned-only')));
    await settle(tester);
    await tapRange(SearchRange.all);
    await pumpUntil(tester, find.text('题目 · 1'));
    await tester.tap(find.byKey(const ValueKey('all-search-clear-records')));
    await pumpUntil(tester, find.text('题目 · 2'));
    await pumpUntil(tester, find.text('材料 · 2'));
    await pumpUntil(tester, find.text('讨论 · 2'));
    expect(find.text('乙题的第一步是画图。'), findsOneWidget);
    expect(find.textContaining('搭子 · '), findsOneWidget);
    expect(find.text('标签：甲目标'), findsNothing);
    expect(find.text('记忆：仅置顶常驻'), findsOneWidget);
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      '题',
    );
    // 等“全部”里其余分组的后台检索收尾，清掉超时定时器。
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论范围可以继续加载更多结果并翻到最早一条', (tester) async {
    await openApp(tester, size: const Size(390, 1400));

    // 二十一独立讨论，第一页放二十条，最后一条要靠自动加载取回。
    await tester.runAsync(() async {
      for (var index = 1; index <= 21; index++) {
        final id = await scope!.testing.conversations.create(
          title: '分页题 $index',
        );
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: '分页关键词 $index',
        );
      }
    });

    await openSearch(tester, SearchRange.discussions);
    await searchKeyword(tester, SearchRange.discussions, '分页关键词');
    await pumpUntil(tester, find.textContaining('分页题'));
    await pumpUntil(tester, find.byKey(const ValueKey('search-range-all')));
    // 滚到接近底部时列表自动读下一页；等最早那条出现，再继续滚到结束语。
    for (
      var round = 0;
      round < 24 && find.text('分页题 1').evaluate().isEmpty;
      round++
    ) {
      await tester.dragFrom(const Offset(195, 700), const Offset(0, -400));
      await settleFrames(tester, scope);
    }
    expect(find.text('分页题 1'), findsOneWidget);
    for (
      var round = 0;
      round < 20 && find.text('已经到最后一条').evaluate().isEmpty;
      round++
    ) {
      await tester.dragFrom(const Offset(195, 700), const Offset(0, -300));
      await settleFrames(tester, scope);
    }
    expect(find.text('已经到最后一条'), findsOneWidget);
    expect(find.text('加载更多结果'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('查找页滑入结束后才要焦点，键盘不跟推入动画一起弹出', (tester) async {
    await openApp(tester, size: const Size(390, 1400));

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => SearchPage(
          initialRange: SearchRange.questions,
          onOpenLearning: (_) async {},
          onOpenDiscussion: (_) async {},
          onOpenFreshAttempt: (_) async {},
        ),
      ),
    );

    // 推入动画中途：输入框已经建出来，但还没有要焦点。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final searchField = fieldIn(SearchRange.questions);
    expect(searchField, findsOneWidget);
    expect(
      tester.widget<EditableText>(searchField).focusNode.hasFocus,
      isFalse,
    );

    // 动画走完之后才要焦点，软键盘这时才弹出；等过渡与收尾读取都落定。
    await settleFrames(tester, scope);
    await tester.pump();
    expect(tester.widget<EditableText>(searchField).focusNode.hasFocus, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('页面推入的过渡里打开查找范围，不再请求输入焦点', (tester) async {
    await openApp(tester, size: const Size(390, 1400));

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => SearchPage(
          initialRange: SearchRange.questions,
          onOpenLearning: (_) async {},
          onOpenDiscussion: (_) async {},
          onOpenFreshAttempt: (_) async {},
        ),
      ),
    );
    // 在过渡结束前打开筛选面板，焦点不应再被请求。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('records-search-filter-entry')));
    await settle(tester);

    expect(find.text('本机全部记录'), findsOneWidget);
    expect(tester.testTextInput.isVisible, isFalse);
    final field = tester.widget<EditableText>(
      find.descendant(
        skipOffstage: false,
        of: find.byType(RecordsSearchPanel, skipOffstage: false),
        matching: find.byType(EditableText, skipOffstage: false),
      ),
    );
    expect(field.focusNode.hasFocus, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('输入关键词防抖自动搜索，点清除按钮立即回到初始引导', (tester) async {
    await openApp(tester, size: const Size(390, 1400));

    await tester.runAsync(() async {
      await scope!.testing.questions.create(stem: '矩阵的秩的方法是什么');
    });

    await openSearch(tester, SearchRange.questions);
    final fieldWrapper = find.byKey(const ValueKey('questions-search-field'));
    final clearButton = find.descendant(
      of: fieldWrapper,
      matching: find.byIcon(FLucideIcons.x),
    );
    expect(
      find.descendant(
        of: fieldWrapper,
        matching: find.byIcon(FLucideIcons.search),
      ),
      findsOneWidget,
    );
    expect(clearButton, findsNothing);

    final searchField = find.descendant(
      of: fieldWrapper,
      matching: find.byType(EditableText),
    );
    await tester.enterText(searchField, '矩阵的秩');
    await pumpUntil(tester, find.text('矩阵的秩的方法是什么'));
    expect(clearButton, findsOneWidget);

    await tester.tap(clearButton);
    await settleFrames(tester, scope);
    expect(tester.widget<EditableText>(searchField).controller.text, isEmpty);
    expect(clearButton, findsNothing);
    expect(find.text('输入要查找的文字'), findsNothing);
    expect(find.text('搜索题干、解法或作答'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('索引打不开时设置页说明状态读取失败', (tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    // 索引根目录的位置先放一个同名文件：打开索引时无法创建目录，启动补建与
    // 设置页读取状态都会失败。这一步要在应用启动之前做。
    File(p.join(directory.path, 'vector_index')).createSync(recursive: true);

    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settleFrames(tester, scope);

    // 配置了嵌入来源，但索引目录建不出来，读取索引状态因此失败。
    await tester.runAsync(() async {
      scope!.settings.embedding.apply(
        const EmbeddingConfig(enabled: true, provider: 'local', dim: 4),
      );
    });

    // 语义索引入口在开发者页面里，这里直接推入页面，只核对读取失败时的说明。
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => const EmbeddingSettingsPage(),
          ),
        );
    await pumpUntil(tester, find.text('索引状态'));
    final error = find.textContaining('读取索引状态没有完成');
    await pumpUntil(tester, error);
    expect(error, findsOneWidget);
    expect(find.text('未启用'), findsNothing, reason: '无法读取状态时不推断为未启用');
    expect(find.textContaining('索引状态暂时无法读取'), findsNothing);
    await tester.tap(find.text('重试'));
    await settleFrames(tester, scope);
    await pumpUntil(tester, find.text('重试'));
    expect(error, findsOneWidget, reason: '重读失败时原处只保留一个错误提示');
    expect(tester.takeException(), isNull);
  });
}
