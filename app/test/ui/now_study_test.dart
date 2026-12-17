import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/features/now_page.dart';

import 'workspace_support.dart';

/// 首页的学习计时与统计卡（02 第 2.1 节）：今日、本周累计时长与今日到期数
/// 都写在这张卡里，专注与到期复习各有一个入口。
void main() {
  registerWorkspaceTests();

  testWidgets('首页显示今日与本周累计时长，补录之后自动重读', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 12, 17, 9));

    expect(find.byType(NowPage), findsOneWidget);
    expect(find.text('学习计时与统计'), findsOneWidget);
    expect(find.text('今日累计'), findsOneWidget);
    expect(find.text('本周累计'), findsOneWidget);
    expect(find.text('还没有记录'), findsNWidgets(2));
    expect(find.text('今天没有到期题目'), findsOneWidget);
    expect(find.text('开始主动复习'), findsOneWidget);

    // 补录一条今日的纸笔学习：首页订阅带回了重读，不需要手动刷新。
    await tester.runAsync(
      () => scope!.study.studyLogs.addManualLog(
        startedAt: DateTime(2026, 12, 17, 8),
        durationMinutes: 30,
      ),
    );
    await settle(tester);

    expect(find.text('30 分钟'), findsNWidgets(2), reason: '今日与本周都计入这一笔');
    expect(find.text('还没有记录'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页一键打开专注计时面板并开始正计时', (tester) async {
    await openApp(tester, clock: () => DateTime(2026, 12, 17, 9));

    expect(find.text('开始专注'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('now-focus-entry')));
    await settle(tester);

    expect(find.text('正计时'), findsOneWidget);
    await tester.tap(find.text('正计时'));
    await settle(tester);

    expect(find.byKey(const ValueKey('focus-timer-elapsed')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
