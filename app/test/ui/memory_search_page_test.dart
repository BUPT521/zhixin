import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/features/memory_search_panel.dart';
import 'package:zhixin/ui/shared/search_result_widgets.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 记忆查找：按正文、类别、适用范围与状态筛选，结果带着来源与有效期，
/// 并沿用记忆页的修改、删除与过期恢复入口。
void main() {
  registerWorkspaceTests();

  /// 推进到所有读取、回填与过渡动画结束。
  ///
  /// 等的是应用自己的访问队列：页面读取都排在应用根上，队列清空之后再画几帧，
  /// 不再按固定时长反复等。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

  Future<T> seed<T>(WidgetTester tester, Future<T> Function() action) async {
    final result = await tester.runAsync(action);
    await settle(tester);
    return result as T;
  }

  /// 直接写一行记忆。
  Future<void> insertMemory(
    WidgetTester tester, {
    required String id,
    required String content,
    bool isPinned = false,
    String? goalId,
    String? materialId,
    String? validUntil,
    String sourceKind = 'user',
    String? sourceId,
    String? deletedAt,
  }) async {
    await seed(tester, () async {
      await insertRow(scope!.testing.db, 'memory', {
        'id': id,
        'goal_id': goalId,
        'material_id': materialId,
        'content': content,
        'is_pinned': isPinned ? 1 : 0,
        'valid_until': validUntil,
        'source_kind': sourceKind,
        'source_id': sourceId,
        'created_at': '2026-11-10 09:00:00',
        'updated_at': '2026-11-10 09:00:00',
        'deleted_at': deletedAt,
      });
    });
  }

  Future<void> openApp(
    WidgetTester tester, {
    Size size = const Size(390, 1600),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  /// 从记忆页标题栏的查找入口进入，顺带核对入口本身。
  Future<void> openSearch(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => const MemoryPage()));
    await settle(tester);
    await tester.tap(find.byIcon(FLucideIcons.search));
    await settle(tester);
    expect(find.byType(MemorySearchPanel), findsOneWidget);
  }

  Finder searchField() => find.descendant(
    of: find.byKey(const ValueKey('memory-search-field')),
    matching: find.byType(EditableText),
  );

  /// 打开标题栏的筛选面板并点中一项；面板收起之后等重查结束。
  ///
  /// 结果卡片上也可能有同名文字（例如类别“语义”），面板在结果之上，取最后
  /// 命中的那一枚。
  Future<void> selectOption(WidgetTester tester, String option) async {
    await tester.tap(find.byKey(const ValueKey('memory-search-filter-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(option).last);
    await settle(tester);
  }

  Finder tileOf(String content) => find.ancestor(
    of: find.text(content),
    matching: find.byType(SearchResultRow),
  );

  Future<void> openTileMenu(WidgetTester tester, String content) async {
    await tester.tap(
      find.descendant(
        of: tileOf(content),
        matching: find.byIcon(FLucideIcons.ellipsis),
      ),
    );
    await settle(tester);
  }

  testWidgets('默认列出有效与已过期，结果带来源、有效期与编辑入口', (tester) async {
    await openApp(tester);

    final goalId = await seed(
      tester,
      () => scope!.testing.tasks.createGoal(title: '概率论期末'),
    );
    final materialId = await seed(
      tester,
      () => scope!.testing.materials.create(title: '线性代数讲义'),
    );
    await insertMemory(
      tester,
      id: 'memory-1',
      isPinned: true,
      content: '先给提示，再看完整解答',
      validUntil: '2030-01-01T00:00:00',
    );
    await insertMemory(
      tester,
      id: 'memory-2',
      content: '容易漏加主对角元素',
      goalId: goalId,
      sourceKind: 'attempt',
      sourceId: 'attempt-0001',
    );
    await insertMemory(
      tester,
      id: 'memory-3',
      content: '第 8 题独立完成',
      materialId: materialId,
      sourceKind: 'conversation',
      sourceId: 'conv-0001',
    );
    await insertMemory(
      tester,
      id: 'memory-4',
      content: '过期的困难记忆',
      validUntil: '2020-01-01T00:00:00',
    );

    await openSearch(tester);

    // 空查询仍按默认范围列出条目，并说明当前显示的是哪部分记忆。
    expect(find.textContaining('没有输入关键词，先列出有效与已过期的记忆'), findsOneWidget);
    expect(find.text('先给提示，再看完整解答'), findsOneWidget);
    expect(find.text('过期的困难记忆'), findsOneWidget);

    expect(find.text('置顶'), findsWidgets);
    expect(find.text('你说的'), findsWidgets);
    expect(find.textContaining('来自作答'), findsOneWidget);
    expect(find.textContaining('来自讨论'), findsOneWidget);
    // 来源行写日期与来源类型：作答条目写“来自 11月10日 作答”。
    expect(find.text('来自 11月10日 作答'), findsOneWidget);
    expect(find.text('来自 11月10日 讨论'), findsOneWidget);
    expect(find.textContaining('有效期：有效至 2030-01-01'), findsOneWidget);
    expect(find.textContaining('目标：概率论期末'), findsOneWidget);
    expect(find.text('已过期'), findsOneWidget);

    // 修改入口沿用记忆页的弹窗；取消之后结果不动。
    await openTileMenu(tester, '先给提示，再看完整解答');
    expect(find.text('修改'), findsOneWidget);
    await tester.tap(find.text('修改'));
    await settle(tester);
    expect(find.text('修改记忆'), findsOneWidget);
    // 查找页顶栏也有“取消”，这里点弹窗自己的取消。
    await tester.tap(find.text('取消').last);
    await settle(tester);
    expect(find.text('先给提示，再看完整解答'), findsOneWidget);

    // 过期条目可以主动查看并恢复，恢复入口打开现有的日期选择。
    await openTileMenu(tester, '过期的困难记忆');
    expect(find.text('恢复（延长有效期）'), findsOneWidget);
    await tester.tap(find.text('恢复（延长有效期）'));
    await settle(tester);
    expect(find.text('选择日期'), findsOneWidget);
    await tester.tap(find.text('取消').last);
    await settle(tester);

    expect(tester.takeException(), isNull);
  });

  testWidgets('按正文、类别与适用范围筛选，结果只保留命中的记忆', (tester) async {
    await openApp(tester);

    final goalId = await seed(
      tester,
      () => scope!.testing.tasks.createGoal(title: '概率论期末'),
    );
    final materialId = await seed(
      tester,
      () => scope!.testing.materials.create(title: '线性代数讲义'),
    );
    await insertMemory(
      tester,
      id: 'memory-global',
      isPinned: true,
      content: '全局偏好：先看例题',
    );
    await insertMemory(
      tester,
      id: 'memory-goal',
      content: '目标困难：漏主对角',
      goalId: goalId,
    );
    await insertMemory(
      tester,
      id: 'memory-procedural',
      content: '材料进展：独立完成第 8 题',
      materialId: materialId,
    );
    await insertMemory(
      tester,
      id: 'memory-material',
      content: '材料困难：把秩算错',
      materialId: materialId,
    );

    await openSearch(tester);

    // 正文关键词。
    await tester.enterText(searchField(), '主对角');
    await settle(tester);
    expect(find.text('目标困难：漏主对角'), findsOneWidget);
    expect(find.text('全局偏好：先看例题'), findsNothing);
    expect(find.text('材料困难：把秩算错'), findsNothing);

    await tester.enterText(searchField(), '');
    await settle(tester);

    // 置顶筛选：选中“仅置顶常驻”之后只剩置顶条目。
    expect(
      find.byKey(const ValueKey('memory-search-filter-entry')),
      findsOneWidget,
    );
    await selectOption(tester, '仅置顶常驻');
    expect(find.text('全局偏好：先看例题'), findsOneWidget);
    expect(find.text('目标困难：漏主对角'), findsNothing);
    expect(find.text('材料进展：独立完成第 8 题'), findsNothing);
    expect(find.text('材料困难：把秩算错'), findsNothing);
    await selectOption(tester, '全部记忆');

    // 适用范围叠加：目标范围只保留这一范围的条目。
    await selectOption(tester, '目标：概率论期末');
    expect(find.text('目标困难：漏主对角'), findsOneWidget);
    expect(find.text('材料困难：把秩算错'), findsNothing);
    expect(find.text('全局偏好：先看例题'), findsNothing);

    // 换材料范围，两个材料内的记忆重新出现。
    await selectOption(tester, '材料：线性代数讲义');
    expect(find.text('材料困难：把秩算错'), findsOneWidget);
    expect(find.text('目标困难：漏主对角'), findsNothing);

    // 清除范围之后回到默认结果：全部记忆都回来。
    await selectOption(tester, '全部范围');
    expect(find.text('材料进展：独立完成第 8 题'), findsOneWidget);
    expect(find.text('材料困难：把秩算错'), findsOneWidget);
    expect(find.text('全局偏好：先看例题'), findsOneWidget);

    expect(tester.takeException(), isNull);
  });

  testWidgets('筛到已删除可查看并直接恢复记忆', (tester) async {
    await openApp(tester);

    await insertMemory(tester, id: 'memory-active', content: '仍在使用的记忆');
    await insertMemory(
      tester,
      id: 'memory-deleted',
      content: '已经删掉的记忆',
      deletedAt: '2026-11-11 09:00:00',
    );

    await openSearch(tester);
    await selectOption(tester, '已删除');

    expect(find.text('已经删掉的记忆'), findsOneWidget);
    expect(find.text('仍在使用的记忆'), findsNothing);

    await selectOption(tester, '有效与已过期');
    expect(find.text('仍在使用的记忆'), findsOneWidget);
    expect(find.text('已经删掉的记忆'), findsNothing);

    expect(tester.takeException(), isNull);
  });

  testWidgets('超过 40 条命中时可以一直翻到最早一条', (tester) async {
    await openApp(tester, size: const Size(390, 1400));

    await seed(tester, () async {
      for (var index = 1; index <= 45; index++) {
        await insertRow(scope!.testing.db, 'memory', {
          'id': 'memory-page-$index',
          'content': '翻页记忆 ${index.toString().padLeft(2, '0')}',
          'source_kind': 'user',
          'created_at': '2026-11-10 09:00:00',
          'updated_at': '2026-11-10 09:00:00',
        });
      }
    });

    await openSearch(tester);
    await tester.enterText(searchField(), '翻页记忆');
    await settle(tester);

    expect(find.text('翻页记忆 45'), findsOneWidget);
    expect(find.text('翻页记忆 01'), findsNothing);

    // 顶栏搜索框与范围胶囊各有一个横向 Scrollable，这里只取竖排的结果列表。
    final scrollable = find
        .descendant(
          of: find.byType(MemorySearchPanel),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is Scrollable &&
                widget.axisDirection == AxisDirection.down,
          ),
        )
        .last;
    // 一页 20 条，45 条命中要再取两页；滚到接近底部时列表自动读下一页。
    for (
      var round = 0;
      round < 40 && find.text('翻页记忆 01').evaluate().isEmpty;
      round++
    ) {
      await tester.drag(scrollable, const Offset(0, -400));
      await settle(tester);
    }
    expect(find.text('翻页记忆 01'), findsOneWidget);
    for (
      var round = 0;
      round < 20 && find.text('已经到最后一条').evaluate().isEmpty;
      round++
    ) {
      await tester.drag(scrollable, const Offset(0, -300));
      await settle(tester);
    }
    expect(find.text('已经到最后一条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快速改条件时只显示最后一次查询的结果', (tester) async {
    await openApp(tester);

    await insertMemory(tester, id: 'memory-old', content: '旧条件命中的记忆');
    await insertMemory(tester, id: 'memory-new', content: '新条件命中的记忆');

    await openSearch(tester);

    // 两次输入之间只推一帧，让第一次搜索还可能在路上；最终只留下第二次结果。
    await tester.enterText(searchField(), '旧条件');
    await tester.pump();
    await tester.enterText(searchField(), '新条件');
    await settle(tester);

    expect(find.text('新条件命中的记忆'), findsOneWidget);
    expect(find.text('旧条件命中的记忆'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('进入页面后自动聚焦，点清除按钮立即恢复默认列表', (tester) async {
    await openApp(tester);

    await insertMemory(tester, id: 'memory-a', content: '全局偏好：先看例题');
    await insertMemory(tester, id: 'memory-b', content: '目标困难：漏主对角');

    await openSearch(tester);
    final fieldWrapper = find.byKey(const ValueKey('memory-search-field'));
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
    expect(
      tester.widget<EditableText>(searchField()).focusNode.hasFocus,
      isTrue,
    );

    await tester.enterText(searchField(), '主对角');
    await settle(tester);
    expect(find.text('目标困难：漏主对角'), findsOneWidget);
    expect(find.text('全局偏好：先看例题'), findsNothing);
    expect(clearButton, findsOneWidget);

    await tester.tap(clearButton);
    await settle(tester);
    expect(tester.widget<EditableText>(searchField()).controller.text, isEmpty);
    expect(clearButton, findsNothing);
    expect(find.text('全局偏好：先看例题'), findsOneWidget);
    expect(find.text('目标困难：漏主对角'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
