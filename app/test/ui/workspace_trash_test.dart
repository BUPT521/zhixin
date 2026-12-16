import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('回收站还原删除的目标，待办清理需要两次确认', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    late String goalId;
    late String itemId;
    await tester.runAsync(() async {
      goalId = await scope!.testing.tasks.createGoal(title: '期末复习');
      itemId = await scope!.testing.tasks.createItem(
        title: '整理错题',
        goalId: goalId,
      );
      await scope!.testing.tasks.deleteGoal(goalId);
      await scope!.testing.tasks.deleteItem(itemId);
    });

    await openMineEntry(tester, '回收站');
    expect(find.text('回收站'), findsOneWidget);
    expect(find.text('期末复习'), findsOneWidget);
    expect(find.text('整理错题'), findsOneWidget);

    Finder cardOf(String title) =>
        find.ancestor(of: find.text(title), matching: find.byType(forui.FCard));
    Finder inCard(String title, String label) => find.descendant(
      of: cardOf(title),
      matching: find.widgetWithText(forui.FButton, label),
    );

    await tester.tap(inCard('期末复习', '还原'));
    await settle(tester);
    expect(
      await tester.runAsync(() => scope!.testing.tasks.goalById(goalId)),
      isNotNull,
      reason: '还原之后目标回到安排视图',
    );
    expect(find.text('期末复习'), findsNothing);

    await tester.tap(inCard('整理错题', '提前清理'));
    await settle(tester);
    expect(find.text('提前清理「整理错题」'), findsOneWidget);
    await tester.tap(find.text('继续'));
    await settle(tester);
    expect(find.text('再次确认清理'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '清理'));
    await settle(tester);

    expect(
      await tester.runAsync(() => scope!.testing.tasks.byId(itemId)),
      isNull,
      reason: '两次确认之后正文与本机记录一起删掉',
    );
    expect(find.text('整理错题'), findsNothing);
    expect(find.text('回收站是空的'), findsOneWidget);
  });
}
