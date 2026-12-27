import 'dart:math' as math;

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

/// 一组互斥的视图切换，例如记录里的“学习记录 / 材料”与安排里的四个页签。
///
/// 等宽时选中滑块支持拖动。点按时滑块快速到位再缩回，横向拖动时
/// 滑块跟随手指移动，越过边缘时有阻力。文字与图标颜色随滑块距离连续变化。
/// 窄屏或放大文字时退回
/// 按内容宽度横向滚动排布。整条与按钮、输入框同高 [ZhixinSpace.controlHeight]；
/// 按住选中的那一项时滑块浮起，按到的那一项收缩几个百分点，松开或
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
  (int, double, TextScaler)? _scrollLayout;
  (double, TextScaler, bool, TextDirection, Locale?, TextStyle)? _labelsFitKey;
  List<(String, IconData?)>? _labelsFitSegments;
  bool? _labelsFitCache;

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
        // 窄屏或放大文字时按内容宽度横向滚动，每一项仍留够可点宽度。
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
        final layout = fits
            ? null
            : (index, constraints.maxWidth, MediaQuery.textScalerOf(context));
        final reveal = layout != _scrollLayout;
        _scrollLayout = layout;

        final children = [
          for (final (i, segment) in widget.segments.indexed)
            _segment(
              context,
              theme,
              segment,
              index: i,
              expand: fits,
              continuous: continuous,
              reveal: reveal && i == index,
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
                      child: RepaintBoundary(
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            // 平底画在文字下面，透镜画在文字上面：按住与拖动时
                            // 透过透镜看得见下面的页签。
                            Positioned.fill(
                              top: ZhixinSegmented._trackPadding,
                              bottom: ZhixinSegmented._trackPadding,
                              child: IgnorePointer(
                                child: ZhixinSlotCapsule(
                                  slider: _slider,
                                  trackWidth: trackWidth,
                                  count: count,
                                  grow: ZhixinGlassLens.segmentGrow,
                                  child: _SegmentedPlatter(
                                    theme: theme,
                                    reduceTransparency: reduceTransparency,
                                    lift: _slider.lift,
                                  ),
                                ),
                              ),
                            ),
                            row,
                            if (!reduceTransparency)
                              Positioned.fill(
                                top: ZhixinSegmented._trackPadding,
                                bottom: ZhixinSegmented._trackPadding,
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
                                          light: light,
                                          lift: _slider.lift,
                                          borderRadius: kCapsuleRadius,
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
                    ),
                  );
                },
              )
            : row;

        // 上下间隙在各项的可点区域内，滑块与透镜单独留出相同的间隙。
        final Widget track = Container(
          padding: const EdgeInsets.symmetric(
            horizontal: ZhixinSegmented._trackPadding,
          ),
          decoration: ShapeDecoration(
            color: theme.colors.surfaceContainerHigh,
            shape: RoundedSuperellipseBorder(borderRadius: kCapsuleRadius),
          ),
          child: trackContent,
        );
        return Semantics(
          container: true,
          child: fits
              ? track
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: track,
                ),
        );
      },
    );
  }

  bool _sameSegmentShapes(
    List<(String, IconData?)>? cached,
    List<ZhixinSegment<T>> current,
  ) {
    if (cached == null || cached.length != current.length) return false;
    for (var i = 0; i < current.length; i++) {
      if (cached[i].$1 != current[i].label || cached[i].$2 != current[i].icon) {
        return false;
      }
    }
    return true;
  }

  bool _labelsFit(BuildContext context, TextStyle style, double width) {
    final textDirection = Directionality.of(context);
    final textScaler = MediaQuery.textScalerOf(context);
    final boldText = MediaQuery.boldTextOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    final key = (width, textScaler, boldText, textDirection, locale, resolved);
    if (_labelsFitCache != null &&
        _labelsFitKey == key &&
        _sameSegmentShapes(_labelsFitSegments, widget.segments)) {
      return _labelsFitCache!;
    }
    final painter = TextPainter(
      textDirection: textDirection,
      textScaler: textScaler,
      locale: locale,
      maxLines: 1,
    );
    final labelStyle = boldText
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
    _labelsFitKey = key;
    _labelsFitSegments = [
      for (final segment in widget.segments) (segment.label, segment.icon),
    ];
    _labelsFitCache = fits;
    return fits;
  }

  // 分段条放不下、退回滚动排布或减少透明度时，选中项直接画成平底：与等宽排布
  // 静息态的平底同一种颜色，不带投影；减少透明度时换成一圈实色描边。
  static ShapeDecoration _restingSelection(
    ZhixinTheme theme, {
    required bool selected,
    bool reduceTransparency = false,
  }) => ShapeDecoration(
    color: selected
        ? ZhixinGlassLens.platterOnTrack(theme)
        : Colors.transparent,
    shape: RoundedSuperellipseBorder(
      borderRadius: kCapsuleRadius,
      side: selected && reduceTransparency
          ? BorderSide(color: theme.colors.outlineVariant, width: 0.75)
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
    required bool reveal,
  }) {
    final isSelected = segment.value == widget.selected;
    final activeColor = theme.colors.primary;
    final inactiveColor = theme.colors.onSurfaceVariant;
    final targetColor = isSelected ? activeColor : inactiveColor;
    final containerDuration = context.motionOf(theme.motion.standard);
    final colorDuration = context.motionOf(
      expand ? theme.motion.emphasized : theme.motion.standard,
    );
    final reduceTransparency = context.reduceTransparency;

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
      final hitHeight = expand
          ? ZhixinSpace.controlHeight
          : ZhixinSpace.buttonHeight;
      const margin = EdgeInsets.symmetric(
        vertical: ZhixinSegmented._trackPadding,
      );
      final constraints = BoxConstraints(
        minWidth: ZhixinSegmented._slotMinWidth,
        minHeight: hitHeight - margin.vertical,
      );
      final padding = EdgeInsets.symmetric(
        horizontal: 10,
        vertical: theme.space.sm,
      );
      // 等分整行时选中底色由连续滑块画，不必再套一层 AnimatedContainer。
      if (expand) {
        return Container(
          margin: margin,
          constraints: constraints,
          padding: padding,
          child: content,
        );
      }
      final decoration = _restingSelection(
        theme,
        selected: isSelected,
        reduceTransparency: reduceTransparency,
      );
      if (containerDuration == Duration.zero) {
        return Container(
          margin: margin,
          constraints: constraints,
          padding: padding,
          decoration: decoration,
          child: content,
        );
      }
      return AnimatedContainer(
        duration: containerDuration,
        curve: theme.motion.move,
        margin: margin,
        constraints: constraints,
        padding: padding,
        decoration: decoration,
        child: content,
      );
    }

    final child = forui.FTappable.static(
      selected: isSelected,
      semanticsInMutuallyExclusiveGroup: true,
      behavior: HitTestBehavior.opaque,
      focusedOutlineStyle: forui.FFocusedOutlineStyle(
        color: theme.colors.onSurface,
        borderRadius: kCapsuleRadius,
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
            ? _ContinuousSegmentSlot(
                listenable: _slider.listenable,
                position: _slider.position,
                lift: _slider.lift,
                index: index,
                activeColor: activeColor,
                inactiveColor: inactiveColor,
                contentBuilder: buildContent,
              )
            : colorDuration == Duration.zero
            ? buildContent(targetColor)
            : TweenAnimationBuilder<Color?>(
                tween: ColorTween(end: targetColor),
                duration: colorDuration,
                curve: expand ? theme.motion.springSnappy : theme.motion.move,
                builder: (context, color, _) =>
                    buildContent(color ?? targetColor),
              ),
      ),
    );
    if (expand) return Expanded(child: child);
    return Builder(
      builder: (context) {
        // 仅选中项或布局变化时定位，保留手动滚动位置，也不滚动外层页面。
        if (reveal) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!context.mounted) return;
            final target = context.findRenderObject();
            if (target == null || !target.attached) return;
            Scrollable.of(context).position
                .ensureVisible(target, alignment: 0.5);
          });
        }
        return child;
      },
    );
  }
}

/// 连续滑动模式下的单个分段项：仅在自身的缩放或前景色变化时重建，并缓存
/// 相同前景色下的内容子树。
class _ContinuousSegmentSlot extends StatefulWidget {
  const _ContinuousSegmentSlot({
    required this.listenable,
    required this.position,
    required this.lift,
    required this.index,
    required this.activeColor,
    required this.inactiveColor,
    required this.contentBuilder,
  });

  final Listenable listenable;
  final Animation<double> position;
  final Animation<double> lift;
  final int index;
  final Color activeColor;
  final Color inactiveColor;
  final Widget Function(Color fg) contentBuilder;

  @override
  State<_ContinuousSegmentSlot> createState() => _ContinuousSegmentSlotState();
}

class _ContinuousSegmentSlotState extends State<_ContinuousSegmentSlot> {
  late double _scale;
  late Color _fg;
  Widget? _cachedContent;

  ({double scale, Color fg}) _computeVisuals() {
    final distance = (widget.position.value - widget.index).abs().clamp(
      0.0,
      1.0,
    );
    final focus = 1.0 - Curves.easeOut.transform(distance);
    // 放大围绕这一项的自身中心，文字位置不随透镜移动。
    final scale =
        1 +
        (ZhixinGlassLens.segmentMagnification - 1) * widget.lift.value * focus;
    final fg =
        Color.lerp(widget.inactiveColor, widget.activeColor, focus) ??
        widget.inactiveColor;
    return (scale: scale, fg: fg);
  }

  void _onSliderChanged() {
    final next = _computeVisuals();
    if (next.scale == _scale && next.fg == _fg) return;
    if (next.fg != _fg) _cachedContent = null;
    setState(() {
      _scale = next.scale;
      _fg = next.fg;
    });
  }

  @override
  void initState() {
    super.initState();
    final initial = _computeVisuals();
    _scale = initial.scale;
    _fg = initial.fg;
    widget.listenable.addListener(_onSliderChanged);
  }

  @override
  void didUpdateWidget(covariant _ContinuousSegmentSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_onSliderChanged);
      widget.listenable.addListener(_onSliderChanged);
    }
    final next = _computeVisuals();
    _scale = next.scale;
    _fg = next.fg;
    _cachedContent = null;
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_onSliderChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final content = _cachedContent ??= widget.contentBuilder(_fg);
    return Transform.scale(scale: _scale, child: content);
  }
}

/// 分段控件选中项的平底：静息时一块不带投影与切面的纯色，按住与拖动时淡出，
/// 由文字上面那层透镜接手（[ZhixinLensPainter]）。
///
/// 静止时与底栏共用纯色胶囊，减少透明度时保留实色描边。
class _SegmentedPlatter extends StatelessWidget {
  const _SegmentedPlatter({
    required this.theme,
    required this.reduceTransparency,
    required this.lift,
  });

  final ZhixinTheme theme;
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
          reduceTransparency: true,
        ),
      );
    }
    return CustomPaint(
      key: const ValueKey('segmented-platter'),
      painter: ZhixinLensPlatterPainter(
        lift: lift,
        color: ZhixinGlassLens.platterOnTrack(theme),
        borderRadius: kCapsuleRadius,
        textDirection: Directionality.of(context),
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
