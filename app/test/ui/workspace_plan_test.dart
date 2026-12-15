import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/discussion_page.dart';
import 'package:zhixin/ui/records_page.dart';
import 'package:zhixin/ui/workspace_widgets.dart';
import 'package:zhixin/ui/zhixin_header.dart';
import 'package:zhixin/ui/zhixin_segmented.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  /// 把面板里的一项滚进可见范围再点：目标可能有很多个，排在三组的最后。
  Future<void> tapSheetOption(WidgetTester tester, Key option) async {
    final finder = find.byKey(option);
    final size = tester.view.physicalSize;
    final ratio = tester.view.devicePixelRatio;
    final height = size.height / ratio;
    for (var round = 0; round < 6; round++) {
      final rect = tester.getRect(finder);
      if (rect.top > 80 && rect.bottom < height - 24) break;
      await tester.dragFrom(
        Offset(size.width / ratio / 2, height - 120),
        const Offset(0, -220),
      );
      await tester.pumpAndSettle();
    }
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  /// 在安排页打开标题栏的筛选面板；面板与记录页同一套，选中一项即生效并收起。
  Future<void> choosePlanFilter(WidgetTester tester, Key option) async {
    await tester.tap(find.byKey(const ValueKey('plan-filter-entry')));
    await tester.pumpAndSettle();
    await tapSheetOption(tester, option);
    await settle(tester);
  }

  /// 从面板标题右侧的“清除”清掉全部筛选。
  Future<void> clearPlanFilter(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('plan-filter-entry')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('plan-filter-clear')));
    await tester.pumpAndSettle();
    await settle(tester);
  }

  testWidgets('安排页标题栏的筛选按状态、目标与截止日期收窄列表', (tester) async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day, 12);
    await openApp(tester);
    final goals = await tester.runAsync(() async {
      final goalA = await scope!.testing.tasks.createGoal(title: '概率论期末');
      final goalB = await scope!.testing.tasks.createGoal(title: '线性代数作业');
      await scope!.testing.tasks.createItem(
        title: '目标甲的练习',
        goalId: goalA,
        dueAt: today,
      );
      await scope!.testing.tasks.createItem(title: '目标乙的练习', goalId: goalB);
      final done = await scope!.testing.tasks.createItem(
        title: '已经做完的事项',
        goalId: goalB,
      );
      await scope!.study.plan.setStatus(done, PlanItemStatus.done);
      return (goalA: goalA, goalB: goalB);
    });

    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);
    expect(find.text('目标甲的练习'), findsOneWidget);
    expect(find.text('目标乙的练习'), findsOneWidget);
    expect(find.text('显示已完成（1）'), findsOneWidget);

    // 目标归属：只留这个目标的事项，已完成按同一份条件算，所以入口随之消失。
    await choosePlanFilter(
      tester,
      ValueKey('plan-filter-goal-${goals!.goalA}'),
    );
    expect(find.text('目标甲的练习'), findsOneWidget);
    expect(find.text('目标乙的练习'), findsNothing);
    expect(find.text('已经做完的事项'), findsNothing);
    expect(find.textContaining('显示已完成'), findsNothing);
    expect(
      tester
          .widget<ZhixinHeaderAction>(
            find.byKey(const ValueKey('plan-filter-entry')),
          )
          .active,
      isTrue,
    );
    expect(find.textContaining('当前筛选：目标：'), findsOneWidget);

    // 再叠一个“已完成”：这个目标下一条都没有，空态给出清除出口。
    await choosePlanFilter(tester, const ValueKey('plan-filter-status-done'));
    expect(find.text('没有符合筛选的事项'), findsOneWidget);
    await tester.tap(find.text('清除筛选'));
    await settle(tester);
    expect(find.text('目标甲的练习'), findsOneWidget);
    expect(find.text('目标乙的练习'), findsOneWidget);

    // 状态筛到已完成时直接列出已完成，不再摆展开入口。
    await choosePlanFilter(tester, const ValueKey('plan-filter-status-done'));
    expect(find.text('已经做完的事项'), findsOneWidget);
    expect(find.text('目标甲的练习'), findsNothing);
    expect(find.text('目标乙的练习'), findsNothing);
    expect(find.textContaining('显示已完成'), findsNothing);

    // 面板标题右侧的“清除”把三组条件一起清掉；已完成已经展开过，保持展开。
    await clearPlanFilter(tester);
    expect(find.textContaining('当前筛选：'), findsNothing);
    expect(find.text('目标甲的练习'), findsOneWidget);
    expect(find.text('目标乙的练习'), findsOneWidget);
    expect(find.text('已经做完的事项'), findsOneWidget);

    // 截止日期：只有今天截止的那一条留下，换成明天就没有命中。
    await choosePlanFilter(tester, const ValueKey('plan-filter-day-today'));
    expect(find.text('目标甲的练习'), findsOneWidget);
    expect(find.text('目标乙的练习'), findsNothing);
    await choosePlanFilter(tester, const ValueKey('plan-filter-day-tomorrow'));
    expect(find.text('没有符合筛选的事项'), findsOneWidget);
    await clearPlanFilter(tester);
    expect(find.text('目标乙的练习'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('事项可定位来源讨论与材料原文', (tester) async {
    await openApp(tester);
    final data = await tester.runAsync(() async {
      final material = await scope!.library.material.create(
        title: '微积分讲义',
        kind: MaterialKind.text,
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 3,
        content: '导数描述函数在一点附近的变化率。',
      );
      final conversation = await scope!.chat.discussion.createConversation(
        title: '理解变化率',
        materialId: material,
        pageNo: 3,
      );
      final item = await scope!.testing.tasks.createItem(
        title: '练习导数定义',
        conversationId: conversation,
        note: '阅读第 3 页后独立写出定义，解释差商与极限的关系',
        estMinutes: 20,
      );
      await scope!.testing.tasks.createItem(title: '另一项任务');
      return (conversation: conversation, item: item);
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await preview(tester, 'plan');
    await tester.tap(find.text('事项'));
    await settle(tester);
    await tester.tap(find.text('练习导数定义'));
    await settle(tester);
    await preview(tester, 'item-detail');
    await tester.tap(find.text('返回来源讨论'));
    await settle(tester);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      data!.conversation,
    );
    await tester.tap(discussionMoreMenu());
    await settle(tester);
    await tester.tap(find.text('查看原文'));
    await settle(tester);
    expect(find.text('导数描述函数在一点附近的变化率。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切页签时旧页签整幅滑出，新页签从屏幕右边缘进来', (tester) async {
    await openApp(tester);
    await tester.tap(find.text('安排').last.hitTestable());
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);

    Finder layer(int tab) =>
        find.byKey(ValueKey('plan-tab-layer-$tab'), skipOffstage: false);
    Finder inLayer(int tab, String text) => find.descendant(
      of: layer(tab),
      matching: find.text(text, skipOffstage: false),
      skipOffstage: false,
    );

    // 屏宽 390，页面边距 24：新页从屏幕右边缘之外开始，不是从版心右边界开始。
    await tester.tap(find.text('目标'));
    await tester.pump();
    expect(
      tester.getTopLeft(inLayer(1, '学习目标')).dx,
      moreOrLessEquals(390 + 24, epsilon: 0.5),
    );

    // 动画走完之前旧页已经整幅滑到屏幕左边缘之外，右端的“新建”不再停在边距里。
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.getTopRight(inLayer(0, '新建')).dx, lessThanOrEqualTo(0));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(inLayer(1, '学习目标')).dx, moreOrLessEquals(24));
    expect(tester.takeException(), isNull);
  });

  testWidgets('已完成事项滚动时自动续读，切回事项页签时保留滚动位置', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      for (var i = 0; i < 32; i++) {
        final id = await scope!.testing.tasks.createItem(title: '已完成事项 $i');
        await scope!.study.plan.setStatus(id, PlanItemStatus.done);
      }
    });

    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byKey(const PageStorageKey<String>('plan-tab-1')),
          matching: find.byType(Scrollable),
        )
        .first;
    final toggle = find.text('显示已完成（32）');
    await tester.tap(toggle);
    await settle(tester);
    expect(find.text('已完成事项 31'), findsOneWidget);
    // 第一页是最近 30 项（31 到 2）；接着的一页还没读，1 与 0 不在列表里。
    expect(find.text('已完成事项 1'), findsNothing);
    expect(find.byType(LoadMoreFooter), findsNothing);

    await tester.scrollUntilVisible(
      find.text('已完成事项 2'),
      350,
      scrollable: scrollable,
    );
    await settle(tester);
    await tester.drag(scrollable, const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(find.text('已完成事项 0').hitTestable(), findsOneWidget);
    expect(find.text('已完成事项 1').hitTestable(), findsOneWidget);
    expect(find.byType(LoadMoreFooter), findsNothing);

    final offset = tester.state<ScrollableState>(scrollable).position.pixels;
    expect(offset, greaterThan(0));
    await tester.tap(find.text('目标'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('事项'));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(scrollable).position.pixels, offset);
    expect(find.text('已完成事项 0').hitTestable(), findsOneWidget);

    final collapse = find.text('收起已完成');
    await tester.scrollUntilVisible(collapse, -350, scrollable: scrollable);
    await tester.tap(collapse);
    await tester.pumpAndSettle();
    expect(toggle, findsOneWidget);
    expect(find.text('已完成事项 31'), findsNothing);
  });

  testWidgets('已完成事项翻过页之后恢复一项，旧页里的那一项随之消失', (tester) async {
    await openApp(tester);
    final ids = <String>[];
    await tester.runAsync(() async {
      for (var i = 0; i < 32; i++) {
        final id = await scope!.testing.tasks.createItem(title: '已完成事项 $i');
        await scope!.study.plan.setStatus(id, PlanItemStatus.done);
        ids.add(id);
      }
    });

    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await tester.pumpAndSettle();
    final scrollable = find
        .descendant(
          of: find.byKey(const PageStorageKey<String>('plan-tab-1')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.tap(find.text('显示已完成（32）'));
    await settle(tester);

    // 续读第二页，让最后两条都显示出来。
    await tester.scrollUntilVisible(
      find.text('已完成事项 2'),
      350,
      scrollable: scrollable,
    );
    await settle(tester);
    await tester.drag(scrollable, const Offset(0, -350));
    await tester.pumpAndSettle();
    await settle(tester);
    expect(find.text('已完成事项 0').hitTestable(), findsOneWidget);

    // 恢复一条只出现在第二页的事项：它已经不在已完成列表里，不能留在旧页中。
    await tester.runAsync(
      () => scope!.study.plan.setStatus(ids[0], PlanItemStatus.todo),
    );
    await settle(tester);
    expect(find.text('已完成事项 0'), findsNothing);
    expect(find.text('已完成事项 1').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统学习设置框在真机宽度下不溢出', (tester) async {
    await openApp(tester, size: const Size(363, 792));
    await tester.runAsync(() async {
      final material = await scope!.library.material.create(
        title: '概率论讲义',
        kind: MaterialKind.text,
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 1,
        content: '条件概率的定义。',
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 2,
        content: '全概率公式。',
      );
    });
    await tester.tap(find.text('记录').last);
    await settle(tester);
    await tester.tap(
      find.widgetWithText(ZhixinSegmented<RecordsTab>, '材料').hitTestable(),
    );
    await settle(tester);
    await tester.tap(find.text('概率论讲义'));
    await settle(tester);
    await tester.tap(find.byIcon(FLucideIcons.route));
    await settle(tester);
    expect(find.textContaining('系统学习《概率论讲义》'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统学习未登录时说明原因并给登录入口', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    await tester.runAsync(() async {
      final material = await scope!.library.material.create(
        title: '概率论讲义',
        kind: MaterialKind.text,
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 1,
        content: '条件概率的定义。',
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 2,
        content: '全概率公式。',
      );
    });
    await tester.tap(find.text('记录').last);
    await settle(tester);
    await tester.tap(
      find.widgetWithText(ZhixinSegmented<RecordsTab>, '材料').hitTestable(),
    );
    await settle(tester);
    await tester.tap(find.text('概率论讲义'));
    await settle(tester);
    await tester.tap(find.byIcon(FLucideIcons.route));
    await settle(tester);
    await tester.tap(find.text('生成顺序'));
    await settle(tester);
    expect(find.textContaining('还没有登录知新服务'), findsOneWidget);
    expect(find.textContaining('这次没有生成学习顺序'), findsOneWidget);
    expect(find.text('登录后使用模型'), findsOneWidget);
    expect(find.textContaining('来源：'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
