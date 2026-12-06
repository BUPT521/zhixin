import 'dart:ui' show ImageFilter, lerpDouble;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 标题栏左右边距从 [ZhixinSpace.page] 里收掉的宽度，等于图标按钮可点区域
/// 与 20 的图标之间那一半留白；见 [ZhixinHeader] 的说明。
const double _iconInset = 6;

/// 将内容区的垂直滚动折叠进度（0.0 = 位于顶部，1.0 = 已滚动收起）传递给
/// [ZhixinHeader]，仅触发顶栏局部重绘，不重建页面内容。
class ZhixinHeaderScrollScope extends InheritedWidget {
  const ZhixinHeaderScrollScope({
    required this.progress,
    this.onSync,
    required super.child,
    super.key,
  });

  final ValueListenable<double> progress;
  final ValueChanged<double>? onSync;

  static ValueListenable<double>? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<ZhixinHeaderScrollScope>()
      ?.progress;

  /// 切换页面内部分段页签时将顶栏折叠进度平滑同步到目标页签的滚动偏移。
  static void sync(BuildContext context, double scrollOffset) {
    context
        .getInheritedWidgetOfExactType<ZhixinHeaderScrollScope>()
        ?.onSync
        ?.call(scrollOffset);
  }

  /// 切换页面内部分段页签时将顶栏折叠进度复位为展开状态。
  static void reset(BuildContext context) => sync(context, 0.0);

  @override
  bool updateShouldNotify(ZhixinHeaderScrollScope oldWidget) =>
      progress != oldWidget.progress || onSync != oldWidget.onSync;
}

/// 页面顶部的一条标题栏。
///
/// 原来的页面用 AppBar，进入下一页时由它自动带返回箭头；换成 FHeader 之后
/// 返回按钮要自己放。标签页里当根页面的用 [nested] 为 false，标题靠左；从别处
/// 推进来的页面用默认的 nested，标题居中，需要返回时打开 [showBack]。标题栏
/// 左侧除了返回还可以放 [prefixes]，右侧放 [actions]。
///
/// 当祖先挂有 [ZhixinHeaderScrollScope] 时：
/// - 根页面（[nested] 为 false）的标题与二级页同一档（20pt），靠左呈现；随内容
///   向上滚动时顶栏收成紧凑高度，标题移到居中；
/// - 滚动后顶栏平滑浮现半透明毛玻璃背景与底部 0.5pt 发丝分隔线；开启系统
///   “减少动态效果”时退回实色背景。
class ZhixinHeader extends StatelessWidget {
  const ZhixinHeader({
    required this.title,
    this.actions = const [],
    this.prefixes = const [],
    this.showBack = false,
    this.onBack,
    this.nested = true,
    super.key,
  });

  final Widget title;
  final List<Widget> actions;
  final List<Widget> prefixes;
  final bool showBack;
  final VoidCallback? onBack;
  final bool nested;

  static const _blurSigma = 20.0;
  static final _blurFilter = ImageFilter.blur(
    sigmaX: _blurSigma,
    sigmaY: _blurSigma,
  );
  // 展开态与紧凑态同档：字号不再随滚动变化，留这个常量只为以后单独调大标题。
  static const _expandedTitleSize = 20.0;
  static const largeMinHeight = 56.0;
  static const compactMinHeight = 48.0;
  static const nestedMinHeight = 56.0;

  /// 标题栏在展开态下的净高度（不含系统顶部状态栏安全区），供悬浮骨架为内容区
  /// 注入初始顶部留白。
  static double clearanceFor(Widget? header) =>
      header is ZhixinHeader && !header.nested
      ? largeMinHeight
      : nestedMinHeight;

  @override
  Widget build(BuildContext context) {
    final scrollProgress = ZhixinHeaderScrollScope.maybeOf(context);
    if (scrollProgress == null) {
      return _buildBar(context, 0.0);
    }
    return RepaintBoundary(
      child: ValueListenableBuilder<double>(
        valueListenable: scrollProgress,
        builder: (context, progress, _) => _buildBar(context, progress),
      ),
    );
  }

  Widget _buildBar(BuildContext context, double rawProgress) {
    final progress = rawProgress.clamp(0.0, 1.0);
    final theme = context.zhixin;
    final light = Theme.of(context).brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;

    // 根页面（四栏主 Tab）的标题与紧凑态同为 20pt，靠左呈现；滚动时只收高度并
    // 把标题移到居中，全程保持 w600 与 0 字距。
    final baseStyle = theme.text.titleLarge;
    final collapsedSize = baseStyle.fontSize ?? 20.0;
    final titleStyle = nested
        ? baseStyle
        : baseStyle.copyWith(
            fontSize: lerpDouble(_expandedTitleSize, collapsedSize, progress),
          );
    final minHeight = nested
        ? nestedMinHeight
        : lerpDouble(largeMinHeight, compactMinHeight, progress)!;

    // 标题栏里图标按钮的可点区域是 44 见方，图标居中；左右边距各收 6，图标
    // 与标题文字离屏边是 [ZhixinSpace.page]，与下面内容的行首对齐。
    final style = forui.FHeaderStyleDelta.delta(
      padding: .value(
        EdgeInsets.symmetric(
          horizontal: theme.space.page - _iconInset,
          vertical: nested ? 6 : lerpDouble(8, 4, progress)!,
        ),
      ),
      titleTextStyle: .value(titleStyle),
      constraints: BoxConstraints(minHeight: minHeight),
      actionSpacing: theme.space.xs,
      actionStyle: .delta(
        padding: const .value(EdgeInsets.all(12)),
        iconStyle: .delta([.all(.delta(size: 20))]),
      ),
    );
    final leading = <Widget>[
      if (showBack)
        _AlignWithContent(
          child: forui.FHeaderAction.back(
            key: const ValueKey('zhixin-header-back'),
            onPress: onBack ?? () => Navigator.maybePop(context),
            semanticsLabel: '返回',
          ),
        ),
      for (final prefix in prefixes) _AlignWithContent(child: prefix),
    ];
    final header = nested
        ? forui.FHeader.nested(
            style: style,
            title: title,
            prefixes: leading,
            suffixes: actions
                .map((action) => _AlignWithContent(child: action))
                .toList(),
          )
        : forui.FHeader.nested(
            style: style,
            titleAlignment: Alignment.lerp(
              Alignment.centerLeft,
              Alignment.center,
              progress,
            )!,
            // FHeader.nested 内部给 title 加了左右 10px 内边距，而外层边距已收掉
            // [_iconInset]；展开态偏移 [_iconInset - 10]（-4px）以与下方内容区
            // 左缘 [theme.space.page] 对齐，收起居中时归零并按物理像素对齐。
            title: Transform.translate(
              offset: Offset(
                _snapToPixel(
                  (_iconInset - 10) * (1 - progress),
                  MediaQuery.devicePixelRatioOf(context),
                ),
                0,
              ),
              child: title,
            ),
            suffixes: actions
                .map((action) => _AlignWithContent(child: action))
                .toList(),
          );

    final content = KeyedSubtree(
      key: const ValueKey('zhixin-header-content'),
      child: header,
    );
    if (progress <= 0.01) {
      return Stack(children: [content]);
    }

    final surfaceAlpha = reduceTransparency
        ? 1.0
        : (light ? 0.84 : 0.78) * progress;
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.surface.withValues(alpha: surfaceAlpha),
        border: Border(
          bottom: BorderSide(
            color: theme.colors.outlineVariant.withValues(
              alpha: (light ? 0.85 : 0.75) * progress,
            ),
            width: 0.5,
          ),
        ),
      ),
    );
    // 模糊半径固定为常量，并与宿主 BackdropGroup 共享同一次背景采样，仅按
    // 滚动进度淡入底色与发丝线，避免滚动区间逐帧重建高斯核以及跨越阈值时重挂标题栏子树。
    final backdrop = reduceTransparency
        ? surface
        : ClipRect(
            child: BackdropFilter.grouped(filter: _blurFilter, child: surface),
          );
    return Stack(
      children: [
        Positioned.fill(child: IgnorePointer(child: backdrop)),
        content,
      ],
    );
  }

  static double _snapToPixel(double value, double devicePixelRatio) =>
      devicePixelRatio > 0
      ? (value * devicePixelRatio).roundToDouble() / devicePixelRatio
      : value;
}

/// 图标动作至少占 44 见方的可点区域，图标居中；标题栏两端的边距因此比页面
/// 边距各少 [_iconInset]，图标离屏边仍是页面边距。文字按钮自己带留白，按原样
/// 摆放不加宽。
class _AlignWithContent extends StatelessWidget {
  const _AlignWithContent({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (child is! forui.FHeaderAction) return child;
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: ZhixinSpace.controlHeight,
        minHeight: ZhixinSpace.controlHeight,
      ),
      child: Center(widthFactor: 1, heightFactor: 1, child: child),
    );
  }
}

/// 标题栏右侧的图标动作，读屏标签用同一句。
class ZhixinHeaderAction extends StatelessWidget {
  const ZhixinHeaderAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    super.key,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return forui.FHeaderAction(
      icon: Icon(icon),
      onPress: onPressed,
      semanticsLabel: tooltip,
      semanticsTooltip: tooltip,
    );
  }
}

/// 标题栏右侧的文字动作，按钮压到标题栏能用的尺寸。
class ZhixinHeaderButton extends StatelessWidget {
  const ZhixinHeaderButton({
    required this.label,
    required this.onPressed,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return forui.FButton(
      variant: forui.FButtonVariant.ghost,
      size: forui.FButtonSizeVariant.sm,
      mainAxisSize: MainAxisSize.min,
      onPress: onPressed,
      child: Text(label),
    );
  }
}
