import 'dart:async';
import 'dart:ui' as ui show Image;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

/// 包裹页面根部（如 [HomeShell]），当上层弹出带底层微缩放的 [showZhixinSheet] 时，
/// 让底层内容跟着面板路由进度实时缩放至 0.94 并呈现顶部圆角，还原 iOS 卡片堆叠层次。
/// 系统开启“减少动态效果”时直接保持原尺寸。
class ZhixinSheetBackdrop extends StatefulWidget {
  const ZhixinSheetBackdrop({required this.child, super.key});

  final Widget child;

  static const double _scaledFactor = 0.94;
  static const double _scaledRadius = 14.0;

  static _ZhixinSheetBackdropState? _maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<_ZhixinSheetBackdropState>();

  @override
  State<ZhixinSheetBackdrop> createState() => _ZhixinSheetBackdropState();
}

class _ZhixinSheetBackdropState extends State<ZhixinSheetBackdrop> {
  final List<ValueListenable<double>> _sources = [];
  final ValueNotifier<double> _progress = ValueNotifier<double>(0.0);
  final GlobalKey _boundaryKey = GlobalKey();
  ui.Image? _snapshot;
  Size? _snapshotSize;
  bool _capturePending = false;
  double _dpr = 1.0;
  bool _reduceMotion = false;
  double _lastProgress = 0.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dpr = MediaQuery.devicePixelRatioOf(context);
    _reduceMotion = context.reduceMotion;
  }

  void _releaseSnapshot() {
    final old = _snapshot;
    _snapshot = null;
    _snapshotSize = null;
    if (old == null) return;
    // 延迟到当前帧绘制完成再释放旧纹理，避免 RenderImage 在换帧前访问已释放句柄。
    SchedulerBinding.instance.addPostFrameCallback((_) => old.dispose());
  }

  void _captureSnapshot() {
    final boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    if (boundary == null || !boundary.attached || !boundary.hasSize) return;
    if (boundary.size.isEmpty) return;
    if (boundary.debugNeedsPaint) {
      if (!_capturePending) {
        _capturePending = true;
        SchedulerBinding.instance.addPostFrameCallback((_) {
          _capturePending = false;
          if (!mounted) return;
          final progress = _reduceMotion ? 0.0 : _progress.value;
          if (progress > 1e-4 && progress < 0.999) {
            _captureSnapshot();
            if (_snapshot != null) setState(() {});
          }
        });
      }
      return;
    }
    try {
      final image = boundary.toImageSync(pixelRatio: _dpr > 0 ? _dpr : 1.0);
      _releaseSnapshot();
      _snapshot = image;
      _snapshotSize = boundary.size;
    } catch (_) {
      // 无图形上下文或软件环境不支持同步截屏时回退实时子树渲染。
    }
  }

  void attach(ValueListenable<double> source) {
    if (_sources.contains(source)) return;
    _sources.add(source);
    source.addListener(_recompute);
    _recompute(fromLifecycle: true);
  }

  void detach(ValueListenable<double> source) {
    if (!_sources.remove(source)) return;
    source.removeListener(_recompute);
    _recompute(fromLifecycle: true);
  }

  void _recompute({bool fromPostFrame = false, bool fromLifecycle = false}) {
    if (!mounted) return;
    var next = 0.0;
    for (final source in _sources) {
      if (source.value > next) next = source.value;
    }
    next = next.clamp(0.0, 1.0);
    if ((next - _progress.value).abs() <= 1e-4) return;
    final scheduler = SchedulerBinding.instance;
    final shouldDefer = fromLifecycle
        ? scheduler.schedulerPhase != SchedulerPhase.postFrameCallbacks
        : scheduler.schedulerPhase == SchedulerPhase.persistentCallbacks;
    if (!fromPostFrame && shouldDefer) {
      scheduler.addPostFrameCallback((_) {
        if (mounted) _recompute(fromPostFrame: true);
      });
      if (scheduler.schedulerPhase == SchedulerPhase.idle) {
        scheduler.ensureVisualUpdate();
      }
      return;
    }
    final prev = _reduceMotion ? 0.0 : _lastProgress;
    final curr = _reduceMotion ? 0.0 : next;
    _lastProgress = next;
    if (curr <= 1e-4 || curr >= 0.999) {
      _releaseSnapshot();
    } else if (_snapshot == null &&
        ((prev <= 1e-4 && curr > 1e-4) || (prev >= 0.999 && curr < 0.999))) {
      _captureSnapshot();
    }
    _progress.value = next;
  }

  @override
  void dispose() {
    for (final source in _sources) {
      source.removeListener(_recompute);
    }
    _sources.clear();
    _progress.dispose();
    _snapshot?.dispose();
    _snapshot = null;
    _snapshotSize = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = context.reduceMotion;
    _reduceMotion = reduceMotion;
    return ValueListenableBuilder<double>(
      valueListenable: _progress,
      child: RepaintBoundary(key: _boundaryKey, child: widget.child),
      builder: (context, rawProgress, content) {
        final progress = reduceMotion ? 0.0 : rawProgress;
        final active = progress > 1e-4;
        final boundary =
            _boundaryKey.currentContext?.findRenderObject()
                as RenderRepaintBoundary?;
        final sizeMatches =
            boundary == null ||
            !boundary.hasSize ||
            _snapshotSize == null ||
            boundary.size == _snapshotSize;
        final showSnapshot =
            active && progress < 0.999 && _snapshot != null && sizeMatches;
        final scale = active
            ? lerpDouble(1.0, ZhixinSheetBackdrop._scaledFactor, progress)!
            : 1.0;
        final radius = active
            ? lerpDouble(0.0, ZhixinSheetBackdrop._scaledRadius, progress)!
            : 0.0;
        final body = showSnapshot
            ? Stack(
                fit: StackFit.passthrough,
                children: [
                  IgnorePointer(
                    child: ExcludeSemantics(
                      child: Opacity(opacity: 0.0, child: content),
                    ),
                  ),
                  Positioned.fill(
                    child: RawImage(
                      image: _snapshot,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.low,
                    ),
                  ),
                ],
              )
            : content!;
        return ColoredBox(
          color: active ? Colors.black : Colors.transparent,
          child: Transform(
            transform: active
                ? Matrix4.diagonal3Values(scale, scale, 1.0)
                : Matrix4.identity(),
            alignment: active ? Alignment.bottomCenter : null,
            child: ClipRSuperellipse(
              borderRadius: active
                  ? BorderRadius.circular(radius)
                  : BorderRadius.zero,
              clipBehavior: radius <= 0.01 ? Clip.none : Clip.antiAlias,
              child: body,
            ),
          ),
        );
      },
    );
  }
}

/// 监听当前底部面板路由的动画进度并同步给祖先 [ZhixinSheetBackdrop]。
///
/// 程序弹出与关闭时按面板同一条曲线映射，手指拖拽关闭时切换为线性 1:1 跟手并在
/// 松手落定前保持线性，避免松手瞬间缩放跳变。
class _SheetBackdropDriver extends StatefulWidget {
  const _SheetBackdropDriver({
    required this.backdrop,
    required this.child,
    this.dismissProgress,
  });

  final _ZhixinSheetBackdropState backdrop;
  final Widget child;
  final ValueListenable<double>? dismissProgress;

  @override
  State<_SheetBackdropDriver> createState() => _SheetBackdropDriverState();
}

class _SheetBackdropDriverState extends State<_SheetBackdropDriver> {
  final ValueNotifier<double> _progress = ValueNotifier<double>(0.0);
  Animation<double>? _animation;
  bool _pointerDown = false;
  bool _interactive = false;

  @override
  void initState() {
    super.initState();
    widget.dismissProgress?.addListener(_onTick);
  }

  @override
  void didUpdateWidget(covariant _SheetBackdropDriver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.dismissProgress != widget.dismissProgress) {
      oldWidget.dismissProgress?.removeListener(_onTick);
      widget.dismissProgress?.addListener(_onTick);
      _onTick();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ModalRoute.of(context)?.animation;
    if (next == _animation) return;
    _detachAnimation();
    _animation = next;
    if (next != null) {
      next.addListener(_onTick);
      next.addStatusListener(_onStatus);
      widget.backdrop.attach(_progress);
      _onTick();
    }
  }

  void _detachAnimation() {
    final current = _animation;
    if (current == null) return;
    current.removeListener(_onTick);
    current.removeStatusListener(_onStatus);
    _animation = null;
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      _interactive = false;
    }
    _onTick();
  }

  void _onTick() {
    final animation = _animation;
    if (animation == null) return;
    final value = animation.value;
    if (_pointerDown && value > 0.0 && value < 1.0) {
      _interactive = true;
    }
    const motion = ZhixinMotion();
    final mapped = switch (value) {
      <= 0.0 => 0.0,
      >= 1.0 => 1.0,
      _ when _interactive => value,
      _ when animation.status == AnimationStatus.reverse =>
        motion.move.flipped.transform(value),
      _ => motion.springGentle.transform(value),
    };
    final pullDown = (widget.dismissProgress?.value ?? 0.0).clamp(0.0, 1.0);
    _progress.value = (mapped * (1.0 - pullDown)).clamp(0.0, 1.0);
  }

  @override
  void dispose() {
    widget.dismissProgress?.removeListener(_onTick);
    _detachAnimation();
    widget.backdrop.detach(_progress);
    _progress.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _pointerDown = true,
    onPointerUp: (_) => _pointerDown = false,
    onPointerCancel: (_) => _pointerDown = false,
    child: widget.child,
  );
}

/// 从底部滑出的 iOS 风格毛玻璃圆角面板，自带顶部精致拖拽条、安全区与轻触觉反馈。
///
/// 高度交给 `isScrollControlled`：内容少时按内容高度停住，内容多时在面板里
/// 滚动，不会被截到 9/16。顶部安全区由 `useSafeArea` 处理，底部安全区收在
/// [ZhixinSheet] 里，调用方不再各自包一层。
///
/// 传入 [detents]（例如 `[0.55, 0.92]`）时启用多段吸附高度，支持半屏与近全屏
/// 之间跟手拖拽切换；[scaleBackground] 为真时（默认开启），底层挂有
/// [ZhixinSheetBackdrop] 的页面会跟着面板进度实时微缩。
///
/// 面板有自己的标题时传 [title]：标题用 titleMedium，内容与标题的左右边距
/// 都取 `space.page`，各面板不再各写一套 16 或 20。不传 [title] 时保持原来的
/// 外观，还没改到的调用方不受影响。
Future<T?> showZhixinSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? title,
  List<double>? detents,
  double? initialDetent,
  bool scaleBackground = true,
}) {
  ZhixinHaptics.light();
  final backdrop = scaleBackground
      ? ZhixinSheetBackdrop._maybeOf(context)
      : null;
  const motion = ZhixinMotion();
  final animationStyle = context.reduceMotion
      ? AnimationStyle.noAnimation
      : AnimationStyle(
          duration: motion.spring,
          reverseDuration: motion.emphasized,
          curve: motion.springGentle,
          reverseCurve: motion.move.flipped,
        );
  return showModalBottomSheet<T>(
    context: context,
    showDragHandle: false,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    elevation: 0,
    sheetAnimationStyle: animationStyle,
    builder: (sheetContext) {
      if (detents != null && detents.isNotEmpty) {
        final sorted = [...detents]..sort();
        final minSize = sorted.first.clamp(0.2, 0.95);
        final maxSize = sorted.last.clamp(minSize, 0.98);
        final initial = (initialDetent ?? sorted.first).clamp(minSize, maxSize);
        return _DetentsSheetHost(
          title: title,
          detents: sorted,
          minSize: minSize,
          maxSize: maxSize,
          initialSize: initial,
          backdrop: backdrop,
          builder: builder,
        );
      }
      final content = ZhixinSheet(title: title, child: builder(sheetContext));
      if (backdrop == null) return content;
      return _SheetBackdropDriver(backdrop: backdrop, child: content);
    },
  );
}

/// 承载多段吸附高度的面板容器：把顶部拖拽条与滚动区统一接到同一个
/// [DraggableScrollableController]，并在跨档吸附时给出轻触觉反馈；
/// 拖过最低档时面板跟着手指向下位移并联动底层缩放同步回弹。
class _DetentsSheetHost extends StatefulWidget {
  const _DetentsSheetHost({
    required this.title,
    required this.detents,
    required this.minSize,
    required this.maxSize,
    required this.initialSize,
    required this.builder,
    this.backdrop,
  });

  final String? title;
  final List<double> detents;
  final double minSize;
  final double maxSize;
  final double initialSize;
  final WidgetBuilder builder;
  final _ZhixinSheetBackdropState? backdrop;

  @override
  State<_DetentsSheetHost> createState() => _DetentsSheetHostState();
}

class _DetentsSheetHostState extends State<_DetentsSheetHost>
    with SingleTickerProviderStateMixin {
  final DraggableScrollableController _controller =
      DraggableScrollableController();
  final ValueNotifier<double> _dismissProgress = ValueNotifier<double>(0.0);
  late final AnimationController _resetBelowController = AnimationController(
    vsync: this,
  )..addListener(_onResetBelowTick);
  late int _activeDetent = _nearestDetentIndex(widget.initialSize);
  double _belowMinDrag = 0.0;
  double _resetBelowFrom = 0.0;

  @override
  void dispose() {
    _resetBelowController.dispose();
    _dismissProgress.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _updateBelowMinDrag(double value) {
    final height = MediaQuery.sizeOf(context).height;
    final maxPull = height > 0 ? height * widget.minSize : 320.0;
    final clamped = value.clamp(0.0, maxPull);
    if ((clamped - _belowMinDrag).abs() > 0.1) {
      setState(() => _belowMinDrag = clamped);
    } else {
      _belowMinDrag = clamped;
    }
    _dismissProgress.value = maxPull > 0
        ? (clamped / maxPull).clamp(0.0, 1.0)
        : 0.0;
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
    final height = MediaQuery.sizeOf(context).height;
    if (height <= 0) return;
    if (_belowMinDrag > 0 && details.delta.dy < 0) {
      final remaining = _belowMinDrag + details.delta.dy;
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
      _updateBelowMinDrag(_belowMinDrag + details.delta.dy);
      return;
    }
    if (_belowMinDrag > 0) _updateBelowMinDrag(0.0);
    _controller.jumpTo(raw.clamp(widget.minSize, widget.maxSize));
  }

  void _onHandleDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    final current = _controller.isAttached
        ? _controller.size
        : widget.initialSize;
    final dismissByPull =
        (_belowMinDrag > 72) ||
        (velocity > 700 && current <= widget.minSize + 0.04);
    if (dismissByPull) {
      Navigator.of(context).maybePop();
      return;
    }
    if (_belowMinDrag > 0) {
      final duration = context.motionOf(const ZhixinMotion().spring);
      if (duration == Duration.zero) {
        _updateBelowMinDrag(0.0);
      } else {
        _resetBelowFrom = _belowMinDrag;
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
    final sheet = NotificationListener<DraggableScrollableNotification>(
      onNotification: _onExtentNotification,
      child: DraggableScrollableSheet(
        controller: _controller,
        expand: false,
        snap: true,
        snapSizes: widget.detents.length > 1 ? widget.detents : null,
        initialChildSize: widget.initialSize,
        minChildSize: widget.minSize,
        maxChildSize: widget.maxSize,
        builder: (dragContext, scrollController) => Transform.translate(
          offset: Offset(0, _belowMinDrag),
          child: ZhixinSheet(
            title: widget.title,
            onHandleDragUpdate: _onHandleDragUpdate,
            onHandleDragEnd: _onHandleDragEnd,
            child: SingleChildScrollView(
              controller: scrollController,
              physics: const AlwaysScrollableScrollPhysics(),
              child: widget.builder(dragContext),
            ),
          ),
        ),
      ),
    );
    final backdrop = widget.backdrop;
    if (backdrop == null) return sheet;
    return _SheetBackdropDriver(
      backdrop: backdrop,
      dismissProgress: _dismissProgress,
      child: sheet,
    );
  }
}

/// iOS 风格毛玻璃卡片容器，包含顶部居中拖拽条、底部安全区与可选标题。
class ZhixinSheet extends StatelessWidget {
  const ZhixinSheet({
    required this.child,
    this.title,
    this.onHandleDragUpdate,
    this.onHandleDragEnd,
    super.key,
  });

  final Widget child;

  /// 面板标题；为空时不显示标题，也不额外加边距。
  final String? title;

  /// 多段高度模式下把顶部拖拽条的纵向拖动转给外层 [DraggableScrollableController]。
  final GestureDragUpdateCallback? onHandleDragUpdate;
  final GestureDragEndCallback? onHandleDragEnd;

  static const _handleWidth = 36.0;
  static const _handleHeight = 4.5;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = Theme.of(context).brightness == Brightness.light;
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
                  child: Semantics(
                    header: true,
                    child: Text(title, style: theme.text.titleMedium),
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
      child: Stack(
        children: [
          if (!reduceTransparency)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: ZhixinGlass.highlightGradient(light: light),
                  ),
                ),
              ),
            ),
          sheetContent,
        ],
      ),
    );

    return ClipRSuperellipse(
      borderRadius: borderRadius,
      child: reduceTransparency
          ? sheet
          : ZhixinGlass.backdropFilter(context, child: sheet),
    );
  }
}
