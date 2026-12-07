import 'dart:math' as math;
import 'dart:ui' show ColorFilter, ImageFilter, lerpDouble;

import 'package:flutter/physics.dart' show SpringSimulation;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';

/// 悬浮液态玻璃底栏的一项。
class ZhixinBottomBarItem {
  const ZhixinBottomBarItem({required this.icon, required this.label});

  final IconData icon;
  final String label;
}

/// iOS 26 风格的悬浮液态玻璃底栏。
///
/// 胶囊悬浮在底部安全区上方，通过 [BackdropFilter.grouped] 采样背后滚动的内容，
/// 叠加多层半透明高光底色、纯净外投影与切面渐变高光描边；选中态以一块可拖动
/// 的液态玻璃胶囊指示，点按时按物理弹簧落位，手指在底栏上横向滑动时胶囊实时
/// 浮起并连续跟手移动，拖过边界带橡皮筋阻尼，松手按位置与速度惯性落位。
///
/// 系统开启“减少动态效果”或“高对比度”时自动退回不透明实色表面与清晰描边，
/// 动画时长归零。
class ZhixinBottomBar extends StatefulWidget {
  const ZhixinBottomBar({
    super.key,
    required this.index,
    required this.items,
    required this.onChange,
  }) : assert(items.length > 0);

  /// 悬浮底栏在内容区底部预留的视觉高度（不含系统底部安全区），注入下层
  /// [MediaQuery.padding.bottom] 后，列表末项可完整滚出胶囊上方，同时滚动时
  /// 内容会从半透明胶囊背后穿过。
  static const double clearance = 80.0;

  /// 胶囊净高下限；大字号下按内容自然增高，避免窄屏放大字体时溢出。
  static const double _barMinHeight = 62.0;

  /// 大屏与横屏下的最大宽度，避免胶囊被拉成过长的横条。
  static const double _maxWidth = 420.0;

  /// 胶囊左右离屏边的呼吸边距。
  static const double _horizontalMargin = 20.0;

  /// 无底部安全区时的悬空距离。
  static const double _bottomMarginNoInset = 12.0;

  /// 有系统底部安全区（手势条）时在安全区之上的悬空距离。
  static const double _bottomMarginWithInset = 6.0;

  /// 胶囊外框与内部可滑动玻璃块之间的内边距。
  static const double _innerPadding = 4.0;

  /// 图标尺寸。
  static const double _iconSize = 22.0;

  /// 背景毛玻璃高斯模糊半径。
  static const double _blurSigma = 24.0;

  /// 轻微提升穿透玻璃的背景饱和度（1.16x），还原液态玻璃的光学通透感。
  static const List<double> _glassSaturationMatrix = <double>[
    1.1259,
    -0.1144,
    -0.0115,
    0,
    0,
    -0.0341,
    1.0456,
    -0.0115,
    0,
    0,
    -0.0341,
    -0.1144,
    1.1485,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];

  static final ImageFilter _glassFilter = ImageFilter.compose(
    outer: const ColorFilter.matrix(_glassSaturationMatrix),
    inner: ImageFilter.blur(
      sigmaX: _blurSigma,
      sigmaY: _blurSigma,
      tileMode: TileMode.clamp,
    ),
  );

  final int index;
  final List<ZhixinBottomBarItem> items;
  final ValueChanged<int> onChange;

  @override
  State<ZhixinBottomBar> createState() => _ZhixinBottomBarState();
}

class _ZhixinBottomBarState extends State<ZhixinBottomBar>
    with TickerProviderStateMixin {
  /// 拖动出首尾边界时的最大橡皮筋偏移（按槽宽比例计）。
  static const double _overscrollLimit = 0.18;

  /// 轻甩松手切到相邻一栏的最低横向速度（逻辑像素每秒）。
  static const double _flingVelocity = 260.0;

  /// 液态胶囊中心所在的连续槽位坐标（0 .. count - 1，边缘允许橡皮筋超出）。
  late final AnimationController _position = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  );

  /// 拖动激活时的液态浮起进度（0 = 静息态，1 = 拖动浮起放大态）。
  late final AnimationController _lift = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 180),
    reverseDuration: const Duration(milliseconds: 220),
    value: 0.0,
  );

  /// 横向拖动瞬时速度驱动的轻微液态拉伸因子（-1 .. 1）。
  double _stretch = 0.0;
  bool _dragging = false;

  /// 拖动开始时的槽位坐标，用于轻甩手势判断目标栏。
  int _dragStartSlot = 0;

  /// 手指落点与当前胶囊中心的抓握偏移，保证按住当前胶囊起拖时首帧不跳变。
  double _grabOffset = 0.0;

  /// 拖动途中最近一次触发触觉反馈的槽位，避免同一槽位重复震动。
  int _lastHapticSlot = 0;

  /// 当前弹簧动画的目标槽位；用于避免松手带初速度落位时被父组件重建覆盖。
  double? _animatingTarget;

  @override
  void initState() {
    super.initState();
    _lastHapticSlot = widget.index;
  }

  @override
  void didUpdateWidget(covariant ZhixinBottomBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final maxSlot = (widget.items.length - 1).toDouble();
    if (!_dragging && widget.index != oldWidget.index) {
      final target = widget.index.toDouble();
      if (!(_position.isAnimating && _animatingTarget == target)) {
        _animateToSlot(target);
      }
    } else if (_position.value > maxSlot) {
      _position.value = maxSlot;
    }
  }

  @override
  void dispose() {
    _position.dispose();
    _lift.dispose();
    super.dispose();
  }

  void _animateToSlot(double target, {double velocitySlotsPerSecond = 0.0}) {
    _animatingTarget = target;
    final duration = context.motionOf(const ZhixinMotion().spring);
    if (duration == Duration.zero) {
      _position.value = target;
      return;
    }
    final simulation = SpringSimulation(
      const ZhixinMotion().springSnappyDescription,
      _position.value,
      target,
      velocitySlotsPerSecond.clamp(-14.0, 14.0),
    );
    _position.animateWith(simulation);
  }

  void _setLift(bool active) {
    final reduce = context.reduceMotion;
    if (reduce) {
      _lift.value = active ? 1.0 : 0.0;
      return;
    }
    if (active) {
      _lift.forward();
    } else {
      _lift.reverse();
    }
  }

  double _rawSlotForDx(double dx, double trackWidth) {
    final count = widget.items.length;
    final slotWidth = trackWidth / count;
    if (slotWidth <= 0) return widget.index.toDouble();
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final x = isRtl ? trackWidth - dx : dx;
    return x / slotWidth - 0.5;
  }

  double _applyRubberBand(double raw) {
    final maxSlot = (widget.items.length - 1).toDouble();
    if (raw < 0) {
      final excess = -raw;
      return -_overscrollLimit * (1 - math.exp(-excess / _overscrollLimit));
    }
    if (raw > maxSlot) {
      final excess = raw - maxSlot;
      return maxSlot +
          _overscrollLimit * (1 - math.exp(-excess / _overscrollLimit));
    }
    return raw;
  }

  void _handleDragStart(DragStartDetails details, double trackWidth) {
    if (widget.items.length <= 1 || trackWidth <= 0) return;
    _position.stop();
    final touchSlot = _rawSlotForDx(details.localPosition.dx, trackWidth);
    final diff = touchSlot - _position.value;
    // 手指落在当前胶囊附近时保留抓握偏移，避免首帧突跳；落在远处则直接吸附到手指。
    _grabOffset = diff.abs() <= 0.65 ? diff : 0.0;
    _dragStartSlot = widget.index;
    _lastHapticSlot = _position.value.round().clamp(0, widget.items.length - 1);
    _dragging = true;
    _stretch = 0.0;
    _setLift(true);
    if (_grabOffset == 0.0) {
      _updateDragPosition(touchSlot);
    }
  }

  void _handleDragUpdate(DragUpdateDetails details, double trackWidth) {
    if (!_dragging || trackWidth <= 0) return;
    final touchSlot = _rawSlotForDx(details.localPosition.dx, trackWidth);
    final raw = touchSlot - _grabOffset;
    // 拖动距离拉开后逐步衰减抓握偏移，手指指到哪里胶囊就居中到哪里。
    _grabOffset *= 0.82;
    final slotWidth = trackWidth / widget.items.length;
    final deltaSlots = slotWidth > 0 ? details.delta.dx / slotWidth : 0.0;
    _stretch = (_stretch * 0.65 + deltaSlots * 2.2).clamp(-1.0, 1.0);
    _updateDragPosition(raw);
  }

  void _updateDragPosition(double rawSlot) {
    final next = _applyRubberBand(rawSlot);
    _position.value = next;
    final nearest = next.round().clamp(0, widget.items.length - 1);
    if (nearest != _lastHapticSlot) {
      _lastHapticSlot = nearest;
      ZhixinHaptics.selection();
    }
  }

  void _handleDragEnd(DragEndDetails details, double trackWidth) {
    if (!_dragging) return;
    final count = widget.items.length;
    final slotWidth = trackWidth / count;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final velocityPx = isRtl
        ? -details.velocity.pixelsPerSecond.dx
        : details.velocity.pixelsPerSecond.dx;
    final velocitySlots = slotWidth > 0 ? velocityPx / slotWidth : 0.0;

    var target = _position.value.round().clamp(0, count - 1);
    if (velocityPx.abs() >= _flingVelocity && target == _dragStartSlot) {
      target = (target + (velocityPx > 0 ? 1 : -1)).clamp(0, count - 1);
    }

    _dragging = false;
    _stretch = 0.0;
    _setLift(false);
    _animateToSlot(target.toDouble(), velocitySlotsPerSecond: velocitySlots);

    if (target != widget.index) {
      widget.onChange(target);
    }
  }

  void _handleDragCancel() {
    if (!_dragging) return;
    _dragging = false;
    _stretch = 0.0;
    _setLift(false);
    _animateToSlot(widget.index.toDouble());
  }

  void _handleTap(int index) {
    if (index != widget.index) {
      _animateToSlot(index.toDouble());
    }
    widget.onChange(index);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light =
        forui.FTheme.of(context).colors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final bottomSafeInset = MediaQuery.paddingOf(context).bottom;
    final bottomGap = bottomSafeInset > 0
        ? bottomSafeInset + ZhixinBottomBar._bottomMarginWithInset
        : ZhixinBottomBar._bottomMarginNoInset;

    return Padding(
      padding: EdgeInsets.fromLTRB(
        ZhixinBottomBar._horizontalMargin,
        0,
        ZhixinBottomBar._horizontalMargin,
        bottomGap,
      ),
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: ZhixinBottomBar._maxWidth,
            minHeight: ZhixinBottomBar._barMinHeight,
          ),
          child: RepaintBoundary(
            child: CustomPaint(
              // 阴影只绘制在胶囊外圈，胶囊内部完全挖空，避免灰黑阴影透过
              // 半透明液态玻璃把底色染脏。
              painter: _CapsuleShadowPainter(
                light: light,
                reduceTransparency: reduceTransparency,
              ),
              child: _buildGlassShell(
                context,
                theme: theme,
                light: light,
                reduceTransparency: reduceTransparency,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGlassShell(
    BuildContext context, {
    required ZhixinTheme theme,
    required bool light,
    required bool reduceTransparency,
  }) {
    final radius = BorderRadius.circular(999);
    final baseDecoration = reduceTransparency
        ? BoxDecoration(color: theme.colors.card, borderRadius: radius)
        : BoxDecoration(
            borderRadius: radius,
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: light
                  ? [
                      const Color(0xFFFFFFFF).withValues(alpha: 0.74),
                      const Color(0xFFF6F7FA).withValues(alpha: 0.56),
                      const Color(0xFFFFFFFF).withValues(alpha: 0.66),
                    ]
                  : [
                      const Color(0xFF2E2E35).withValues(alpha: 0.72),
                      const Color(0xFF19191E).withValues(alpha: 0.80),
                      const Color(0xFF24242B).withValues(alpha: 0.70),
                    ],
              stops: const [0.0, 0.52, 1.0],
            ),
          );

    final track = Padding(
      padding: const EdgeInsets.all(ZhixinBottomBar._innerPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackWidth = constraints.maxWidth;
          return GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (d) => _handleDragStart(d, trackWidth),
            onHorizontalDragUpdate: (d) => _handleDragUpdate(d, trackWidth),
            onHorizontalDragEnd: (d) => _handleDragEnd(d, trackWidth),
            onHorizontalDragCancel: _handleDragCancel,
            child: _buildTrackContent(
              context,
              theme: theme,
              light: light,
              reduceTransparency: reduceTransparency,
              trackWidth: trackWidth,
            ),
          );
        },
      ),
    );

    final interior = DecoratedBox(
      decoration: baseDecoration,
      child: Stack(
        children: [
          if (!reduceTransparency)
            // 顶部柔和镜面高光带，增强液态玻璃的曲面纵深感。
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: light
                          ? [
                              const Color(0xFFFFFFFF).withValues(alpha: 0.42),
                              const Color(0xFFFFFFFF).withValues(alpha: 0.0),
                            ]
                          : [
                              const Color(0xFFFFFFFF).withValues(alpha: 0.11),
                              const Color(0xFFFFFFFF).withValues(alpha: 0.0),
                            ],
                      stops: const [0.0, 0.45],
                    ),
                  ),
                ),
              ),
            ),
          track,
          // 玻璃切面渐变描边压在最顶层，高光随深浅色分别调校。
          Positioned.fill(
            child: IgnorePointer(
              child: CustomPaint(
                painter: _LiquidGlassRimPainter(
                  light: light,
                  reduceTransparency: reduceTransparency,
                  solidBorderColor: theme.colors.outlineVariant,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return ClipRRect(
      borderRadius: radius,
      child: reduceTransparency
          ? interior
          : BackdropFilter.grouped(
              filter: ZhixinBottomBar._glassFilter,
              child: interior,
            ),
    );
  }

  Widget _buildTrackContent(
    BuildContext context, {
    required ZhixinTheme theme,
    required bool light,
    required bool reduceTransparency,
    required double trackWidth,
  }) {
    final count = widget.items.length;
    final slotWidth = trackWidth / count;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final anim = Listenable.merge([_position, _lift]);

    return Stack(
      alignment: Alignment.center,
      children: [
        // 可拖动滑动的液态玻璃选中胶囊。
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: anim,
              builder: (context, _) {
                final pos = _position.value;
                final lift = Curves.easeOutCubic.transform(_lift.value);
                final logicalX = pos * slotWidth;
                final dx = isRtl
                    ? (trackWidth - slotWidth - logicalX)
                    : logicalX;
                final stretchAmt = _stretch.abs() * 0.05 * lift;
                final scaleX = 1.0 + 0.04 * lift + stretchAmt;
                final scaleY = 1.0 + 0.06 * lift - stretchAmt * 0.45;
                return Align(
                  alignment: Alignment.centerLeft,
                  child: Transform.translate(
                    offset: Offset(dx, 0),
                    child: Transform.scale(
                      scaleX: scaleX,
                      scaleY: scaleY,
                      child: SizedBox(
                        width: slotWidth,
                        height: double.infinity,
                        child: _LiquidPill(
                          theme: theme,
                          light: light,
                          reduceTransparency: reduceTransparency,
                          lift: lift,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
        // 四栏图标与标签：颜色随液态胶囊实时靠近与离开连续过渡。
        Row(
          children: [
            for (final (i, item) in widget.items.indexed)
              Expanded(
                child: _BottomBarSlot(
                  index: i,
                  item: item,
                  selected: i == widget.index,
                  position: _position,
                  activeColor: theme.colors.primary,
                  inactiveColor: theme.colors.onSurfaceVariant,
                  onTap: () => _handleTap(i),
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// 选中的液态玻璃滑动胶囊。
class _LiquidPill extends StatelessWidget {
  const _LiquidPill({
    required this.theme,
    required this.light,
    required this.reduceTransparency,
    required this.lift,
  });

  final ZhixinTheme theme;
  final bool light;
  final bool reduceTransparency;
  final double lift;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(999);
    if (reduceTransparency) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: light
              ? theme.colors.primarySoft
              : theme.colors.surfaceSelected,
          borderRadius: radius,
          border: Border.all(
            color: light
                ? theme.colors.primary.withValues(alpha: 0.24)
                : theme.colors.outlineVariant,
            width: 0.75,
          ),
        ),
      );
    }

    final primaryTint = theme.colors.primary;
    final topAlpha = light
        ? lerpDouble(0.88, 0.96, lift)!
        : lerpDouble(0.18, 0.28, lift)!;
    final bottomAlpha = light
        ? lerpDouble(0.56, 0.68, lift)!
        : lerpDouble(0.08, 0.14, lift)!;
    final tintAlpha = light
        ? lerpDouble(0.06, 0.11, lift)!
        : lerpDouble(0.14, 0.20, lift)!;

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: light
              ? [
                  Color.alphaBlend(
                    primaryTint.withValues(alpha: tintAlpha),
                    const Color(0xFFFFFFFF).withValues(alpha: topAlpha),
                  ),
                  Color.alphaBlend(
                    primaryTint.withValues(alpha: tintAlpha * 0.8),
                    const Color(0xFFFFFFFF).withValues(alpha: bottomAlpha),
                  ),
                ]
              : [
                  Color.alphaBlend(
                    primaryTint.withValues(alpha: tintAlpha),
                    const Color(0xFFFFFFFF).withValues(alpha: topAlpha),
                  ),
                  Color.alphaBlend(
                    primaryTint.withValues(alpha: tintAlpha * 0.6),
                    const Color(0xFFFFFFFF).withValues(alpha: bottomAlpha),
                  ),
                ],
        ),
        boxShadow: [
          if (light)
            BoxShadow(
              color: const Color(0xFF000000)
                  .withValues(alpha: lerpDouble(0.06, 0.11, lift)!),
              blurRadius: lerpDouble(8, 14, lift)!,
              offset: Offset(0, lerpDouble(2, 4, lift)!),
            )
          else
            BoxShadow(
              color: const Color(0xFF000000)
                  .withValues(alpha: lerpDouble(0.24, 0.36, lift)!),
              blurRadius: lerpDouble(8, 14, lift)!,
              offset: Offset(0, lerpDouble(2, 4, lift)!),
            ),
        ],
      ),
      child: CustomPaint(
        painter: _LiquidPillRimPainter(
          light: light,
          primary: primaryTint,
          lift: lift,
        ),
      ),
    );
  }
}

/// 单个底栏槽位：支持点击、语义播报、选中瞬间弹簧微弹，以及随液态胶囊靠近
/// 时的连续色值插值。
class _BottomBarSlot extends StatefulWidget {
  const _BottomBarSlot({
    required this.index,
    required this.item,
    required this.selected,
    required this.position,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  final int index;
  final ZhixinBottomBarItem item;
  final bool selected;
  final Animation<double> position;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onTap;

  @override
  State<_BottomBarSlot> createState() => _BottomBarSlotState();
}

class _BottomBarSlotState extends State<_BottomBarSlot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    value: 1.0,
  );
  late final Animation<double> _scale = Tween<double>(begin: 0.92, end: 1.0)
      .animate(
        CurvedAnimation(
          parent: _pulse,
          curve: const ZhixinMotion().springSnappy,
        ),
      );

  @override
  void didUpdateWidget(covariant _BottomBarSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.selected && widget.selected) {
      final duration = context.motionOf(const ZhixinMotion().spring);
      if (duration == Duration.zero) {
        _pulse.value = 1.0;
      } else {
        _pulse.duration = duration;
        _pulse.forward(from: 0.0);
      }
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 固定强调字重：选中与未选中只插值颜色，避免切换瞬间字宽跳变引起重排。
    final baseLabelStyle = theme.text.labelSmall.copyWith(
      fontWeight: FontWeight.w600,
    );

    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: true,
      label: widget.item.label,
      excludeSemantics: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
            child: AnimatedBuilder(
              animation: widget.position,
              builder: (context, _) {
                final distance = (widget.position.value - widget.index)
                    .abs()
                    .clamp(0.0, 1.0);
                final focus = 1.0 - Curves.easeOut.transform(distance);
                final color =
                    Color.lerp(
                      widget.inactiveColor,
                      widget.activeColor,
                      focus,
                    ) ??
                    widget.inactiveColor;
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    SizedBox(
                      height: ZhixinBottomBar._iconSize,
                      child: ScaleTransition(
                        scale: _scale,
                        child: Icon(
                          widget.item.icon,
                          size: ZhixinBottomBar._iconSize,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      widget.item.label,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: baseLabelStyle.copyWith(color: color),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// 纯净外投影画笔：挖空胶囊内部，只在外围绘制柔和多层悬浮阴影。
class _CapsuleShadowPainter extends CustomPainter {
  const _CapsuleShadowPainter({
    required this.light,
    required this.reduceTransparency,
  });

  final bool light;
  final bool reduceTransparency;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(size.height / 2),
    );
    final clipPath = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(rect.inflate(48))
      ..addRRect(rrect);

    canvas.save();
    canvas.clipPath(clipPath);

    final shadows = light
        ? <BoxShadow>[
            BoxShadow(
              color: const Color(0xFF000000)
                  .withValues(alpha: reduceTransparency ? 0.08 : 0.07),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
            BoxShadow(
              color: const Color(0xFF000000)
                  .withValues(alpha: reduceTransparency ? 0.06 : 0.08),
              blurRadius: 28,
              offset: const Offset(0, 10),
            ),
          ]
        : <BoxShadow>[
            BoxShadow(
              color: const Color(0xFF000000).withValues(alpha: 0.44),
              blurRadius: 24,
              offset: const Offset(0, 10),
            ),
          ];

    for (final shadow in shadows) {
      final paint = shadow.toPaint();
      canvas.drawRRect(rrect.shift(shadow.offset), paint);
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CapsuleShadowPainter oldDelegate) =>
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency;
}

/// 外层液态玻璃切面描边：左上与顶部呈清亮折射高光，底部有柔和回弹反光。
class _LiquidGlassRimPainter extends CustomPainter {
  const _LiquidGlassRimPainter({
    required this.light,
    required this.reduceTransparency,
    required this.solidBorderColor,
  });

  final bool light;
  final bool reduceTransparency;
  final Color solidBorderColor;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 1.0;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(rect.height / 2),
    );

    if (reduceTransparency) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..color = solidBorderColor;
      canvas.drawRRect(rrect, paint);
      return;
    }

    final gradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: light
          ? [
              const Color(0xFFFFFFFF).withValues(alpha: 0.94),
              const Color(0xFF000000).withValues(alpha: 0.07),
              const Color(0xFFFFFFFF).withValues(alpha: 0.65),
            ]
          : [
              const Color(0xFFFFFFFF).withValues(alpha: 0.30),
              const Color(0xFFFFFFFF).withValues(alpha: 0.06),
              const Color(0xFFFFFFFF).withValues(alpha: 0.16),
            ],
      stops: const [0.0, 0.52, 1.0],
    );

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = gradient.createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) =>
      oldDelegate.light != light ||
      oldDelegate.reduceTransparency != reduceTransparency ||
      oldDelegate.solidBorderColor != solidBorderColor;
}

/// 内部液态选中胶囊的高光描边，拖动浮起时高光增强。
class _LiquidPillRimPainter extends CustomPainter {
  const _LiquidPillRimPainter({
    required this.light,
    required this.primary,
    required this.lift,
  });

  final bool light;
  final Color primary;
  final double lift;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 0.85;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final rrect = RRect.fromRectAndRadius(
      rect,
      Radius.circular(rect.height / 2),
    );

    final topHighlight = light
        ? lerpDouble(0.95, 1.0, lift)!
        : lerpDouble(0.28, 0.42, lift)!;
    final bottomHighlight = light
        ? lerpDouble(0.32, 0.48, lift)!
        : lerpDouble(0.10, 0.20, lift)!;

    final gradient = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        const Color(0xFFFFFFFF).withValues(alpha: topHighlight),
        primary.withValues(alpha: light ? 0.10 : 0.14),
        const Color(0xFFFFFFFF).withValues(alpha: bottomHighlight),
      ],
      stops: const [0.0, 0.55, 1.0],
    );

    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = gradient.createShader(rect);
    canvas.drawRRect(rrect, paint);
  }

  @override
  bool shouldRepaint(covariant _LiquidPillRimPainter oldDelegate) =>
      oldDelegate.light != light ||
      oldDelegate.primary != primary ||
      oldDelegate.lift != lift;
}
