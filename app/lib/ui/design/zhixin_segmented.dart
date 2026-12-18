import 'dart:math' as math;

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
/// 按住选中的那一项时滑块与底栏一样浮起，按到的那一项收缩几个百分点，松开或
/// 切换之后回位，当前项再按没有动作；按别的项只收缩被按的那一项，不抬起滑块。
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
    final light = context.isLight;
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
                  return Listener(
                    behavior: HitTestBehavior.translucent,
                    // 按住选中的那一项才抬起滑块，与底部四栏同一套物理：不必等
                    // 横向拖动识别，按下去滑块先浮起，松手落回原大小；按别的项
                    // 不把滑块放大。
                    onPointerDown: (event) =>
                        _slider.pressAt(event.localPosition, trackWidth),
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
                          // 平底画在文字下面，透镜画在文字上面：按住与拖动时
                          // 透过透镜看得见下面的页签。
                          Positioned.fill(
                            child: IgnorePointer(
                              child: ZhixinSlotCapsule(
                                slider: _slider,
                                trackWidth: trackWidth,
                                count: count,
                                grow: ZhixinGlassLens.segmentGrow,
                                child: _SegmentedPlatter(
                                  theme: theme,
                                  light: light,
                                  reduceTransparency: reduceTransparency,
                                  lift: _slider.lift,
                                ),
                              ),
                            ),
                          ),
                          row,
                          // 透镜里的放大层：采样的背景里有页签文字，没有透镜
                          // 自己的色纱与切面，所以排在透镜前面。
                          if (!reduceTransparency)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: ZhixinLensMagnifier(
                                  slider: _slider,
                                  trackWidth: trackWidth,
                                  count: count,
                                  grow: ZhixinGlassLens.segmentGrow,
                                  magnification:
                                      ZhixinGlassLens.segmentMagnification,
                                  borderRadius: theme.radius.control,
                                ),
                              ),
                            ),
                          if (!reduceTransparency)
                            Positioned.fill(
                              child: IgnorePointer(
                                child: RepaintBoundary(
                                  child: ZhixinSlotCapsule(
                                    slider: _slider,
                                    trackWidth: trackWidth,
                                    count: count,
                                    grow: ZhixinGlassLens.segmentGrow,
                                    child: CustomPaint(
                                      key: const ValueKey('segmented-lens'),
                                      painter: ZhixinLensPainter(
                                        lift: _slider.lift,
                                        light: light,
                                        borderRadius: theme.radius.control,
                                        textDirection: Directionality.of(
                                          context,
                                        ),
                                        pixelRatio:
                                            MediaQuery.devicePixelRatioOf(
                                              context,
                                            ),
                                        solidBorderColor:
                                            theme.colors.outlineVariant,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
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

  // 分段条放不下、退回滚动排布或减少透明度时，选中项直接画成平底：与等宽排布
  // 静息态的平底同一种颜色，不带投影；减少透明度时换成一圈实色描边。
  static ShapeDecoration _restingSelection(
    ZhixinTheme theme, {
    required bool selected,
    required bool light,
    bool reduceTransparency = false,
  }) => ShapeDecoration(
    color: selected
        ? ZhixinGlassLens.platterOnTrack(theme)
        : Colors.transparent,
    shape: RoundedSuperellipseBorder(
      borderRadius: theme.radius.control,
      side: !selected
          ? BorderSide.none
          : reduceTransparency
          ? BorderSide(color: theme.colors.outlineVariant, width: 0.75)
          : light
          ? BorderSide(
              color: const Color(0xFF000000).withValues(alpha: 0.06),
              width: 0.5,
            )
          : BorderSide.none,
    ),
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
          reduceTransparency: context.reduceTransparency,
        ),
        child: content,
      );
    }

    final child = forui.FTappable.static(
      selected: isSelected,
      semanticsInMutuallyExclusiveGroup: true,
      behavior: HitTestBehavior.opaque,
      focusedOutlineStyle: forui.FFocusedOutlineStyle(
        color: theme.colors.onSurface,
        borderRadius: theme.radius.control,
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
      child: PressFeedback.scale(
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

/// 分段控件选中项的平底：静息时一块不带投影与切面的纯色，按住与拖动时淡出，
/// 由文字上面那层透镜接手（[ZhixinLensPainter]）。
///
/// 浅色下平底是纯白、轨道是浅灰，两者只差一档，另描一圈很淡的发丝边；深色下
/// 两者差得开，不描边。减少透明度时退回带描边与轻投影的实色块。
class _SegmentedPlatter extends StatelessWidget {
  const _SegmentedPlatter({
    required this.theme,
    required this.light,
    required this.reduceTransparency,
    required this.lift,
  });

  final ZhixinTheme theme;
  final bool light;
  final bool reduceTransparency;
  final Animation<double> lift;

  @override
  Widget build(BuildContext context) {
    if (reduceTransparency) {
      return DecoratedBox(
        key: const ValueKey('segmented-platter'),
        decoration: _ZhixinSegmentedState._restingSelection(
          theme,
          selected: true,
          light: light,
          reduceTransparency: true,
        ),
      );
    }
    return CustomPaint(
      key: const ValueKey('segmented-platter'),
      painter: ZhixinLensPlatterPainter(
        lift: lift,
        color: ZhixinGlassLens.platterOnTrack(theme),
        borderRadius: theme.radius.control,
        textDirection: Directionality.of(context),
        edgeColor: light
            ? const Color(0xFF000000).withValues(alpha: 0.06)
            : null,
      ),
    );
  }
}

/// 分段里的一项。
class ZhixinSegment<T> {
  const ZhixinSegment({required this.value, required this.label, this.icon});

  final T value;

  /// 显示在整条里的短标签；空间不够时截断。读屏也读这一句。
  final String label;
  final IconData? icon;
}
