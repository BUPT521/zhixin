import 'dart:async';
import 'dart:io';
import 'dart:math' show max;
import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'space_switch_guard.dart';
import '../../app_scope.dart';
import '../design/theme.dart';
import '../design/zhixin_toast.dart';

/// 监听图片缓存写入事件，只在这张图片写入本机后再重新解析文件（ADR-0174）。
///
/// 订阅随 [path] 或 [AppScope] 的同步服务变化重建，避免在每次 `build` 里
/// 重新包一层 `where` 流。
class CachedImageFile extends StatefulWidget {
  const CachedImageFile({
    super.key,
    required this.path,
    required this.builder,
    this.images,
    this.cacheWidth,
  });

  final String path;
  final Widget Function(BuildContext context, int revision) builder;

  /// 可选的缓存写入流；不传时读取 [AppScope] 里同步服务的 `cachedImages`。
  final Stream<String>? images;

  /// 若调用方通过 `cacheWidth` 解码缩略图，刷新时一并清掉对应的缩放缓存项。
  final int? cacheWidth;

  @override
  State<CachedImageFile> createState() => _CachedImageFileState();
}

class _CachedImageFileState extends State<CachedImageFile> {
  Stream<String>? _source;
  StreamSubscription<String>? _subscription;
  int _revision = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resubscribe();
  }

  @override
  void didUpdateWidget(covariant CachedImageFile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.path != widget.path ||
        !identical(oldWidget.images, widget.images)) {
      if (oldWidget.path != widget.path) _revision = 0;
      _resubscribe();
    }
  }

  void _resubscribe() {
    final next =
        widget.images ??
        AppScope.maybeOf(context)?.accountServices.sync.cachedImages;
    if (identical(_source, next) && (_subscription != null || next == null)) {
      return;
    }
    unawaited(_subscription?.cancel());
    _source = next;
    _subscription = next?.listen((ready) async {
      if (!mounted || ready != widget.path) return;
      final provider = FileImage(File(ready));
      // 缩略图的缓存键由 ResizeImage 生成，与原图的 FileImage 不同。
      await Future.wait([
        provider.evict(),
        if (widget.cacheWidth case final width?)
          ResizeImage(provider, width: width).evict(),
      ]);
      if (mounted && ready == widget.path && identical(_source, next)) {
        setState(() => _revision++);
      }
    });
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _revision);
}

/// 本机图片缩略图：按显示尺寸解码，读不到文件时换成同尺寸的统一占位。
///
/// 讨论消息、学习页原题、分享带入与待发送照片四处原先各写一遍 `Image.file`
/// 与各自的错误占位；现在缩略图只在这里按显示尺寸解码，错误占位也统一成同一块
/// 浅底；需要说明“本机没有这张原图”的地方传入 [errorLabel]。圆角统一取
/// [ZhixinRadius.control]，调用方不再各自裁切。
class ImageThumbnail extends StatelessWidget {
  const ImageThumbnail({
    super.key,
    required this.path,
    required this.width,
    required this.height,
    this.errorLabel,
    this.fit = BoxFit.cover,
  });

  final String path;
  final double width;
  final double height;

  /// 读不到文件时写在占位里的说明；为空时只画图片图标。
  final String? errorLabel;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final cacheWidth = (width * MediaQuery.devicePixelRatioOf(context)).round();
    return ClipRSuperellipse(
      borderRadius: context.zhixin.radius.control,
      child: CachedImageFile(
        path: path,
        cacheWidth: cacheWidth,
        builder: (context, revision) => Image.file(
          File(path),
          key: ValueKey('$path#$revision'),
          width: width,
          height: height,
          cacheWidth: cacheWidth,
          fit: fit,
          errorBuilder: (_, _, _) =>
              ImagePlaceholder(width: width, height: height, label: errorLabel),
        ),
      ),
    );
  }
}

/// 缩略图右上角的移除按钮：实心圆底压在照片上，深色浅色照片都看得清。
///
/// 可点区域按 44 见方给，叉号本身只画 26，缩略图不大也点得中；按下只缩绘制，
/// 可点区域不变。
class ThumbnailRemoveButton extends StatelessWidget {
  const ThumbnailRemoveButton({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    return Semantics(
      button: true,
      label: label,
      child: PressFeedback.scale(
        small: true,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onPressed,
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: Container(
                width: 26,
                height: 26,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: colors.card,
                  border: Border.all(color: colors.outlineVariant),
                ),
                child: Icon(FLucideIcons.x, size: 16, color: colors.onSurface),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 图片读不到时的统一占位：一块浅底与一张图片图标，可以再带一句说明。
class ImagePlaceholder extends StatelessWidget {
  const ImagePlaceholder({
    super.key,
    required this.width,
    required this.height,
    this.label,
  });

  final double width;
  final double height;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final iconSize = (width < height ? width : height) * 0.34;
    final label = this.label;
    return ColoredBox(
      color: theme.colors.surfaceContainerHigh,
      child: SizedBox(
        width: width,
        height: height,
        child: Center(
          child: label == null
              ? Icon(
                  FLucideIcons.image,
                  size: iconSize,
                  color: theme.colors.onSurfaceVariant,
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      FLucideIcons.image,
                      size: iconSize * 0.72,
                      color: theme.colors.onSurfaceVariant,
                    ),
                    SizedBox(height: theme.space.xs / 2),
                    Text(
                      label,
                      textAlign: TextAlign.center,
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

/// 点开一张本机原图看大图；消息里的图片与学习页的原题共用这一处。
///
/// 未放大状态下支持单指上下拖拽跟手缩小并渐透背景关闭，双指捏合或双击
/// 可围绕点击点平滑缩放（1.0× ↔ 2.5×），点击空白区域同样收起。
Future<void> showImagePreview(BuildContext context, String filePath) async {
  final file = File(filePath);
  if (!await file.exists()) {
    if (!context.mounted) return;
    showToast(context, '找不到这张原图');
    return;
  }
  if (!context.mounted) return;
  final motion = context.zhixin.motion;
  await Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierDismissible: true,
      barrierLabel: '关闭图片预览',
      barrierColor: Colors.transparent,
      transitionDuration: context.motionOf(motion.emphasized),
      reverseTransitionDuration: context.motionOf(motion.standard),
      pageBuilder: (routeContext, _, _) {
        final size = MediaQuery.sizeOf(routeContext);
        final pixels = size.width * MediaQuery.devicePixelRatioOf(routeContext);
        return SpaceSwitchGuard(
          child: _ImagePreviewViewer(
            // 旋转或调整窗口后，旧缩放矩阵中的像素偏移不再适用。
            key: ValueKey(size),
            file: file,
            filePath: filePath,
            maxWidth: max(0.0, size.width - 24),
            maxHeight: max(0.0, size.height - 24),
            decodeWidth: max(1, (pixels * 2).round()),
            thumbWidth: max(1, pixels.round()),
          ),
        );
      },
      transitionsBuilder: (routeContext, animation, _, child) {
        if (routeContext.reduceMotion) return child;
        final reversing = animation.status == AnimationStatus.reverse;
        final fade = animation.drive(
          CurveTween(curve: reversing ? motion.exit : motion.enter),
        );
        return FadeTransition(opacity: fade, child: child);
      },
    ),
  );
}

/// 双击放大的缩放动画：在起止矩阵之间插值，曲线经 [CurveTween] 现推一条派生动画。
///
/// 不构造 `CurvedAnimation`：它在构造时向控制器登记状态监听，只有 `dispose` 才能
/// 移除，而双击可以反复发生，每双击一次都会多留一个监听。派生动画不登记监听。
@visibleForTesting
Animation<Matrix4> zoomAnimation(
  Animation<double> parent, {
  required Matrix4 begin,
  required Matrix4 end,
}) => Matrix4Tween(
  begin: begin,
  end: end,
).animate(parent.drive(CurveTween(curve: const ZhixinMotion().springSnappy)));

class _ImagePreviewViewer extends StatefulWidget {
  const _ImagePreviewViewer({
    super.key,
    required this.file,
    required this.filePath,
    required this.maxWidth,
    required this.maxHeight,
    required this.decodeWidth,
    required this.thumbWidth,
  });

  final File file;
  final String filePath;
  final double maxWidth;
  final double maxHeight;
  final int decodeWidth;
  final int thumbWidth;

  @override
  State<_ImagePreviewViewer> createState() => _ImagePreviewViewerState();
}

class _ImagePreviewViewerState extends State<_ImagePreviewViewer>
    with TickerProviderStateMixin {
  static const double _doubleTapScale = 2.5;
  static const double _dismissDistance = 100.0;
  static const double _dismissVelocity = 700.0;

  final GlobalKey _viewerKey = GlobalKey();
  final TransformationController _transform = TransformationController();
  late final AnimationController _zoomController = AnimationController(
    vsync: this,
  )..addListener(_onZoomTick);
  late final AnimationController _resetDragController = AnimationController(
    vsync: this,
  )..addListener(_onResetDragTick);

  Animation<Matrix4>? _zoomAnimation;
  final ValueNotifier<Offset> _dragOffset = ValueNotifier<Offset>(Offset.zero);
  Offset _resetFrom = Offset.zero;
  Offset? _doubleTapPosition;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_onTransformChanged);
  }

  @override
  void dispose() {
    _transform.removeListener(_onTransformChanged);
    _transform.dispose();
    _dragOffset.dispose();
    _zoomController.dispose();
    _resetDragController.dispose();
    super.dispose();
  }

  void _onTransformChanged() {
    final next = _transform.value.getMaxScaleOnAxis() > 1.02;
    if (next != _zoomed && mounted) {
      setState(() => _zoomed = next);
    }
  }

  void _onZoomTick() {
    final animation = _zoomAnimation;
    if (animation != null) {
      _transform.value = animation.value;
    }
  }

  void _onResetDragTick() {
    final t = const ZhixinMotion().springSnappy.transform(
      _resetDragController.value,
    );
    _dragOffset.value = Offset.lerp(_resetFrom, Offset.zero, t) ?? Offset.zero;
  }

  void _handleDoubleTap() {
    _zoomController.stop();
    final target = _zoomed ? Matrix4.identity() : _zoomTargetMatrix();
    final motion = const ZhixinMotion();
    final duration = context.motionOf(motion.spring);
    if (duration == Duration.zero) {
      _transform.value = target;
      return;
    }
    _zoomAnimation = zoomAnimation(
      _zoomController,
      begin: _transform.value,
      end: target,
    );
    _zoomController
      ..duration = duration
      ..forward(from: 0);
  }

  Matrix4 _zoomTargetMatrix() {
    final box = _viewerKey.currentContext?.findRenderObject() as RenderBox?;
    final size = box?.size;
    final focal = _doubleTapPosition != null && box != null
        ? box.globalToLocal(_doubleTapPosition!)
        : (size == null
              ? Offset.zero
              : Offset(size.width / 2, size.height / 2));
    var tx = -focal.dx * (_doubleTapScale - 1);
    var ty = -focal.dy * (_doubleTapScale - 1);
    if (size != null) {
      tx = tx.clamp(-size.width * (_doubleTapScale - 1), 0.0);
      ty = ty.clamp(-size.height * (_doubleTapScale - 1), 0.0);
    }
    return Matrix4.diagonal3Values(_doubleTapScale, _doubleTapScale, 1.0)
      ..setTranslationRaw(tx, ty, 0.0);
  }

  void _onVerticalDragStart(DragStartDetails details) {
    _resetDragController.stop();
  }

  void _onVerticalDragUpdate(DragUpdateDetails details) {
    _dragOffset.value += Offset(details.delta.dx * 0.45, details.delta.dy);
  }

  void _onVerticalDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0.0;
    if (_dragOffset.value.dy.abs() >= _dismissDistance ||
        velocity.abs() >= _dismissVelocity) {
      Navigator.of(context).maybePop();
      return;
    }
    final duration = context.motionOf(const ZhixinMotion().spring);
    if (duration == Duration.zero) {
      _dragOffset.value = Offset.zero;
      return;
    }
    _resetFrom = _dragOffset.value;
    _resetDragController
      ..duration = duration
      ..forward(from: 0);
  }

  void _onVerticalDragCancel() => _onVerticalDragEnd(DragEndDetails());

  double _dragProgressOf(Offset offset) =>
      (offset.dy.abs() / 240.0).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;

    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: zhixinSystemOverlayStyle(Brightness.dark),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => Navigator.of(context).maybePop(),
        onVerticalDragStart: _zoomed ? null : _onVerticalDragStart,
        onVerticalDragUpdate: _zoomed ? null : _onVerticalDragUpdate,
        onVerticalDragEnd: _zoomed ? null : _onVerticalDragEnd,
        onVerticalDragCancel: _zoomed ? null : _onVerticalDragCancel,
        child: ValueListenableBuilder<Offset>(
          valueListenable: _dragOffset,
          builder: (context, offset, child) {
            final backdropAlpha = lerpDouble(
              0.72,
              0.18,
              _dragProgressOf(offset),
            )!;
            return ColoredBox(
              color: Colors.black.withValues(alpha: backdropAlpha),
              child: child,
            );
          },
          child: SafeArea(
            child: InteractiveViewer(
              key: _viewerKey,
              transformationController: _transform,
              panEnabled: _zoomed,
              minScale: 1,
              maxScale: 4,
              child: Center(
                child: ValueListenableBuilder<Offset>(
                  valueListenable: _dragOffset,
                  builder: (context, offset, child) {
                    final dragScale = lerpDouble(
                      1.0,
                      0.78,
                      _dragProgressOf(offset),
                    )!;
                    return Transform.translate(
                      offset: offset,
                      child: Transform.scale(scale: dragScale, child: child),
                    );
                  },
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () {},
                    onDoubleTapDown: (details) =>
                        _doubleTapPosition = details.globalPosition,
                    onDoubleTap: _handleDoubleTap,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: widget.maxWidth,
                        maxHeight: widget.maxHeight,
                      ),
                      child: RepaintBoundary(
                        child: Material(
                          color: Colors.transparent,
                          borderRadius: theme.radius.card,
                          clipBehavior: Clip.antiAlias,
                          child: ZhixinHero(
                            tag: ZhixinHeroTags.image(widget.filePath),
                            child: Image.file(
                              widget.file,
                              cacheWidth: widget.decodeWidth,
                              frameBuilder:
                                  (
                                    context,
                                    child,
                                    frame,
                                    wasSynchronouslyLoaded,
                                  ) {
                                    if (wasSynchronouslyLoaded ||
                                        frame != null) {
                                      return child;
                                    }
                                    return Image.file(
                                      widget.file,
                                      cacheWidth: widget.thumbWidth,
                                    );
                                  },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
