import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库标签筛选条只列常用标签；长按面板可以设为常用或取消常用。
void main() {
  registerWorkspaceTests();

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

  Future<void> openLibrary(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
  }

  testWidgets('筛选条只列常用标签，非常用标签只留在选择器里', (tester) async {
    await openApp(tester);
    final seeded = await tester.runAsync(() async {
      final pinned = await scope!.testing.tasks.createGoal(title: '高等数学');
      final loose = await scope!.testing.tasks.createGoal(
        title: '细标签',
        pinned: false,
      );
      await scope!.chat.learning.capture(
        stem: '求函数极限',
        goalId: pinned,
        tagNames: ['细标签', '导数', '矩阵'],
      );
      return (pinned: pinned, loose: loose);
    });
    await openLibrary(tester);
    await pumpUntil(
      tester,
      find.byKey(ValueKey('records-goal-chip-${seeded!.pinned}')),
    );
    await tester.tap(find.text(recordsTabQuestions).last);
    await settle(tester);
    await pumpUntil(tester, find.text('求函数极限'));

    expect(
      find.byKey(ValueKey('records-goal-chip-${seeded.pinned}')),
      findsOneWidget,
    );
    expect(
      find.byKey(ValueKey('records-goal-chip-${seeded.loose}')),
      findsNothing,
      reason: '非常用标签不进入筛选条',
    );
    final rowText = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data ?? '')
        .join('|');
    expect(rowText, isNot(contains('标签：')));
    expect(rowText, contains('等 4 个'), reason: '题目行显示多个标签并截断');
  });

  testWidgets('长按常用标签可以把标签取消常用，筛选条随之移除', (tester) async {
    await openApp(tester);
    final goalId = await tester.runAsync(
      () => scope!.testing.tasks.createGoal(title: '高等数学'),
    );
    await openLibrary(tester);
    await pumpUntil(tester, find.byKey(ValueKey('records-goal-chip-$goalId')));

    await tester.longPress(find.byKey(ValueKey('records-goal-chip-$goalId')));
    await tester.pumpAndSettle();
    expect(find.text('取消常用'), findsOneWidget);

    await tester.tap(find.text('取消常用'));
    await settle(tester);
    await pumpUntilAbsent(
      tester,
      find.byKey(ValueKey('records-goal-chip-$goalId')),
    );
    expect(find.byKey(ValueKey('records-goal-chip-$goalId')), findsNothing);
  });
}

Future<void> pumpUntilAbsent(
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
    if (finder.evaluate().isEmpty) return;
  }
  fail('等待界面消失超时：$finder');
}
