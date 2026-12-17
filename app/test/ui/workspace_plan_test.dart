import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/all_items_page.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/goal_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 全部事项与目标页的列表、分组与新建用例。
///
/// 旧“安排”底栏页的筛选与两个页签已经拆开：目标筛选进了学习库顶部的筛选条，
/// 全部事项按截止日期分五组，目标详情单独成页。这里保留旧的来源定位、已完成
/// 恢复与撤销、目标下新建事项等覆盖。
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

  /// 直接推入全部事项页；从今天页入口进入的路径在 workspace_shell_test 覆盖。
  Future<void> pushAllItems(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => const AllItemsPage()),
    );
    await settle(tester);
    await pumpUntil(tester, find.byType(AllItemsPage));
  }

  testWidgets('全部事项只列最近 7 天完成的事项，已完成恢复待办后可撤销', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final seeded = await tester.runAsync(() async {
      final recent = await scope!.testing.tasks.createItem(title: '最近完成的事项');
      await scope!.study.plan.setStatus(recent, PlanItemStatus.done);
      final old = await scope!.testing.tasks.createItem(title: '较早完成的事项');
      await scope!.chat.learning.transactions.run((txn) async {
        await scope!.testing.tasks.setItemStatus(
          old,
          PlanItemStatus.done,
          completedAt: fixedNow.subtract(const Duration(days: 9)),
          transaction: txn,
        );
      });
      return (recent: recent, old: old);
    });
    await settle(tester);
    await pushAllItems(tester);

    expect(find.text('已完成'), findsOneWidget);
    expect(find.text('最近完成的事项'), findsOneWidget);
    expect(find.text('较早完成的事项'), findsNothing);

    // 点行首圆圈恢复待办：回执带撤销，事项离开已完成组。
    await tester.tap(
      find.byKey(ValueKey('plan-item-toggle-${seeded!.recent}')),
    );
    await settle(tester);
    await pumpUntil(tester, find.text('已恢复为待办'));
    expect(find.text('已恢复为待办'), findsOneWidget);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(seeded.recent)))!
          .status,
      PlanItemStatus.todo,
    );

    // 点回执条上的“撤销”：事项又回到已完成。
    await tester.tap(find.text('撤销').last);
    await settle(tester);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(seeded.recent)))!
          .status,
      PlanItemStatus.done,
    );
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('事项可定位来源讨论与材料原文', (tester) async {
    await openApp(tester);
    final data = await tester.runAsync(() async {
      final material = await scope!.library.material.create(
        title: '微积分讲义',
        kind: MaterialSourceKind.text,
      );
      await scope!.library.material.addPage(
        materialId: material,
        pageNo: 1,
        content: '导数描述函数在一点附近的变化率。',
      );
      final conversation = await scope!.chat.discussion.createConversation(
        title: '理解变化率',
        materialId: material,
      );
      final item = await scope!.testing.tasks.createItem(
        title: '练习导数定义',
        conversationId: conversation,
        note: '阅读第 1 页后独立写出定义，解释差商与极限的关系',
        estimatedMinutes: 20,
      );
      await scope!.testing.tasks.createItem(title: '另一项任务');
      return (conversation: conversation, item: item);
    });
    await settle(tester);
    await pushAllItems(tester);
    await preview(tester, 'all-items');

    await tester.tap(find.text('练习导数定义'));
    await settle(tester);
    await preview(tester, 'item-detail');
    await tester.tap(find.text('打开来源讨论'));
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

  testWidgets('从目标页新建事项默认归属当前目标', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goal = await tester.runAsync(() async {
      final id = await scope!.testing.tasks.createGoal(title: '高数复习');
      await scope!.chat.learning.capture(stem: '一道题', goalId: id);
      return id;
    });
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await pumpUntil(tester, find.text('高数复习'));

    await tester.longPress(find.byKey(ValueKey('records-goal-chip-$goal')));
    await settle(tester);
    await pumpUntil(tester, find.byType(GoalPage));
    await tester.tap(find.byKey(const ValueKey('goal-add-item')));
    await settle(tester);
    expect(find.text('新建学习事项'), findsOneWidget);

    // 归属下拉框默认选中当前目标。
    expect(
      tester
          .widget<EditableText>(selectField<GoalChoice>(goalSelectLabel))
          .controller
          .text,
      '高数复习',
    );
    await tester.enterText(editableFields().first, '目标下的新事项');
    await settle(tester);
    await tester.tap(find.text('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('目标下的新事项'));
    expect(find.text('目标下的新事项'), findsOneWidget);

    final items = await tester.runAsync(
      () => scope!.testing.tasks.items(includeDone: true),
    );
    final created = items!.singleWhere((item) => item.title == '目标下的新事项');
    expect(created.goalId, goal);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('最近 7 天完成的事项全部直接列出，不出现旧分页入口', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() async {
      for (var index = 0; index < 32; index++) {
        final id = await scope!.testing.tasks.createItem(title: '已完成事项 $index');
        await scope!.study.plan.setStatus(id, PlanItemStatus.done);
      }
    });
    await settle(tester);
    await pushAllItems(tester);
    expect(find.text('已完成'), findsOneWidget);

    final scrollable = find
        .descendant(
          of: find.byType(AllItemsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('已完成事项 0'),
      320,
      scrollable: scrollable,
    );
    await settle(tester);
    expect(find.text('已完成事项 0').hitTestable(), findsOneWidget);
    expect(find.byType(LoadMoreFooter), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全部事项里的事项行点按打开操作面板，暂缓后仍留在列表并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => fixedNow);
    final item = await tester.runAsync(
      () => scope!.testing.tasks.createItem(title: '可以暂缓的一项'),
    );
    await settle(tester);
    await pushAllItems(tester);

    await tester.tap(find.text('可以暂缓的一项'));
    await settle(tester);
    await tester.tap(find.text('暂缓'));
    await settle(tester);
    await pumpUntil(tester, find.text('已暂缓事项'));
    expect(find.text('已暂缓事项'), findsOneWidget);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(item!)))!.status,
      PlanItemStatus.deferred,
    );
    // 暂缓不是删除也不是完成：事项仍在未完成分组里。
    expect(find.text('可以暂缓的一项'), findsOneWidget);
    await clearToasts(tester);

    // 撤销：状态回到待办。
    await tester.tap(find.text('可以暂缓的一项'));
    await settle(tester);
    await tester.tap(find.text('恢复待办'));
    await settle(tester);
    await pumpUntil(tester, find.text('已恢复为待办'));
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(item!)))!.status,
      PlanItemStatus.todo,
    );
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });
}
