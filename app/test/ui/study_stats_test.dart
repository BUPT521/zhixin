import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/study_stats_page.dart';
import 'package:zhixin/ui/workspace_widgets.dart';

import 'workspace_support.dart';

/// 学习统计页：今日、本周与各模式时长，题目掌握度，以及可撤销的手动补录。
void main() {
  registerWorkspaceTests();

  Finder statsScrollable() => find
      .descendant(
        of: find.byType(StudyStatsPage),
        matching: find.byType(Scrollable),
      )
      .first;

  Future<void> scrollStatsTo(WidgetTester tester, Finder target) async {
    await tester.scrollUntilVisible(target, 200, scrollable: statsScrollable());
    await tester.pumpAndSettle();
  }

  testWidgets('学习统计页展示累计与分模式时长', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 12, 17, 9));

    await tester.runAsync(
      () => scope!.study.studyLogs.addManualLog(
        startedAt: DateTime(2026, 12, 17, 8),
        durationMinutes: 30,
      ),
    );
    await settle(tester);

    await openMineEntry(tester, '学习统计');
    await settle(tester);

    expect(find.byType(StudyStatsPage), findsOneWidget);
    expect(find.text('今日累计'), findsOneWidget);
    final todayRow = find.ancestor(
      of: find.text('今日累计'),
      matching: find.byType(GroupRow),
    );
    expect(
      find.descendant(of: todayRow, matching: find.text('30 分钟')),
      findsOneWidget,
      reason: '今日累计含这一笔 30 分钟手动补录',
    );
    expect(find.text('专注计时'), findsOneWidget);
    expect(find.text('活跃学习'), findsOneWidget);
    expect(find.text('手动补录'), findsWidgets);

    await scrollStatsTo(tester, find.text('题目掌握度'));
    expect(find.text('题目掌握度'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
