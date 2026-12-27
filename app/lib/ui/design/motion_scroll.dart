part of 'motion.dart';

/// 页面纵向滚动从落指位置计算位移。可点行与列表竞争手势时，仍由系统判定
/// 点击或拖动，确认拖动后计入判定前的位移，短划才和从空白处起滑一样远。
const pageDragStartBehavior = DragStartBehavior.down;

/// 将列表行的即时按下高亮抑制回调传给行尾按钮、开关等独立子交互控件。
///
/// 点击行尾菜单、开关或独立按钮时，由子控件在落指阶段先登记本次指针编号，
/// 祖先列表行收到同一指针的落指事件后跳过整行高亮。
class RowHighlightScope extends InheritedWidget {
  const RowHighlightScope({
    required this.onSuppress,
    required super.child,
    super.key,
  });

  final ValueChanged<int> onSuppress;

  static void suppress(BuildContext context, int pointer) {
    context.getInheritedWidgetOfExactType<RowHighlightScope>()?.onSuppress(
      pointer,
    );
  }

  @override
  bool updateShouldNotify(RowHighlightScope oldWidget) =>
      onSuppress != oldWidget.onSuppress;
}

/// 包裹列表行内的独立交互控件（如图标按钮、开关与行内操作按钮），按下它时不
/// 触发外层整行的按下高亮。
class SuppressRowHighlight extends StatelessWidget {
  const SuppressRowHighlight({
    required this.child,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) =>
          RowHighlightScope.suppress(context, event.pointer),
      child: child,
    );
  }
}

/// 跨页共享元素转场（Hero）的统一标签命名空间，避免常驻多栏页面之间发生 tag 冲突。
abstract final class ZhixinHeroTags {
  static String image(String path) => 'zhixin-hero-image:$path';

  static String materialTitle(String materialId) =>
      'zhixin-hero-material:$materialId';

  static String continueEntry(String id) => 'zhixin-hero-continue:$id';
}

/// 遵循知新动效规范的共享元素转场容器：
/// - 开启 [transitionOnUserGestures]，让 iOS 边缘右滑返回时共享元素能跟手还原；
/// - 飞行期间自动用透明 [Material] 包裹，避免文本元素丢失默认文字样式；
/// - 开启系统“减少动态效果”时直接返回 [child]，不做跨页飞行过渡。
class ZhixinHero extends StatelessWidget {
  const ZhixinHero({required this.tag, required this.child, super.key});

  final Object tag;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (context.reduceMotion) return child;
    return Hero(
      tag: tag,
      transitionOnUserGestures: true,
      flightShuttleBuilder:
          (
            flightContext,
            animation,
            flightDirection,
            fromHeroContext,
            toHeroContext,
          ) {
            final target = flightDirection == HeroFlightDirection.push
                ? toHeroContext.widget
                : fromHeroContext.widget;
            return Material(
              type: MaterialType.transparency,
              child: (target as Hero).child,
            );
          },
      child: child,
    );
  }
}
