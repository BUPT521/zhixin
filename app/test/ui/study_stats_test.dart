import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/features/study_stats_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 学习统计页：累计、分模式与做题，本周七天时间条，掌握度分布，
/// 以及可撤销的手动补录。
void main() {
  registerWorkspaceTests();

  Finder statsScrollable() => find
      .descendant(
        of: find.byType(StudyStatsPage),
        matching: find.byType(Scrollable),
      )
      .first;

  Future<void> scrollStatsTo(
    WidgetTester tester,
    Finder target, {
    double delta = 200,
  }) async {
    await tester.scrollUntilVisible(
      target,
      delta,
      scrollable: statsScrollable(),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tapStats(WidgetTester tester, Finder target) async {
    await scrollStatsTo(tester, target);
    await Scrollable.ensureVisible(tester.element(target), alignment: 0.4);
    await tester.pumpAndSettle();
    await tester.tap(target);
  }

  Finder under(Finder parent, String text) =>
      find.descendant(of: parent, matching: find.text(text));

  Finder weekRow(int index) => find.byKey(ValueKey('stats-week-day-$index'));

  /// 打开整个应用并把生命周期切到非前台：`ActiveBeat` 每 30 秒会写一条活跃
  /// 记录，多条用例累计推进的假时间会跨过这个间隔，改写掉本用例要核对的时长。
  /// 统计页的数据走真实写入，不依赖心跳，所以这里停掉心跳之后数字才是用例
  /// 种下的那几笔。
  Future<void> openAppForStats(WidgetTester tester) async {
    await openApp(tester, clock: () => DateTime(2026, 12, 17, 9));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
  }

  Future<void> openStats(WidgetTester tester) async {
    await openMineEntry(tester, '学习统计');
    await waitFor(tester, find.text('累计时长'));
    await settle(tester);
  }

  Future<void> addLog(
    WidgetTester tester, {
    required DateTime startedAt,
    required Duration duration,
    StudyLogMode mode = StudyLogMode.manual,
  }) async {
    await tester.runAsync(() async {
      if (mode == StudyLogMode.manual) {
        await scope!.study.studyLogs.addManualLog(
          startedAt: startedAt,
          durationMinutes: duration.inMinutes,
        );
      } else {
        await scope!.study.studyLogs.studyLogs.insert(
          mode: mode,
          startedAt: startedAt,
          endedAt: startedAt.add(duration),
          durationSeconds: duration.inSeconds,
        );
      }
    });
  }

  testWidgets('学习统计页展示累计、分模式、今日做题与掌握度分布', (tester) async {
    await openAppForStats(tester);

    // 今日：专注 10 分钟、活跃 5 分钟、手动补录 30 分钟，合计 45 分钟。
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 7),
      duration: const Duration(minutes: 10),
      mode: StudyLogMode.focus,
    );
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 7, 20),
      duration: const Duration(minutes: 5),
      mode: StudyLogMode.active,
    );
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 8),
      duration: const Duration(minutes: 30),
    );
    await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final correct = await learning.capture(stem: '统计页做对的题目');
      final attempt = await learning.openAttempt(correct);
      await learning.submit(
        attemptId: attempt.id,
        answerText: '答案',
        isCorrect: true,
      );
      // 第二道题还没有作答，仍停在未掌握。
      await learning.capture(stem: '统计页还没做的题目');
    });
    await settle(tester);

    await openStats(tester);
    final statsList = find
        .descendant(
          of: find.byType(StudyStatsPage),
          matching: find.byType(ListView),
        )
        .first;
    final statsHeader = find
        .descendant(
          of: find.byType(StudyStatsPage),
          matching: find.byType(ZhixinHeader),
        )
        .first;
    final topPadding = tester
        .widget<ListView>(statsList)
        .padding!
        .resolve(TextDirection.ltr)
        .top;
    expect(
      tester.getTopLeft(statsList).dy + topPadding,
      greaterThanOrEqualTo(tester.getBottomLeft(statsHeader).dy),
    );

    expect(find.byType(StudyStatsPage), findsOneWidget);
    expect(find.text('今日累计'), findsOneWidget);
    expect(
      under(find.byKey(const ValueKey('stats-today-total')), '45 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-week-total')), '45 分钟'),
      findsOneWidget,
    );

    await scrollStatsTo(tester, find.text('今日分模式'));
    expect(find.text('专注计时'), findsOneWidget);
    expect(find.text('活跃学习'), findsOneWidget);
    expect(find.text('手动补录'), findsWidgets);
    expect(
      under(find.byKey(const ValueKey('stats-mode-focus')), '10 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-mode-active')), '5 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-mode-manual')), '30 分钟'),
      findsOneWidget,
    );

    await scrollStatsTo(tester, find.text('今日做题'));
    expect(
      under(find.byKey(const ValueKey('stats-answered')), '1 道'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-accuracy')), '100%'),
      findsOneWidget,
    );

    await scrollStatsTo(tester, find.text('题目掌握度'));
    expect(find.text('题目掌握度'), findsOneWidget);
    final distribution = tester.widget<ZhixinMasteryDistribution>(
      find.byKey(const ValueKey('stats-mastery')),
    );
    expect(distribution.counts[QuestionMastery.unmastered], 1);
    expect(distribution.counts[QuestionMastery.basic], 1);
    expect(find.text('共 2 道题，按四档掌握程度分布。'), findsOneWidget);
    for (final label in const ['未掌握', '模糊', '基本掌握', '已掌握']) {
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('stats-mastery')),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
    }
    // 两档各 1 道，分布条下方对应两列数字都是 1。
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stats-mastery')),
        matching: find.text('1'),
      ),
      findsNWidgets(2),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('本周七天按归属日分桶，今天突出，补录跨截止小时拆到两天', (tester) async {
    await openAppForStats(tester);

    // 2026-12-17 是周四：周一 12/14 到周日 12/20。
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 14, 10),
      duration: const Duration(minutes: 30),
    );
    // 周三 23:30 开始的一小时全部属于周三。
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 16, 23, 30),
      duration: const Duration(minutes: 60),
    );
    // 周四凌晨 03:30 开始的补录在 4:00 截止处切开：周三 30 分钟、周四 30 分钟。
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 3, 30),
      duration: const Duration(minutes: 60),
    );
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 8, 45),
      duration: const Duration(minutes: 15),
    );
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 6),
      duration: const Duration(minutes: 10),
      mode: StudyLogMode.focus,
    );
    await addLog(
      tester,
      startedAt: DateTime(2026, 12, 17, 7),
      duration: const Duration(minutes: 5),
      mode: StudyLogMode.active,
    );
    await settle(tester);

    await openStats(tester);

    for (var index = 0; index < 7; index++) {
      expect(weekRow(index), findsOneWidget, reason: '第 $index 天应有一行');
      expect(
        find.byKey(ValueKey('stats-week-bar-$index')),
        findsOneWidget,
        reason: '第 $index 天应有一条时间条',
      );
    }

    // 周一 30 分钟；周二没有记录；周三 60 + 30 = 90 分钟；周四 30 + 15 + 10 + 5 = 60 分钟。
    expect(under(weekRow(0), '周一'), findsOneWidget);
    expect(under(weekRow(0), '12/14'), findsOneWidget);
    expect(under(weekRow(0), '30 分钟'), findsOneWidget);
    expect(under(weekRow(1), '周二'), findsOneWidget);
    expect(under(weekRow(1), '12/15'), findsOneWidget);
    expect(under(weekRow(1), '0 分钟'), findsOneWidget);
    expect(under(weekRow(2), '周三'), findsOneWidget);
    expect(under(weekRow(2), '12/16'), findsOneWidget);
    expect(under(weekRow(2), '1 小时 30 分钟'), findsOneWidget);
    expect(under(weekRow(3), '周四'), findsOneWidget);
    expect(under(weekRow(3), '12/17'), findsOneWidget);
    expect(under(weekRow(3), '今天'), findsOneWidget);
    expect(under(weekRow(3), '1 小时'), findsOneWidget);

    // 未来三天只留空条与“—”。
    for (var index = 4; index < 7; index++) {
      expect(under(weekRow(index), '—'), findsOneWidget, reason: '第 $index 天');
      expect(under(weekRow(index), '0 分钟'), findsNothing);
    }
    for (final index in const [0, 1, 2, 4, 5, 6]) {
      expect(under(weekRow(index), '今天'), findsNothing, reason: '$index');
    }

    // 今天行用主色文字突出。
    final colors = tester.element(find.byType(StudyStatsPage)).zhixin.colors;
    final todayWeekday = tester.widget<Text>(
      find.descendant(of: weekRow(3), matching: find.text('周四')),
    );
    expect(todayWeekday.style?.color, colors.primary);
    final mondayWeekday = tester.widget<Text>(
      find.descendant(of: weekRow(0), matching: find.text('周一')),
    );
    expect(mondayWeekday.style?.color, colors.onSurface);

    // 补录用斜线块画出：周三有两笔补录（23:30 一笔与凌晨 03:30 拆到周三的一半），
    // 所以有两块斜线；周二没有记录，没有斜线。
    expect(
      find.descendant(of: weekRow(2), matching: find.byType(CustomPaint)),
      findsNWidgets(2),
    );
    expect(
      find.descendant(of: weekRow(1), matching: find.byType(CustomPaint)),
      findsNothing,
    );
    // 周四同时有专注（主色实色）、活跃（主色半透明）与补录（斜线）。
    final thursdayBoxes = tester
        .widgetList<DecoratedBox>(
          find.descendant(of: weekRow(3), matching: find.byType(DecoratedBox)),
        )
        .map((box) => (box.decoration as BoxDecoration).color)
        .toList();
    expect(thursdayBoxes, contains(colors.primary));
    expect(thursdayBoxes, contains(colors.primary.withValues(alpha: 0.55)));
    expect(
      find.descendant(of: weekRow(3), matching: find.byType(CustomPaint)),
      findsNWidgets(2),
      reason: '周四有凌晨拆过来的 30 分钟与 08:45 的 15 分钟两笔补录',
    );

    // 累计与今日分模式取自同一组归属桶：本周 30 + 0 + 90 + 60 = 180 分钟。
    expect(
      under(find.byKey(const ValueKey('stats-week-total')), '3 小时'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-today-total')), '1 小时'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-mode-focus')), '10 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-mode-active')), '5 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-mode-manual')), '45 分钟'),
      findsOneWidget,
    );

    final semantics = tester.ensureSemantics();
    try {
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('stats-week-bar-3')))
            .label,
        contains('周四 12月17日 学习 1 小时：专注 10 分钟，活跃 5 分钟，补录 45 分钟'),
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('stats-week-bar-4')))
            .label,
        contains('未来日期，暂无学习记录'),
      );
    } finally {
      semantics.dispose();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有记录时仍显示七天与掌握度分布', (tester) async {
    await openAppForStats(tester);
    await openStats(tester);

    expect(find.byKey(const ValueKey('stats-week')), findsOneWidget);
    for (var index = 0; index < 7; index++) {
      expect(weekRow(index), findsOneWidget);
      expect(find.byKey(ValueKey('stats-week-bar-$index')), findsOneWidget);
    }
    expect(under(weekRow(0), '周一'), findsOneWidget);
    expect(under(weekRow(0), '12/14'), findsOneWidget);
    expect(under(weekRow(0), '0 分钟'), findsOneWidget);
    expect(under(weekRow(3), '周四'), findsOneWidget);
    expect(under(weekRow(3), '12/17'), findsOneWidget);
    expect(under(weekRow(3), '今天'), findsOneWidget);
    expect(under(weekRow(3), '0 分钟'), findsOneWidget);
    for (var index = 4; index < 7; index++) {
      expect(under(weekRow(index), '—'), findsOneWidget);
    }
    expect(
      find.descendant(of: weekRow(0), matching: find.byType(CustomPaint)),
      findsNothing,
      reason: '没有补录时时间条不画斜线',
    );

    expect(
      under(find.byKey(const ValueKey('stats-today-total')), '还没有记录'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-week-total')), '还没有记录'),
      findsOneWidget,
    );

    await scrollStatsTo(tester, find.byKey(const ValueKey('stats-mastery')));
    expect(find.text('还没有题目，整理进题库后会在这里按四档分布。'), findsOneWidget);
    for (final label in const ['未掌握', '模糊', '基本掌握', '已掌握']) {
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('stats-mastery')),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('stats-mastery')),
        matching: find.text('0'),
      ),
      findsNWidgets(4),
      reason: '四档都没有题时四列都写 0',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动补录计入当天并更新七天，撤销后恢复', (tester) async {
    await openAppForStats(tester);
    await openStats(tester);

    await scrollStatsTo(
      tester,
      find.byKey(const ValueKey('stats-manual-submit')),
    );
    expect(find.byType(EditableText), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '25');
    await tester.pump();
    await tapStats(tester, find.byKey(const ValueKey('stats-manual-submit')));
    await settle(tester);

    // 补录 25 分钟之后：今日、本周、七天里的今天与手动补录一行都变成 25 分钟。
    await scrollStatsTo(
      tester,
      find.byKey(const ValueKey('stats-manual-undo')),
    );
    expect(
      find.byKey(const ValueKey('stats-manual-undo')),
      findsOneWidget,
      reason: '补录之后出现撤销这笔补录',
    );
    await scrollStatsTo(
      tester,
      find.byKey(const ValueKey('stats-today-total')),
      delta: -200,
    );
    expect(
      under(find.byKey(const ValueKey('stats-today-total')), '25 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-week-total')), '25 分钟'),
      findsOneWidget,
    );
    expect(under(weekRow(3), '25 分钟'), findsOneWidget);
    expect(
      under(find.byKey(const ValueKey('stats-mode-manual')), '25 分钟'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-mode-focus')), '还没有记录'),
      findsOneWidget,
    );

    // 撤销之后回到没有记录的状态。
    await tapStats(tester, find.byKey(const ValueKey('stats-manual-undo')));
    await settle(tester);
    expect(find.byKey(const ValueKey('stats-manual-undo')), findsNothing);
    await scrollStatsTo(
      tester,
      find.byKey(const ValueKey('stats-today-total')),
      delta: -200,
    );
    expect(
      under(find.byKey(const ValueKey('stats-today-total')), '还没有记录'),
      findsOneWidget,
    );
    expect(
      under(find.byKey(const ValueKey('stats-week-total')), '还没有记录'),
      findsOneWidget,
    );
    expect(under(weekRow(3), '0 分钟'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // 深色、大字号与横屏只影响排版：用一个独立的页面宿主把统计页按窄屏与横屏各排
  // 一遍，滚到页面底部确认没有溢出；数据里同时有补录与专注，斜线和分色也一起渲染。
  for (final (name, size) in [
    ('横屏大字号', const Size(844, 390)),
    ('窄屏大字号', const Size(320, 700)),
  ]) {
    testWidgets('$name不溢出', (tester) async {
      useFakeSecureStorage();
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final navigator = GlobalKey<NavigatorState>();
      scope = await pumpAppScope(
        tester,
        navigator: navigator,
        size: size,
        home: const SizedBox.shrink(),
      );
      await tester.runAsync(() async {
        await scope!.study.studyLogs.addManualLog(
          startedAt: DateTime(2026, 12, 17, 5),
          durationMinutes: 90,
        );
        await scope!.study.studyLogs.studyLogs.insert(
          mode: StudyLogMode.focus,
          startedAt: DateTime(2026, 12, 17, 7),
          endedAt: DateTime(2026, 12, 17, 7, 45),
          durationSeconds: 2700,
        );
        final learning = scope!.chat.learning;
        final question = await learning.capture(stem: '排版用的较长题干');
        final attempt = await learning.openAttempt(question);
        await learning.submit(
          attemptId: attempt.id,
          answerText: '答案',
          isCorrect: true,
        );
      });
      navigator.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const StudyStatsPage()),
      );
      await waitFor(tester, find.text('累计时长'));
      await tester.pumpAndSettle();

      for (var step = 0; step < 8; step++) {
        expect(tester.takeException(), isNull, reason: '$name 第 $step 屏');
        final scroll = statsScrollable();
        if (find
            .byKey(const ValueKey('stats-manual-submit'))
            .evaluate()
            .isNotEmpty) {
          await Scrollable.ensureVisible(
            tester.element(find.byKey(const ValueKey('stats-manual-submit'))),
            alignment: 0.4,
          );
          await tester.pumpAndSettle();
          break;
        }
        await tester.drag(scroll, const Offset(0, -320));
        await tester.pumpAndSettle();
      }
      expect(find.byKey(const ValueKey('stats-manual-submit')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
