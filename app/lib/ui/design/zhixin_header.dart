import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/foundation.dart'
    show TargetPlatform, ValueListenable, defaultTargetPlatform;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';

/// 三栏与详情页共用的内容宽度：手机上铺满，平板与横屏上按页面宽度居中。
///
/// 最大宽度包含两侧的页面边距，屏上的内容字行因此不比手机上更宽，标题栏、
/// 卡片与底栏的左右边界也与内容一致，不随着屏幕变宽各自贴着两边。
class PageWidth extends StatelessWidget {
  const PageWidth({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final space = context.zhixin.space;
    final maxWidth = PageWidthScope.maybeOf(context) ?? space.maxWidth;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth + space.page * 2),
        child: child,
      ),
    );
  }
}

/// 给一页放宽 [PageWidth] 的正文最大宽度；标题栏与正文都在这一层之下，
/// 两者按同一宽度对齐。宽屏分栏的页面（例如题目页两栏）用它，其余页面
/// 仍按单栏的阅读宽度。
class PageWidthScope extends InheritedWidget {
  const PageWidthScope({
    super.key,
    required this.maxWidth,
    required super.child,
  });

  final double maxWidth;

  static double? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<PageWidthScope>()?.maxWidth;

  @override
  bool updateShouldNotify(PageWidthScope oldWidget) =>
      oldWidget.maxWidth != maxWidth;
}

/// 标记宽屏分栏右侧的第一页：这一页的返回按钮画成关闭。
///
/// 右栏有自己的导航，第一页下面只有空白说明；从这一页继续打开的页面不在这个
/// 标记之内，仍然显示返回。
class ZhixinPaneRoot extends InheritedWidget {
  const ZhixinPaneRoot({super.key, required this.split, required super.child});

  final bool split;

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<ZhixinPaneRoot>()?.split ??
      false;

  @override
  bool updateShouldNotify(ZhixinPaneRoot oldWidget) => split != oldWidget.split;
}

/// 标题栏左右水平边距，与底栏悬浮胶囊 [ZhixinBottomBar] 保持同一呼吸留白。
const double _headerHorizontalMargin = 20.0;

/// 顶栏悬浮液态玻璃按钮组、单枚动作按钮与首页查找胶囊的统一净高。
///
/// 不取 [ZhixinSpace.controlHeight]：顶栏这枚胶囊里的切面高光、暗色轮廓与图标
/// 居中都是按 44 调的，跟着表单控件一起长高之后，玻璃的明暗落在错误的位置、
/// 图标也偏上，所以这里单独固定一档。
const double kHeaderActionHeight = 44;

/// 根页面顶栏标题展开与收起时的字号：展开取 22，滚动收起到 20，与二级页同档。
const double kRootHeaderTitleSize = 22;
const double kRootHeaderCompactTitleSize = 20;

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

/// 页面顶部的悬浮控制标题栏（iOS 26 Liquid Glass 风格）。
///
/// 左侧返回按钮为独立圆形液态玻璃按钮，右侧动作按钮收进单枚圆形或成组液态玻璃
/// 胶囊中，与底部悬浮液态玻璃胶囊首尾呼应。滚动时不绘制全宽毛玻璃横带与硬质
/// 发丝底边线，仅在标题与状态栏后方淡入极轻的渐变羽化承接滚动内容；系统开启
/// “高对比度”或“减少动态效果”时玻璃退回实色按钮与实色底面。
class ZhixinHeader extends StatelessWidget {
  const ZhixinHeader({
    required this.title,
    this.actions = const [],
    this.prefixes = const [],
    this.showBack = false,
    this.onBack,
    this.nested = true,
    this.titleStaysLeading = false,
    super.key,
  });

  final Widget title;
  final List<Widget> actions;
  final List<Widget> prefixes;
  final bool showBack;
  final VoidCallback? onBack;
  final bool nested;

  /// 主栏标题滚动收起时仍贴左、不移到中间：标题行里还带着分段页签时
  /// （手机横屏把页签并进标题栏），整行居中会让页签跟着横移。
  final bool titleStaysLeading;

  static const largeMinHeight = 56.0;
  static const compactMinHeight = 48.0;
  static const nestedMinHeight = 56.0;

  /// 标题栏在展开态下的净高度（不含系统顶部状态栏安全区），供悬浮骨架为内容区
  /// 注入初始顶部留白。
  static double clearanceFor(Widget? header) =>
      header is ZhixinHeader && !header.nested
      ? largeMinHeight
      : nestedMinHeight;

  /// 结合当前字号缩放返回顶栏实际所需顶部留白：常规字号维持 [clearanceFor]，
  /// 超大字号下随标题文字高度顺延，避免顶栏压住内容首行。
  static double clearanceForContext(BuildContext context, Widget? header) {
    final base = clearanceFor(header);
    final text = context.zhixin.text.titleLarge;
    // 四栏主栏的标题比二级页大一档，放大文字时预留的顶部留白按各自字号算；
    // 对话页自带根页面顶栏，也按根页标题字号留白。
    final rootTitle = header is ZhixinHeader ? !header.nested : header != null;
    final fontSize = rootTitle ? kRootHeaderTitleSize : text.fontSize ?? 20.0;
    final lineHeight = text.height ?? 1.3;
    final titleHeight =
        MediaQuery.textScalerOf(context).scale(fontSize) * lineHeight;
    return math.max(base, titleHeight + 16.0);
  }

  static final forui.FHeaderActionStyleDelta _actionStyleDelta =
      forui.FHeaderActionStyleDelta.delta(
        padding: .value(EdgeInsets.all(12)),
        iconStyle: .delta([.all(.delta(size: 20))]),
        // 单枚玻璃按钮由底座统一缩放，内部图标不再单独缩放。
        tappableStyle: const forui.FTappableStyleDelta.delta(
          motion: forui.FTappableMotion.none,
        ),
      );

  static forui.FHeaderVariant _platformHeaderVariant() =>
      switch (defaultTargetPlatform) {
        TargetPlatform.android => forui.FHeaderVariant.android,
        TargetPlatform.iOS => forui.FHeaderVariant.iOS,
        TargetPlatform.macOS => forui.FHeaderVariant.macOS,
        TargetPlatform.windows => forui.FHeaderVariant.windows,
        TargetPlatform.linux => forui.FHeaderVariant.linux,
        TargetPlatform.fuchsia => forui.FHeaderVariant.fuchsia,
      };

  @override
  Widget build(BuildContext context) {
    final scrollProgress = ZhixinHeaderScrollScope.maybeOf(context);
    final theme = context.zhixin;
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;

    if (scrollProgress == null || nested) {
      final bar = _buildStaticContent(context, theme);
      if (scrollProgress == null) {
        return bar;
      }
      return RepaintBoundary(
        child: Stack(
          children: [
            Positioned.fill(
              child: IgnorePointer(
                child: HeaderScrollFeather(
                  progress: scrollProgress,
                  surface: theme.colors.surface,
                  light: light,
                  reduceTransparency: reduceTransparency,
                ),
              ),
            ),
            bar,
          ],
        ),
      );
    }

    // 主栏顶栏滚动时仅重绘背景羽化与标题位置，右侧液态玻璃胶囊放进 child 复用，
    // 避免滚动前 40px 内逐帧重建 BackdropFilter 与阴影路径。
    final baseHeaderStyle = forui.FTheme.of(context).headerStyles
        .resolve({_platformHeaderVariant(), forui.FHeaderVariant.nested});
    final resolvedActionStyle = _actionStyleDelta(baseHeaderStyle.actionStyle);
    final actionCapsule = actions.isEmpty
        ? null
        : RepaintBoundary(
            child: forui.FHeaderData(
              actionStyle: resolvedActionStyle,
              child: _wrapActionGroup(actions),
            ),
          );

    final devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
    final leadingOffsetX = theme.space.page - (_headerHorizontalMargin + 10);

    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: RepaintBoundary(
              child: HeaderScrollFeather(
                progress: scrollProgress,
                surface: theme.colors.surface,
                light: light,
                reduceTransparency: reduceTransparency,
              ),
            ),
          ),
        ),
        RepaintBoundary(
          child: ValueListenableBuilder<double>(
            valueListenable: scrollProgress,
            child: actionCapsule,
            builder: (context, rawProgress, cachedActions) => _buildRootContent(
              theme: theme,
              rawProgress: rawProgress,
              cachedActions: cachedActions,
              devicePixelRatio: devicePixelRatio,
              leadingOffsetX: leadingOffsetX,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStaticContent(BuildContext context, ZhixinTheme theme) {
    final style = forui.FHeaderStyleDelta.delta(
      padding: const .value(
        EdgeInsets.symmetric(horizontal: _headerHorizontalMargin, vertical: 6),
      ),
      titleTextStyle: .value(theme.text.titleLarge),
      constraints: const BoxConstraints(minHeight: nestedMinHeight),
      actionSpacing: theme.space.sm,
      actionStyle: _actionStyleDelta,
    );

    // 宽屏右栏里的第一页没有“上一页”，返回改写成关闭，退回右栏的空白说明。
    final paneRoot = ZhixinPaneRoot.of(context);
    final leading = <Widget>[
      if (showBack)
        _HeaderGlassCircle(
          child: forui.FHeaderAction(
            key: const ValueKey('zhixin-header-back'),
            icon: Icon(paneRoot ? FLucideIcons.x : FLucideIcons.arrowLeft),
            onPress: onBack ?? () => Navigator.maybePop(context),
            semanticsLabel: paneRoot ? '关闭' : '返回',
            semanticsTooltip: paneRoot ? '关闭' : '返回',
          ),
        ),
      if (prefixes.isNotEmpty) _wrapActionGroup(prefixes),
    ];

    final suffixes = actions.isEmpty
        ? const <Widget>[]
        : [_wrapActionGroup(actions)];

    final header = nested
        ? forui.FHeader.nested(
            style: style,
            title: title,
            prefixes: leading,
            suffixes: suffixes,
          )
        : forui.FHeader.nested(
            style: style,
            titleAlignment: Alignment.centerLeft,
            title: Transform.translate(
              offset: Offset(
                _snapToPixel(
                  theme.space.page - (_headerHorizontalMargin + 10),
                  MediaQuery.devicePixelRatioOf(context),
                ),
                0,
              ),
              child: title,
            ),
            suffixes: suffixes,
          );

    return SafeArea(
      top: false,
      bottom: false,
      child: PageWidth(
        child: KeyedSubtree(
          key: const ValueKey('zhixin-header-content'),
          child: header,
        ),
      ),
    );
  }

  Widget _buildRootContent({
    required ZhixinTheme theme,
    required double rawProgress,
    required Widget? cachedActions,
    required double devicePixelRatio,
    required double leadingOffsetX,
  }) {
    final progress = rawProgress.clamp(0.0, 1.0);

    // 根页面（四栏主 Tab）的标题展开时 22，收起时 20：比二级页标题大一档，
    // 滚动过程中随高度一起收到同一档；标题只有一个短词，逐帧重排的代价很小。
    final titleStyle = theme.text.titleLarge.copyWith(
      fontSize: lerpDouble(
        kRootHeaderTitleSize,
        kRootHeaderCompactTitleSize,
        progress,
      ),
    );
    final minHeight = lerpDouble(largeMinHeight, compactMinHeight, progress)!;

    // 顶栏外边距取 20，与底栏悬浮胶囊保持同一侧边距；根页面标题左侧自带 10px 内边距，
    // 展开态左移 -6px 使文字左缘对齐下方内容区的 [ZhixinSpace.page]（24px）。
    final style = forui.FHeaderStyleDelta.delta(
      padding: .value(
        EdgeInsets.symmetric(
          horizontal: _headerHorizontalMargin,
          vertical: lerpDouble(6, 2, progress)!,
        ),
      ),
      titleTextStyle: .value(titleStyle),
      constraints: BoxConstraints(minHeight: minHeight),
      actionSpacing: theme.space.sm,
      actionStyle: _actionStyleDelta,
    );

    final suffixes = cachedActions == null ? const <Widget>[] : [cachedActions];

    final travel = titleStaysLeading ? 0.0 : progress;
    final header = forui.FHeader.nested(
      style: style,
      titleAlignment: Alignment.lerp(
        Alignment.centerLeft,
        Alignment.center,
        travel,
      )!,
      title: Transform.translate(
        offset: Offset(
          _snapToPixel(leadingOffsetX * (1 - travel), devicePixelRatio),
          0,
        ),
        child: title,
      ),
      suffixes: suffixes,
    );

    return SafeArea(
      top: false,
      bottom: false,
      child: PageWidth(
        child: KeyedSubtree(
          key: const ValueKey('zhixin-header-content'),
          child: header,
        ),
      ),
    );
  }

  /// 将单枚图标收成独立圆形玻璃按钮，多枚动作或文字按钮收进同一枚悬浮玻璃胶囊。
  Widget _wrapActionGroup(List<Widget> items) {
    if (items.length == 1 && items.first is ZhixinHeaderAction) {
      return _HeaderGlassCircle(child: items.first);
    }
    return _HeaderGlassCapsule(items: items);
  }

  static double _snapToPixel(double value, double devicePixelRatio) =>
      devicePixelRatio > 0
      ? (value * devicePixelRatio).roundToDouble() / devicePixelRatio
      : value;
}

/// 单枚顶栏动作能不能点：为假时玻璃底座不跟着收缩，免得看起来像会切到别处。
bool _enabledOf(Widget item) => switch (item) {
  ZhixinHeaderAction(:final onPressed) => onPressed != null,
  ZhixinHeaderButton(:final onPressed) => onPressed != null,
  _ => true,
};

/// 独立圆形液态玻璃按钮底座，容纳单枚图标动作或返回按钮。
///
/// 圆角取短边的一半，44 见方的按钮因此收成圆；首页顶栏的两枚入口也是同一种圆形，
/// 打开讨论时两个页面的顶栏不换一套形状。
class _HeaderGlassCircle extends StatelessWidget {
  const _HeaderGlassCircle({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: kHeaderActionHeight,
        minHeight: kHeaderActionHeight,
      ),
      // 按下时整枚玻璃鼓起一点而不是缩下去：与 iOS 26 的可交互玻璃一致，也与
      // 分段控件按住时透镜放大同一个方向。松手时以中心为轴缩回。
      // 鼓起的同时玻璃从指尖亮起，不能点的按钮两样都没有。
      child: PressFeedback.glass(
        enabled: _enabledOf(child),
        child: ZhixinLiquidGlass(
          subtleShadow: true,
          interactive: _enabledOf(child),
          child: Center(widthFactor: 1, heightFactor: 1, child: child),
        ),
      ),
    );
  }
}

/// 成组悬浮液态玻璃胶囊，将右侧多枚动作或文字动作收在同一块玻璃底座内。
class _HeaderGlassCapsule extends StatelessWidget {
  const _HeaderGlassCapsule({required this.items});

  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    final multiIcon = items.length > 1;
    final horizontalPad = multiIcon
        ? 4.0
        : (items.first is ZhixinHeaderButton ? 4.0 : 0.0);
    final headerData = forui.FHeaderData.of(context);
    // 多枚图标在玻璃胶囊里同样保持 44 宽的点击区域，激活时的主色胶囊垫在 4px 水平
    // 外边距之内，能呈现横向舒展的胶囊比例而不是逼近正圆。
    final compactActionStyle = multiIcon
        ? headerData.actionStyle.copyWith(
            padding: const .value(
              EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            ),
          )
        : headerData.actionStyle;

    return ConstrainedBox(
      constraints: const BoxConstraints(
        minWidth: kHeaderActionHeight,
        minHeight: kHeaderActionHeight,
      ),
      // 玻璃胶囊本身不缩放：按下哪一枚就缩哪一枚，多枚动作排在一起时一眼看得出
      // 按的是哪一枚。动作自己的弹跳已在 FHeaderActionStyle 与 FButton 的样式里
      // 关掉，这里只留一层。玻璃底座不缩放，但按下时会从指尖亮起，光铺到同一块
      // 底座上的相邻动作，看得出它们是同一块玻璃。
      child: ZhixinLiquidGlass(
        subtleShadow: true,
        interactive: items.any(_enabledOf),
        child: forui.FHeaderData(
          actionStyle: compactActionStyle,
          child: _HeaderCapsuleScope(
            hasHorizontalPad: horizontalPad > 0,
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: horizontalPad),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < items.length; i++) ...[
                    if (i > 0) const SizedBox(width: 4),
                    PressFeedback.scale(
                      enabled: _enabledOf(items[i]),
                      child: items[i],
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 标记当前动作是否位于已有水平内边距的 [_HeaderGlassCapsule] 内。
///
/// 在成组玻璃胶囊里，外层已经给两侧留出 4px，激活项的内嵌主色胶囊只在上下各缩
/// 4px；而在独立圆形玻璃按钮或无外框场景里，四边各缩 4px 以维持同心圆弧。
class _HeaderCapsuleScope extends InheritedWidget {
  const _HeaderCapsuleScope({
    required this.hasHorizontalPad,
    required super.child,
  });

  final bool hasHorizontalPad;

  static bool hasOuterHorizontalPad(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<_HeaderCapsuleScope>()
          ?.hasHorizontalPad ??
      false;

  @override
  bool updateShouldNotify(_HeaderCapsuleScope oldWidget) =>
      hasHorizontalPad != oldWidget.hasHorizontalPad;
}

/// 顶栏滚动渐变羽化宿主：仅在跨越 `0.01` 阈值时增删画布节点，连续滚动时直接
/// 通过 [CustomPainter] 的 `repaint` 通道重绘，不触发组件重建。
class HeaderScrollFeather extends StatefulWidget {
  const HeaderScrollFeather({
    super.key,
    required this.progress,
    required this.surface,
    required this.light,
    required this.reduceTransparency,
  });

  final ValueListenable<double> progress;
  final Color surface;
  final bool light;
  final bool reduceTransparency;

  @override
  State<HeaderScrollFeather> createState() => _HeaderScrollFeatherState();
}

class _HeaderScrollFeatherState extends State<HeaderScrollFeather> {
  late bool _visible = widget.progress.value > 0.01;

  @override
  void initState() {
    super.initState();
    widget.progress.addListener(_onProgressChanged);
  }

  @override
  void didUpdateWidget(covariant HeaderScrollFeather oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.progress != widget.progress) {
      oldWidget.progress.removeListener(_onProgressChanged);
      widget.progress.addListener(_onProgressChanged);
      _visible = widget.progress.value > 0.01;
    }
  }

  @override
  void dispose() {
    widget.progress.removeListener(_onProgressChanged);
    super.dispose();
  }

  void _onProgressChanged() {
    final next = widget.progress.value > 0.01;
    if (next == _visible) return;
    setState(() => _visible = next);
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    return CustomPaint(
      key: const ValueKey('zhixin-header-feather'),
      painter: _HeaderFeatherPainter(
        progress: widget.progress,
        surface: widget.surface,
        light: widget.light,
        reduceTransparency: widget.reduceTransparency,
      ),
    );
  }
}

/// 顶栏滚动时承接居中标题的极轻垂直渐变羽化，无硬边发丝线。
class _HeaderFeatherPainter extends CustomPainter {
  _HeaderFeatherPainter({
    required this.surface,
    required this.progress,
    required this.light,
    required this.reduceTransparency,
  }) : super(repaint: progress);

  final Color surface;
  final ValueListenable<double> progress;
  final bool light;
  final bool reduceTransparency;

  final Paint _paint = Paint();
  Size? _lastSize;
  double? _lastValue;
  Shader? _lastShader;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final value = progress.value.clamp(0.0, 1.0);
    if (value <= 0.01) return;
    final rect = Offset.zero & size;
    if (reduceTransparency) {
      _paint
        ..shader = null
        ..color = surface.withValues(alpha: value);
      canvas.drawRect(rect, _paint);
      return;
    }

    if (_lastSize != size || _lastValue != value || _lastShader == null) {
      final fadeSpan = math.min(18.0, size.height * 0.4);
      final midStop = size.height > fadeSpan
          ? (size.height - fadeSpan) / size.height
          : 0.5;
      final topAlpha = (light ? 0.90 : 0.88) * value;
      final midAlpha = (light ? 0.76 : 0.72) * value;

      final gradient = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          surface.withValues(alpha: topAlpha),
          surface.withValues(alpha: midAlpha),
          surface.withValues(alpha: 0.0),
        ],
        stops: [0.0, midStop, 1.0],
      );
      _lastShader = gradient.createShader(rect);
      _lastSize = size;
      _lastValue = value;
    }
    _paint
      ..color = const Color(0xFFFFFFFF)
      ..shader = _lastShader;
    canvas.drawRect(rect, _paint);
  }

  @override
  bool shouldRepaint(covariant _HeaderFeatherPainter oldDelegate) =>
      oldDelegate.surface != surface ||
      oldDelegate.progress != progress ||
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency;
}

/// 标题栏右侧的图标动作，读屏标签用同一句。
class ZhixinHeaderAction extends StatefulWidget {
  const ZhixinHeaderAction({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
    super.key,
  });

  static const double _activePillInset = 4.0;

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  /// 这一项处于生效状态时在玻璃胶囊内部垫出主色实心胶囊并把图标换成压在主色
  /// 上的前景色，例如记录页、安排页与各查找页已经应用了筛选。
  ///
  /// 外框仍由玻璃胶囊与独立圆形底座统一承载；激活底色缩进外框 4px，形成同心
  /// 胶囊或圆形，按下时随所在动作一起轻微收缩。
  final bool active;

  @override
  State<ZhixinHeaderAction> createState() => _ZhixinHeaderActionState();
}

class _ZhixinHeaderActionState extends State<ZhixinHeaderAction>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;
  late double _lastTarget = widget.active ? 1.0 : 0.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = _controller;
    if (controller != null &&
        controller.isAnimating &&
        context.motionOf(context.zhixin.motion.fast) == Duration.zero) {
      controller.value = _lastTarget;
    }
  }

  @override
  void didUpdateWidget(covariant ZhixinHeaderAction oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active == widget.active) return;
    final target = widget.active ? 1.0 : 0.0;
    final theme = context.zhixin;
    final duration = context.motionOf(theme.motion.fast);
    if (duration == Duration.zero) {
      _controller?.value = target;
    } else {
      final controller = _controller ??= AnimationController(
        vsync: this,
        value: _lastTarget,
      );
      controller.animateTo(
        target,
        duration: duration,
        curve: theme.motion.move,
      );
    }
    _lastTarget = target;
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final fColors = forui.FTheme.of(context).colors;
    final duration = context.motionOf(theme.motion.fast);
    final inCapsule = _HeaderCapsuleScope.hasOuterHorizontalPad(context);
    final pillInset = inCapsule
        ? const EdgeInsets.symmetric(
            vertical: ZhixinHeaderAction._activePillInset,
          )
        : const EdgeInsets.all(ZhixinHeaderAction._activePillInset);
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: theme.radius.pill,
    );
    final disabled = widget.onPressed == null;
    final pillBase = disabled
        ? fColors.disable(theme.colors.primary)
        : theme.colors.primary;
    final idleIconColor = disabled
        ? fColors.disable(fColors.foreground)
        : fColors.foreground;
    final activeIconColor = disabled
        ? fColors.disable(theme.colors.onPrimary)
        : theme.colors.onPrimary;
    final target = widget.active ? 1.0 : 0.0;
    final controller = _controller;
    final staticPath = duration == Duration.zero || controller == null;

    return RepaintBoundary(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: staticPath
                  ? (target <= 0.0
                        ? const SizedBox.shrink()
                        : Padding(
                            padding: pillInset,
                            child: DecoratedBox(
                              decoration: ShapeDecoration(
                                color: pillBase.withValues(
                                  alpha: pillBase.a * target,
                                ),
                                shape: pillShape,
                              ),
                            ),
                          ))
                  : AnimatedBuilder(
                      animation: controller,
                      builder: (context, _) {
                        final progress = controller.value;
                        if (progress <= 0.0) return const SizedBox.shrink();
                        return Padding(
                          padding: pillInset,
                          child: DecoratedBox(
                            decoration: ShapeDecoration(
                              color: pillBase.withValues(
                                alpha: pillBase.a * progress,
                              ),
                              shape: pillShape,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
          forui.FHeaderAction(
            selected: widget.active,
            icon: staticPath
                ? Icon(
                    widget.icon,
                    color: target <= 0.0 ? null : activeIconColor,
                  )
                : AnimatedBuilder(
                    animation: controller,
                    builder: (context, _) {
                      final progress = controller.value;
                      return Icon(
                        widget.icon,
                        color: progress <= 0.0
                            ? null
                            : Color.lerp(
                                idleIconColor,
                                activeIconColor,
                                progress,
                              ),
                      );
                    },
                  ),
            onPress: widget.onPressed,
            semanticsLabel: widget.tooltip,
            semanticsTooltip: widget.tooltip,
          ),
        ],
      ),
    );
  }
}

/// 标题栏右侧的文字动作，压到可融入玻璃胶囊的胶囊尺寸与按压圆角。
class ZhixinHeaderButton extends StatelessWidget {
  const ZhixinHeaderButton({
    required this.label,
    required this.onPressed,
    this.prefix,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;
  final Widget? prefix;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final pressedBg = theme.colors.pressed;
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: theme.radius.pill,
    );

    return forui.FButton(
      variant: forui.FButtonVariant.ghost,
      size: forui.FButtonSizeVariant.sm,
      mainAxisSize: MainAxisSize.min,
      prefix: prefix,
      onPress: onPressed,
      style: forui.FButtonStyleDelta.delta(
        // 文字动作也放在玻璃胶囊里，按下时由动作自己那一层 PressFeedback.scale 收缩；这里同样
        // 关掉按钮自己的弹跳，否则一次按下会叠出两层缩放。
        tappableStyle: const forui.FTappableStyleDelta.delta(
          motion: forui.FTappableMotion.none,
        ),
        // 文字动作压回顶栏胶囊的 44，不跟表单控件一起长高：胶囊里的切面高光与
        // 图标居中都是按 44 调的，按钮撑到 48 会把玻璃拉长、文字偏上。
        contentStyle: const .delta(
          constraints: BoxConstraints(
            minWidth: kHeaderActionHeight,
            minHeight: kHeaderActionHeight,
          ),
        ),
        decoration: .delta([
          .base(forui.DecorationDelta.value(ShapeDecoration(shape: pillShape))),
          .exact({.hovered, .pressed}, .shapeDelta(color: pressedBg)),
        ]),
      ),
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }
}
