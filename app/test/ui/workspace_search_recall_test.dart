import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart' show MaterialSourceKind;
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/material_markdown_highlight.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Finder field(String range) => find.descendant(
    of: find.byKey(ValueKey('$range-search-field')),
    matching: find.byType(EditableText),
  );

  Future<void> submit(WidgetTester tester, String range, String query) async {
    await tester.enterText(field(range), query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
  }

  /// 整条回答可能比视口还高，需要检查命中那一行的实际位置。
  double matchTop(WidgetTester tester, String query) {
    final ys = <double>[];
    for (final paragraph in tester.renderObjectList<RenderParagraph>(
      find.byType(RichText),
    )) {
      var offset = 0;
      paragraph.text.visitChildren((span) {
        final end = offset + (span is TextSpan ? span.text?.length ?? 0 : 1);
        if (span is MaterialCurrentMatchSpan && span.text == query) {
          final box = paragraph
              .getBoxesForSelection(
                TextSelection(baseOffset: offset, extentOffset: end),
              )
              .first;
          ys.add(paragraph.localToGlobal(Offset(0, box.top)).dy);
        }
        offset = end;
        return true;
      });
    }
    return ys.single;
  }

  testWidgets('长回答从查找直接读到命中行，在同一消息里换词时滚到新的位置', (tester) async {
    await openApp(tester, size: const Size(360, 740));
    const query = '例 3-2';
    final content =
        '先看例 3-20。\n\n${'这一段先讨论取值范围。\n\n' * 40}'
        '最后核对 **例 3-2** 的条件。\n\n'
        '${'换一种方法来算。\n\n' * 26}';
    await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      await repo.append(id, role: MessageRole.user, content: '哪些条件容易遗漏？');
      await repo.append(id, role: MessageRole.assistant, content: content);
    });
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', query);
    final row = find.textContaining('最后核对');
    await waitFor(tester, row);
    await tester.tap(row);
    await waitFor(tester, find.byType(DiscussionMessage));
    await settle(tester);
    expect(find.byKey(const ValueKey('discussion-search-bar')), findsNothing);
    expect(matchTop(tester, query), inInclusiveRange(64, 600));
    await preview(tester, 'recall-long-answer');

    await tester.tap(discussionMoreMenu());
    await settle(tester);
    await tester.tap(find.text('查找讨论'));
    await settle(tester);
    for (final term in ['先看', '最后核对']) {
      await tester.enterText(field('discussion'), term);
      await settle(tester);
      expect(matchTop(tester, term), inInclusiveRange(165, 600));
    }
    await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
    await settle(tester);
    expect(matchTop(tester, query), inInclusiveRange(64, 600));
    expect(tester.takeException(), isNull);
  });

  testWidgets('未整理的旧讨论按原句查找，定位当时的话并保留后来的补充和返回位置', (tester) async {
    await openApp(tester);
    const original = '我当时以为互斥的事件一定不独立。';
    const later = '还要补上两个事件的概率都大于零这个条件。';
    final target = (await tester.runAsync(() async {
      final conversations = scope!.testing.conversations;
      final id = await conversations.create();
      await conversations.append(
        id,
        role: MessageRole.user,
        content: '这一行有点疑问。',
      );
      final message = await conversations.append(
        id,
        role: MessageRole.user,
        content: original,
      );
      await conversations.append(
        id,
        role: MessageRole.assistant,
        content: later,
      );
      for (var n = 1; n <= 55; n++) {
        await conversations.append(
          id,
          role: MessageRole.user,
          content: '之后讨论的第 $n 个问题。',
        );
      }
      return message;
    }))!;
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('records-search-entry')));
    await settle(tester);
    await submit(tester, 'discussions', '一定不独立');
    await waitFor(tester, find.text(original));
    expect(find.textContaining('你 · '), findsOneWidget);
    expect(find.textContaining('第 55 个问题'), findsNothing);
    await preview(tester, 'recall-message');
    await tester.tap(find.text(original));
    final highlighted = find.byWidgetPredicate(
      (w) =>
          w is DiscussionMessage && w.highlighted && w.message.id == target.id,
    );
    await waitFor(tester, highlighted);
    await settle(tester);
    expect(tester.getCenter(highlighted).dy, inInclusiveRange(60, 730));
    expect(find.textContaining(later, findRichText: true), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      target.conversationId,
    );
    expect(find.byKey(const ValueKey('discussion-search-bar')), findsNothing);
    await preview(tester, 'recall-context');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(
      tester.widget<EditableText>(field('discussions')).controller.text,
      '一定不独立',
    );
    await submit(tester, 'discussions', '都大于零');
    await waitFor(tester, find.text(later));
    expect(find.textContaining('搭子 · '), findsOneWidget);
    expect(find.textContaining('第 55 个问题'), findsNothing);
    expect(scope!.broughtSources.identities, isEmpty);
    expect(
      (await tester.runAsync(
        () => scope!.testing.conversations.messages(target.conversationId),
      ))!.length,
      58,
    );
    scope!.dataVersion.value++;
    await settle(tester);
    expect(find.text(later), findsNothing);
    expect(tester.widget<EditableText>(field('all')).controller.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一讨论多处原文命中时先回到所点的一句，按消息切换且不弹键盘', (tester) async {
    await openApp(tester);
    const original = '例 3-2 的样本空间已经变了。';
    const reply = '例 3-2 先限定在事件 B 中。';
    final pair = (await tester.runAsync(() async {
      final materials = scope!.testing.materials;
      final source = await materials.create(title: '概率讲义');
      await materials.addPage(
        materialId: source,
        pageNo: 1,
        content: '第一页是上次阅读的位置。',
      );
      await materials.addPage(
        materialId: source,
        pageNo: 2,
        content: '第二页说明如何限定样本空间。',
      );
      final repo = scope!.testing.conversations;
      final id = await repo.create(materialId: source, pageNo: 2);
      final first = await repo.append(
        id,
        role: MessageRole.user,
        content: original,
      );
      for (var n = 0; n < 52; n++) {
        await repo.append(
          id,
          role: MessageRole.user,
          content: '接着看例 3-20 的条件 $n。',
        );
      }
      final last = await repo.append(
        id,
        role: MessageRole.assistant,
        content: reply,
      );
      return (first: first, last: last);
    }))!;
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '例 3-2');
    final excerpt = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          [original, reply].contains(w.data ?? w.textSpan?.toPlainText()),
    );
    await waitFor(tester, excerpt);
    expect(excerpt, findsNWidgets(2));
    expect(find.textContaining('你 ·'), findsOneWidget);
    expect(find.textContaining('搭子 ·'), findsOneWidget);
    await preview(tester, 'recall-both');
    final anchor = pair.first;
    final other = pair.last;
    Finder highlighted(ChatMessage message) => find.byWidgetPredicate(
      (w) =>
          w is DiscussionMessage && w.highlighted && w.message.id == message.id,
    );
    await tester.tap(find.text(original));
    await waitFor(tester, highlighted(anchor));
    await settle(tester);
    expect(find.textContaining('共 2 处'), findsOneWidget);
    expect(
      tester.widget<EditableText>(field('discussion')).focusNode.hasFocus,
      isFalse,
    );
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.getCenter(highlighted(anchor)).dy, inInclusiveRange(60, 760));
    await tester.tap(find.byKey(const ValueKey('discussion-search-next')));
    await waitFor(tester, highlighted(other));
    await settle(tester);
    expect(tester.getCenter(highlighted(other)).dy, inInclusiveRange(60, 760));
    await preview(tester, 'recall-matches');
    await tester.tap(find.byKey(const ValueKey('discussion-search-close')));
    await settle(tester);
    expect(find.byKey(const ValueKey('discussion-search-bar')), findsNothing);
    expect(highlighted(other), findsOneWidget);
    expect(tester.getCenter(highlighted(other)).dy, inInclusiveRange(60, 760));
    await tester.tap(discussionMoreMenu());
    await settle(tester);
    await tester.tap(find.text('查看原文'));
    await settle(tester);
    expect(find.text('概率讲义 · 第 2 页'), findsOneWidget);
    expect(find.textContaining('第二页说明如何限定样本空间'), findsOneWidget);
    expect(find.textContaining('第一页是上次阅读的位置'), findsNothing);
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(tester.widget<EditableText>(field('all')).controller.text, '例 3-2');
    expect(scope!.broughtSources.identities, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回看时同步删除原话，命中数和原文一起更新', (tester) async {
    await openApp(tester);
    final removed = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      final first = await repo.append(
        id,
        role: MessageRole.user,
        content: '分母只剩下红球。',
      );
      await repo.append(
        id,
        role: MessageRole.assistant,
        content: '分母取符合条件的总数。',
      );
      return first;
    }))!;
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '分母');
    final quote = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          [
            '分母只剩下红球。',
            '分母取符合条件的总数。',
          ].contains(w.data ?? w.textSpan?.toPlainText()),
    );
    await waitFor(tester, quote);
    expect(quote, findsNWidgets(2));
    await tester.tap(find.text('分母取符合条件的总数。'));
    await waitFor(tester, find.byType(DiscussionPage));
    await waitFor(tester, find.textContaining('共 2 处'));
    await tester.runAsync(
      () => scope!.testing.conversations.deleteMessage(removed.id),
    );
    await waitFor(tester, find.textContaining('共 1 处'));
    await settle(tester);
    expect(find.textContaining('只剩下红球', findRichText: true), findsNothing);
    expect(find.textContaining('取符合条件的总数', findRichText: true), findsOneWidget);
    // 从学习库自动展开的查找不多拦一次返回。
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.byType(DiscussionPage), findsNothing);
    expect(tester.widget<EditableText>(field('all')).controller.text, '分母');
    expect(tester.takeException(), isNull);
  });

  testWidgets('讨论标题单独命中时不把无关消息作为摘录，点开后可阅读完整讨论', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(360, 800));
    final title = '${'课程复习记录' * 16}离散分布的直观理解';
    const message = '先看抛硬币的例子。';
    await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create(title: title);
      await repo.append(id, role: MessageRole.user, content: message);
    });
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '“离散分布”');
    await waitFor(tester, find.textContaining('按标题找到'));
    expect(find.text(message), findsNothing);
    final headline = find.textContaining('离散分布的直观理解', findRichText: true);
    expect(headline, findsOneWidget);
    await preview(tester, 'recall-title-large');
    await tester.tap(headline);
    await waitFor(tester, find.textContaining(message, findRichText: true));
    expect(
      tester
          .widget<DiscussionPage>(find.byType(DiscussionPage))
          .initialMessageId,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('长短消息相间时仍能定位到中间那句提问', (tester) async {
    await openApp(tester);
    const original = '什么时候能把求导和积分交换？';
    await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create(title: '微积分');
      for (var n = 0; n < 35; n++) {
        await repo.append(
          id,
          role: MessageRole.user,
          content: n == 16
              ? original
              : n == 12 || n == 13
              ? '前面推导里的一段。' * 100
              : '第 $n 个问题。',
        );
      }
    });
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '求导和积分交换');
    await waitFor(tester, find.text(original));
    await tester.tap(find.text(original));
    await waitFor(tester, find.byType(DiscussionMessage));
    await settle(tester);
    final target = find.byWidgetPredicate(
      (w) =>
          w is DiscussionMessage &&
          w.highlighted &&
          w.message.content == original,
    );
    expect(target, findsOneWidget);
    expect(tester.getCenter(target).dy, inInclusiveRange(60, 730));
  });

  testWidgets('同一讨论并列两人的原话时，只带入用户选定的一条', (tester) async {
    await openApp(tester, size: const Size(360, 850));
    final mine = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create(title: '上次讨论的实验条件');
      final message = await repo.append(
        id,
        role: MessageRole.user,
        content: '我那时没有注意到实验条件已经变了。',
      );
      await repo.append(
        id,
        role: MessageRole.assistant,
        content: '先对照两种实验条件和原始数据。',
      );
      return message;
    }))!;
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '实验条件');
    await waitFor(tester, find.text('我那时没有注意到实验条件已经变了。'));
    final menu = find.byWidgetPredicate(
      (widget) =>
          widget is ZhixinRowMenuButton && widget.label.startsWith('讨论更多操作'),
    );
    await tester.tap(menu);
    await settle(tester);
    expect(find.text('带入我的原话'), findsOneWidget);
    expect(find.text('带入搭子的回答'), findsOneWidget);
    await tester.tap(find.text('带入我的原话'));
    await settle(tester);
    expect(scope!.broughtSources.identities, {'message/${mine.id}'});
    final selected = find.textContaining('已加入 1 条来源');
    expect(selected, findsOneWidget);
    await tester.tap(selected);
    final remove = find.text('移除').hitTestable();
    await waitFor(tester, remove);
    await tester.pumpAndSettle();
    await tester.tap(remove);
    await settle(tester);
    expect(selected, findsNothing);
    expect(scope!.broughtSources.identities, isEmpty);
    expect(find.text('我那时没有注意到实验条件已经变了。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点开前同步删去另一条命中，仅定位仍在的原话并收起查找', (tester) async {
    await openApp(tester);
    const first = '对称性是从哪里来的？';
    const second = '对称性来自交换条件。';
    final pair = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      final a = await repo.append(id, role: MessageRole.user, content: first);
      final b = await repo.append(
        id,
        role: MessageRole.assistant,
        content: second,
      );
      return (a: a, b: b);
    }))!;
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '对称性');
    final quote = find.byWidgetPredicate(
      (w) =>
          w is Text &&
          [first, second].contains(w.data ?? w.textSpan?.toPlainText()),
    );
    await waitFor(tester, quote);
    expect(quote, findsNWidgets(2));
    final kept = pair.b;
    final gone = pair.a;
    await tester.runAsync(
      () => scope!.testing.conversations.deleteMessage(gone.id),
    );
    await tester.tap(find.text(second));
    await waitFor(tester, find.byType(DiscussionPage));
    await settle(tester);
    expect(find.byKey(const ValueKey('discussion-search-bar')), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is DiscussionMessage && w.highlighted && w.message.id == kept.id,
      ),
      findsOneWidget,
    );
    expect(find.textContaining(first, findRichText: true), findsNothing);
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('原话在查找后已删除时，不会定位到别人的解释或另一条消息', (tester) async {
    await openApp(tester);
    const original = '没有交集就一定独立吗？';
    const remaining = '我再看看定义。';
    final target = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      final message = await repo.append(
        id,
        role: MessageRole.user,
        content: original,
      );
      await repo.append(id, role: MessageRole.user, content: remaining);
      return message;
    }))!;
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '没有交集');
    await waitFor(tester, find.text(original));
    await tester.runAsync(
      () => scope!.testing.conversations.deleteMessage(target.id),
    );
    await tester.tap(find.text(original));
    await waitFor(tester, find.textContaining(remaining, findRichText: true));
    await settle(tester);
    expect(find.textContaining(original, findRichText: true), findsNothing);
    expect(find.textContaining('没有找到原消息', findRichText: true), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is DiscussionMessage && w.highlighted),
      findsNothing,
    );
    await tester.binding.handlePopRoute();
    await waitFor(tester, find.text('没有找到‘没有交集’'));
    expect(find.text(original), findsNothing);
  });

  testWidgets('材料在查找后已有更正时，显示当前正文并说明原句已找不到', (tester) async {
    await openApp(tester);
    const current = '如果两事件独立且互斥，至少有一个事件的概率为零。';
    final pageId = (await tester.runAsync(() async {
      final materials = scope!.testing.materials;
      final id = await materials.create(title: '事件的关系');
      return materials.addPage(
        materialId: id,
        pageNo: 1,
        content: '独立和互斥不能同时成立。',
      );
    }))!;
    await tester.tap(find.byKey(const ValueKey('now-search')));
    await settle(tester);
    await submit(tester, 'all', '不能同时成立');
    final item = find.text('事件的关系 · 第 1 页');
    await waitFor(tester, item);
    await tester.runAsync(
      () => scope!.testing.materials.replacePageContent(
        pageId: pageId,
        content: current,
      ),
    );
    await tester.tap(item);
    await waitFor(tester, find.textContaining(current, findRichText: true));
    expect(find.text('当前正文里已找不到这句话'), findsOneWidget);
    expect(find.textContaining('不能同时成立', findRichText: true), findsNothing);
    await tester.binding.handlePopRoute();
    await waitFor(tester, find.text('没有找到‘不能同时成立’'));
    expect(item, findsNothing);
  });

  for (final kind in [MaterialSourceKind.text, MaterialSourceKind.markdown]) {
    testWidgets('从全部查找定位长页里的原句，不附加引文核对结论（${kind.label}）', (tester) async {
      final wide = kind == MaterialSourceKind.markdown;
      await openApp(
        tester,
        size: wide ? const Size(1024, 768) : const Size(390, 844),
      );
      const query = '例 3-2';
      const title = '概率论讲义';
      await tester.runAsync(() async {
        final materials = scope!.testing.materials;
        final id = await materials.create(title: title, kind: kind);
        await materials.addPage(materialId: id, pageNo: 1, content: '第一讲');
        await materials.addPage(
          materialId: id,
          pageNo: 2,
          content:
              '先看例 3-20。\n\n${'样本空间与随机试验。\n\n' * 26}这里要考虑例 3-2。\n\n${'接下来的例子。\n\n' * 12}',
        );
      });
      await tester.tap(find.byKey(const ValueKey('now-search')));
      await settle(tester);
      await submit(tester, 'all', '“$query”');
      await waitFor(tester, find.text('$title · 第 2 页'));
      await tester.tap(find.text('$title · 第 2 页'));
      await waitFor(tester, find.textContaining('这里要考虑', findRichText: true));
      await settle(tester);
      final page = tester.widget<MaterialDetailPage>(
        find.byType(MaterialDetailPage),
      );
      expect(page.pageFrom, 2);
      expect(page.searchText, query);
      expect(page.citationVerified, isNull);
      expect(find.text('原文已核对'), findsNothing);
      expect(find.text('待核实'), findsNothing);
      final reader = find.ancestor(
        of: find.textContaining('这里要考虑', findRichText: true),
        matching: find.byType(SingleChildScrollView),
      );
      expect(tester.getTopLeft(reader.first).dy, greaterThanOrEqualTo(56));
      expect(matchTop(tester, query), inInclusiveRange(60, 690));
      await preview(tester, 'recall-page-${kind.name}');
      expect(tester.takeException(), isNull);
    });
  }
}
