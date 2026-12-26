import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/question.dart';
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

  testWidgets('未评价与未知档位省略刻度和语义，不向读屏报告未掌握', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      for (final mastery in [
        QuestionMastery.unrated,
        QuestionMastery.unknown,
      ]) {
        await tester.pumpWidget(
          pageHost(Scaffold(body: ZhixinMasteryTicks(mastery: mastery))),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ZhixinTicks), findsNothing);
        expect(find.bySemanticsLabel(RegExp('掌握度')), findsNothing);
      }
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('本轮十格显示已完成数量', (tester) async {
    await tester.pumpWidget(
      pageHost(const Scaffold(body: Center(child: ZhixinReviewTicks(done: 4)))),
    );
    await tester.pumpAndSettle();
    final ticks = tester.widget<ZhixinTicks>(find.byType(ZhixinTicks));
    expect(ticks.count, 10);
    expect(ticks.filled, 4);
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

  testWidgets('刻度使用单个 CustomPaint 绘制，减少动态效果时不创建 ticker', (tester) async {
    bool hasTicker() => tester
        .state(find.byType(ZhixinTicks))
        .toDiagnosticsNode()
        .getProperties()
        .any((property) => property.name == 'ticker' && property.value != null);

    await tester.pumpWidget(
      pageHost(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ZhixinTicks(count: 4, filled: 1)),
        ),
      ),
    );
    expect(find.byType(AnimatedContainer), findsNothing);
    expect(
      find.descendant(
        of: find.byType(ZhixinTicks),
        matching: find.byType(CustomPaint),
      ),
      findsOneWidget,
    );
    expect(hasTicker(), isFalse);

    await tester.pumpWidget(
      pageHost(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: Scaffold(body: ZhixinTicks(count: 4, filled: 4)),
        ),
      ),
    );
    await tester.pump();
    expect(hasTicker(), isFalse);
  });
}
