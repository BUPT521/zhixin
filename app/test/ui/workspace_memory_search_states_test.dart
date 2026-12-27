import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/memory_service.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/features/memory_search_panel.dart';
import 'package:zhixin/ui/shared/search_result_widgets.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart' show waitFor;
import 'workspace_support.dart';

/// 记忆查找：空库与无命中时的说法、筛选条件的清除、来源行与命中片段，
/// 以及读不到结果与删除之后的可撤销写回。
void main() {
  registerWorkspaceTests();

  /// 推进到页面读取、回填与提示都落定，但不清掉提示条。
  Future<void> waitForReceipt(WidgetTester tester) async {
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));
  }

  /// 装好应用并推进到记忆页；查找页要在数据写好之后再进，面板只在打开时查一次。
  Future<void> openMemoryPage(WidgetTester tester) async {
    await openApp(tester, size: const Size(390, 1600));
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MemoryPage()));
    await settle(tester);
  }

  Future<void> openSearch(WidgetTester tester) async {
    await tester.tap(find.byIcon(FLucideIcons.search));
    await settle(tester);
    expect(find.byType(MemorySearchPanel), findsOneWidget);
  }

  Finder searchField() => find.descendant(
    of: find.byKey(const ValueKey('memory-search-field')),
    matching: find.byType(EditableText),
  );

  /// 直接写一行记忆；[link] 是站内链接，按它补一行 `link`。
  Future<void> seedMemory(
    WidgetTester tester, {
    required String id,
    required String content,
    bool isPinned = false,
    String? validUntil,
    String? deletedAt,
    String? link,
  }) async {
    await tester.runAsync(() async {
      await insertRow(scope!.testing.db, 'memory', {
        'id': id,
        'content': content,
        'is_pinned': isPinned ? 1 : 0,
        'valid_until': validUntil,
        'created_at': '2026-11-10 09:00:00',
        'updated_at': '2026-11-10 09:00:00',
        'deleted_at': deletedAt,
      });
      if (link != null) {
        final uri = Uri.parse(link);
        await insertRow(scope!.testing.db, 'link', {
          'id': 'link-$id',
          'kind': 'origin',
          'source_table': 'memory',
          'source_id': id,
          'target_table': uri.host,
          'target_id': uri.pathSegments.single,
          'created_at': '2026-11-10 09:00:00',
          'updated_at': '2026-11-10 09:00:00',
        });
      }
    });
    await settle(tester);
  }

  /// 打开标题栏的筛选面板并点中一项；面板收起之后等重查结束。
  Future<void> selectOption(WidgetTester tester, String option) async {
    await tester.tap(find.byKey(const ValueKey('memory-search-filter-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last);
    await settle(tester);
  }

  Finder undoButton() => find.widgetWithText(forui.FButton, '撤销');

  testWidgets('空库时给出记忆空态，只选筛选时说明没有符合条件的记忆', (tester) async {
    await openMemoryPage(tester);
    await openSearch(tester);

    // 默认条件下列出的就是全部有效记忆；库是空的，用记忆自己的空态。
    expect(find.text('还没有学习记忆'), findsOneWidget);
    expect(find.textContaining('经你确认后才会保存'), findsOneWidget);
    await tester.tap(find.text('添加记忆'));
    await settle(tester);
    expect(find.text('记一条'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await settle(tester);

    // 点中已经生效的那一项不重复查询，面板照常收起。
    await selectOption(tester, '全部记忆');
    expect(find.text('还没有学习记忆'), findsOneWidget);

    // 只选筛选、不输关键词：空态换成可清除筛选的那一张卡。
    await selectOption(tester, '仅置顶常驻');
    expect(find.text('没有找到符合条件的记忆'), findsOneWidget);
    expect(find.text('仅置顶常驻'), findsOneWidget);
    expect(find.text('添加记忆'), findsNothing);
    expect(find.text('还没有学习记忆'), findsNothing);

    // 没有关键词时清除筛选，回到默认列表。
    await tester.tap(find.widgetWithText(forui.FButton, '清除筛选'));
    await settle(tester);
    expect(find.text('还没有学习记忆'), findsOneWidget);
    expect(find.text('仅置顶常驻'), findsNothing);
    await tester.tap(find.text('添加记忆'));
    await settle(tester);
    await tester.enterText(find.byType(EditableText).last, '先从定义讲起');
    await tester.tap(find.text('保存'));
    await waitForReceipt(tester);
    expect(find.text('先从定义讲起'), findsOneWidget);
    expect(find.text('还没有学习记忆'), findsNothing);
    await tester.tap(undoButton());
    await waitForReceipt(tester);
    expect(find.text('还没有学习记忆'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关键词没有命中时说明查的是什么，带筛选时可以说清条件再清除', (tester) async {
    await openMemoryPage(tester);
    await seedMemory(
      tester,
      id: 'memory-1',
      isPinned: true,
      content: '全局偏好：先看例题',
    );
    await seedMemory(tester, id: 'memory-2', content: '目标困难：漏主对角');
    await openSearch(tester);

    await tester.enterText(searchField(), '泰勒展开');
    await settle(tester);
    expect(find.text('记忆里没有找到‘泰勒展开’'), findsOneWidget);
    expect(find.text('可以换一个关键词再试。'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '清除筛选'), findsNothing);

    // 已选条件只出现一次，空结果可以直接清除筛选。
    await selectOption(tester, '仅置顶常驻');
    expect(find.text('记忆里没有找到‘泰勒展开’'), findsOneWidget);
    expect(find.textContaining('仅置顶常驻'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '清除筛选'));
    await settle(tester);
    // 只清筛选，保留原关键词。
    expect(find.text('仅置顶常驻'), findsNothing);
    expect(find.text('记忆里没有找到‘泰勒展开’'), findsOneWidget);
    expect(searchFieldText(tester), '泰勒展开');
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源行按链接类型写出来源，长正文按命中的关键词截出片段', (tester) async {
    await openMemoryPage(tester);
    // 讨论来源要写出来源讨论的标题，先建一条真实的讨论。
    final conversationId = await tester.runAsync(() async {
      final id = await scope!.testing.conversations.create(title: '矩阵');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '矩阵先给例子',
      );
      return id;
    });
    await seedMemory(
      tester,
      id: 'memory-question',
      content: '来自题目的记忆',
      link: 'zhixin://question/question-1',
    );
    await seedMemory(
      tester,
      id: 'memory-conversation',
      content: '来自讨论的记忆',
      link: 'zhixin://conversation/$conversationId',
    );
    await seedMemory(
      tester,
      id: 'memory-attempt',
      content: '来自作答的记忆',
      link: 'zhixin://attempt/attempt-1',
    );
    await seedMemory(
      tester,
      id: 'memory-material',
      content: '来自材料页的记忆',
      link: 'zhixin://material_page/page-1',
    );
    await seedMemory(
      tester,
      id: 'memory-tag',
      content: '来自标签的记忆',
      link: 'zhixin://tag/tag-1',
    );
    await seedMemory(
      tester,
      id: 'memory-plan',
      content: '来自待办的记忆',
      link: 'zhixin://plan_item/plan-1',
    );
    await seedMemory(
      tester,
      id: 'memory-message',
      content: '来自消息的记忆',
      link: 'zhixin://message/message-1',
    );
    await seedMemory(
      tester,
      id: 'memory-memory',
      content: '来自另一条记忆的记忆',
      link: 'zhixin://memory/memory-source',
    );
    await seedMemory(
      tester,
      id: 'memory-expired',
      content: '已经过期的记忆',
      validUntil: '2020-01-01T00:00:00.000Z',
    );
    // 关键词落在正文末尾：片段前面补省略号，后面不补。
    await seedMemory(tester, id: 'memory-short', content: '把秩算错的情形');
    // 正文超过片段半径时，命中位置前后各取一段，两端补省略号。
    final longContent = '${'配' * 70}矩阵特征值${'备' * 70}';
    await seedMemory(tester, id: 'memory-long', content: longContent);
    await openSearch(tester);

    expect(find.text('讨论 · 矩阵'), findsOneWidget);
    // 题目、作答、材料页和消息找不到目标；其他三类链接暂时不能打开。
    expect(find.text('来源已删除'), findsNWidgets(4));
    expect(find.text('来源暂时无法打开'), findsNWidgets(3));
    // 过期的条目在查找结果里同样标出来。
    expect(find.text('已过期'), findsOneWidget);

    await tester.enterText(searchField(), '矩阵特征值');
    await settle(tester);

    final snippet = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(SearchResultRow),
            matching: find.byType(Text),
          ),
        )
        .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
        .firstWhere((text) => text.contains('矩阵特征值'));
    expect(snippet.startsWith('…'), isTrue, reason: '命中位置之前还有正文');
    expect(snippet.endsWith('…'), isTrue, reason: '命中位置之后还有正文');
    expect(snippet, contains('矩阵特征值'));

    await tester.enterText(searchField(), '情形');
    await settle(tester);
    final tail = tester
        .widgetList<Text>(
          find.descendant(
            of: find.byType(SearchResultRow),
            matching: find.byType(Text),
          ),
        )
        .map((text) => text.data ?? text.textSpan?.toPlainText() ?? '')
        .firstWhere((text) => text.contains('情形'));
    expect(tail.endsWith('…'), isFalse, reason: '命中位置之后没有正文');
    expect(tester.takeException(), isNull);
  });

  testWidgets('长期记忆重新读取来源失败时隐藏旧摘录，来源恢复后重新显示', (tester) async {
    await openApp(tester);
    final conversation = (await tester.runAsync(() async {
      final data = scope!.testing;
      final id = await data.conversations.create(title: '原来的讨论');
      final message = await data.conversations.append(
        id,
        role: MessageRole.user,
        content: '我的原话在这里。',
      );
      await data.memories.create(
        content: '记忆正文仍然可用。',
        link: ZhixinLink.conversation(id, messageId: message.id),
      );
      return id;
    }))!;
    final service = _FlakyMemoryService(scope!.memory.edit)..failSearch = false;
    replaceMemoryService(service);
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MemoryPage()));
    await settle(tester);
    final excerpt = find.textContaining('我的原话在这里。');
    expect(excerpt, findsOneWidget);
    service.failOrigins = true;
    await tester.runAsync(
      () => scope!.testing.conversations.delete(conversation),
    );
    await waitFor(tester, find.text('来源暂时无法读取'));
    await settle(tester);
    expect(excerpt, findsNothing);
    expect(find.textContaining('原来的讨论'), findsNothing);
    expect(find.text('记忆正文仍然可用。'), findsOneWidget);
    expect(find.textContaining('读取记忆来源没有完成'), findsOneWidget);
    service.failOrigins = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await tester.pump();
    expect(excerpt, findsNothing);
    await waitFor(tester, find.text('来源已删除'));
    await tester.runAsync(
      () => scope!.testing.conversations.restore(conversation),
    );
    await waitFor(tester, excerpt);
    expect(find.text('来源已删除'), findsNothing);
    scope!.dataVersion.value++;
    await tester.pump();
    expect(excerpt, findsNothing);
    expect(find.text('记忆正文仍然可用。'), findsNothing);
    await waitFor(tester, excerpt);
  });

  for (final preview in [false, true]) {
    testWidgets('${preview ? "全部预览" : "记忆查找"}区分来源读失败和已删除，重试只补读出处', (
      tester,
    ) async {
      await openMemoryPage(tester);
      for (final id in ['unread', 'missing', 'ready']) {
        final target = id == 'missing'
            ? 'missing'
            : await tester.runAsync(
                () => scope!.testing.conversations.create(
                  title: id == 'ready' ? '已知讨论' : '重读的讨论',
                ),
              );
        await seedMemory(
          tester,
          id: 'memory-$id',
          content: '记忆正文$id',
          link: 'zhixin://conversation/$target',
        );
      }
      final sources = _FlakyMemoryService(scope!.memory.edit)
        ..failSearch = false
        ..failOrigins = true;
      replaceMemoryService(sources);
      await openSearch(tester);
      if (preview) {
        await tester.enterText(searchField(), '记忆正文');
        await tester.tap(find.byKey(const ValueKey('search-range-all')));
        await settle(tester);
      }
      expect(find.text('来源已删除'), findsNothing);
      expect(find.text('来源暂时无法读取'), findsNWidgets(3));
      expect(find.textContaining('读取记忆来源没有完成'), findsOneWidget);
      expect(find.textContaining('内部异常详情'), findsNothing);
      expect(find.textContaining('已知讨论'), findsNothing);
      expect(
        find.byKey(const ValueKey('memory-search-row-memory-unread')),
        findsOneWidget,
      );

      sources.originReads.clear();
      sources.failOrigins = false;
      sources.failSearch = true;
      await tester.tap(find.widgetWithText(forui.FButton, '重试'));
      await settle(tester);

      expect(sources.originReads.single, {
        'memory-unread',
        'memory-ready',
        'memory-missing',
      });
      expect(find.text('来源暂时无法读取'), findsNothing);
      expect(find.textContaining('读取记忆来源没有完成'), findsNothing);
      expect(find.text('来源已删除'), findsOneWidget);
      expect(find.text('讨论 · 已知讨论'), findsOneWidget);
      expect(find.text('讨论 · 重读的讨论'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('查找读不出来时说明原因，重试之后重新列出结果', (tester) async {
    await openApp(tester, size: const Size(390, 1600));
    await seedMemory(tester, id: 'memory-1', content: '已经保存的记忆');

    // 置换成查找失败的替身：面板首查报错，点重试之后恢复转发真实服务。
    final failing = _FlakyMemoryService(scope!.memory.edit);
    replaceMemoryService(failing);
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MemoryPage()));
    await settle(tester);
    await tester.tap(find.byIcon(FLucideIcons.search));
    await settle(tester);

    expect(find.text('查找记忆没有完成，请重试。'), findsOneWidget);
    expect(find.text('已经保存的记忆'), findsNothing);

    failing.failSearch = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await settle(tester);
    expect(find.text('已经保存的记忆'), findsOneWidget);
    expect(find.textContaining('查找记忆没有完成'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('在查找结果里删除一条记忆，提示条上的撤销把它找回来', (tester) async {
    await openMemoryPage(tester);
    await seedMemory(tester, id: 'memory-1', content: '要删掉的记忆');
    await seedMemory(tester, id: 'memory-2', content: '另一条记忆');
    await openSearch(tester);

    await tester.longPress(find.text('要删掉的记忆'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    await settle(tester);
    expect(find.text('删除这条记忆'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    await waitForReceipt(tester);

    expect(find.text('要删掉的记忆'), findsNothing);
    expect(find.text('另一条记忆'), findsOneWidget);
    expect(find.text('已删除这条记忆'), findsOneWidget);

    // 撤销之后按当前条件重查一次，被删的那条回到结果里。
    await tester.tap(undoButton());
    await waitForReceipt(tester);
    expect(find.text('要删掉的记忆'), findsOneWidget);
    final restored = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-1'),
    );
    expect(restored!.deleted, isFalse);
    await clearToasts(tester);
  });

  testWidgets('筛到已删除的记忆点一下就能恢复，恢复之后回到有效列表', (tester) async {
    await openMemoryPage(tester);
    await seedMemory(tester, id: 'memory-active', content: '还在用的记忆');
    await seedMemory(
      tester,
      id: 'memory-deleted',
      content: '已经删掉的记忆',
      deletedAt: '2026-11-11 09:00:00',
    );
    await openSearch(tester);

    await selectOption(tester, '已删除');
    expect(find.text('已经删掉的记忆'), findsOneWidget);
    expect(find.text('已删除'), findsWidgets);
    expect(find.text('还在用的记忆'), findsNothing);

    // 已删除条目没有修改与删除入口，点一下就是恢复。
    await tester.tap(find.text('已经删掉的记忆'));
    await waitForReceipt(tester);
    expect(find.text('已恢复这条记忆'), findsOneWidget);
    expect(find.text('已经删掉的记忆'), findsNothing, reason: '已删除筛选下不再有它');
    await clearToasts(tester);

    await selectOption(tester, '有效与已过期');
    expect(find.text('已经删掉的记忆'), findsOneWidget);
    expect(find.text('还在用的记忆'), findsOneWidget);
    final restored = await tester.runAsync(
      () => scope!.testing.memories.byId('memory-deleted'),
    );
    expect(restored!.deleted, isFalse);
    expect(tester.takeException(), isNull);
  });
}

/// 查找输入框里的文字。
String searchFieldText(WidgetTester tester) => tester
    .widget<EditableText>(
      find.descendant(
        of: find.byKey(const ValueKey('memory-search-field')),
        matching: find.byType(EditableText),
      ),
    )
    .controller
    .text;

/// 只替换记忆或来源读取服务，其余服务保持原样。
void replaceMemoryService(MemoryService memory) {
  final current = scope!.services;
  scope!.testing.replaceServices(
    AppServices(
      chat: current.chat,
      study: current.study,
      library: current.library,
      memory: MemoryServices(edit: memory),
      settings: current.settings,
      data: current.data,
      account: current.account,
    ),
  );
}

/// 记忆查找替身：首查可以按用例设置成报错，其余访问照常转发。
class _FlakyMemoryService extends MemoryService {
  _FlakyMemoryService(MemoryService inner)
    : super(
        inner.repository,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
      );

  bool failSearch = true;
  bool failOrigins = false;
  final originReads = <Set<String>>[];

  @override
  Future<MemoryOrigins> origins(Set<String> ids) async {
    originReads.add(ids);
    if (failOrigins) throw StateError('内部异常详情');
    return super.origins(ids);
  }

  @override
  Future<PagedResult<Memory>> search(
    MemorySearchQuery query, {
    int offset = 0,
    int pageSize = kSearchPageSize,
  }) async {
    if (failSearch) throw StateError('测试注入：记忆查找失败');
    return super.search(query, offset: offset, pageSize: pageSize);
  }
}
