import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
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
              onOpenFreshAttempt: (_) async {},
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

  /// 四个来源各一条含“泰勒”的命中。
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
      await scope!.testing.conversations.create(title: '泰勒', goalId: goalId);
      // 来源讨论已不存在的记忆：来源行只留降级说明。
      await insertRow(scope!.testing.db, 'memory', {
        'id': 'memory-taylor',
        'content': '泰勒展开到几阶容易拿不准，喜欢先看一个反例',
        'is_pinned': 0,
        'created_at': '2026-12-15 09:00:00',
        'updated_at': '2026-12-15 09:00:00',
      });
      await insertRow(scope!.testing.db, 'link', {
        'id': 'link-memory-taylor',
        'kind': 'origin',
        'source_table': 'memory',
        'source_id': 'memory-taylor',
        'target_table': 'conversation',
        'target_id': 'conv-taylor',
        'created_at': '2026-12-15 09:00:00',
        'updated_at': '2026-12-15 09:00:00',
      });
    });
  }

  testWidgets('全部范围按四组排开并写条数，各行内容与命中字高亮', (tester) async {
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
    await pumpUntil(tester, find.text('记忆 · 1'));
    expect(find.text('材料 · 1'), findsOneWidget);
    expect(find.text('讨论 · 1'), findsOneWidget);
    expect(find.text('记忆 · 1'), findsOneWidget);

    // 四组按 讨论、材料、题目、记忆 的顺序上下排开（02 第 3.12 节）。
    final order = ['讨论 · 1', '材料 · 1', '题目 · 1', '记忆 · 1'];
    for (var index = 1; index < order.length; index++) {
      final above = tester.getTopLeft(find.text(order[index - 1])).dy;
      final below = tester.getTopLeft(find.text(order[index])).dy;
      expect(above, lessThan(below));
    }

    // 题目行：题干、标签、下次复习日期和掌握度。
    expect(find.text('用泰勒展开估计 e^0.1 的误差'), findsOneWidget);
    expect(find.textContaining('高等数学'), findsWidgets);
    expect(find.textContaining(RegExp('建议.+复习')), findsOneWidget);
    expect(find.text('基本掌握'), findsOneWidget);
    expect(find.byType(ZhixinMasteryTicks), findsOneWidget);

    // 材料页码只在标题中出现，右侧留给更多按钮。
    expect(find.text('高等数学讲义 · 第 41 页'), findsOneWidget);
    expect(find.text('p.41'), findsNothing);
    expect(find.textContaining('泰勒公式'), findsWidgets);

    // 讨论行显示命中原话的说话人、时间和关联题数。
    final who = find.textContaining(RegExp(r'^你 · .*\d{2}:\d{2} · 1 道题$'));
    await pumpUntil(tester, who);
    expect(who, findsOneWidget);
    expect(find.textContaining('余项写成佩亚诺余项够不够'), findsOneWidget);
    expect(find.text('泰勒展开的余项为什么要这样写'), findsNothing);

    // 记忆行：正文与来源降级说明。
    expect(find.text('泰勒展开到几阶容易拿不准，喜欢先看一个反例'), findsOneWidget);
    expect(find.text('来源已删除'), findsOneWidget);
    expect(find.byType(ZhixinRowMenuButton), findsNWidgets(4));
    await preview(tester, 'search-results');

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

    expect(find.text('查看全部'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字能读到摘录末尾的原话，移动光标留在原处，改词立即撤下旧结果', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(360, 780));
    const keyword = '样本空间';
    String passage(String label) =>
        '$label：从原来的一组事件中依次取出两个，先记下第一轮的结果，再看第二轮还可能发生哪些情况。\n\n这里要先约定$keyword。';
    await tester.runAsync(() async {
      final data = scope!.testing;
      final discussion = await data.conversations.create(title: '两次抽取');
      await data.conversations.append(
        discussion,
        role: MessageRole.user,
        content: passage('提问'),
      );
      await data.conversations.append(
        discussion,
        role: MessageRole.assistant,
        content: passage('回答'),
      );
      final material = await data.materials.create(title: '概率讲义');
      await data.materials.addPage(
        materialId: material,
        pageNo: 7,
        content: passage('材料'),
      );
      await data.questions.create(title: '随机试验', stem: passage('题干'));
      final question = await data.questions.create(stem: '抽取两次时要注意什么？');
      final attempt = await data.attempts.ensureOpen(question);
      await data.attempts.submit(attempt.id, answerText: passage('作答'));
      await insertRow(data.db, 'memory', {
        'id': 'memory-probability',
        'content': passage('记忆'),
        'is_pinned': 0,
        'created_at': '2026-12-15 09:00:00',
        'updated_at': '2026-12-15 09:00:00',
      });
    });
    await openSearch(tester);
    await searchAll(tester, keyword);

    // TextSpan 有命中字样时，屏幕上仍可能被行尾省略号截掉。
    String shown(String label) => passage(label).replaceAll('\n\n', ' ');
    for (final label in ['提问', '回答', '材料', '题干', '作答', '记忆']) {
      final text = shown(label);
      final line = find.text(text);
      await pumpUntil(tester, line);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: line, matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse, reason: label);
      final start = text.indexOf(keyword);
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: start,
            extentOffset: start + keyword.length,
          ),
        ),
        isNotEmpty,
        reason: label,
      );
    }
    expect(
      tester.getTopLeft(find.text(shown('材料'))).dy,
      lessThan(tester.getTopLeft(find.text('概率讲义 · 第 7 页')).dy),
    );
    await drainSearch(tester);
    final position = Scrollable.of(tester.element(find.text('材料 · 1')))
        .position;
    position.jumpTo(100);
    await tester.pumpAndSettle();
    final field = fieldIn(SearchRange.all);
    tester.widget<EditableText>(field).controller.selection =
        const TextSelection.collapsed(offset: 1);
    await tester.pump(const Duration(milliseconds: 300));
    expect(position.pixels, 100);

    await tester.enterText(field, 'QZ7619');
    await tester.pump();
    expect(find.text('材料 · 1'), findsNothing);
    expect(find.text('没有找到‘QZ7619’'), findsNothing);
    await pumpUntil(tester, find.text('没有找到‘QZ7619’'));
    await drainSearch(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('空组不显示，单范围空态写范围与关键词，全部都没有才写总空态', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final materialId = await scope!.testing.materials.create(
        title: '联系泰勒的讲义',
      );
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '泰勒展开的余项',
      );
    });
    await openSearch(tester);

    await searchAll(tester, '泰勒');
    await pumpUntil(tester, find.text('材料 · 1'));
    // 只有命中的材料组出现；其他范围没有空组名。
    expect(find.textContaining('题目 ·'), findsNothing);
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

    await tester.tap(find.text('搜索全部'));
    await pumpUntil(tester, find.text('材料 · 1'));
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      '泰勒',
    );

    await tapRange(tester, SearchRange.discussions);
    await pumpUntil(tester, find.text('讨论里没有找到‘泰勒’'));

    // 改变查找范围不会丢失已选的原话，记忆里没找到时仍能取消并按原词扩大查找。
    await tapRange(tester, SearchRange.materials);
    await pumpUntil(tester, find.text('泰勒展开的余项'));
    await tester.tap(find.byType(ZhixinRowMenuButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加入本次回答'));
    await tester.pumpAndSettle();
    await tapRange(tester, SearchRange.memory);
    await pumpUntil(tester, find.text('记忆里没有找到‘泰勒’'));
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(scope!.broughtSources.identities, isEmpty);
    await tester.tap(find.text('搜索全部'));
    await pumpUntil(tester, find.text('材料 · 1'));
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      '泰勒',
    );

    await tapRange(tester, SearchRange.materials);
    await pumpUntil(tester, find.textContaining('联系泰勒的讲义'));

    // 回到全部，换一个哪里都没有的词：四组都没有命中，才写总空态。
    await tapRange(tester, SearchRange.all);
    await tester.pump();
    await searchAll(tester, '完全不存在的内容');
    await pumpUntil(tester, find.text('没有找到‘完全不存在的内容’'));
    expect(find.textContaining('里没有找到'), findsNothing);
    expect(find.text('清除查询'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换范围保留光标和键盘状态，查看全部不重新弹键盘，清空后不恢复旧查询', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      final discussions = scope!.testing.conversations;
      for (var i = 1; i <= 4; i++) {
        final id = await discussions.create(title: '泰勒讨论 $i');
        await discussions.append(
          id,
          role: MessageRole.user,
          content: '泰勒展开第 $i 次练习',
        );
      }
    });

    await openSearch(tester);
    final allField = fieldIn(SearchRange.all);
    await tester.enterText(allField, '泰勒');
    await pumpUntil(tester, find.text('讨论 · 4'));
    final input = tester.widget<EditableText>(allField);
    input.controller.selection = const TextSelection.collapsed(offset: 1);
    await tester.pump();
    expect(input.focusNode.hasFocus, isTrue);

    // 切到讨论范围：关键词、光标与焦点都还在。
    await tapRange(tester, SearchRange.discussions);
    await pumpUntil(tester, find.text('泰勒展开第 1 次练习'));
    final discussionField = fieldIn(SearchRange.discussions);
    expect(tester.widget<EditableText>(discussionField).controller.text, '泰勒');
    expect(
      tester
          .widget<EditableText>(discussionField)
          .controller
          .selection
          .baseOffset,
      1,
    );
    expect(
      tester.widget<EditableText>(discussionField).focusNode.hasFocus,
      isTrue,
    );

    // 已收起键盘后查看完整列表，再换到另一类结果，继续阅读。
    input.focusNode.unfocus();
    await tester.pumpAndSettle();
    await tapRange(tester, SearchRange.all);
    await pumpUntil(tester, find.text('讨论 · 4'));
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      '泰勒',
    );
    await tester.tap(find.byKey(const ValueKey('search-view-all-discussions')));
    await pumpUntil(tester, find.text('泰勒展开第 1 次练习'));
    expect(
      tester.widget<EditableText>(discussionField).focusNode.hasFocus,
      isFalse,
    );
    expect(tester.testTextInput.isVisible, isFalse);
    await tapRange(tester, SearchRange.memory);
    await pumpUntil(tester, find.text('记忆里没有找到‘泰勒’'));
    expect(
      tester
          .widget<EditableText>(fieldIn(SearchRange.memory))
          .focusNode
          .hasFocus,
      isFalse,
    );
    await tapRange(tester, SearchRange.discussions);
    await pumpUntil(tester, find.text('泰勒展开第 1 次练习'));

    // 清空输入：立即回到入口提示，切到全部也不会把旧查询带回来。
    final clearButton = find.descendant(
      of: find.byKey(const ValueKey('discussions-search-field')),
      matching: find.byIcon(FLucideIcons.x),
    );
    expect(clearButton, findsOneWidget);
    await tester.tap(clearButton);
    await pumpUntil(tester, find.text('搜索讨论里的消息'));
    expect(
      tester.widget<EditableText>(discussionField).controller.text,
      isEmpty,
    );

    await tapRange(tester, SearchRange.all);
    await tester.pump();
    expect(find.text('输入要查找的文字'), findsNothing);
    expect(find.text('输入关键词或记得的原话'), findsOneWidget);
    expect(find.text('讨论 · 4'), findsNothing);
    expect(find.text('泰勒展开第 1 次练习'), findsNothing);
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

  testWidgets('按文件名找到改名的材料时能直接打开，不把无关正文带进回答', (tester) async {
    await openApp(tester);
    const original = '课前读物-7x.互斥.md';
    const text = '两个互斥事件不可能同时发生。';
    await tester.runAsync(() async {
      final repo = scope!.testing.materials;
      final id = await repo.create(title: '概率练习', sourceRef: original);
      await repo.addPage(materialId: id, pageNo: 1, content: text);
      await repo.addPage(materialId: id, pageNo: 2, content: '课后题。');
    });
    await openSearch(tester, initialRange: SearchRange.materials);
    await searchIn(tester, SearchRange.materials, '“课前读物-7x”');
    final found = find.textContaining('按文件名找到', findRichText: true);
    await pumpUntil(tester, found);
    expect(found, findsOneWidget);
    expect(find.textContaining(original, findRichText: true), findsOneWidget);
    expect(find.text(text), findsNothing);
    expect(find.text('概率练习 · 第 2 页'), findsNothing);
    Iterable<String> actions() => tester
        .widget<ZhixinInteractiveRow>(
          find.ancestor(
            of: find.text('概率练习 · 第 1 页'),
            matching: find.byType(ZhixinInteractiveRow),
          ),
        )
        .contextActions
        .map((action) => action.label);
    expect(actions(), isNot(contains('加入本次回答')));
    await tester.tap(found);
    await pumpUntil(tester, find.textContaining(text, findRichText: true));
    await tester.pumpAndSettle();
    expect(scope!.broughtSources.identities, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await pumpUntil(tester, found);
    await searchIn(tester, SearchRange.materials, '互斥');
    await pumpUntil(
      tester,
      find.ancestor(
        of: find.text(text),
        matching: find.byType(ZhixinInteractiveRow),
      ),
    );
    expect(found, findsNothing);
    expect(actions(), contains('加入本次回答'));
    await drainSearch(tester);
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
        label: '向量空间',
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
    expect(find.text('按标题找到'), findsOneWidget);
    expect(find.text('导言。'), findsNothing);

    await searchIn(tester, SearchRange.materials, '向量空间');
    await pumpUntil(tester, find.text('按页标签找到'));
    expect(find.text('线性代数讲义 · 第 2 页'), findsOneWidget);
    expect(find.text('第一章正文。'), findsNothing);

    // 正文命中仍然逐页返回，不受标题去重影响。
    await searchIn(tester, SearchRange.materials, '正文');
    await pumpUntil(tester, find.text('线性代数讲义 · 第 2 页'));
    await pumpUntil(tester, find.text('线性代数讲义 · 第 3 页'));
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
    await pumpUntil(tester, find.text('仅置顶常驻'));
    await pumpUntilGone(tester, find.text('另一条泰勒相关记忆'));
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);

    await tapRange(tester, SearchRange.all);
    await pumpUntil(tester, find.text('记忆 · 1'));
    expect(find.text('记忆：仅置顶常驻'), findsOneWidget);
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);
    expect(find.text('另一条泰勒相关记忆'), findsNothing);

    await tapRange(tester, SearchRange.memory);
    await pumpUntil(tester, find.text('仅置顶常驻'));
    await pumpUntil(tester, find.text('泰勒展开先看一个反例'));
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);
    expect(find.text('另一条泰勒相关记忆'), findsNothing);

    // 两个条件同时生效时没有命中。去掉删除状态后，仍然只查置顶记忆。
    await tester.tap(find.byKey(const ValueKey('memory-search-filter-entry')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('memory-filter-status-deleted')),
    );
    await settle(tester);
    await tapRange(tester, SearchRange.all);
    await pumpUntil(tester, find.text('没有找到‘泰勒’'));
    expect(find.text('记忆：仅置顶常驻'), findsOneWidget);
    expect(find.text('记忆：仅已删除'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('all-search-clear-deleted')));
    await pumpUntil(tester, find.text('记忆 · 1'));
    expect(find.text('记忆：仅置顶常驻'), findsOneWidget);
    expect(find.text('记忆：仅已删除'), findsNothing);
    expect(find.text('泰勒展开先看一个反例'), findsOneWidget);

    // 空态按钮保留关键词并重查，默认布局不再留筛选行。
    await searchAll(tester, '另一条');
    await pumpUntil(tester, find.text('没有找到‘另一条’'));
    await tester.tap(find.text('清除筛选'));
    await pumpUntil(tester, find.text('另一条泰勒相关记忆'));
    expect(find.text('记忆：仅置顶常驻'), findsNothing);
    expect(
      tester.widget<EditableText>(fieldIn(SearchRange.all)).controller.text,
      '另一条',
    );
    await drainSearch(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('搜索页与对话框取消按钮在各状态均无底色阴影，字号取 15', (tester) async {
    await openApp(tester, size: const Size(390, 900));
    await openSearch(tester);

    final cancelFinder = find.byKey(const ValueKey('search-cancel'));
    final fieldFinder = find.byKey(const ValueKey('all-search-field'));
    final fieldRect = tester.getRect(fieldFinder);
    final iconRect = tester.getRect(
      find.descendant(
        of: fieldFinder,
        matching: find.byIcon(FLucideIcons.search),
      ),
    );
    final hintRect = tester.getRect(find.text('输入关键词或记得的原话'));
    final cancelRect = tester.getRect(cancelFinder);
    final cancelTextRect = tester.getRect(
      find.descendant(of: cancelFinder, matching: find.text('取消')),
    );
    expect(iconRect.center.dy, closeTo(fieldRect.center.dy, 0.1));
    expect(hintRect.center.dy, closeTo(fieldRect.center.dy, 0.1));
    expect(cancelRect.center.dy, closeTo(fieldRect.center.dy, 0.1));
    expect(cancelTextRect.center.dy, closeTo(hintRect.center.dy, 0.1));

    final cancelContext = tester.element(cancelFinder);
    final theme = cancelContext.zhixin;
    final fTheme = forui.FTheme.of(cancelContext);
    final searchCancel = tester.widget<forui.FButton>(cancelFinder);
    final searchStyle = searchCancel.style(
      fTheme.buttonStyles.resolve({forui.FButtonVariant.ghost}).resolve({
        forui.FButtonSizeVariant.sm,
      }),
    );

    final states = <Set<forui.FTappableVariant>>[
      {},
      {forui.FTappableVariant.hovered},
      {forui.FTappableVariant.pressed},
      {forui.FTappableVariant.selected},
      {forui.FTappableVariant.disabled},
    ];
    for (final state in states) {
      final decoration = searchStyle.decoration.resolve(state) as BoxDecoration;
      expect(decoration.color, isNull, reason: 'search-cancel $state 不应有底色');
      expect(
        decoration.boxShadow,
        isNull,
        reason: 'search-cancel $state 不应有阴影',
      );
    }
    expect(
      searchStyle.contentStyle.textStyle.base.fontSize,
      theme.text.control.fontSize,
    );
    expect(theme.text.control.fontSize, 15);

    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => Column(
                children: [
                  cancelZhixinButton(context, label: '启用取消'),
                  cancelZhixinButton(context, label: '禁用取消', enabled: false),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final enabledCancel = tester.widget<forui.FButton>(
      find.ancestor(
        of: find.text('启用取消'),
        matching: find.byType(forui.FButton),
      ),
    );
    final disabledCancel = tester.widget<forui.FButton>(
      find.ancestor(
        of: find.text('禁用取消'),
        matching: find.byType(forui.FButton),
      ),
    );
    final baseDialogStyle = zhixinForuiTheme.buttonStyles
        .resolve({forui.FButtonVariant.ghost})
        .resolve({forui.FButtonSizeVariant.md});
    final enabledStyle = enabledCancel.style(baseDialogStyle);
    final disabledStyle = disabledCancel.style(baseDialogStyle);
    for (final state in states) {
      for (final style in [enabledStyle, disabledStyle]) {
        final decoration = style.decoration.resolve(state) as BoxDecoration;
        expect(decoration.color, isNull, reason: 'dialog cancel $state 不应有底色');
        expect(
          decoration.boxShadow,
          isNull,
          reason: 'dialog cancel $state 不应有阴影',
        );
      }
    }
    final zhixinColors = zhixinForuiTheme.extension<ZhixinTheme>().colors;
    expect(enabledStyle.contentStyle.textStyle.base.fontSize, 15);
    expect(
      enabledStyle.contentStyle.textStyle.base.color,
      zhixinColors.primary,
    );
    expect(
      disabledStyle.contentStyle.textStyle.resolve({
        forui.FTappableVariant.disabled,
      }).color,
      zhixinForuiTheme.colors.disable(
        zhixinForuiTheme.colors.secondaryForeground,
      ),
    );
    expect(tester.takeException(), isNull);
  });
}
