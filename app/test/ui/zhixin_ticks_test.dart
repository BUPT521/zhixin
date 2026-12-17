import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';

import '../support/ui_harness.dart';

void main() {
  testWidgets('掌握度四格从一格到四格依次填满并带文字语义', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      for (final (index, mastery) in ZhixinMasteryTicks.levels.indexed) {
        await tester.pumpWidget(
          pageHost(
            Scaffold(
              body: Center(child: ZhixinMasteryTicks(mastery: mastery)),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final ticks = tester.widget<ZhixinTicks>(
          find.descendant(
            of: find.byType(ZhixinMasteryTicks),
            matching: find.byType(ZhixinTicks),
          ),
        );
        expect(ticks.filled, index + 1);
        expect(find.bySemanticsLabel('掌握度 ${mastery.label}'), findsOneWidget);
      }
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('提示五格与本轮十格显示对应数量', (tester) async {
    await tester.pumpWidget(
      pageHost(
        Scaffold(
          body: Column(
            children: [
              const ZhixinHintTicks(level: 3),
              const ZhixinReviewTicks(done: 4),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final ticks = tester
        .widgetList<ZhixinTicks>(find.byType(ZhixinTicks))
        .toList();
    expect(ticks.first.count, 5);
    expect(ticks.first.filled, 3);
    expect(ticks.last.count, 10);
    expect(ticks.last.filled, 4);
  });

  testWidgets('可点掌握度四格每格都有 48 见方的命中区域', (tester) async {
    QuestionMastery? chosen;
    await tester.pumpWidget(
      pageHost(
        Scaffold(
          body: Center(
            child: ZhixinMasteryTicks(
              mastery: QuestionMastery.vague,
              onChanged: (value) => chosen = value,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final cells = find.descendant(
      of: find.byType(ZhixinMasteryTicks),
      matching: find.byType(GestureDetector),
    );
    expect(cells, findsNWidgets(4));
    for (var index = 0; index < 4; index++) {
      final size = tester.getSize(cells.at(index));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
    }
    await tester.tap(cells.at(3));
    expect(chosen, QuestionMastery.mastered);
  });

  testWidgets('今日时间条画出三种时长与补录说明', (tester) async {
    final day = DateTime(2026, 12, 17);
    final logs = [
      StudyLog(
        id: 'focus',
        mode: StudyLogMode.focus,
        startedAt: day.add(const Duration(hours: 8)),
        endedAt: day.add(const Duration(hours: 8, minutes: 30)),
        durationSeconds: 1800,
      ),
      StudyLog(
        id: 'active',
        mode: StudyLogMode.active,
        startedAt: day.add(const Duration(hours: 9)),
        endedAt: day.add(const Duration(hours: 9, minutes: 20)),
        durationSeconds: 1200,
      ),
      StudyLog(
        id: 'manual',
        mode: StudyLogMode.manual,
        startedAt: day.add(const Duration(hours: 10)),
        endedAt: day.add(const Duration(hours: 10)),
        durationSeconds: 600,
      ),
    ];
    await tester.pumpWidget(
      pageHost(
        Scaffold(
          body: ZhixinStudyTimeBar(
            logs: logs,
            dayStart: day.add(const Duration(hours: 4)),
            now: day.add(const Duration(hours: 20)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('4:00'), findsOneWidget);
    expect(find.text('现在'), findsOneWidget);
    expect(find.text('阅读与讨论'), findsOneWidget);
    expect(find.text('专注'), findsOneWidget);
    expect(find.text('补录（不计时刻）'), findsOneWidget);
    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('今日时间条只计归属日内的时长，跨截止点的记录不重复计入', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final day = DateTime(2026, 12, 17);
      await tester.pumpWidget(
        pageHost(
          Scaffold(
            body: ZhixinStudyTimeBar(
              logs: [
                StudyLog(
                  id: 'cross-focus',
                  mode: StudyLogMode.focus,
                  startedAt: day.add(const Duration(hours: 3, minutes: 30)),
                  endedAt: day.add(const Duration(hours: 4, minutes: 30)),
                  durationSeconds: 3600,
                ),
                StudyLog(
                  id: 'cross-manual',
                  mode: StudyLogMode.manual,
                  startedAt: day.add(const Duration(hours: 3)),
                  endedAt: day.add(const Duration(hours: 4, minutes: 30)),
                  durationSeconds: 5400,
                ),
              ],
              dayStart: day.add(const Duration(hours: 4)),
              now: day.add(const Duration(hours: 5)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      // 两条记录在 4:00 之后各剩 30 分钟，共 60 分钟；整段相加会误报 150 分钟。
      expect(find.bySemanticsLabel(RegExp('今日学习时间分布，共 60 分钟')), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('掌握度分布显示四档题数', (tester) async {
    await tester.pumpWidget(
      pageHost(
        Scaffold(
          body: ZhixinMasteryDistribution(
            counts: {
              QuestionMastery.unmastered: 4,
              QuestionMastery.vague: 2,
              QuestionMastery.basic: 3,
              QuestionMastery.mastered: 1,
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final mastery in ZhixinMasteryTicks.levels) {
      expect(find.text(mastery.label), findsOneWidget);
    }
    expect(find.text('4'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('3'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('减少动态效果时不留下待触发的填格计时器', (tester) async {
    await tester.pumpWidget(
      pageHost(
        const Scaffold(
          body: ZhixinTicks(count: 4, filled: 1, semanticLabel: '掌握度 未掌握'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(
      pageHost(
        const Scaffold(
          body: ZhixinTicks(count: 4, filled: 4, semanticLabel: '掌握度 已掌握'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ZhixinTicks), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
