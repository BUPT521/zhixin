import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/search_page_frame.dart';
import 'package:zhixin/ui/shared/search_result_widgets.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 查找页的刻度重构：范围胶囊、分组与条数、每组前三条与“查看全部”、各行内容、
/// 空组与空态文案，以及切换范围保留关键词、清空后不恢复旧查询。
void main() {
  registerWorkspaceTests();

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

  /// 等“全部”里其他分组的后台检索收尾并清掉超时定时器，避免跨用例遗留。
  Future<void> drainSearch(WidgetTester tester) async {
    await settleFrames(
      tester,
      scope,
      rounds: 6,
      frame: const Duration(milliseconds: 100),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  /// 推入查找页；入口只指定初始范围，范围胶囊与分组都由查找页自己承担。
  Future<void> openSearch(
    WidgetTester tester, {
    SearchRange initialRange = SearchRange.all,
  }) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => SearchPage(
              initialRange: initialRange,
              onOpenLearning: (_) async {},
              onOpenDiscussion: (_) async {},
              onOpenLearningRedo: (_) async {},
            ),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settleFrames(tester, scope);
  }

  Finder fieldIn(SearchRange range) => find.descendant(
    of: find.byKey(
      ValueKey(switch (range) {
        SearchRange.questions => 'questions-search-field',
        SearchRange.materials => 'materials-search-field',
        SearchRange.discussions => 'discussions-search-field',
        SearchRange.plan => 'plan-search-field',
        SearchRange.memory => 'memory-search-field',
        SearchRange.all => 'all-search-field',
      }),
    ),
    matching: find.byType(EditableText),
  );

  Future<void> searchAll(WidgetTester tester, String text) async {
    await tester.enterText(fieldIn(SearchRange.all), text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
  }

  Future<void> searchIn(
    WidgetTester tester,
    SearchRange range,
    String text,
  ) async {
    await tester.enterText(fieldIn(range), text);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
  }

  Future<void> tapRange(WidgetTester tester, SearchRange range) async {
    final chip = find.byKey(ValueKey('search-range-${range.name}'));
    // 范围胶囊可以横滑；靠后的范围先滑进可见区域再点。
    await tester.ensureVisible(chip);
    await tester.pumpAndSettle();
    await tester.tap(chip);
    await tester.pump();
  }

  List<TextSpan> flatten(InlineSpan span) {
    final spans = <TextSpan>[];
    void visit(InlineSpan current) {
      if (current is! TextSpan) return;
      spans.add(current);
      for (final child in current.children ?? const <InlineSpan>[]) {
        visit(child);
      }
    }

    visit(span);
    return spans;
  }

  /// 五个来源各一条含“泰勒”的命中；事项有四条，用来核对每组前三条与“查看全部”。
  Future<void> seedAll(WidgetTester tester) async {
    await tester.runAsync(() async {
      final goalId = await scope!.testing.tasks.createGoal(title: '高等数学');
      await scope!.testing.questions.create(
        stem: '用泰勒展开估计 e^0.1 的误差',
        goalId: goalId,
        mastery: QuestionMastery.basic,
        nextReviewAt: DateTime.now().add(const Duration(days: 2)),
      );
      final materialId = await scope!.testing.materials.create(
        title: '高等数学讲义',
        goalId: goalId,
      );
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 41,
        content: '3.3 泰勒公式 若函数 f(x) 在含有 x0 的某个开区间内具有 n 阶导数，则可以用泰勒多项式近似。',
      );
      final discussionId = await scope!.testing.conversations.create(
        title: '泰勒展开的余项为什么要这样写',
        goalId: goalId,
      );
      await scope!.testing.conversations.append(
        discussionId,
        role: MessageRole.user,
        content: '余项写成佩亚诺余项够不够，泰勒展开的余项为什么要这样写',
      );
      // 关联一道题干不含“泰勒”的题，讨论行因此写“1 道题”。
      await scope!.testing.questions.create(
        stem: '余项为什么写成高阶无穷小',
        goalId: goalId,
        conversationId: discussionId,
      );
      final memorySourceId = await scope!.testing.conversations.create(
        title: '泰勒',
        goalId: goalId,
      );
      await scope!.testing.conversations.append(
        memorySourceId,
        role: MessageRole.user,
        content: '记下一条学习感受',
      );
      final today = DateTime.now();
      for (var index = 1; index <= 4; index++) {
        await scope!.testing.tasks.createItem(
          title: '泰勒展开练习 $index',
          note: '整理第 $index 阶展开的余项',
          goalId: goalId,
          estimatedMinutes: 20 + index,
          dueAt: DateTime(today.year, today.month, today.day + index, 12),
        );
      }
      await insertRow(scope!.testing.db, 'memory', {
        'id': 'memory-taylor',
        'content': '泰勒展开到几阶容易拿不准，喜欢先看一个反例',
        'is_pinned': 0,
        'source_kind': 'conversation',
        'source_id': memorySourceId,
        'created_at': '2026-12-15 09:00:00',
        'updated_at': '2026-12-15 09:00:00',
      });
    });
  }

  testWidgets('全部范围按五组排开并写条数，每组三条，查看全部跳到对应范围', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedAll(tester);
    await openSearch(tester);

    // 范围胶囊的选中态与其他可切换选项一致：主色浅底配主色文字，不再用黑底白字；
    // 未选中项取抬高表面配次要文字。
    ShapeDecoration rangeDecoration(SearchRange range) {
      final chip = find.byKey(ValueKey('search-range-${range.name}'));
      return tester
              .widget<AnimatedContainer>(
                find.descendant(
                  of: chip,
                  matching: find.byType(AnimatedContainer),
                ),
              )
              .decoration!
          as ShapeDecoration;
    }

    Color? rangeLabelColor(SearchRange range) {
      final chip = find.byKey(ValueKey('search-range-${range.name}'));
      return tester
          .widget<Text>(
            find.descendant(of: chip, matching: find.text(range.label)),
          )
          .style
          ?.color;
    }

    final rangeColors = tester
        .element(find.byKey(const ValueKey('search-range-all')))
        .zhixin
        .colors;
    expect(rangeDecoration(SearchRange.all).color, rangeColors.primarySoft);
    expect(rangeLabelColor(SearchRange.all), rangeColors.primary);
    for (final range in SearchRange.values.where(
      (range) => range != SearchRange.all,
    )) {
      expect(
        rangeDecoration(range).color,
        rangeColors.surfaceContainerHigh,
        reason: '${range.label}未选中时取抬高表面',
      );
      expect(
        rangeLabelColor(range),
        rangeColors.onSurfaceVariant,
        reason: '${range.label}未选中时取次要文字',
      );
    }

    await searchAll(tester, '泰勒');
    await pumpUntil(tester, find.text('题目 · 1'));
    await pumpUntil(tester, find.text('材料 · 1'));
    await pumpUntil(tester, find.text('讨论 · 1'));
    await pumpUntil(tester, find.text('事项 · 4'));
    await pumpUntil(tester, find.text('记忆 · 1'));
    expect(find.text('材料 · 1'), findsOneWidget);
    expect(find.text('讨论 · 1'), findsOneWidget);
    expect(find.text('事项 · 4'), findsOneWidget);
    expect(find.text('记忆 · 1'), findsOneWidget);

    // 五组按 题目、材料、讨论、事项、记忆 的顺序上下排开。
    final order = ['题目 · 1', '材料 · 1', '讨论 · 1', '事项 · 4', '记忆 · 1'];
    for (var index = 1; index < order.length; index++) {
      final above = tester.getTopLeft(find.text(order[index - 1])).dy;
      final below = tester.getTopLeft(find.text(order[index])).dy;
      expect(above, lessThan(below));
    }

    // 题目行：题干、目标、下次复习日期，右侧掌握度四格与文字。
    expect(find.text('用泰勒展开估计 e^0.1 的误差'), findsOneWidget);
    expect(find.textContaining('高等数学'), findsWidgets);
    expect(find.textContaining('下次复习'), findsOneWidget);
    expect(find.text('基本掌握'), findsOneWidget);
    expect(find.byType(ZhixinMasteryTicks), findsOneWidget);

    // 材料行：标题 + 页码、两行摘录与右侧页码。
    expect(find.text('高等数学讲义 · 第 41 页'), findsOneWidget);
    expect(find.text('p.41'), findsOneWidget);
    expect(find.textContaining('泰勒公式'), findsWidgets);

    // 讨论行：日期、关联题数与最后消息摘要。
    await pumpUntil(tester, find.text('今天 · 1 道题'));
    expect(find.text('今天 · 1 道题'), findsOneWidget);
    expect(find.textContaining('余项写成佩亚诺余项够不够'), findsOneWidget);

    // 事项行：目标、预计用时与截止；只显示前三条，第四条等“查看全部”。
    expect(find.text('泰勒展开练习 4'), findsOneWidget);
    expect(find.text('泰勒展开练习 3'), findsOneWidget);
    expect(find.text('泰勒展开练习 2'), findsOneWidget);
    expect(find.text('泰勒展开练习 1'), findsNothing);
    expect(find.textContaining('预计 24 分钟'), findsOneWidget);
    expect(find.textContaining('截止'), findsWidgets);

    // 记忆行：正文与来源（讨论标题与日期）。
    expect(find.text('泰勒展开到几阶容易拿不准，喜欢先看一个反例'), findsOneWidget);
    expect(find.text('来自 12月15日 泰勒讨论'), findsOneWidget);

    // 命中字用主色加粗，不加底色。
    final context = tester.element(find.byType(SearchHighlightText).first);
    final theme = context.zhixin;
    final sample = tester
        .widgetList<SearchHighlightText>(find.byType(SearchHighlightText))
        .firstWhere((widget) => widget.text.contains('泰勒'));
    final rich = tester.widget<Text>(
      find
          .descendant(of: find.byWidget(sample), matching: find.byType(Text))
          .first,
    );
    final spans = flatten(rich.textSpan!);
    final marked = spans
        .where((span) => span.style?.fontWeight == FontWeight.w600)
        .toList();
    expect(marked, isNotEmpty);
    expect(marked.every((span) => span.text == '泰勒'), isTrue);
    expect(marked.first.style?.color, theme.colors.primary);
    expect(marked.first.style?.backgroundColor, isNull);

    // 只有事项组超过三条，也只有它有“查看全部”。
    expect(find.text('查看全部'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('search-view-all-plan')));
    await tester.pump();
    await pumpUntil(tester, find.text('泰勒展开练习 1'));
    expect(find.text('泰勒展开练习 4'), findsOneWidget);
    expect(find.text('泰勒展开练习 3'), findsOneWidget);
    expect(find.text('泰勒展开练习 2'), findsOneWidget);
    // 跳到事项范围后保留关键词，分组标题与“查看全部”不再出现。
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.plan)).controller.text,
      '泰勒',
    );
    expect(find.text('题目 · 1'), findsNothing);
    expect(find.text('查看全部'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空组不显示，单范围空态写范围与关键词，全部都没有才写总空态', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '联系泰勒讨论');
    });
    await openSearch(tester);

    await searchAll(tester, '泰勒');
    await pumpUntil(tester, find.text('事项 · 1'));
    // 只有命中的事项组出现；其他范围没有空组名。
    expect(find.textContaining('题目 ·'), findsNothing);
    expect(find.textContaining('材料 ·'), findsNothing);
    expect(find.textContaining('讨论 ·'), findsNothing);
    expect(find.textContaining('记忆 ·'), findsNothing);
    expect(find.text('查看全部'), findsNothing);

    // 每个单范围没有命中时写一句自己的范围名与关键词，关键词一直保留。
    await tapRange(tester, SearchRange.questions);
    await pumpUntil(tester, find.text('题目里没有找到‘泰勒’'));
    expect(
      tester
          .widget<EditableText>(fieldIn(SearchRange.questions))
          .controller
          .text,
      '泰勒',
    );

    await tapRange(tester, SearchRange.materials);
    await pumpUntil(tester, find.text('材料里没有找到‘泰勒’'));

    await tapRange(tester, SearchRange.discussions);
    await pumpUntil(tester, find.text('讨论里没有找到‘泰勒’'));

    await tapRange(tester, SearchRange.memory);
    await pumpUntil(tester, find.text('记忆里没有找到‘泰勒’'));

    await tapRange(tester, SearchRange.plan);
    await pumpUntil(tester, find.text('联系泰勒讨论'));

    // 回到全部，换一个哪里都没有的词：五组都没有命中，才写总空态。
    await tapRange(tester, SearchRange.all);
    await tester.pump();
    await searchAll(tester, '完全不存在的内容');
    await pumpUntil(tester, find.text('没有找到‘完全不存在的内容’'));
    expect(find.textContaining('里没有找到'), findsNothing);
    expect(find.text('清除查询'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换范围保留关键词与光标，清空后不恢复旧查询', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final id = await scope!.testing.conversations.create(title: '泰勒讨论');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '泰勒展开的余项为什么要这样写',
      );
    });

    await openSearch(tester);
    await searchAll(tester, '泰勒');
    await pumpUntil(tester, find.text('讨论 · 1'));

    // 切到讨论范围：关键词、光标与焦点都还在。
    await tapRange(tester, SearchRange.discussions);
    await pumpUntil(tester, find.text('泰勒展开的余项为什么要这样写'));
    final discussionField = fieldIn(SearchRange.discussions);
    expect(tester.widget<EditableText>(discussionField).controller.text, '泰勒');
    expect(
      tester.widget<EditableText>(discussionField).focusNode.hasFocus,
      isTrue,
    );

    // 切回全部再回来，输入框仍保留关键词。
    await tapRange(tester, SearchRange.all);
    await pumpUntil(tester, find.text('讨论 · 1'));
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      '泰勒',
    );
    await tapRange(tester, SearchRange.discussions);
    await pumpUntil(tester, find.text('泰勒展开的余项为什么要这样写'));

    // 清空输入：立即回到入口提示，切到全部也不会把旧查询带回来。
    final clearButton = find.descendant(
      of: find.byKey(const ValueKey('discussions-search-field')),
      matching: find.byIcon(FLucideIcons.x),
    );
    expect(clearButton, findsOneWidget);
    await tester.tap(clearButton);
    await pumpUntil(tester, find.text('输入要查找的文字'));
    expect(
      tester.widget<EditableText>(discussionField).controller.text,
      isEmpty,
    );

    await tapRange(tester, SearchRange.all);
    await tester.pump();
    expect(find.text('输入要查找的文字'), findsOneWidget);
    expect(find.text('讨论 · 1'), findsNothing);
    expect(find.text('泰勒展开的余项为什么要这样写'), findsNothing);
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      isEmpty,
    );

    // “取消”退回上一页。
    await tester.tap(find.byKey(const ValueKey('search-cancel')));
    await tester.pumpAndSettle();
    expect(find.byType(SearchPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料标题命中只出一条，逐页正文命中仍按页列出', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final material = await scope!.testing.materials.create(title: '线性代数讲义');
      await scope!.testing.materials.addPage(
        materialId: material,
        pageNo: 1,
        content: '导言。',
      );
      await scope!.testing.materials.addPage(
        materialId: material,
        pageNo: 2,
        content: '第一章正文。',
      );
      await scope!.testing.materials.addPage(
        materialId: material,
        pageNo: 3,
        content: '第二章正文。',
      );
    });

    await openSearch(tester, initialRange: SearchRange.materials);
    await searchIn(tester, SearchRange.materials, '线性代数');
    await pumpUntil(tester, find.text('线性代数讲义 · 第 1 页'));
    expect(find.textContaining('线性代数讲义 · 第'), findsOneWidget);
    expect(find.text('线性代数讲义 · 第 2 页'), findsNothing);

    // 正文命中仍然逐页返回，不受标题去重影响。
    await searchIn(tester, SearchRange.materials, '正文');
    await pumpUntil(tester, find.text('线性代数讲义 · 第 2 页'));
    await pumpUntil(tester, find.text('线性代数讲义 · 第 3 页'));
    expect(tester.takeException(), isNull);
  });

  testWidgets('题目查找命中知识点标签，结果仍按一道题一行', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(() async {
      final id = await scope!.testing.questions.create(stem: '题干与参考解法里都没有那个词');
      await scope!.testing.questions.setTags(id, ['极限']);
      await scope!.testing.questions.create(stem: '另一道普通题');
      return id;
    }))!;
    expect(id, isNotEmpty);

    await openSearch(tester, initialRange: SearchRange.questions);
    await searchIn(tester, SearchRange.questions, '极限');
    await pumpUntil(tester, find.text('题干与参考解法里都没有那个词'));
    expect(find.text('另一道普通题'), findsNothing);
    // 只命中标签也是一道题，不额外生成标签行。
    expect(find.text('题干与参考解法里都没有那个词'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记忆筛选在全部与记忆范围切换间保留，并作用于对应分组', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      for (final (id, content, pinned) in [
        ('memory-pinned', '泰勒展开先看一个反例', 1),
        ('memory-plain', '另一条泰勒相关记忆', 0),
      ]) {
        await insertRow(scope!.testing.db, 'memory', {
          'id': id,
          'content': content,
          'is_pinned': pinned,
          'source_kind': 'user',
          'created_at': '2026-12-15 09:00:00',
          'updated_at': '2026-12-15 09:00:00',
        });
      }
    });

    await openSearch(tester);
    await searchAll(tester, '泰勒');
    await pumpUntil(tester, find.text('记忆 · 2'));
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);
    expect(find.text('另一条泰勒相关记忆'), findsOneWidget);

    // 在记忆范围只看置顶；切回全部后，记忆组沿用这个筛选。
    await tapRange(tester, SearchRange.memory);
    await pumpUntil(tester, find.text('另一条泰勒相关记忆'));
    await tester.tap(find.byKey(const ValueKey('memory-search-filter-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('memory-filter-pinned-only')));
    await settle(tester);
    await pumpUntil(tester, find.textContaining('当前筛选：仅置顶常驻'));
    await pumpUntilGone(tester, find.text('另一条泰勒相关记忆'));
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);

    await tapRange(tester, SearchRange.all);
    await pumpUntil(tester, find.text('记忆 · 1'));
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);
    expect(find.text('另一条泰勒相关记忆'), findsNothing);

    await tapRange(tester, SearchRange.memory);
    await pumpUntil(tester, find.textContaining('当前筛选：仅置顶常驻'));
    await pumpUntil(tester, find.text('泰勒展开先看一个反例'));
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);
    expect(find.text('另一条泰勒相关记忆'), findsNothing);
    await drainSearch(tester);
    expect(tester.takeException(), isNull);
  });
}
