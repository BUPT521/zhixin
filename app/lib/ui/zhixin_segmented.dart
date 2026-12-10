import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

/// 一组互斥的视图切换，例如记录里的“学习记录 / 材料”与安排里的四个页签。
///
/// 等宽时选中滑块复用与底栏相同的连续跟手液态玻璃物理引擎：点击时按临界
/// 阻尼弹簧落位，横向拖动时滑块微幅浮起并伴随速度拉伸、连续跟手与边缘
/// 橡皮筋回弹，文字与图标色值随滑块距离连续插值。窄屏或放大文字时退回
/// 按内容宽度横向滚动排布。整条与按钮、输入框同高 [ZhixinSpace.controlHeight]；
/// 手指一按选中滑块就与底栏一样浮起，按到的那一项收缩几个百分点，松开或切换
/// 之后回位，当前项再按没有动作。
class ZhixinSegmented<T> extends StatefulWidget {
  const ZhixinSegmented({
    super.key,
    required this.segments,
    required this.selected,
    required this.onChanged,
  });

  final List<ZhixinSegment<T>> segments;
  final T selected;
  final ValueChanged<T> onChanged;

  static const _trackPadding = 3.0;
  static const _iconSize = 16.0;
  static const _iconSpacing = 6.0;

  /// 图标相对文字的竖向补偿：两者外框都居中，但中文的字面重心在字框里偏
  /// 下约 1，图标按外框居中就显得偏上。这里把图标下移一档，墨迹中心才对得齐。
  static const _iconBaselineShift = 1.0;

  /// 等分一项时扣掉的横向内边距：左右各 10。窄屏上四个中文页签能等分排下，
  /// 不因为两三个像素的余量退回滚动排布。
  static const _slotInsets = 20.0;

  /// 窄屏滚动时一项的最小宽度：等分放不下时才取这一档，每一项不低于
  /// 一行的可点宽度。
  static const _slotMinWidth = 56.0;

  @override
  State<ZhixinSegmented<T>> createState() => _ZhixinSegmentedState<T>();
}

class _ZhixinSegmentedState<T> extends State<ZhixinSegmented<T>>
    with TickerProviderStateMixin {
  int get _selectedIndex =>
      widget.segments.indexWhere((s) => s.value == widget.selected);

  late final ZhixinSlotSliderController _slider = ZhixinSlotSliderController(
    vsync: this,
    initialIndex: math.max(0, _selectedIndex),
    countProvider: () => widget.segments.length,
    indexProvider: () => math.max(0, _selectedIndex),
    contextProvider: () => context,
    maxOverscrollPx: 8.0,
    onChange: (next) => widget.onChanged(widget.segments[next].value),
    onDragStateChanged: () {
      if (mounted) setState(() {});
    },
  );

  @override
  void didUpdateWidget(covariant ZhixinSegmented<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldIdx = oldWidget.segments.indexWhere(
      (s) => s.value == oldWidget.selected,
    );
    _slider.syncIndex(math.max(0, _selectedIndex), math.max(0, oldIdx));
  }

  @override
  void dispose() {
    _slider.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light =
        forui.FTheme.of(context).colors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final labelStyle = theme.text.labelLarge.copyWith(
      fontWeight: FontWeight.w600,
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final count = widget.segments.length;
        final slotWidth =
            (constraints.maxWidth - 2 * ZhixinSegmented._trackPadding) / count;
        // 窄屏或放大文字时放不下：整条不设最小高度、按内容宽度横向滚动，
        // 每一项仍留够可点宽度，超出整条的部分用户横向划过去。
        final tight =
            !constraints.hasBoundedWidth ||
            slotWidth < ZhixinSegmented._slotMinWidth;
        final fits =
            !tight &&
            slotWidth >= ZhixinSegmented._slotMinWidth &&
            _labelsFit(
              context,
              labelStyle,
              slotWidth - ZhixinSegmented._slotInsets,
            );
        final index = _selectedIndex;
        final continuous = fits && index >= 0;

        final children = [
          for (final (i, segment) in widget.segments.indexed)
            _segment(
              context,
              theme,
              segment,
              index: i,
              expand: fits,
              continuous: continuous,
              light: light,
            ),
        ];
        final row = Row(
          mainAxisSize: fits ? MainAxisSize.max : MainAxisSize.min,
          children: children,
        );

        final trackContent = continuous
            ? LayoutBuilder(
                builder: (context, track) {
                  final trackWidth = track.maxWidth;
                  final isRtl = Directionality.of(context) == TextDirection.rtl;
                  final slotW = trackWidth / count;
                  final anim = Listenable.merge([
                    _slider.position,
                    _slider.lift,
                  ]);
                  return Listener(
                    behavior: HitTestBehavior.translucent,
                    // 手指一按就抬起选中滑块，与底部四栏同一套物理：不必等横向
                    // 拖动识别，按下去胶囊先浮起，松手落回原大小。
                    onPointerDown: (_) => _slider.press(true),
                    onPointerUp: (_) => _slider.press(false),
                    onPointerCancel: (_) => _slider.press(false),
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onHorizontalDragStart: count > 1
                          ? (d) => _slider.handleDragStart(d, trackWidth)
                          : null,
                      onHorizontalDragUpdate: count > 1
                          ? (d) => _slider.handleDragUpdate(d, trackWidth)
                          : null,
                      onHorizontalDragEnd: count > 1
                          ? (d) => _slider.handleDragEnd(d, trackWidth)
                          : null,
                      onHorizontalDragCancel: count > 1
                          ? _slider.handleDragCancel
                          : null,
                      child: Stack(
                        clipBehavior: Clip.none,
                        children: [
                          Positioned.fill(
                            child: IgnorePointer(
                              child: AnimatedBuilder(
                                animation: anim,
                                builder: (context, _) {
                                  final pos = _slider.position.value;
                                  final lift = Curves.easeOutCubic.transform(
                                    _slider.lift.value,
                                  );
                                  final logicalX = pos * slotW;
                                  final dx = isRtl
                                      ? (trackWidth - slotW - logicalX)
                                      : logicalX;
                                  final stretchAmt =
                                      _slider.stretch.abs() * 0.05 * lift;
                                  final scaleX = 1.0 + 0.04 * lift + stretchAmt;
                                  final scaleY =
                                      1.0 + 0.06 * lift - stretchAmt * 0.45;
                                  return Align(
                                    alignment: Alignment.centerLeft,
                                    child: Transform.translate(
                                      offset: Offset(dx, 0),
                                      child: Transform.scale(
                                        scaleX: scaleX,
                                        scaleY: scaleY,
                                        child: SizedBox(
                                          width: slotW,
                                          height: double.infinity,
                                          child: RepaintBoundary(
                                            child: _LiquidSegmentedThumb(
                                              theme: theme,
                                              light: light,
                                              reduceTransparency:
                                                  reduceTransparency,
                                              lift: lift,
                                              sampled: _slider.dragging,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ),
                          row,
                        ],
                      ),
                    ),
                  );
                },
              )
            : row;

        // 容器内边距 3 是滑块与轨道之间的光学间隙，属于微调，不占令牌档位。
        final Widget track = Container(
          padding: const EdgeInsets.all(ZhixinSegmented._trackPadding),
          decoration: ShapeDecoration(
            color: theme.colors.surfaceContainerHigh,
            shape: RoundedSuperellipseBorder(
              borderRadius: theme.radius.control,
            ),
          ),
          child: trackContent,
        );
        return Semantics(
          container: true,
          child: fits
              // 整条与按钮、输入框同高：每一项的可点区域跟着撑满这一档。
              ? ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: ZhixinSpace.controlHeight,
                  ),
                  child: track,
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: track,
                ),
        );
      },
    );
  }

  bool _labelsFit(BuildContext context, TextStyle style, double width) {
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    );
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final labelStyle = MediaQuery.boldTextOf(context)
        ? resolved.copyWith(fontWeight: FontWeight.bold)
        : resolved;
    final fits = widget.segments.every((segment) {
      painter.text = TextSpan(text: segment.label, style: labelStyle);
      painter.layout();
      final iconWidth = segment.icon == null
          ? 0.0
          : ZhixinSegmented._iconSize + ZhixinSegmented._iconSpacing;
      return painter.width + iconWidth <= width;
    });
    painter.dispose();
    return fits;
  }

  // 分段条放不下、退回滚动排布或减少透明度时，选中项取轨道底色换算出来的玻璃面
  // 颜色；等宽排布时这块底色由滑块自己绘制，并带切面高光与暗色轮廓。
  static ShapeDecoration _restingSelection(
    ZhixinTheme theme, {
    required bool selected,
    required bool light,
  }) => ShapeDecoration(
    color: selected
        ? ZhixinGlass.faceOn(theme.colors.surfaceContainerHigh, light: light)
        : Colors.transparent,
    shadows: selected
        ? [
            BoxShadow(
              color: const Color(0xFF000000)
                  .withValues(alpha: light ? 0.07 : 0.26),
              blurRadius: 6,
              offset: const Offset(0, 2),
            ),
          ]
        : null,
    shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
  );

  Widget _segment(
    BuildContext context,
    ZhixinTheme theme,
    ZhixinSegment<T> segment, {
    required int index,
    required bool expand,
    required bool continuous,
    required bool light,
  }) {
    final isSelected = segment.value == widget.selected;
    final activeColor = theme.colors.onPrimaryContainer;
    final inactiveColor = theme.colors.onSurfaceVariant;
    final targetColor = isSelected ? activeColor : inactiveColor;

    Widget buildContent(Color fg) {
      final content = Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (segment.icon != null) ...[
            Transform.translate(
              offset: const Offset(0, ZhixinSegmented._iconBaselineShift),
              child: Icon(
                segment.icon,
                size: ZhixinSegmented._iconSize,
                color: fg,
              ),
            ),
            const SizedBox(width: ZhixinSegmented._iconSpacing),
          ],
          Flexible(
            // 选中与否都取同一个字重：选中态已经由滑块底色与文字颜色
            // 说明，字重再变会改变字宽，等分整行时标签会轻微重新居中。
            child: Text(
              segment.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.text.labelLarge.copyWith(color: fg),
            ),
          ),
        ],
      );
      const constraints = BoxConstraints(
        minWidth: ZhixinSegmented._slotMinWidth,
        // 等分整行时与滚动排布都取 38：轨道高 44，减去 3 的上下内边距之后
        // 内容刚好填满，选中底色与文字上下居中，不留一条空白。
        minHeight: 38,
      );
      final padding = EdgeInsets.symmetric(
        horizontal: 10,
        vertical: theme.space.sm,
      );
      // 等分整行时选中底色由连续滑块画，不必再套一层 AnimatedContainer。
      if (expand) {
        return Container(
          constraints: constraints,
          padding: padding,
          child: content,
        );
      }
      return AnimatedContainer(
        duration: context.motionOf(theme.motion.standard),
        curve: theme.motion.move,
        constraints: constraints,
        padding: padding,
        decoration: _restingSelection(
          theme,
          selected: isSelected,
          light: light,
        ),
        child: content,
      );
    }

    final child = forui.FTappable.static(
      selected: isSelected,
      semanticsInMutuallyExclusiveGroup: true,
      // 标签写短了的一项另给读屏一句完整说法，并把里面的短标签从语义里排除，
      // 读屏不会读成“AI 的改动 AI”。
      semanticsLabel: segment.semanticsLabel,
      excludeSemantics: segment.semanticsLabel != null,
      behavior: HitTestBehavior.opaque,
      focusedOutlineStyle: forui.FFocusedOutlineStyle(
        color: theme.colors.onSurface,
        borderRadius: theme.radius.card,
        width: 2,
        spacing: -2,
      ),
      onPress: () {
        if (!isSelected) {
          ZhixinHaptics.selection();
          if (continuous) {
            _slider.handleTap(index);
          } else {
            widget.onChanged(segment.value);
          }
        }
      },
      // 按下时这一项放大几个百分点：当前项再按一次没有动作，不放大；开始横向拖动时
      // 自动回位，交由液态滑块承接浮起与拉伸。
      child: PressScale(
        enabled: !isSelected && !_slider.dragging,
        child: continuous
            ? AnimatedBuilder(
                animation: _slider.position,
                builder: (context, _) {
                  final distance = (_slider.position.value - index).abs().clamp(
                    0.0,
                    1.0,
                  );
                  final focus = 1.0 - Curves.easeOut.transform(distance);
                  final fg =
                      Color.lerp(inactiveColor, activeColor, focus) ??
                      inactiveColor;
                  return buildContent(fg);
                },
              )
            : TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: targetColor),
                duration: context.motionOf(
                  expand ? theme.motion.emphasized : theme.motion.standard,
                ),
                curve: expand ? theme.motion.springSnappy : theme.motion.move,
                builder: (context, color, _) =>
                    buildContent(color ?? targetColor),
              ),
      ),
    );
    return expand ? Expanded(child: child) : child;
  }
}

/// 分段控件选中滑块：静息态就是一块玻璃透镜，面层颜色由轨道底色按液态玻璃的面层
/// 传递算出，切面高光与暗色轮廓由 [ZhixinGlassChromePainter] 绘制；拖动浮起时改用
/// 真实的背景采样，玻璃更透、阴影更远。
class _LiquidSegmentedThumb extends StatelessWidget {
  const _LiquidSegmentedThumb({
    required this.theme,
    required this.light,
    required this.reduceTransparency,
    required this.lift,
    required this.sampled,
  });

  final ZhixinTheme theme;
  final bool light;
  final bool reduceTransparency;
  final double lift;

  /// 是否改用真实背景采样：只有拖动时用，按下时保持轨道底色换算出来的面层，
  /// 不为一枚滑块多开一次离屏采样。
  final bool sampled;

  @override
  Widget build(BuildContext context) {
    final radius = theme.radius.control;
    if (reduceTransparency) {
      return DecoratedBox(
        decoration: _ZhixinSegmentedState._restingSelection(
          theme,
          selected: true,
          light: light,
        ),
      );
    }

    final strength = lerpDouble(0.85, 1.2, lift)!;
    final chrome = ZhixinGlassChromePainter(
      borderRadius: radius,
      textDirection: Directionality.of(context),
      light: light,
      reduceTransparency: false,
      solidBorderColor: theme.colors.outlineVariant,
      strength: strength,
      pixelRatio: MediaQuery.devicePixelRatioOf(context),
    );

    // 静息与按下时下面只有轨道底色，面层颜色可以直接算出来，不必为一枚滑块再采样
    // 一次背景；拖动时才换成真实背景采样，滑块滑过别的标签时才会透出它们。
    final face = sampled
        ? ZhixinGlass.backdropFilter(
            context,
            filter: ZhixinGlass.filterFor(light: light, shortSide: 36),
            child: const SizedBox.expand(),
          )
        : DecoratedBox(
            decoration: ShapeDecoration(
              shape: RoundedSuperellipseBorder(borderRadius: radius),
              color: ZhixinGlass.faceOn(
                theme.colors.surfaceContainerHigh,
                light: light,
              ),
            ),
            child: const SizedBox.expand(),
          );

    return DecoratedBox(
      decoration: ShapeDecoration(
        shape: RoundedSuperellipseBorder(borderRadius: radius),
        shadows: [
          BoxShadow(
            color: const Color(0xFF000000).withValues(
              alpha: light
                  ? lerpDouble(0.07, 0.14, lift)!
                  : lerpDouble(0.26, 0.40, lift)!,
            ),
            blurRadius: lerpDouble(6, 16, lift)!,
            offset: Offset(0, lerpDouble(2, 6, lift)!),
          ),
        ],
      ),
      // 切面叠在面层之上、不参与裁剪：高光跨在轮廓线上，轮廓压在轮廓之外。
      child: Stack(
        children: [
          ClipRSuperellipse(borderRadius: radius, child: face),
          Positioned.fill(
            child: IgnorePointer(child: CustomPaint(painter: chrome)),
          ),
        ],
      ),
    );
  }
}

/// 分段里的一项。
class ZhixinSegment<T> {
  const ZhixinSegment({
    required this.value,
    required this.label,
    this.icon,
    this.semanticsLabel,
  });

  final T value;

  /// 显示在整条里的短标签；空间不够时截断。
  final String label;
  final IconData? icon;

  /// 读屏用的完整说法；为空时读 [label]。标签为了等分排布可以写短，读屏仍
  /// 读出完整名称。
  final String? semanticsLabel;
}
