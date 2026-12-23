import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/scroll_behavior.dart';

void main() {
  testWidgets('Android 纵向惯性滑行增加约一成，横向、慢拖和边界保持原样', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(platform: TargetPlatform.android),
        scrollBehavior: const ZhixinScrollBehavior(),
        home: ListView(children: const [SizedBox(height: 3000)]),
      ),
    );
    final physics = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position
        .physics;
    const stock = ClampingScrollPhysics();
    for (final direction in AxisDirection.values) {
      final metrics = FixedScrollMetrics(
        minScrollExtent: 0,
        maxScrollExtent: 10000,
        pixels: 5000,
        viewportDimension: 600,
        axisDirection: direction,
        devicePixelRatio: 2,
      );
      for (final speed in [-2000.0, 2000.0]) {
        double distance(ScrollPhysics p) =>
            p.createBallisticSimulation(metrics, speed)!.x(10) - metrics.pixels;
        final ratio = distance(physics) / distance(stock);
        expect(
          ratio,
          metrics.axis == Axis.vertical ? closeTo(1.1, 0.02) : equals(1),
        );
      }
      expect(physics.applyPhysicsToUserOffset(metrics, 12), 12);
      expect(physics.createBallisticSimulation(metrics, 0), isNull);
      expect(
        physics.createBallisticSimulation(metrics.copyWith(pixels: 0), -2000),
        isNull,
      );
      expect(
        physics.createBallisticSimulation(
          metrics.copyWith(pixels: 10000),
          2000,
        ),
        isNull,
      );
    }
  });
}
