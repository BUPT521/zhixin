import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/copy.dart';
import 'package:zhixin/ui/learning_page.dart';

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
}
