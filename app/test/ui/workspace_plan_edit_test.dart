import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 今天页与学习库上的待办维护动作：改待办、删待办，以及目标的改名与删除。
///
/// schema 42 起待办只挂在今天页的“快到期的事项”里，操作面板从这一行点开。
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

  /// 先放一条今天到期的事项，再从今天页点开它的操作面板。
  Future<void> openItemPanel(WidgetTester tester, String id) async {
    final row = find.byKey(ValueKey('now-plan-item-$id'));
    await pumpUntil(tester, row);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await settle(tester);
  }

  testWidgets('事项面板可以改标题与开始日期', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final itemId = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '原来的名称',
        startAt: DateTime.now().add(const Duration(hours: 1)),
      ),
    ))!;
    await settle(tester);

    await openItemPanel(tester, itemId);
    await tester.tap(find.text('编辑待办'));
    await settle(tester);
    expect(find.text('修改待办'), findsOneWidget);

    // 对话框按现有内容预填，改的是同一项而不是新建一项。
    expect(
      tester.widget<EditableText>(dialogFields().at(0)).controller.text,
      '原来的名称',
    );
    await tester.enterText(dialogFields().at(0), '改好的名称');
    await settle(tester);
    await tester.tap(dialogButton('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('已修改待办'));

    expect(find.text('改好的名称'), findsOneWidget);
    expect(find.text('原来的名称'), findsNothing);
    final stored = await tester.runAsync(
      () => scope!.testing.tasks.byId(itemId),
    );
    expect(stored!.title, '改好的名称');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('快到期的事项按开始时间升序排列', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.testing.tasks.createItem(
        title: '开始较晚的一项',
        startAt: DateTime.now().add(const Duration(days: 2)),
      );
      await scope!.testing.tasks.createItem(
        title: '开始较早的一项',
        startAt: DateTime.now().add(const Duration(days: 1)),
      );
    });
    await settle(tester);
    await pumpUntil(tester, find.text('快到期的事项'));

    expect(
      tester.getTopLeft(find.text('开始较早的一项')).dy,
      lessThan(tester.getTopLeft(find.text('开始较晚的一项')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除事项前先确认，删除之后可以在提示条里撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final itemId = (await tester.runAsync(
      () => scope!.testing.tasks.createItem(
        title: '待删事项',
        startAt: DateTime.now().add(const Duration(hours: 1)),
      ),
    ))!;
    await settle(tester);

    await openItemPanel(tester, itemId);
    await tester.tap(find.text('删除待办'));
    await settle(tester);
    expect(find.text('删除「待删事项」'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    // 确认框收起、写入与提示先后到达；先等后台库删除走完再读提示条。
    await settleFrames(tester, scope, rounds: 4);
    await settle(tester);
    await pumpUntil(tester, find.text('已删除待办'));

    expect(find.text('待删事项'), findsNothing);
    expect(
      (await tester.runAsync(() => scope!.testing.tasks.byId(itemId))),
      isNull,
    );

    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(find.text('待删事项'), findsOneWidget);
    final restored = await tester.runAsync(
      () => scope!.testing.tasks.byId(itemId),
    );
    expect(restored, isNotNull);
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('目标可以改名，删除后从筛选条消失', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.study.plan.addGoal(title: '原来的目标');
      await scope!.testing.tasks.createItem(title: '目标下的事项');
    });
    await settle(tester);
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await pumpUntil(tester, find.text('原来的目标'));

    // 长按目标胶囊打开操作面板并改名。
    await tester.longPress(find.text('原来的目标'));
    await settle(tester);
    await tester.tap(find.text('修改目标'));
    await settle(tester);
    await tester.enterText(dialogFields().at(0), '改好的目标');
    await settle(tester);
    await tester.tap(dialogButton('保存'));
    await settle(tester);
    await pumpUntil(tester, find.text('改好的目标'));
    expect(find.text('改好的目标'), findsOneWidget);
    expect(find.text('原来的目标'), findsNothing);
    await clearToasts(tester);

    // 删除目标：先说明内容保留为无归属；确认后从筛选条消失。
    await tester.longPress(find.text('改好的目标'));
    await settle(tester);
    await tester.tap(find.text('删除目标'));
    await settle(tester);
    expect(find.textContaining('归属变为无归属'), findsOneWidget);
    await tester.tap(dialogButton('删除'));
    await settle(tester);
    await pumpUntil(
      tester,
      find.byKey(const ValueKey('records-goal-chip-add')),
    );
    expect(find.text('改好的目标'), findsNothing);

    // 目标已经软删除；事项保留，仍在待办里。
    final goals = await tester.runAsync(() => scope!.testing.tasks.goals());
    expect(goals, isEmpty);
    final items = await tester.runAsync(() => scope!.testing.tasks.items());
    expect(items!.single.title, '目标下的事项');
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
