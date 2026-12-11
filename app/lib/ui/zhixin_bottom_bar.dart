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
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;
    // 避让按 viewPadding 算：padding 等于 viewPadding 减 viewInsets，键盘弹起时
    // 归零，用它会让底栏跟着键盘动画往下沉一截、收起时再升回来；viewPadding 是
    // 系统的稳定安全区，键盘起落的过程里不变，底栏因此停在原处，只被键盘盖住。
    final safe = MediaQuery.viewPaddingOf(context);
    final bottomGap = safe.bottom > 0
        ? safe.bottom + ZhixinBottomBar._bottomMarginWithInset
        : ZhixinBottomBar._bottomMarginNoInset;

    final track = Padding(
      padding: const EdgeInsets.all(ZhixinBottomBar._innerPadding),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final trackWidth = constraints.maxWidth;
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _slider.press(true),
            onPointerUp: (_) => _slider.press(false),
            onPointerCancel: (_) => _slider.press(false),
            child: GestureDetector(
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
            ),
          );
        },
      ),
    );

    return ZhixinToastClearance(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          safe.left + ZhixinBottomBar._horizontalMargin,
          0,
          safe.right + ZhixinBottomBar._horizontalMargin,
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
            child: Align(
              alignment: Alignment.centerLeft,
              // 胶囊的外观只建一次：面层深浅、外投影与切面强度随抬起高度变化，
              // 由画笔的 repaint 通道逐帧重画。这里每帧只换位移与拉伸的两个
              // 变换，子树本身不重建。
              child: AnimatedBuilder(
                animation: anim,
                child: SizedBox(
                  width: slotWidth,
                  height: double.infinity,
                  child: _LiquidPill(
                    theme: theme,
                    light: light,
                    reduceTransparency: reduceTransparency,
                    lift: _slider.lift,
                  ),
                ),
                builder: (context, child) {
                  final pos = _slider.position.value;
                  final lift = _liftCurve.transform(_slider.lift.value);
                  final logicalX = pos * slotWidth;
                  final dx = isRtl
                      ? (trackWidth - slotWidth - logicalX)
                      : logicalX;
                  final stretchAmt = _slider.stretch.abs() * 0.05 * lift;
                  final scaleX = 1.0 + 0.04 * lift + stretchAmt;
                  final scaleY = 1.0 + 0.06 * lift - stretchAmt * 0.45;
                  return Transform.translate(
                    offset: Offset(dx, 0),
                    child: Transform.scale(
                      scaleX: scaleX,
                      scaleY: scaleY,
                      child: child,
                    ),
                  );
                },
              ),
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

List<BoxShadow> _pillShadows({required bool light, required double lift}) {
  final rest = ZhixinGlass.outerShadows(
    light: light,
    reduceTransparency: false,
    subtle: true,
  );
  final lifted = ZhixinGlass.outerShadows(
    light: light,
    reduceTransparency: false,
  );
  return [
    for (var i = 0; i < rest.length; i++)
      BoxShadow.lerp(rest[i], lifted[i], lift) ?? rest[i],
  ];
}

/// 抬起进度的插值曲线：按下与松手的浮起、落下都用这一条。
const Curve _liftCurve = Curves.easeOutCubic;

/// 选中的液态玻璃滑动胶囊。
///
/// 外观随抬起高度连续变化：面层深浅、外投影与切面强度都按 [lift] 插值。三项都由
/// 画笔直接绘制并监听 [lift] 重画，组件本身在切栏与拖动期间不重建，避免每帧重排
/// 一遍装饰与两级模糊阴影。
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
  final Animation<double> lift;

  @override
  Widget build(BuildContext context) {
    final radius = theme.radius.pill;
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

    final direction = Directionality.of(context);
    return CustomPaint(
      // 面层：外投影与主题色底色，与其余悬浮控制层共用同一套外投影令牌——静息取
      // 轻量那一组，浮起时插值到常规那一组。
      painter: _PillFacePainter(
        lift: lift,
        theme: theme,
        light: light,
        radius: radius,
        textDirection: direction,
      ),
      // 切面叠在面层之上、不参与裁剪：高光跨在轮廓线上，轮廓压在轮廓之外。胶囊的
      // 面层是按底栏面层算出来的颜色，这里不再采一次背景。
      foregroundPainter: _PillChromePainter(
        lift: lift,
        theme: theme,
        light: light,
        radius: radius,
        textDirection: direction,
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
      ),
    );
  }
}

/// 胶囊的面层与外投影，按抬起高度插值。
class _PillFacePainter extends CustomPainter {
  _PillFacePainter({
    required this.lift,
    required this.theme,
    required this.light,
    required this.radius,
    required this.textDirection,
  }) : super(repaint: lift);

  final Animation<double> lift;
  final ZhixinTheme theme;
  final bool light;
  final BorderRadius radius;
  final TextDirection textDirection;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;
    final silhouette = radius.resolve(textDirection).toRSuperellipse(rect);
    final progress = _liftCurve.transform(lift.value.clamp(0.0, 1.0));

    final shadows = _pillShadows(light: light, lift: progress);
    for (final shadow in shadows) {
      canvas.drawRSuperellipse(
        silhouette.shift(shadow.offset),
        shadow.toPaint(),
      );
    }

    // 胶囊叠在底栏这块玻璃上，面层按底栏背后的页面底色只换算一次，再补一层主题色；
    // 浮起时颜色加深。
    final face = ZhixinGlass.faceOn(theme.colors.surface, light: light);
    final tintAlpha = light
        ? lerpDouble(0.10, 0.16, progress)!
        : lerpDouble(0.16, 0.26, progress)!;
    canvas.drawRSuperellipse(
      silhouette,
      Paint()
        ..color = Color.alphaBlend(
          theme.colors.primary.withValues(alpha: tintAlpha),
          face,
        ),
    );
  }

  @override
  bool shouldRepaint(covariant _PillFacePainter oldDelegate) =>
      oldDelegate.lift != lift ||
      oldDelegate.theme != theme ||
      oldDelegate.light != light ||
      oldDelegate.radius != radius ||
      oldDelegate.textDirection != textDirection;
}

/// 胶囊的切面：浮起时高光增强，按抬起高度插值。
///
/// 强度按百分位取整，同一档复用同一个画笔：抬起过程里不会逐帧新建切面画笔，接上
/// 着色器缓存之后也不会逐帧新建着色器实例，1% 的档差看不出来。
class _PillChromePainter extends CustomPainter {
  _PillChromePainter({
    required this.lift,
    required this.theme,
    required this.light,
    required this.radius,
    required this.textDirection,
    required this.pixelRatio,
  }) : super(repaint: lift);

  final Animation<double> lift;
  final ZhixinTheme theme;
  final bool light;
  final BorderRadius radius;
  final TextDirection textDirection;
  final double pixelRatio;

  ZhixinGlassChromePainter? _delegate;
  int _step = -1;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final progress = _liftCurve.transform(lift.value.clamp(0.0, 1.0));
    final step = (lerpDouble(0.9, 1.15, progress)! * 100).round();
    if (step != _step) {
      _step = step;
      _delegate = ZhixinGlassChromePainter(
        borderRadius: radius,
        textDirection: textDirection,
        light: light,
        reduceTransparency: false,
        solidBorderColor: theme.colors.outlineVariant,
        strength: step / 100,
        pixelRatio: pixelRatio,
      );
    }
    _delegate!.paint(canvas, size);
  }

  @override
  bool shouldRepaint(covariant _PillChromePainter oldDelegate) =>
      oldDelegate.lift != lift ||
      oldDelegate.theme != theme ||
      oldDelegate.light != light ||
      oldDelegate.radius != radius ||
      oldDelegate.textDirection != textDirection ||
      oldDelegate.pixelRatio != pixelRatio;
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
  late final Animation<double> _scale = Tween<double>(
    begin: 0.92,
    end: 1.0,
  ).animate(CurvedAnimation(parent: _pulse, curve: const ZhixinMotion().flex));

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
            borderRadius: theme.radius.pill,
            width: 2,
            spacing: -2,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            // 按当前栏没有动作，不再给按下的样子；按别的栏时铺一层很浅的底色，
            // 图标位置与大小都不动（滑动接手指时位置要稳），选中胶囊的浮起仍由
            // 整条底栏负责。
            child: PressFeedback.tint(
              enabled: !widget.selected,
              color: theme.colors.pressed,
              borderRadius: theme.radius.pill,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
                // 每帧只重建图标与文字这两个叶子：颜色要跟着胶囊连续插值，而这两个
                // 组件本身就是取色的地方。列、固定高度、等比缩小与按下的微弹都放在
                // 它们外面，随切栏动画逐帧重建的只有下面这两个组件。
                child: AnimatedBuilder(
                  animation: Listenable.merge([widget.position, _scale]),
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
                          child: Transform.scale(
                            scale: _scale.value,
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
      ),
    );
  }
}
