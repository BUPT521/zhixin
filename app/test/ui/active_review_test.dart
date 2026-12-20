import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  /// 等某个控件出现：入口会先读题号再推入题目页，单靠 settle 的忙态可能刚好
  /// 错过一帧，逐帧给真实异步留时间。
  Future<void> pumpUntil(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  /// 今天页没有到期题时点“主动抽查”，在面板里直接开始：目标和知识点都不限。
  Future<void> startActiveReviewFromNow(WidgetTester tester) async {
    await tester.tap(find.text('主动抽查'));
    await settle(tester);
    final confirm = find.byKey(const ValueKey('active-review-confirm'));
    await pumpUntil(tester, confirm);
    await tester.ensureVisible(confirm);
    await tester.pumpAndSettle();
    await tester.tap(confirm);
    await settle(tester);
    await pumpUntil(tester, find.byType(LearningPage));
    await settle(tester);
  }

  testWidgets('首页主动抽查开始本轮，移出本轮换下一题且不改掌握度', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await tester.runAsync(() async {
      await scope!.chat.learning.capture(stem: '第一道抽查题');
      await scope!.chat.learning.capture(stem: '第二道抽查题');
    });
    await settle(tester);
    final before = (await tester.runAsync(() async {
      final list = await scope!.testing.questions.list();
      return list.firstWhere((question) => question.stem == '第一道抽查题');
    }))!;

    await startActiveReviewFromNow(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('抽查 1 / 2'), findsOneWidget);
    expect(find.text('第一道抽查题'), findsOneWidget);

    await tester.tap(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byIcon(FLucideIcons.ellipsis),
      ),
    );
    await settle(tester);
    expect(find.text('移出本轮'), findsOneWidget);
    expect(find.text('不改掌握度'), findsOneWidget);
    await tester.tap(find.text('移出本轮'));
    await settle(tester);
    await pumpUntil(tester, find.text('抽查 2 / 2'));
    await settle(tester);

    expect(find.text('抽查 2 / 2'), findsOneWidget);
    expect(find.text('第二道抽查题'), findsOneWidget);
    final after = (await tester.runAsync(() async {
      final list = await scope!.testing.questions.list();
      return list.firstWhere((question) => question.stem == '第一道抽查题');
    }))!;
    expect(after.mastery, before.mastery);
    expect(after.nextReviewAt, before.nextReviewAt);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有到期题时首页开始主动抽查', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      await scope!.chat.learning.capture(stem: '首页主动抽查题');
    });
    await settle(tester);
    expect(find.text('今天的复习做完了'), findsOneWidget);
    await startActiveReviewFromNow(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('首页主动抽查题'), findsOneWidget);
    expect(find.text('抽查 1 / 1'), findsOneWidget);
  });
}
