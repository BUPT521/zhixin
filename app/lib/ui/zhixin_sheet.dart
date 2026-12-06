import 'dart:ui' show ImageFilter;

import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';

/// 包裹页面根部（如 [HomeShell]），当上层弹出带底层微缩放的 [showZhixinSheet] 时，
/// 让底层内容以弹簧曲线轻微缩放至 0.94 并呈现顶部圆角，还原 iOS 卡片堆叠层次。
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
  final ValueNotifier<int> _depth = ValueNotifier<int>(0);

  void enter() {
    if (mounted) _depth.value = _depth.value + 1;
  }

  void exit() {
    if (mounted && _depth.value > 0) _depth.value = _depth.value - 1;
  }

  @override
  void dispose() {
    _depth.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = context.reduceMotion;
    const motion = ZhixinMotion();
    return ValueListenableBuilder<int>(
      valueListenable: _depth,
      child: RepaintBoundary(child: widget.child),
      builder: (context, depth, content) {
        final scaled = depth > 0 && !reduceMotion;
        final duration = context.motionOf(
          scaled ? motion.spring : motion.emphasized,
        );
        final curve = scaled ? motion.springGentle : motion.move;
        return ColoredBox(
          color: Colors.black,
          child: AnimatedScale(
            scale: scaled ? ZhixinSheetBackdrop._scaledFactor : 1.0,
            alignment: Alignment.bottomCenter,
            duration: duration,
            curve: curve,
            child: AnimatedContainer(
              duration: duration,
              curve: curve,
              clipBehavior: Clip.antiAlias,
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(
                    scaled ? ZhixinSheetBackdrop._scaledRadius : 0,
                  ),
                ),
              ),
              child: content,
            ),
          ),
        );
      },
    );
  }
}

/// 从底部滑出的 iOS 风格毛玻璃圆角面板，自带顶部精致拖拽条、安全区与轻触觉反馈。
///
/// 高度交给 `isScrollControlled`：内容少时按内容高度停住，内容多时在面板里
/// 滚动，不会被截到 9/16。顶部安全区由 `useSafeArea` 处理，底部安全区收在
/// [ZhixinSheet] 里，调用方不再各自包一层。
///
/// 传入 [detents]（例如 `[0.55, 0.92]`）时启用多段吸附高度，支持半屏与近全屏
/// 之间跟手拖拽切换；[scaleBackground] 为真时（默认开启），底层挂有
/// [ZhixinSheetBackdrop] 的页面会轻微后退缩放。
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
  backdrop?.enter();
  const motion = ZhixinMotion();
  final animationStyle = context.reduceMotion
      ? AnimationStyle.noAnimation
      : AnimationStyle(
          duration: motion.spring,
          reverseDuration: motion.emphasized,
          curve: motion.springGentle,
          reverseCurve: motion.move.flipped,
        );
  final future = showModalBottomSheet<T>(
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
        return DraggableScrollableSheet(
          expand: false,
          snap: true,
          snapSizes: sorted.length > 1 ? sorted : null,
          initialChildSize: initial,
          minChildSize: minSize,
          maxChildSize: maxSize,
          builder: (dragContext, scrollController) => ZhixinSheet(
            title: title,
            child: SingleChildScrollView(
              controller: scrollController,
              child: builder(dragContext),
            ),
          ),
        );
      }
      return ZhixinSheet(title: title, child: builder(sheetContext));
    },
  );
  if (backdrop == null) return future;
  return future.whenComplete(backdrop.exit);
}

/// iOS 风格毛玻璃卡片容器，包含顶部居中拖拽条、底部安全区与可选标题。
class ZhixinSheet extends StatelessWidget {
  const ZhixinSheet({required this.child, this.title, super.key});

  final Widget child;

  /// 面板标题；为空时不显示标题，也不额外加边距。
  final String? title;

  static const _blurSigma = 24.0;
  static const _handleWidth = 36.0;
  static const _handleHeight = 4.5;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = Theme.of(context).brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final surfaceColor = reduceTransparency
        ? theme.colors.card
        : theme.colors.card.withValues(alpha: light ? 0.90 : 0.86);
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

    final sheet = DecoratedBox(
      decoration: BoxDecoration(
        color: surfaceColor,
        border: Border(
          top: BorderSide(
            color: theme.colors.outlineVariant.withValues(
              alpha: light ? 0.8 : 0.9,
            ),
            width: 0.5,
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // iOS 风格顶部居中拖拽指示条。
            Center(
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
            ),
            Flexible(child: body),
          ],
        ),
      ),
    );

    return ClipRSuperellipse(
      borderRadius: borderRadius,
      child: reduceTransparency
          ? sheet
          : BackdropFilter(
              filter: ImageFilter.blur(sigmaX: _blurSigma, sigmaY: _blurSigma),
              child: sheet,
            ),
    );
  }
}
