import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'workspace_support.dart';

/// 前台心跳：应用在前台时每 30 秒累加一段活跃学习，切到后台后停表。
///
/// 心跳由 ActiveBeat 的周期定时器驱动，定时器的每次触发都走真实的库访问；
/// 这里用假时间推进周期，再用短暂的真实等待让那一次写入落进库。
void main() {
  registerWorkspaceTests();

  testWidgets('前台心跳每 30 秒累加活跃学习，切到后台后停表', (tester) async {
    var now = DateTime(2026, 12, 17, 9);
    await openApp(tester, clock: () => now);

    Future<void> advanceBeat() async {
      // 心跳按真实走过的壁钟时间累加，时钟跟着假时间一起前进。
      now = now.add(const Duration(seconds: 30));
      await tester.pump(const Duration(seconds: 30));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }

    await advanceBeat();
    await advanceBeat();

    final before = await tester.runAsync(
      () => scope!.study.studyLogs.summaryForDay(DateTime(2026, 12, 17, 9)),
    );
    expect(
      before!.activeSeconds,
      greaterThanOrEqualTo(60),
      reason: '两轮心跳各累加 30 秒活跃学习',
    );

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    for (var round = 0; round < 3; round++) {
      await tester.pump(const Duration(seconds: 30));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
    }

    final after = await tester.runAsync(
      () => scope!.study.studyLogs.summaryForDay(DateTime(2026, 12, 17, 9)),
    );
    expect(
      after!.activeSeconds,
      before.activeSeconds,
      reason: '切到后台之后心跳停表，后台时间不计入活跃学习',
    );
    expect(tester.takeException(), isNull);
  });
}
