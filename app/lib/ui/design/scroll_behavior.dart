import 'package:material_ui/material_ui.dart';

class ZhixinScrollBehavior extends MaterialScrollBehavior {
  const ZhixinScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return switch (getPlatform(context)) {
      TargetPlatform.android => _AndroidScrollPhysics(
        parent: super.getScrollPhysics(context),
      ),
      TargetPlatform.iOS || TargetPlatform.macOS => const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      _ => super.getScrollPhysics(context),
    };
  }
}

class _AndroidScrollPhysics extends ScrollPhysics {
  const _AndroidScrollPhysics({super.parent});

  @override
  _AndroidScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      _AndroidScrollPhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final simulation = super.createBallisticSimulation(position, velocity);
    // 保留系统的停止阈值与越界恢复，只让纵向惯性滑行距离增加约一成。
    if (position.axis != Axis.vertical ||
        simulation is! ClampingScrollSimulation) {
      return simulation;
    }
    return ClampingScrollSimulation(
      position: position.pixels,
      velocity: velocity,
      friction: 0.013,
      tolerance: simulation.tolerance,
    );
  }
}
