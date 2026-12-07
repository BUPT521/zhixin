import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui show Image;
import 'dart:ui' show lerpDouble;

import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/physics.dart' show SpringSimulation, Tolerance;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_glass.dart';

/// 长按预览菜单中的单个动作项。
class ZhixinContextAction {
  const ZhixinContextAction({
    required this.label,
    required this.onSelected,
    this.icon,
    this.destructive = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback onSelected;
  final bool destructive;
}

/// 列表行左右滑动触发的快捷动作。
class ZhixinSwipeAction {
  const ZhixinSwipeAction({
    required this.label,
    required this.icon,
    required this.onTriggered,
    this.backgroundColor,
    this.destructive = false,
  });

  final String label;
  final IconData icon;
  final VoidCallback onTriggered;
  final Color? backgroundColor;
  final bool destructive;
}

/// 为列表项统一提供 iOS 风格的长按预览菜单（Context Menu）与行内左右滑快捷动作
/// （Swipe Actions）。
///
/// - 长按前先以轻微蓄力微缩提示，触发时伴随中等触觉反馈并按原行屏幕位置就近弹出
///   背景模糊的预览卡片与紧凑动作列表；
/// - 左右滑行内动作跨过 22% 阈值时轻震并弹出图标，越过阈值后施加橡皮筋阻尼，
///   松手后以物理弹簧回弹，由数据流驱动列表刷新。
class ZhixinInteractiveRow extends StatelessWidget {
  const ZhixinInteractiveRow({
    required this.rowKey,
    required this.child,
    this.previewTitle,
    this.previewSubtitle,
    this.contextActions = const [],
    this.leadingSwipe,
    this.trailingSwipe,
    this.clipRadius,
    super.key,
  });

  final Key rowKey;
  final Widget child;
  final String? previewTitle;
  final String? previewSubtitle;
  final List<ZhixinContextAction> contextActions;

  /// 向右滑动（从左到右）触发的快捷动作。
  final ZhixinSwipeAction? leadingSwipe;

  /// 向左滑动（从右到左）触发的快捷动作。
  final ZhixinSwipeAction? trailingSwipe;

  /// 滑动底色裁切用的圆角；为空时按独立卡片的圆角。行收进分组卡片之后由外层
  /// 卡片负责圆角，这里传 `BorderRadius.zero`，中间行的裁切不再带圆角。
  final BorderRadius? clipRadius;

  @override
  Widget build(BuildContext context) {
    Widget current = child;

    if (contextActions.isNotEmpty) {
      current = _ContextMenuRow(
        previewTitle: previewTitle,
        previewSubtitle: previewSubtitle,
        contextActions: contextActions,
        child: current,
      );
    }

    final leading = leadingSwipe;
    final trailing = trailingSwipe;
    if (leading == null && trailing == null) return current;

    return _SwipeActionRow(
      key: rowKey,
      leading: leading,
      trailing: trailing,
      clipRadius: clipRadius ?? context.zhixin.radius.card,
      child: current,
    );
  }
}

/// 承载长按蓄力微缩（1.0 → 0.96）与就近定位弹出的上下文菜单宿主。
class _ContextMenuRow extends StatefulWidget {
  const _ContextMenuRow({
    required this.previewTitle,
    required this.previewSubtitle,
    required this.contextActions,
    required this.child,
  });

  final String? previewTitle;
  final String? previewSubtitle;
  final List<ZhixinContextAction> contextActions;
  final Widget child;

  @override
  State<_ContextMenuRow> createState() => _ContextMenuRowState();
}

class _ContextMenuRowState extends State<_ContextMenuRow> {
  static const double _anticipationScale = 0.96;
  static const Duration _anticipationDelay = Duration(milliseconds: 140);

  final GlobalKey _anchorKey = GlobalKey();
  int? _pointer;
  Offset? _downPosition;
  Timer? _anticipationTimer;
  bool _anticipating = false;

  @override
  void dispose() {
    _anticipationTimer?.cancel();
    super.dispose();
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
    _pointer = event.pointer;
    _downPosition = event.position;
    _anticipationTimer?.cancel();
    if (context.reduceMotion) return;
    _anticipationTimer = Timer(_anticipationDelay, () {
      if (!mounted || _pointer != event.pointer) return;
      setState(() => _anticipating = true);
    });
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _downPosition == null) return;
    if ((event.position - _downPosition!).distance > kTouchSlop) {
      _clearAnticipation();
    }
  }

  void _onPointerEnd(PointerEvent event) {
    if (event.pointer != _pointer) return;
    _clearAnticipation();
  }

  void _clearAnticipation() {
    _pointer = null;
    _downPosition = null;
    _anticipationTimer?.cancel();
    _anticipationTimer = null;
    if (_anticipating && mounted) {
      setState(() => _anticipating = false);
    }
  }

  Future<void> _showContextMenu(BuildContext context) async {
    _clearAnticipation();
    final box = _anchorKey.currentContext?.findRenderObject() as RenderBox?;
    final anchorRect = box == null || !box.hasSize
        ? null
        : box.localToGlobal(Offset.zero) & box.size;
    ZhixinHaptics.medium();
    final reduceMotion = context.reduceMotion;
    final reduceTransparency = context.reduceTransparency;
    const motion = ZhixinMotion();
    final selected = await showGeneralDialog<ZhixinContextAction>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭快捷菜单',
      barrierColor: Colors.black.withValues(
        alpha: reduceTransparency ? 0.45 : 0.28,
      ),
      transitionDuration: context.motionOf(motion.standard),
      pageBuilder: (dialogContext, _, _) => _ContextMenuCard(
        title: widget.previewTitle,
        subtitle: widget.previewSubtitle,
        actions: widget.contextActions,
        reduceTransparency: reduceTransparency,
      ),
      transitionBuilder: (dialogContext, animation, _, child) {
        final media = MediaQuery.of(dialogContext);
        final margin = dialogContext.zhixin.space.xl;
        final backdrop = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => Navigator.of(dialogContext).pop(),
          child: reduceTransparency
              ? const SizedBox.expand()
              : BackdropFilter(
                  filter: ZhixinGlass.modalBarrierFilter,
                  child: const SizedBox.expand(),
                ),
        );
        final scaleAlignment = _scaleAlignmentFor(anchorRect, media.size);
        final positioned = CustomSingleChildLayout(
          delegate: _ContextMenuLayoutDelegate(
            anchorRect: anchorRect,
            padding: media.padding,
            horizontalMargin: margin,
          ),
          child: reduceMotion
              ? child
              : _buildAnimatedMenu(animation, motion, scaleAlignment, child),
        );
        if (reduceMotion) {
          return Stack(fit: StackFit.expand, children: [backdrop, positioned]);
        }
        final reversing = animation.status == AnimationStatus.reverse;
        final fadeAnimation = animation.drive(
          CurveTween(curve: reversing ? motion.exit : motion.enter),
        );
        return Stack(
          fit: StackFit.expand,
          children: [
            // 模糊层固定占满全屏只做透明度渐变，避免跟着菜单卡片一起缩放露边，也避免全屏模糊半径逐帧重建管线。
            FadeTransition(opacity: fadeAnimation, child: backdrop),
            positioned,
          ],
        );
      },
    );
    if (selected != null) {
      if (selected.destructive) {
        ZhixinHaptics.warning();
      } else {
        ZhixinHaptics.selection();
      }
      selected.onSelected();
    }
  }

  static Alignment _scaleAlignmentFor(Rect? anchorRect, Size screenSize) {
    if (anchorRect == null || screenSize.height <= 0) return Alignment.center;
    final ratio = (anchorRect.center.dy / screenSize.height).clamp(0.0, 1.0);
    if (ratio < 0.35) return Alignment.topCenter;
    if (ratio > 0.65) return Alignment.bottomCenter;
    return Alignment.center;
  }

  static Widget _buildAnimatedMenu(
    Animation<double> animation,
    ZhixinMotion motion,
    Alignment alignment,
    Widget child,
  ) {
    final reversing = animation.status == AnimationStatus.reverse;
    final fadeAnimation = animation.drive(
      CurveTween(curve: reversing ? motion.exit : motion.enter),
    );
    final scaleAnimation = animation.drive(
      CurveTween(curve: reversing ? motion.exit : motion.springSnappy),
    );
    return FadeTransition(
      opacity: fadeAnimation,
      child: _ContextMenuScale(
        progress: animation,
        scale: Tween<double>(begin: 0.92, end: 1.0).animate(scaleAnimation),
        alignment: alignment,
        child: child,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    const motion = ZhixinMotion();
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: _onPointerDown,
      onPointerMove: _onPointerMove,
      onPointerUp: _onPointerEnd,
      onPointerCancel: _onPointerEnd,
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () => _showContextMenu(context),
        child: AnimatedScale(
          key: _anchorKey,
          scale: _anticipating ? _anticipationScale : 1.0,
          duration: context.motionOf(motion.fast),
          curve: motion.move,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 菜单卡片弹出时的缩放：动画期间只缩放一张同分辨率快照。
///
/// 直接缩放实时文字会让光栅线程按每一帧的比例重建字形图集，实测 67 帧里
/// `CreateGlyphAtlas` 出现 67 次、累计 154.9ms。这里在第一帧画完之后用
/// `toImageSync` 取一次快照，过渡期间只对快照做缩放，落定后再换回实时子树；
/// 实时的菜单项始终留在树里，点击区域与布局尺寸都不变。
class _ContextMenuScale extends StatefulWidget {
  const _ContextMenuScale({
    required this.progress,
    required this.scale,
    required this.alignment,
    required this.child,
  });

  /// 路由过渡的原始进度，用来判断动画是否仍在推进。
  final Animation<double> progress;

  /// 已经按曲线与起止值换算好的缩放比例。
  final Animation<double> scale;

  final Alignment alignment;
  final Widget child;

  @override
  State<_ContextMenuScale> createState() => _ContextMenuScaleState();
}

class _ContextMenuScaleState extends State<_ContextMenuScale> {
  final GlobalKey _boundaryKey = GlobalKey();
  ui.Image? _snapshot;
  Size? _snapshotSize;
  bool _captureScheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scheduleCapture();
  }

  @override
  void dispose() {
    _snapshot?.dispose();
    _snapshot = null;
    super.dispose();
  }

  void _scheduleCapture() {
    if (_captureScheduled || _snapshot != null) return;
    _captureScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      if (!mounted || _snapshot != null) return;
      final boundary =
          _boundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      if (boundary == null || !boundary.attached || !boundary.hasSize) return;
      if (boundary.size.isEmpty) return;
      if (boundary.debugNeedsPaint) {
        _scheduleCapture();
        return;
      }
      final dpr = MediaQuery.devicePixelRatioOf(context);
      try {
        final image = boundary.toImageSync(pixelRatio: dpr > 0 ? dpr : 1.0);
        if (!mounted) {
          image.dispose();
          return;
        }
        setState(() {
          _snapshot = image;
          _snapshotSize = boundary.size;
        });
      } catch (_) {
        // 无图形上下文或软件环境不支持同步截屏时回退实时子树缩放。
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.progress,
      child: RepaintBoundary(key: _boundaryKey, child: widget.child),
      builder: (context, live) {
        final image = _snapshot;
        final size = _snapshotSize;
        final animating =
            widget.progress.status == AnimationStatus.forward ||
            widget.progress.status == AnimationStatus.reverse;
        // 过渡落定后直接显示实时子树，文字按最终比例渲染，阴影也不再受快照边界裁切。
        if (!animating || image == null || size == null) {
          return Transform.scale(
            scale: widget.scale.value,
            alignment: widget.alignment,
            child: live,
          );
        }
        return Transform.scale(
          scale: widget.scale.value,
          alignment: widget.alignment,
          child: SizedBox.fromSize(
            size: size,
            child: Stack(
              fit: StackFit.expand,
              children: [
                // 实时子树透明留在树里：保持布局、滚动位置与点击区域，不参与绘制。
                Opacity(opacity: 0, child: live!),
                RawImage(
                  image: image,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.low,
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 按长按行在屏幕中的位置就近摆放菜单卡片，并始终约束在安全区域以内。
class _ContextMenuLayoutDelegate extends SingleChildLayoutDelegate {
  const _ContextMenuLayoutDelegate({
    required this.anchorRect,
    required this.padding,
    required this.horizontalMargin,
  });

  final Rect? anchorRect;
  final EdgeInsets padding;
  final double horizontalMargin;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    final maxWidth = math.max(0.0, constraints.maxWidth - horizontalMargin * 2);
    final maxHeight = math.max(
      0.0,
      constraints.maxHeight - padding.top - padding.bottom - 32,
    );
    return BoxConstraints(maxWidth: maxWidth, maxHeight: maxHeight);
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final anchor = anchorRect;
    final minX = horizontalMargin;
    final maxX = math.max(
      minX,
      size.width - horizontalMargin - childSize.width,
    );
    final minY = padding.top + 16;
    final maxY = math.max(
      minY,
      size.height - padding.bottom - 16 - childSize.height,
    );
    if (anchor == null) {
      return Offset(
        ((size.width - childSize.width) / 2).clamp(minX, maxX),
        ((size.height - childSize.height) / 2).clamp(minY, maxY),
      );
    }
    final targetX = (anchor.center.dx - childSize.width / 2).clamp(minX, maxX);
    // 优先贴着原行顶部展开；行靠屏幕下半区时向上收齐，避免遮出底边。
    final prefersAbove =
        anchor.top + childSize.height > maxY + childSize.height;
    final rawY = prefersAbove ? anchor.bottom - childSize.height : anchor.top;
    final targetY = rawY.clamp(minY, maxY);
    return Offset(targetX, targetY);
  }

  @override
  bool shouldRelayout(covariant _ContextMenuLayoutDelegate oldDelegate) =>
      anchorRect != oldDelegate.anchorRect ||
      padding != oldDelegate.padding ||
      horizontalMargin != oldDelegate.horizontalMargin;
}

/// 列表行左右滑动快捷动作容器：
/// - 0 ~ 22% 阈值内 1:1 跟手，图标与文案随进度渐显；
/// - 越过 22% 阈值时触发轻震并轻弹图标，继续拖动施加橡皮筋阻尼限制最大位移；
/// - 松手时由临界阻尼弹簧回弹归位。
class _SwipeActionRow extends StatefulWidget {
  const _SwipeActionRow({
    required this.leading,
    required this.trailing,
    required this.clipRadius,
    required this.child,
    super.key,
  });

  final ZhixinSwipeAction? leading;
  final ZhixinSwipeAction? trailing;
  final BorderRadius clipRadius;
  final Widget child;

  @override
  State<_SwipeActionRow> createState() => _SwipeActionRowState();
}

class _SwipeActionRowState extends State<_SwipeActionRow>
    with SingleTickerProviderStateMixin {
  static const double _thresholdFraction = 0.22;

  late final AnimationController _settleController =
      AnimationController.unbounded(vsync: this)..addListener(_onSettleTick);
  final ValueNotifier<double> _offsetNotifier = ValueNotifier<double>(0.0);

  double _rawOffset = 0.0;
  double _dragWidth = 0.0;
  bool _reached = false;
  bool _dragging = false;

  @override
  void dispose() {
    _settleController.dispose();
    _offsetNotifier.dispose();
    super.dispose();
  }

  double get _rowWidth => context.size?.width ?? 0.0;

  double _dampedOffset(double raw, double width) {
    if (raw == 0 || width <= 0) return 0.0;
    final threshold = width * _thresholdFraction;
    final absRaw = raw.abs();
    if (absRaw <= threshold) return raw;
    final excess = absRaw - threshold;
    final maxExtra = math.min(width * 0.14, 56.0);
    final damped =
        threshold + maxExtra * (1.0 - math.exp(-excess / (maxExtra * 1.4)));
    return raw.sign * damped;
  }

  void _onSettleTick() {
    if (!mounted) return;
    final next = _settleController.value;
    final settled = next.abs() < 0.25 ? 0.0 : next;
    _offsetNotifier.value = settled;
    if (settled == 0.0) {
      _rawOffset = 0.0;
      _reached = false;
    }
  }

  void _onDragStart(DragStartDetails details) {
    _settleController.stop();
    _dragging = true;
    _dragWidth = _rowWidth;
    _rawOffset = _offsetNotifier.value;
  }

  void _onDragUpdate(DragUpdateDetails details) {
    if (!_dragging) return;
    final width = _rowWidth;
    if (width <= 0) return;
    _dragWidth = width;
    var nextRaw = _rawOffset + details.delta.dx;
    if (nextRaw > 0 && widget.leading == null) nextRaw = 0.0;
    if (nextRaw < 0 && widget.trailing == null) nextRaw = 0.0;
    final threshold = width * _thresholdFraction;
    final nextReached = nextRaw.abs() >= threshold;
    if (nextReached && !_reached) {
      ZhixinHaptics.selection();
    }
    _rawOffset = nextRaw;
    _reached = nextReached;
    final nextDisplay = _dampedOffset(nextRaw, width);
    if ((nextDisplay - _offsetNotifier.value).abs() > 0.1 ||
        nextDisplay == 0.0) {
      _offsetNotifier.value = nextDisplay;
    }
  }

  void _onDragEnd(DragEndDetails details) {
    if (!_dragging) return;
    _dragging = false;
    final triggered = _reached
        ? (_rawOffset > 0 ? widget.leading : widget.trailing)
        : null;
    if (triggered != null) {
      if (triggered.destructive) {
        ZhixinHaptics.warning();
      } else {
        ZhixinHaptics.light();
      }
      triggered.onTriggered();
    }
    _reached = false;
    _rawOffset = 0.0;
    final current = _offsetNotifier.value;
    if (current == 0.0) return;
    if (context.reduceMotion) {
      _offsetNotifier.value = 0.0;
      return;
    }
    final spring = const ZhixinMotion().springSnappyDescription;
    _settleController.animateWith(
      SpringSimulation(
        spring,
        current,
        0.0,
        0.0,
        snapToEnd: true,
        tolerance: const Tolerance(distance: 0.25, velocity: 1.0),
      ),
    );
  }

  void _onDragCancel() => _onDragEnd(DragEndDetails());

  @override
  Widget build(BuildContext context) {
    final rowContent = RepaintBoundary(
      child: KeyedSubtree(
        key: const ValueKey('swipe-row-content'),
        child: widget.child,
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      onHorizontalDragCancel: _onDragCancel,
      child: AnimatedBuilder(
        animation: _offsetNotifier,
        child: rowContent,
        builder: (context, content) {
          final displayOffset = _offsetNotifier.value;
          final active = displayOffset != 0.0;
          final isLeading = displayOffset > 0.0;
          final action = isLeading ? widget.leading : widget.trailing;
          final threshold = _dragWidth > 0
              ? _dragWidth * _thresholdFraction
              : 80.0;
          final progress = (displayOffset.abs() / threshold).clamp(0.0, 1.0);
          return ClipRSuperellipse(
            borderRadius: widget.clipRadius,
            clipBehavior: active ? Clip.antiAlias : Clip.none,
            child: Stack(
              children: [
                if (active && action != null)
                  Positioned.fill(
                    child: _SwipeBackground(
                      action: action,
                      alignment: isLeading
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      progress: progress,
                      reached: _reached,
                    ),
                  ),
                Transform.translate(
                  offset: Offset(displayOffset, 0),
                  child: content,
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _SwipeBackground extends StatelessWidget {
  const _SwipeBackground({
    required this.action,
    required this.alignment,
    required this.progress,
    required this.reached,
  });

  final ZhixinSwipeAction action;
  final Alignment alignment;
  final double progress;
  final bool reached;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final bg =
        action.backgroundColor ??
        (action.destructive ? theme.colors.error : theme.colors.primary);
    final baseFg = action.destructive
        ? theme.colors.onError
        : theme.colors.onPrimary;
    final isLeft = alignment == Alignment.centerLeft;
    final contentOpacity = ((progress - 0.15) / 0.6).clamp(0.0, 1.0);
    final fg = baseFg.withValues(alpha: baseFg.a * contentOpacity);
    final iconScale = reached ? 1.18 : lerpDouble(0.85, 1.0, progress)!;

    return Container(
      alignment: alignment,
      padding: EdgeInsets.symmetric(horizontal: theme.space.lg),
      color: bg,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isLeft) ...[
            Text(
              action.label,
              style: theme.text.labelLarge.copyWith(color: fg),
            ),
            SizedBox(width: theme.space.xs),
          ],
          Transform.scale(
            scale: iconScale,
            child: Icon(action.icon, color: fg, size: 18),
          ),
          if (isLeft) ...[
            SizedBox(width: theme.space.xs),
            Text(
              action.label,
              style: theme.text.labelLarge.copyWith(color: fg),
            ),
          ],
        ],
      ),
    );
  }
}

class _ContextMenuCard extends StatelessWidget {
  const _ContextMenuCard({
    required this.title,
    required this.subtitle,
    required this.actions,
    required this.reduceTransparency,
  });

  final String? title;
  final String? subtitle;
  final List<ZhixinContextAction> actions;
  final bool reduceTransparency;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = Theme.of(context).brightness == Brightness.light;
    final cardDecoration = ZhixinGlassDecoration(
      cardColor: theme.colors.card,
      solidBorderColor: theme.colors.outlineVariant,
      light: light,
      reduceTransparency: reduceTransparency,
      borderRadius: theme.radius.card,
      subtleShadow: true,
      frosted: true,
    );

    final borderShape = RoundedSuperellipseBorder(
      borderRadius: theme.radius.card,
    );
    const splashFactory = NoSplash.splashFactory;

    final menuCard = ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 320),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null && title!.trim().isNotEmpty) ...[
            DecoratedBox(
              decoration: cardDecoration,
              child: Material(
                type: MaterialType.transparency,
                shape: borderShape,
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: EdgeInsets.all(theme.space.md),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.titleSmall,
                      ),
                      if (subtitle != null && subtitle!.trim().isNotEmpty) ...[
                        SizedBox(height: theme.space.tight),
                        Text(
                          subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.bodySmall.copyWith(
                            color: theme.colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            SizedBox(height: theme.space.sm),
          ],
          DecoratedBox(
            decoration: cardDecoration,
            child: Material(
              type: MaterialType.transparency,
              shape: borderShape,
              clipBehavior: Clip.antiAlias,
              child: ClipPath(
                clipper: ShapeBorderClipper(shape: borderShape),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var i = 0; i < actions.length; i++) ...[
                      if (i > 0)
                        HairlineDivider(
                          color: theme.colors.outlineVariant.withValues(
                            alpha: 0.7,
                          ),
                        ),
                      InkWell(
                        splashFactory: splashFactory,
                        onTap: () => Navigator.of(context).pop(actions[i]),
                        child: Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: theme.space.md,
                            vertical: 13,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  actions[i].label,
                                  style: theme.text.bodyMedium.copyWith(
                                    color: actions[i].destructive
                                        ? theme.colors.error
                                        : theme.colors.onSurface,
                                    fontWeight: actions[i].destructive
                                        ? FontWeight.w600
                                        : FontWeight.w400,
                                  ),
                                ),
                              ),
                              if (actions[i].icon case final icon?)
                                Icon(
                                  icon,
                                  size: 18,
                                  color: actions[i].destructive
                                      ? theme.colors.error
                                      : theme.colors.onSurfaceVariant,
                                ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return GestureDetector(onTap: () {}, child: menuCard);
  }
}
