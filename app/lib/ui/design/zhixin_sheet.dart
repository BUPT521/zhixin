import 'dart:async';
import 'dart:ui' show ImageFilter;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

/// 普通筛选与长列表共用最高档，选择项目较多时多显示几行。
const standardSheetDetents = [0.60, 0.92];
const largeSheetDetents = [0.72, 0.92];

/// 从底部滑出的 iOS 风格毛玻璃圆角面板，自带顶部精致拖拽条、安全区与轻触觉反馈。
///
/// 遮罩与对话框同一套：遮罩色取 Forui 主题的 `barrier`，背后整屏按
/// [ZhixinGlass.modalBarrierBlur] 的档位模糊；面板与对话框的卡片都不再自行做
/// 一次背景模糊。
///
/// 高度交给 `isScrollControlled`：内容少时按内容高度停住，内容多时在面板里
/// 滚动，不会被截到 9/16。顶部安全区由 `useSafeArea` 处理，底部安全区收在
/// [ZhixinSheet] 里，调用方不再各自包一层。
///
/// 传入 [detents]（例如 `[0.55, 0.92]`）时启用多段吸附高度，支持半屏与近全屏
/// 之间跟手拖拽切换。面板只改自己的位置，底层页面保持原样，不跟着缩放。
///
/// 面板有自己的标题时传 [title]：标题与页名同档，下面可以再给一句 [subtitle]，
/// 右侧的 [trailing] 放这一张面板自己的动作（例如“清除”）。标题、说明与动作都
/// 留在面板顶部，不随内容滚动；内容与它们的左右边距都取 `space.page`。
/// 长列表可设 [primaryList] 并使用 primary 的滚动视图，直接接收拖拽控制器，
/// 避免外层滚动容器给列表无限高度，导致全部候选一次构建。
Future<T?> showZhixinSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? title,
  String? subtitle,
  Widget? trailing,
  List<double>? detents,
  double? initialDetent,
  bool primaryList = false,
}) {
  ZhixinHaptics.light();
  const motion = ZhixinMotion();
  final animationStyle = context.reduceMotion
      ? AnimationStyle.noAnimation
      : AnimationStyle(
          duration: motion.spring,
          reverseDuration: motion.emphasized,
          curve: motion.springGentle,
          reverseCurve: motion.move.flipped,
        );
  final navigator = Navigator.of(context);
  final localizations = MaterialLocalizations.of(context);
  return navigator.push(
    _ZhixinSheetRoute<T>(
      barrierColor: forui.FTheme.of(context).colors.barrier,
      reduceTransparency: context.reduceTransparency,
      capturedThemes: InheritedTheme.capture(
        from: context,
        to: navigator.context,
      ),
      barrierLabel: localizations.scrimLabel,
      barrierOnTapHint: localizations.scrimOnTapHint(
        localizations.bottomSheetLabel,
      ),
      backgroundColor: Colors.transparent,
      elevation: 0,
      isScrollControlled: true,
      useSafeArea: true,
      sheetAnimationStyle: animationStyle,
      builder: (sheetContext) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final height = constraints.maxHeight;
            if (detents == null || detents.isEmpty) {
              return ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: height * standardSheetDetents.last,
                ),
                child: ZhixinSheet(
                  title: title,
                  subtitle: subtitle,
                  trailing: trailing,
                  child: builder(context),
                ),
              );
            }
            // 以路由扣除顶部安全区后的可用高度为准。先限幅再去重，保证吸附点严格递增。
            final short = height < 480;
            final sorted = {
              for (final stop in detents) stop.clamp(0.2, 0.98),
              if (short &&
                  detents.every((stop) => stop < standardSheetDetents.last))
                standardSheetDetents.last,
            }.toList()..sort();
            final initial = short
                ? sorted.last
                : (initialDetent ?? sorted.first).clamp(
                    sorted.first,
                    sorted.last,
                  );
            return _DetentsSheetHost(
              title: title,
              subtitle: subtitle,
              trailing: trailing,
              detents: sorted,
              minSize: sorted.first,
              maxSize: sorted.last,
              initialSize: initial,
              primaryList: primaryList,
              builder: builder,
            );
          },
        );
      },
    ),
  );
}

/// 面板的路由：在 Material 的遮罩下面补一层与对话框同档的背景模糊。
///
/// [ModalBottomSheetRoute] 的遮罩只把背后染暗，页面本身仍然清楚；对话框的遮罩
/// 由 Forui 与 [ZhixinGlass.dialogBarrierFilter] 整屏模糊。这里在 Material 的
/// 遮罩下面增加一层同样按动画分档的模糊（[ZhixinGlass.modalBarrierBlur]），染色
/// 继续交给 [AnimatedModalBarrier]，打开与关闭时两处一起进退。系统开启“减少
/// 透明度”时只染色，与对话框的处理一致。
class _ZhixinSheetRoute<T> extends ModalBottomSheetRoute<T> {
  _ZhixinSheetRoute({
    required super.builder,
    super.capturedThemes,
    super.barrierLabel,
    super.barrierOnTapHint,
    super.backgroundColor,
    super.elevation,
    required super.isScrollControlled,
    super.useSafeArea,
    super.sheetAnimationStyle,
    required this.barrierColor,
    required this.reduceTransparency,
  });

  @override
  final Color barrierColor;
  final bool reduceTransparency;

  @override
  Widget buildModalBarrier() {
    final barrier = super.buildModalBarrier();
    if (reduceTransparency || offstage) return barrier;
    final routeAnimation = animation!;
    ImageFilter? lastFilter;
    Widget? lastBackdrop;
    return Stack(
      fit: StackFit.expand,
      children: [
        AnimatedBuilder(
          animation: routeAnimation,
          child: const SizedBox.expand(),
          builder: (context, child) {
            final filter = ZhixinGlass.modalBarrierBlur(routeAnimation.value);
            if (!identical(filter, lastFilter) || lastBackdrop == null) {
              lastFilter = filter;
              lastBackdrop = BackdropFilter(filter: filter, child: child);
            }
            return lastBackdrop!;
          },
        ),
        barrier,
      ],
    );
  }
}

/// 承载多段吸附高度的面板容器：把顶部拖拽条与滚动区统一接到同一个
/// [DraggableScrollableController]，并在跨档吸附时给出轻触觉反馈；
/// 拖过最低档时面板跟着手指向下位移，松手后按阈值收起或回弹。
class _DetentsSheetHost extends StatefulWidget {
  const _DetentsSheetHost({
    required this.title,
    required this.subtitle,
    required this.trailing,
    required this.detents,
    required this.minSize,
    required this.maxSize,
    required this.initialSize,
    required this.primaryList,
    required this.builder,
  });

  final String? title;
  final String? subtitle;
  final Widget? trailing;
  final List<double> detents;
  final double minSize;
  final double maxSize;
  final double initialSize;
  final bool primaryList;
  final WidgetBuilder builder;

  @override
  State<_DetentsSheetHost> createState() => _DetentsSheetHostState();
}

class _DetentsSheetHostState extends State<_DetentsSheetHost>
    with SingleTickerProviderStateMixin {
  final DraggableScrollableController _controller =
      DraggableScrollableController();
  late final AnimationController _resetBelowController = AnimationController(
    vsync: this,
  )..addListener(_onResetBelowTick);
  late int _activeDetent = _nearestDetentIndex(widget.initialSize);
  final ValueNotifier<double> _belowMinDrag = ValueNotifier<double>(0.0);
  double _resetBelowFrom = 0.0;

  @override
  void dispose() {
    _resetBelowController.dispose();
    _belowMinDrag.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _updateBelowMinDrag(double value) {
    final maxPull = _controller.isAttached
        ? _controller.sizeToPixels(widget.minSize)
        : 320.0;
    final clamped = value.clamp(0.0, maxPull);
    if ((clamped - _belowMinDrag.value).abs() > 0.1 ||
        (clamped == 0.0 && _belowMinDrag.value != 0.0)) {
      _belowMinDrag.value = clamped;
    }
  }

  void _onResetBelowTick() {
    final t = const ZhixinMotion().springSnappy.transform(
      _resetBelowController.value,
    );
    _updateBelowMinDrag(_resetBelowFrom * (1.0 - t));
  }

  int _nearestDetentIndex(double extent) {
    var best = 0;
    var bestDist = (extent - widget.detents[0]).abs();
    for (var i = 1; i < widget.detents.length; i++) {
      final dist = (extent - widget.detents[i]).abs();
      if (dist < bestDist) {
        best = i;
        bestDist = dist;
      }
    }
    return best;
  }

  bool _onExtentNotification(DraggableScrollableNotification notification) {
    if (widget.detents.length <= 1) return false;
    final nearest = _nearestDetentIndex(notification.extent);
    if (nearest != _activeDetent &&
        (notification.extent - widget.detents[nearest]).abs() <= 0.03) {
      _activeDetent = nearest;
      ZhixinHaptics.selection();
    }
    return false;
  }

  void _onHandleDragUpdate(DragUpdateDetails details) {
    if (!_controller.isAttached) return;
    _resetBelowController.stop();
    final height = _controller.sizeToPixels(1);
    if (height <= 0) return;
    if (_belowMinDrag.value > 0 && details.delta.dy < 0) {
      final remaining = _belowMinDrag.value + details.delta.dy;
      if (remaining > 0) {
        _updateBelowMinDrag(remaining);
        return;
      }
      _updateBelowMinDrag(0.0);
      final leftover = -remaining;
      _controller.jumpTo(
        (_controller.size + leftover / height).clamp(
          widget.minSize,
          widget.maxSize,
        ),
      );
      return;
    }
    final deltaFraction = -details.delta.dy / height;
    final raw = _controller.size + deltaFraction;
    if (raw < widget.minSize) {
      _controller.jumpTo(widget.minSize);
      _updateBelowMinDrag(_belowMinDrag.value + details.delta.dy);
      return;
    }
    if (_belowMinDrag.value > 0) _updateBelowMinDrag(0.0);
    _controller.jumpTo(raw.clamp(widget.minSize, widget.maxSize));
  }

  void _onHandleDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    final current = _controller.isAttached
        ? _controller.size
        : widget.initialSize;
    final belowMin = _belowMinDrag.value;
    final dismissByPull =
        (belowMin > 72) || (velocity > 700 && current <= widget.minSize + 0.04);
    if (dismissByPull) {
      Navigator.of(context).maybePop();
      return;
    }
    if (belowMin > 0) {
      final duration = context.motionOf(const ZhixinMotion().spring);
      if (duration == Duration.zero) {
        _updateBelowMinDrag(0.0);
      } else {
        _resetBelowFrom = belowMin;
        _resetBelowController
          ..duration = duration
          ..forward(from: 0);
      }
      return;
    }
    if (!_controller.isAttached || widget.detents.isEmpty) return;
    var targetIndex = _nearestDetentIndex(current);
    if (velocity < -450 && targetIndex < widget.detents.length - 1) {
      targetIndex++;
    } else if (velocity > 450 && targetIndex > 0) {
      targetIndex--;
    }
    final target = widget.detents[targetIndex];
    final motion = const ZhixinMotion();
    final duration = context.motionOf(motion.spring);
    if (duration == Duration.zero) {
      _controller.jumpTo(target);
    } else {
      unawaited(
        _controller.animateTo(
          target,
          duration: duration,
          curve: motion.springSnappy,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<DraggableScrollableNotification>(
      onNotification: _onExtentNotification,
      child: DraggableScrollableSheet(
        controller: _controller,
        expand: false,
        snap: true,
        snapSizes: widget.detents.length > 1 ? widget.detents : null,
        initialChildSize: widget.initialSize,
        minChildSize: widget.minSize,
        maxChildSize: widget.maxSize,
        builder: (dragContext, scrollController) =>
            ValueListenableBuilder<double>(
              valueListenable: _belowMinDrag,
              child: RepaintBoundary(
                child: ZhixinSheet(
                  title: widget.title,
                  subtitle: widget.subtitle,
                  trailing: widget.trailing,
                  onHandleDragUpdate: _onHandleDragUpdate,
                  onHandleDragEnd: _onHandleDragEnd,
                  child: _scrollBody(
                    scrollController,
                    widget.builder(dragContext),
                  ),
                ),
              ),
              builder: (_, offset, child) =>
                  Transform.translate(offset: Offset(0, offset), child: child),
            ),
      ),
    );
  }

  Widget _scrollBody(ScrollController controller, Widget child) {
    Widget scrollAll() => SingleChildScrollView(
      controller: controller,
      physics: const AlwaysScrollableScrollPhysics(),
      child: child,
    );
    if (!widget.primaryList) return scrollAll();
    return LayoutBuilder(
      builder: (context, constraints) {
        // 横屏或大字号下留不出列表空间时，允许输入框和操作按钮一起滚动。
        if (constraints.maxHeight <
            MediaQuery.textScalerOf(context).scale(180)) {
          return scrollAll();
        }
        return PrimaryScrollController(controller: controller, child: child);
      },
    );
  }
}

/// iOS 风格毛玻璃卡片容器，包含顶部居中拖拽条、底部安全区与可选标题。
class ZhixinSheet extends StatelessWidget {
  const ZhixinSheet({
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    this.onHandleDragUpdate,
    this.onHandleDragEnd,
    super.key,
  });

  final Widget child;

  /// 面板标题；为空时不显示标题，也不额外加边距。
  final String? title;

  /// 标题下的一句说明；为空时不占位置。
  final String? subtitle;

  /// 标题行右侧的动作，例如“清除”；与标题同一行，不随内容滚动。
  final Widget? trailing;

  /// 多段高度模式下把顶部拖拽条的纵向拖动转给外层 [DraggableScrollableController]。
  final GestureDragUpdateCallback? onHandleDragUpdate;
  final GestureDragEndCallback? onHandleDragEnd;

  static const _handleWidth = 36.0;
  static const _handleHeight = 4.5;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;
    final borderRadius = BorderRadius.vertical(
      top: theme.radius.feature.topLeft,
    );
    final title = this.title;

    final body = title == null
        ? child
        : Padding(
            padding: EdgeInsets.fromLTRB(
              theme.space.page,
              0,
              theme.space.page,
              theme.space.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: EdgeInsets.only(bottom: theme.space.md),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Semantics(
                              header: true,
                              child: Text(title, style: theme.text.titleLarge),
                            ),
                            if (subtitle case final subtitle?)
                              Padding(
                                padding: EdgeInsets.only(top: theme.space.xs),
                                child: Text(
                                  subtitle,
                                  style: theme.text.bodySmall.copyWith(
                                    color: theme.colors.onSurfaceVariant,
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                      if (trailing case final trailing?) ...[
                        SizedBox(width: theme.space.sm),
                        trailing,
                      ],
                    ],
                  ),
                ),
                // 内容多时由它自己滚动：面板给的高度有上限，Flexible 让滚动区
                // 停在剩余高度里，不会把标题顶出屏幕。
                Flexible(child: child),
              ],
            ),
          );

    Widget handle = Center(
      child: Padding(
        padding: const EdgeInsets.only(top: 10, bottom: 12),
        child: Container(
          width: _handleWidth,
          height: _handleHeight,
          decoration: BoxDecoration(
            color: theme.colors.onSurfaceVariant.withValues(
              alpha: light ? 0.28 : 0.38,
            ),
            borderRadius: BorderRadius.circular(_handleHeight / 2),
          ),
        ),
      ),
    );
    if (onHandleDragUpdate != null || onHandleDragEnd != null) {
      handle = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragUpdate: onHandleDragUpdate,
        onVerticalDragEnd: onHandleDragEnd,
        child: handle,
      );
    }

    final sheetContent = SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // iOS 风格顶部居中拖拽指示条。
          handle,
          Flexible(child: body),
        ],
      ),
    );

    final sheet = DecoratedBox(
      decoration: ZhixinGlass.sheetDecoration(
        cardColor: theme.colors.card,
        borderColor: theme.colors.outlineVariant,
        light: light,
        reduceTransparency: reduceTransparency,
      ),
      child: sheetContent,
    );

    // 背景已经由遮罩统一模糊，面板不再自行做：与对话框卡片一样只叠加色纱。
    return ClipRSuperellipse(borderRadius: borderRadius, child: sheet);
  }
}

/// 面板内容的列表：高度按内容走，滚动交给面板自己，底部留一档留白。
///
/// 筛选、选择标签与选择页码四处原先各写一份同样的 `ListView`；现在只留这一处，
/// 调用方只给 [children]，不再各自重复配置滚动与内边距。
class ZhixinSheetList extends StatelessWidget {
  const ZhixinSheetList({super.key, required this.children, this.padding});

  final List<Widget> children;

  /// 整块列表的内边距；不传时只在底部留一档 `space.lg`。
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ListView(
      shrinkWrap: true,
      primary: false,
      physics:
          context.findAncestorWidgetOfExactType<_DetentsSheetHost>() == null
          ? null
          : const NeverScrollableScrollPhysics(),
      padding: padding ?? EdgeInsets.only(bottom: theme.space.lg),
      children: children,
    );
  }
}
