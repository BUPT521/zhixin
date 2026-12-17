import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/features/all_items_page.dart';
import 'package:zhixin/ui/features/goal_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 全部事项与目标页的维护动作：改事项、删事项、完成恢复与目标的改名、删除。
void main() {
  registerWorkspaceTests();

  Finder dialogFields() => find.descendant(
    of: find.byType(ZhixinDialogLayout),
    matching: editableFields(),
  );

  Finder dialogButton(String label) => find.descendant(
    of: find.byType(ZhixinDialogLayout),
    matching: find.widgetWithText(forui.FButton, label),
  );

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

  /// 直接推入全部事项页；页面布局需要把操作面板滚到可见范围时用高一点的屏。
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

  testWidgets('事项面板可以改标题、说明、截止与预计用时，超范围的时长不放过', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '原来的名称',
        note: '原来的说明',
        estimatedMinutes: 30,
      );
    });
    await settle(tester);
    await pushAllItems(tester);

    await tester.tap(find.text('原来的名称'));
    await settle(tester);
    await tester.tap(find.text('编辑事项'));
    await settle(tester);

    // 对话框按现有内容预填，改的是同一项而不是新建一项。
    expect(
      tester.widget<EditableText>(dialogFields().at(0)).controller.text,
      '原来的名称',
    );
    expect(
      tester.widget<EditableText>(dialogFields().at(2)).controller.text,
      '30',
    );
    await tester.enterText(dialogFields().at(0), '改好的名称');
    await tester.enterText(dialogFields().at(2), '45');
    await settle(tester);
    await tester.tap(dialogButton('保存'));
    await settle(tester);

    expect(find.text('改好的名称'), findsOneWidget);
    expect(find.text('原来的名称'), findsNothing);
    expect(find.textContaining('预计 45 分钟'), findsOneWidget);
    await clearToasts(tester);

    // 预计时长超出 5–240 分钟时停在对话框里说明原因；保存按钮保持可点，点按
    // 之后统一校验，不通过就留在对话框里。
    await tester.tap(find.text('改好的名称'));
    await settle(tester);
    await tester.tap(find.text('编辑事项'));
    await settle(tester);
    await tester.enterText(dialogFields().at(2), '3');
    await settle(tester);
    expect(find.text('预计时长在 5 到 240 分钟之间'), findsOneWidget);
    expect(tester.widget<forui.FButton>(dialogButton('保存')).onPress, isNotNull);
    await tester.tap(dialogButton('保存'));
    await settle(tester);
    expect(
      find.text('预计时长在 5 到 240 分钟之间'),
      findsOneWidget,
      reason: '字段错误写在字段旁',
    );
    expect(
      find.byType(ZhixinDialogLayout),
      findsOneWidget,
      reason: '校验不通过时留在对话框',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('同一组内设为最高优先的事项排在前面', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '截止最近的普通项',
        dueAt: DateTime.now().add(const Duration(days: 1)),
      );
      final top = await scope!.testing.tasks.createItem(
        title: '最高优先的一项',
        dueAt: DateTime.now().add(const Duration(days: 2)),
      );
      await scope!.study.plan.setPriority(top, 2);
    });
    await settle(tester);
    await pushAllItems(tester);

    // 同属“三天内”：组内先按优先顺序，最高优先排在普通项前面。
    expect(
      tester.getTopLeft(find.text('最高优先的一项')).dy,
      lessThan(tester.getTopLeft(find.text('截止最近的普通项')).dy),
    );
    expect(find.text('三天内'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除事项前先确认，删除之后可以在提示条里撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '待删事项');
    });
    await settle(tester);
    await pushAllItems(tester);

    await tester.tap(find.text('待删事项'));
    await settle(tester);
    await tester.tap(find.text('删除事项'));
    await settle(tester);
    expect(find.text('删除「待删事项」'), findsOneWidget);
    expect(find.textContaining('学习记录与作答保留'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    // 确认框收起、写入与提示先后到达；先等后台库删除走完再读提示条。
    await settleFrames(tester, scope, rounds: 4);
    await settle(tester);

    expect(find.text('待删事项'), findsNothing);
    expect(find.text('已删除事项'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('待删事项'), findsOneWidget);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已完成事项可以从面板恢复待办，撤销后重新算完成', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final itemId = await tester.runAsync(() async {
      final id = await scope!.testing.tasks.createItem(title: '完成过的一项');
      await scope!.study.plan.setStatus(id, PlanItemStatus.done);
      return id;
    });
    await settle(tester);
    await pushAllItems(tester);
    await tester.tap(find.text('完成过的一项'));
    await settle(tester);

    await tester.tap(find.text('恢复待办'));
    await settle(tester);
    await pumpUntil(tester, find.text('已恢复为待办'));
    expect(find.text('已恢复为待办'), findsOneWidget);
    expect(
      await tester.runAsync(
        () async => (await scope!.testing.tasks.byId(itemId!))!.status,
      ),
      PlanItemStatus.todo,
    );

    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(
      await tester.runAsync(
        () async => (await scope!.testing.tasks.byId(itemId!))!.status,
      ),
      PlanItemStatus.done,
    );
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('事项原来的目标已暂停时，编辑框保留这个归属并写明状态', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final (goalId, itemId) = await tester.runAsync(() async {
      await scope!.study.plan.addGoal(title: '暂停的目标');
      final goal = (await scope!.testing.tasks.goals()).single.id;
      final item = await scope!.testing.tasks.createItem(
        title: '目标下的事项',
        goalId: goal,
      );
      await scope!.study.plan.pauseGoal(goal);
      return (goal, item);
    }) as (String, String);
    await settle(tester);
    await pushAllItems(tester);

    await tester.tap(find.text('目标下的事项'));
    await settle(tester);
    await tester.tap(find.text('编辑事项'));
    await settle(tester);

    // 下拉框里保留原来的目标，并在名称后标出它已经暂停。
    expect(
      tester
          .widget<EditableText>(selectField<GoalChoice>(goalSelectLabel))
          .controller
          .text,
      '暂停的目标（已暂停）',
    );
    await tester.tap(dialogButton('保存'));
    await settle(tester);
    final saved = await tester.runAsync(
      () async => (await scope!.testing.tasks.byId(itemId))!.goalId,
    );
    expect(saved, goalId, reason: '保存之后归属仍然是原来那个已暂停的目标');
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目标可以改名，删除后事项保留为无归属，目标从筛选条消失', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.study.plan.addGoal(title: '原来的目标');
      final goalId = (await scope!.testing.tasks.goals()).single.id;
      await scope!.testing.tasks.createItem(title: '目标下的事项', goalId: goalId);
    });
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await pumpUntil(tester, find.text('原来的目标'));

    // 长按目标胶囊进入目标页，右上角菜单改名。
    await tester.longPress(find.text('原来的目标'));
    await settle(tester);
    await pumpUntil(tester, find.byType(GoalPage));
    await tester.tap(find.byKey(const ValueKey('goal-more-entry')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('goal-menu-edit')));
    await settle(tester);
    await tester.enterText(dialogFields().at(0), '改好的目标');
    await settle(tester);
    await tester.tap(dialogButton('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('改好的目标'));
    expect(find.text('改好的目标'), findsOneWidget);
    expect(find.text('原来的目标'), findsNothing);
    await clearToasts(tester);

    // 删除目标：先说明内容保留为无归属；确认后回到学习库。
    await tester.tap(find.byKey(const ValueKey('goal-more-entry')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('goal-menu-delete')));
    await settle(tester);
    expect(find.textContaining('归属变为无归属'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    await settle(tester);
    expect(find.byType(GoalPage), findsNothing);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('records-goal-chip-add')),
    );
    expect(find.text('改好的目标'), findsNothing);

    // 目标已经软删除；事项保留为无归属，仍出现在全部事项里。
    final goals = await tester.runAsync(() => scope!.testing.tasks.goals());
    expect(goals, isEmpty);
    final items = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(items!.single.title, '目标下的事项');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
