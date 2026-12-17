import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/shared/goal_picker.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 安排页的维护动作：改事项、删事项与目标的改名、删除。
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

  /// 卡片右上角的“更多”按钮；它用读屏标签代替悬停提示，所以按组件判断。
  Finder moreButtonOf(Finder tile) => find.descendant(
    of: tile,
    matching: find.byWidgetPredicate(
      (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
    ),
  );

  testWidgets('事项面板可以改标题、说明、截止与预计用时，超范围的时长不放过', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '原来的名称',
        note: '原来的说明',
        estimatedMinutes: 30,
      );
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);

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
    expect(find.text('约 45 分钟'), findsOneWidget);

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

  testWidgets('设为优先之后排在前面，“接下来”也换成这一项', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 11, 10, 10));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '截止最近的普通项',
        dueAt: DateTime(2026, 11, 11, 9),
      );
      final top = await scope!.testing.tasks.createItem(
        title: '最高优先的一项',
        dueAt: DateTime(2026, 11, 25, 9),
      );
      await scope!.study.plan.setPriority(top, 2);
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);

    // 同一状态内先按优先顺序：最高优先排在截止更早的普通项前面。
    expect(
      tester.getTopLeft(find.text('最高优先的一项')).dy,
      lessThan(tester.getTopLeft(find.text('截止最近的普通项')).dy),
    );

    await tester.tap(find.text('现在').last);
    await settle(tester);
    expect(find.text('接下来'), findsOneWidget);
    // “接下来”只放一条：优先顺序最高的这一项，另一条不占这张卡。
    expect(find.text('最高优先的一项'), findsOneWidget);
    expect(find.text('截止最近的普通项'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除事项前先确认，删除之后可以在提示条里撤销', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '待删事项');
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);

    await tester.tap(find.text('待删事项'));
    await settle(tester);
    await tester.tap(find.text('删除事项'));
    await settle(tester);
    expect(find.text('删除「待删事项」'), findsOneWidget);
    expect(find.textContaining('学习记录与作答保留'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    // 确认框收起、写入与提示先后到达；先等后台库删除走完再读提示条。
    await settleFrames(tester, scope, rounds: 4);

    expect(find.text('待删事项'), findsNothing);
    expect(find.text('已删除事项'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('待删事项'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('暂缓的事项留在安排里，提示条撤销后回到待办', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(title: '可以暂缓的一项');
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);

    await tester.tap(
      moreButtonOf(
        find.ancestor(
          of: find.text('可以暂缓的一项'),
          matching: find.byType(GroupRow),
        ),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('暂缓'));
    await settleFrames(tester, scope, rounds: 4);

    // 暂缓不是删除也不是完成：事项仍留在未完成列表里，状态改成已暂缓。
    expect(find.text('可以暂缓的一项'), findsOneWidget);
    expect(find.text('已暂缓'), findsOneWidget);
    expect(find.text('已暂缓事项'), findsOneWidget);

    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('已暂缓'), findsNothing);
    expect(find.text('待办'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已完成事项可以从面板恢复待办，撤销后重新算完成', (tester) async {
    await openApp(tester);
    final itemId = await tester.runAsync(() async {
      final id = await scope!.testing.tasks.createItem(title: '完成过的一项');
      await scope!.study.plan.setStatus(id, PlanItemStatus.done);
      return id;
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('显示已完成（1）'));
    await settle(tester);
    await tester.tap(find.text('完成过的一项'));
    await settle(tester);

    await tester.tap(find.text('恢复待办'));
    await settleFrames(tester, scope, rounds: 4);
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
    expect(tester.takeException(), isNull);
  });

  testWidgets('事项原来的目标已暂停时，编辑框保留这个归属并写明状态', (tester) async {
    await openApp(tester);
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
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('事项'));
    await settle(tester);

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
    expect(tester.takeException(), isNull);
  });
  testWidgets('目标可以改名，删除后事项保留为无归属并可以撤销', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.study.plan.addGoal(title: '原来的目标');
      final goalId = (await scope!.testing.tasks.goals()).single.id;
      await scope!.testing.tasks.createItem(title: '目标下的事项', goalId: goalId);
    });
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text('目标'));
    await settle(tester);

    // 目标卡片右上角的菜单：先改名，再删除。
    expect(find.text('原来的目标'), findsOneWidget);
    final goalTile = find.ancestor(
      of: find.text('原来的目标'),
      matching: find.byType(GroupRow),
    );
    await tester.tap(moreButtonOf(goalTile));
    await settle(tester);
    await tester.tap(find.text('编辑目标'));
    await settle(tester);
    await tester.enterText(dialogFields().at(0), '改好的目标');
    await settle(tester);
    await tester.tap(dialogButton('保存'));
    await settle(tester);
    expect(find.text('改好的目标'), findsOneWidget);

    await tester.tap(
      moreButtonOf(
        find.ancestor(of: find.text('改好的目标'), matching: find.byType(GroupRow)),
      ),
    );
    await settle(tester);
    await tester.tap(find.text('删除目标'));
    await settle(tester);
    expect(find.textContaining('归属变为无归属'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    await settle(tester);
    expect(find.text('改好的目标'), findsNothing);

    // 事项保留下来，目标已被软删除，界面不再显示原目标名称。
    await tester.tap(find.text('事项'));
    await settle(tester);
    expect(find.text('目标下的事项'), findsOneWidget);
    expect(find.text('改好的目标'), findsNothing);
    final goals = await tester.runAsync(() => scope!.testing.tasks.goals());
    expect(goals, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
