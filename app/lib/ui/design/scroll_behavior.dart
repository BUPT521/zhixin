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

/// 正文的滚动提示不参与手势。内容只多出几像素时仍可滚到末尾，
/// 但不显示几乎占满视口的滑块。尺寸变化时沿用同一个滚动位置。
class ZhixinScrollHint extends StatefulWidget {
  const ZhixinScrollHint({
    super.key,
    required this.controller,
    required this.color,
    required this.child,
  });

  final ScrollController controller;
  final Color color;
  final Widget child;

  @override
  State<ZhixinScrollHint> createState() => _ZhixinScrollHintState();
}

class _ZhixinScrollHintState extends State<ZhixinScrollHint> {
  bool _visible = false;

  bool _measure(ScrollMetricsNotification notification) {
    if (notification.depth != 0) return false;
    final metrics = notification.metrics;
    final overflow = metrics.maxScrollExtent - metrics.minScrollExtent;
    final visible = overflow > 8 && overflow > metrics.viewportDimension * 0.02;
    if (_visible != visible) setState(() => _visible = visible);
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: _measure,
        child: RawScrollbar(
          controller: widget.controller,
          padding: EdgeInsets.zero,
          interactive: false,
          thumbVisibility: _visible,
          thickness: 2,
          crossAxisMargin: -2,
          radius: const Radius.circular(1),
          thumbColor: _visible ? widget.color : Colors.transparent,
          child: widget.child,
        ),
      );
}
