import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('题目与掌握度按筛选开始主动复习，下一题替换当前页', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.chat.learning.capture(stem: '第一道复习题');
      await scope!.chat.learning.capture(stem: '第二道复习题');
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('records-review-entry')));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('第一道复习题'), findsOneWidget);

    await tester.tap(find.text('下一题'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('第二道复习题'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('没有到期题时首页开始主动复习', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.chat.learning.capture(stem: '首页主动复习题');
    });
    await settle(tester);
    expect(find.text('开始主动复习'), findsOneWidget);
    await tester.tap(find.text('开始主动复习'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('首页主动复习题'), findsOneWidget);
  });

  testWidgets('目标卡按目标开始主动复习', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.study.plan.addGoal(title: '线代目标');
      final overview = await scope!.study.plan.loadOverview();
      await scope!.chat.learning.capture(
        stem: '目标下的题目',
        goalId: overview.goals.single.id,
      );
    });
    await settle(tester);
    await tester.tap(find.text('安排').last);
    await settle(tester);
    await tester.tap(find.text(planTabGoals));
    await settle(tester);
    await tester.tap(find.byIcon(FLucideIcons.ellipsis).first);
    await settle(tester);
    await tester.tap(find.text('主动复习'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('目标下的题目'), findsOneWidget);
  });
}
