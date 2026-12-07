import 'dart:ui' show lerpDouble;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';
import 'zhixin_toast.dart';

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

  /// 按当前文本缩放计算底栏所需预留高度：常规字号维持 [clearance]，超大字号下
  /// 顺延文字增高部分，防止列表末行被放大后的底栏遮挡。
  static double clearanceFor(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context).scale(11.0) * 1.45;
    final extra = (scaled - 16.0).clamp(0.0, double.infinity);
    return clearance + extra;
  }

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

  final int index;
  final List<ZhixinBottomBarItem> items;
  final ValueChanged<int> onChange;

  @override
  State<ZhixinBottomBar> createState() => _ZhixinBottomBarState();
}

class _ZhixinBottomBarState extends State<ZhixinBottomBar>
    with TickerProviderStateMixin {
  late final ZhixinSlotSliderController _slider = ZhixinSlotSliderController(
    vsync: this,
    initialIndex: widget.index,
    countProvider: () => widget.items.length,
    indexProvider: () => widget.index,
    contextProvider: () => context,
    onChange: (next) => widget.onChange(next),
  );

  @override
  void didUpdateWidget(covariant ZhixinBottomBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _slider.syncIndex(widget.index, oldWidget.index);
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
    final padding = MediaQuery.paddingOf(context);
    final bottomSafeInset = padding.bottom;
    final bottomGap = bottomSafeInset > 0
        ? bottomSafeInset + ZhixinBottomBar._bottomMarginWithInset
        : ZhixinBottomBar._bottomMarginNoInset;

    final track = Padding(
      padding: const EdgeInsets.all(ZhixinBottomBar._innerPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackWidth = constraints.maxWidth;
          return GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (d) =>
                _slider.handleDragStart(d, trackWidth),
            onHorizontalDragUpdate: (d) =>
                _slider.handleDragUpdate(d, trackWidth),
            onHorizontalDragEnd: (d) => _slider.handleDragEnd(d, trackWidth),
            onHorizontalDragCancel: _slider.handleDragCancel,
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

    return ZhixinToastClearance(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          padding.left + ZhixinBottomBar._horizontalMargin,
          0,
          padding.right + ZhixinBottomBar._horizontalMargin,
          bottomGap,
        ),
        child: Center(
          heightFactor: 1.0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: ZhixinBottomBar._maxWidth,
              minHeight: ZhixinBottomBar._barMinHeight,
            ),
            child: RepaintBoundary(child: ZhixinLiquidGlass(child: track)),
          ),
        ),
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
    final anim = Listenable.merge([_slider.position, _slider.lift]);

    return Stack(
      alignment: Alignment.center,
      children: [
        // 可拖动滑动的液态玻璃选中胶囊。
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedBuilder(
              animation: anim,
              builder: (context, _) {
                final pos = _slider.position.value;
                final lift = Curves.easeOutCubic.transform(_slider.lift.value);
                final logicalX = pos * slotWidth;
                final dx = isRtl
                    ? (trackWidth - slotWidth - logicalX)
                    : logicalX;
                final stretchAmt = _slider.stretch.abs() * 0.05 * lift;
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
                  position: _slider.position,
                  activeColor: theme.colors.primary,
                  inactiveColor: theme.colors.onSurfaceVariant,
                  onTap: () => _slider.handleTap(i),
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
    final shape = RoundedSuperellipseBorder(borderRadius: radius);
    if (reduceTransparency) {
      return DecoratedBox(
        decoration: ShapeDecoration(
          color: light
              ? theme.colors.primarySoft
              : theme.colors.surfaceSelected,
          shape: RoundedSuperellipseBorder(
            borderRadius: radius,
            side: BorderSide(
              color: light
                  ? theme.colors.primary.withValues(alpha: 0.24)
                  : theme.colors.outlineVariant,
              width: 0.75,
            ),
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
      decoration: ShapeDecoration(
        shape: shape,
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
        shadows: [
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
          borderRadius: radius,
          textDirection: Directionality.of(context),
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
  bool _focused = false;
  bool _focusHighlight = false;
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
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        includeFocusSemantics: false,
        mouseCursor: SystemMouseCursors.click,
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
        },
        onFocusChange: (focused) {
          if (_focused != focused) setState(() => _focused = focused);
        },
        onShowFocusHighlight: (show) {
          if (_focusHighlight != show) setState(() => _focusHighlight = show);
        },
        child: forui.FFocusedOutline(
          focused: _focusHighlight,
          style: forui.FFocusedOutlineStyle(
            color: theme.colors.onSurface,
            borderRadius: BorderRadius.circular(999),
            width: 2,
            spacing: -2,
          ),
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
                      FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          widget.item.label,
                          maxLines: 1,
                          softWrap: false,
                          style: baseLabelStyle.copyWith(color: color),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 内部液态选中胶囊的高光描边，拖动浮起时高光增强。
class _LiquidPillRimPainter extends CustomPainter {
  const _LiquidPillRimPainter({
    required this.borderRadius,
    required this.textDirection,
    required this.light,
    required this.primary,
    required this.lift,
  });

  final BorderRadius borderRadius;
  final TextDirection textDirection;
  final bool light;
  final Color primary;
  final double lift;

  @override
  void paint(Canvas canvas, Size size) {
    const strokeWidth = 0.85;
    final rect = (Offset.zero & size).deflate(strokeWidth / 2);
    final rse = borderRadius.resolve(textDirection).toRSuperellipse(rect);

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
    canvas.drawRSuperellipse(rse, paint);
  }

  @override
  bool shouldRepaint(covariant _LiquidPillRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.light != light ||
      oldDelegate.primary != primary ||
      oldDelegate.lift != lift;
}
