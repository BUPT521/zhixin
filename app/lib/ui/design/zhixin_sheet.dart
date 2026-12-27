import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

/// 从底部滑出的 iOS 风格毛玻璃圆角面板，自带顶部精致拖拽条、安全区与轻触觉反馈。
///
/// 遮罩与对话框同一套：遮罩色取 Forui 主题的 `barrier`，背后整屏按
/// [ZhixinGlass.modalBarrierBlur] 的档位模糊；面板与对话框的卡片都不再自行做
/// 一次背景模糊。
///
/// 面板按内容取高。上方留出关闭面板的空间，剩余高度放不下时才在面板内滚动。
/// 顶部安全区由 `useSafeArea` 处理，底部安全区收在 [ZhixinSheet] 里。
///
/// 搜索、多选和长篇阅读使用独立页面。
///
/// 面板有自己的标题时传 [title]：标题与页名同档，下面可以再给一句 [subtitle]，
/// 右侧的 [trailing] 放这一张面板自己的动作（例如“清除”）。标题、说明与动作都
/// 留在面板顶部，不随内容滚动；内容与它们的左右边距都取 `space.page`。
Future<T?> showZhixinSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  String? title,
  String? subtitle,
  Widget? trailing,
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
      builder: (context) => LayoutBuilder(
        builder: (context, constraints) {
          // 路由已避开状态栏。窗口未提供屏幕尺寸时，以实际布局高度为准。
          final screenHeight = math.max(
            constraints.maxHeight,
            MediaQuery.sizeOf(context).height,
          );
          final maxHeight = math.min(
            screenHeight - ZhixinSpace.controlHeight,
            constraints.maxHeight - context.zhixin.space.lg,
          );
          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: math.max(0, maxHeight)),
            child: ZhixinSheet(
              title: title,
              subtitle: subtitle,
              trailing: trailing,
              child: builder(context),
            ),
          );
        },
      ),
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

/// iOS 风格毛玻璃卡片容器，包含顶部居中拖拽条、底部安全区与可选标题。
class ZhixinSheet extends StatelessWidget {
  const ZhixinSheet({
    required this.child,
    this.title,
    this.subtitle,
    this.trailing,
    super.key,
  });

  final Widget child;

  /// 面板标题；为空时不显示标题，也不额外加边距。
  final String? title;

  /// 标题下的一句说明；为空时不占位置。
  final String? subtitle;

  /// 标题行右侧的动作，例如“清除”；与标题同一行，不随内容滚动。
  final Widget? trailing;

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

    final handle = Center(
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

/// 面板与独立选择页共用的列表，按内容取高，超出可用高度时滚动。
class ZhixinSheetList extends StatelessWidget {
  const ZhixinSheetList({super.key, required this.children, this.padding});

  final List<Widget> children;

  /// 带标题的面板已在列表外留出底边距，独立页面由列表自己留出。
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final sheet = context.findAncestorWidgetOfExactType<ZhixinSheet>();
    return ListView(
      shrinkWrap: true,
      primary: false,
      padding:
          padding ??
          (sheet?.title == null
              ? EdgeInsets.only(bottom: context.zhixin.space.lg)
              : EdgeInsets.zero),
      children: children,
    );
  }
}
