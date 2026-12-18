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

  /// 底座上的触摸辉光：按到哪里从哪里亮起，拖动时跟着手指走。
  late final ZhixinGlassGlowController _glow = ZhixinGlassGlowController(
    vsync: this,
  );

  /// 指针在轨道里的位置换算到底座（多一圈内边距）的坐标。
  static const Offset _trackOrigin = Offset(
    ZhixinBottomBar._innerPadding,
    ZhixinBottomBar._innerPadding,
  );

  @override
  void didUpdateWidget(covariant ZhixinBottomBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    _slider.syncIndex(widget.index, oldWidget.index);
  }

  @override
  void dispose() {
    _slider.dispose();
    _glow.dispose();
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
            // 按住选中的那一栏才抬起胶囊：按别的栏时把选中的胶囊放大，看起来像
            // 按错了按钮。
            // 按任何一栏玻璃都会从指尖亮起；透镜只在按住选中那一栏时浮起。
            onPointerDown: (event) {
              _slider.pressAt(event.localPosition, trackWidth);
              _glow.down(
                event.localPosition + _trackOrigin,
                reduceMotion: context.reduceMotion,
              );
            },
            onPointerMove: (event) =>
                _glow.move(event.localPosition + _trackOrigin),
            onPointerUp: (_) {
              _slider.press(false);
              _glow.up();
            },
            onPointerCancel: (_) {
              _slider.press(false);
              _glow.up();
            },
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
            // 底栏比 48 高的控件高一截，圆角取任意高度的胶囊档，两侧才不会各留
            // 一段直边。透镜画在玻璃底座外面的一层：底座要裁出形状给毛玻璃用，
            // 透镜放大时越出底座上下缘，放在里面会被裁掉。
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                RepaintBoundary(
                  child: ZhixinLiquidGlass(
                    borderRadius: kCapsuleRadius,
                    glow: reduceTransparency ? null : _glow,
                    child: track,
                  ),
                ),
                if (!reduceTransparency)
                  Positioned.fill(
                    child: IgnorePointer(
                      child: RepaintBoundary(
                        child: Padding(
                          padding: const EdgeInsets.all(
                            ZhixinBottomBar._innerPadding,
                          ),
                          child: LayoutBuilder(
                            builder: (context, constraints) => Stack(
                              clipBehavior: Clip.none,
                              children: [
                                // 透镜里的放大层先画：它采样的背景里要有图标，
                                // 不能有透镜自己的色纱与切面。
                                Positioned.fill(
                                  child: ZhixinLensMagnifier(
                                    slider: _slider,
                                    trackWidth: constraints.maxWidth,
                                    count: widget.items.length,
                                    grow: ZhixinGlassLens.barGrow,
                                    magnification:
                                        ZhixinGlassLens.barMagnification,
                                    borderRadius: kCapsuleRadius,
                                  ),
                                ),
                                ZhixinSlotCapsule(
                                  slider: _slider,
                                  trackWidth: constraints.maxWidth,
                                  count: widget.items.length,
                                  grow: ZhixinGlassLens.barGrow,
                                  child: CustomPaint(
                                    key: const ValueKey('bottom-bar-lens'),
                                    painter: ZhixinLensPainter(
                                      lift: _slider.lift,
                                      light: light,
                                      borderRadius: kCapsuleRadius,
                                      textDirection: Directionality.of(context),
                                      pixelRatio: MediaQuery.devicePixelRatioOf(
                                        context,
                                      ),
                                      solidBorderColor:
                                          theme.colors.outlineVariant,
                                    ),
                                  ),
                                ),
                              ],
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

    return Stack(
      alignment: Alignment.center,
      children: [
        // 选中胶囊的平底：画在图标下面，静息时只有这一块纯色；按住、拖动与点别的栏
        // 切换时淡出，换成底座外面那层透镜。
        Positioned.fill(
          child: IgnorePointer(
            child: ZhixinSlotCapsule(
              slider: _slider,
              trackWidth: trackWidth,
              count: count,
              grow: ZhixinGlassLens.barGrow,
              child: reduceTransparency
                  ? DecoratedBox(
                      key: const ValueKey('bottom-bar-platter'),
                      decoration: ShapeDecoration(
                        // 选中块的底色取中性表面，主题色只出现在图标与文字上。
                        color: light
                            ? theme.colors.surfaceContainerHigh
                            : theme.colors.surfaceSelected,
                        shape: RoundedSuperellipseBorder(
                          borderRadius: kCapsuleRadius,
                          side: BorderSide(
                            color: theme.colors.outlineVariant,
                            width: 0.75,
                          ),
                        ),
                      ),
                    )
                  : CustomPaint(
                      key: const ValueKey('bottom-bar-platter'),
                      painter: ZhixinLensPlatterPainter(
                        lift: _slider.lift,
                        color: ZhixinGlassLens.platterOnGlass(
                          theme,
                          light: light,
                        ),
                        borderRadius: kCapsuleRadius,
                        textDirection: Directionality.of(context),
                      ),
                    ),
            ),
          ),
        ),
        // 四栏图标与标签：拖动时随胶囊实时过渡；点按或程序跨栏切换只过渡起止两栏，
        // 中间经过的槽位保持未选中色与静息态。
        // 四栏撑满底座的内框：平底与底座外那层透镜都按这块内框定位，两者一样大。
        ConstrainedBox(
          constraints: const BoxConstraints(
            minHeight:
                ZhixinBottomBar._barMinHeight -
                2 * ZhixinBottomBar._innerPadding,
          ),
          child: Row(
            children: [
              for (final (i, item) in widget.items.indexed)
                Expanded(
                  child: _BottomBarSlot(
                    index: i,
                    item: item,
                    selected: i == widget.index,
                    position: _slider.position,
                    focusOf: _slider.focusOf,
                    activeColor: theme.colors.primary,
                    inactiveColor: theme.colors.onSurfaceVariant,
                    onTap: () => _slider.handleTap(i),
                  ),
                ),
            ],
          ),
        ),
      ],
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
    required this.focusOf,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  final int index;
  final ZhixinBottomBarItem item;
  final bool selected;
  final Animation<double> position;
  final double Function(int index) focusOf;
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
            borderRadius: kCapsuleRadius,
            width: 2,
            spacing: -2,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            // 按下不铺底色：底栏只保留选中胶囊随手指浮起这一种反馈，按别的栏时
            // 图标位置与大小都不动（滑动接手指时位置要稳）。
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              // 每帧只重建图标与文字这两个叶子：颜色要跟着胶囊连续插值，而这两个
              // 组件本身就是取色的地方。列、固定高度、等比缩小与按下的微弹都放在
              // 它们外面，随切栏动画逐帧重建的只有下面这两个组件。
              child: AnimatedBuilder(
                animation: Listenable.merge([widget.position, _scale]),
                builder: (context, _) {
                  final focus = widget.focusOf(widget.index);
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
    );
  }
}
