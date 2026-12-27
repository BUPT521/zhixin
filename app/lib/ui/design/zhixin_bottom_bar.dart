import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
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

/// 底栏和侧栏使用相同的选中背景。图标和文字只改变颜色。
ShapeDecoration navSelectionDecoration(BuildContext context) {
  final theme = context.zhixin;
  final solid = context.reduceTransparency;
  return ShapeDecoration(
    color: solid && context.isLight
        ? theme.colors.surfaceContainerHigh
        : theme.colors.surfaceSelected,
    shape: RoundedSuperellipseBorder(
      borderRadius: kCapsuleRadius,
      side: solid
          ? BorderSide(color: theme.colors.outlineVariant, width: 0.75)
          : BorderSide.none,
    ),
  );
}

/// 悬浮底栏。选中背景点按时平移，横向拖动时跟随手指，松手后按位置与速度选栏。
/// 传入 [onCreate] 时，右侧另有一枚圆形玻璃加号按钮。
class ZhixinBottomBar extends StatefulWidget {
  const ZhixinBottomBar({
    super.key,
    required this.index,
    required this.items,
    required this.onChange,
    this.onCreate,
  }) : assert(items.length > 0);

  /// 悬浮底栏在内容区底部预留的视觉高度（不含系统底部安全区），注入下层
  /// [MediaQuery.padding.bottom] 后，列表末项可完整滚出胶囊上方，同时滚动时
  /// 内容会从半透明胶囊背后穿过。
  static const double clearance = 79.0;

  /// 按当前文本缩放计算底栏所需预留高度：常规字号维持 [clearance]，超大字号下
  /// 顺延文字增高部分，防止列表末行被放大后的底栏遮挡。
  static double clearanceFor(BuildContext context) {
    final scaled = MediaQuery.textScalerOf(context).scale(11.0) * 1.45;
    final extra = (scaled - 16.0).clamp(0.0, double.infinity);
    return clearance + extra;
  }

  /// 胶囊净高下限；大字号下按内容自然增高，避免窄屏放大字体时溢出。
  static const double _barMinHeight = 56.0;

  /// 大屏与横屏下胶囊与加号整组的最大宽度，避免胶囊被拉成过长的横条。
  static const double _maxWidth = 420.0;

  /// 胶囊左右离屏边的呼吸边距。
  static const double _horizontalMargin = 16.0;

  /// 无底部安全区时的悬空距离。
  static const double _bottomMarginNoInset = 16.0;

  /// 有系统底部安全区（手势条）时在安全区之上的悬空距离。
  static const double _bottomMarginWithInset = 12.0;

  /// 胶囊外框与内部可滑动玻璃块之间的内边距。
  static const double _innerPadding = 4.0;

  /// 图标尺寸。
  static const double _iconSize = 21.0;

  /// 右侧独立圆形新建按钮的直径与图标尺寸：比底栏净高略小一档，视觉上更轻。
  static const double _actionSize = 54.0;
  static const double _actionIconSize = 23.0;

  /// 胶囊与新建按钮之间的间隙。
  static const double _actionGap = 14.0;

  final int index;
  final List<ZhixinBottomBarItem> items;
  final ValueChanged<int> onChange;

  /// 右侧圆形加号的动作；为空时不显示这枚按钮。
  final VoidCallback? onCreate;

  @override
  State<ZhixinBottomBar> createState() => _ZhixinBottomBarState();
}

class _ZhixinBottomBarState extends State<ZhixinBottomBar>
    with TickerProviderStateMixin {
  late final ZhixinSlotSliderController _slider = ZhixinSlotSliderController(
    vsync: this,
    initialIndex: widget.index,
    enableLift: false,
    overscrollLimit: 0,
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
              trackWidth: trackWidth,
            ),
          );
        },
      ),
    );

    final bar = Flexible(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ZhixinBottomBar._barMinHeight,
        ),
        child: RepaintBoundary(
          child: ZhixinLiquidGlass(
            key: const ValueKey('bottom-bar-glass'),
            borderRadius: kCapsuleRadius,
            interactive: true,
            child: track,
          ),
        ),
      ),
    );
    final onCreate = widget.onCreate;

    final navigation = ZhixinToastClearance(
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
            ),
            child: Row(
              key: const ValueKey('bottom-bar-group'),
              mainAxisSize: MainAxisSize.min,
              children: [
                bar,
                if (onCreate != null) ...[
                  const SizedBox(width: ZhixinBottomBar._actionGap),
                  ZhixinNavCreateButton(onPressed: onCreate),
                ],
              ],
            ),
          ),
        ),
      ),
    );
    // 键盘动画只更新外层。底栏保持原位，完全遮住后不再接收焦点和点按。
    return Builder(
      builder: (context) => Visibility(
        visible:
            MediaQuery.viewInsetsOf(context).bottom <
            safe.bottom + ZhixinBottomBar.clearanceFor(context),
        maintainState: true,
        maintainAnimation: true,
        maintainSize: true,
        child: navigation,
      ),
    );
  }

  Widget _buildTrackContent(
    BuildContext context, {
    required ZhixinTheme theme,
    required double trackWidth,
  }) {
    final count = widget.items.length;

    return RepaintBoundary(
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: ZhixinSlotCapsule(
                slider: _slider,
                trackWidth: trackWidth,
                count: count,
                child: DecoratedBox(
                  key: const ValueKey('bottom-bar-platter'),
                  decoration: navSelectionDecoration(context),
                ),
              ),
            ),
          ),
          // 拖动时逐栏变色，直接切换时只过渡起止两栏。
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
                      listenable: _slider.position,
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
      ),
    );
  }
}

/// 底栏右侧独立的圆形新建按钮：与底栏同高的玻璃圆片，中间一个加号。
///
/// 按下时与顶栏圆形玻璃按钮一样鼓起并从指尖亮起；系统减少透明度或高对比度时
/// 随 [ZhixinLiquidGlass] 退回实色圆片。
class ZhixinNavCreateButton extends StatelessWidget {
  const ZhixinNavCreateButton({
    super.key,
    required this.onPressed,
    this.hitKey = const ValueKey('bottom-bar-create'),
  });

  final VoidCallback onPressed;
  final Key hitKey;

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    return ZhixinNavAction(
      key: hitKey,
      label: '新建',
      onTap: onPressed,
      child: Tooltip(
        message: '新建',
        excludeFromSemantics: true,
        child: PressFeedback.glass(
          child: ZhixinLiquidGlass(
            borderRadius: kCapsuleRadius,
            subtleShadow: true,
            interactive: true,
            child: SizedBox(
              width: ZhixinBottomBar._actionSize,
              height: ZhixinBottomBar._actionSize,
              child: Center(
                child: Icon(
                  FLucideIcons.plus,
                  size: ZhixinBottomBar._actionIconSize,
                  color: colors.onSurface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 只在当前栏颜色变化时重建图标与文字。
class _BottomBarSlot extends StatefulWidget {
  const _BottomBarSlot({
    required this.index,
    required this.item,
    required this.selected,
    required this.listenable,
    required this.focusOf,
    required this.activeColor,
    required this.inactiveColor,
    required this.onTap,
  });

  final int index;
  final ZhixinBottomBarItem item;
  final bool selected;
  final Listenable listenable;
  final double Function(int index) focusOf;
  final Color activeColor;
  final Color inactiveColor;
  final VoidCallback onTap;

  @override
  State<_BottomBarSlot> createState() => _BottomBarSlotState();
}

class _BottomBarSlotState extends State<_BottomBarSlot> {
  late Color _color;

  Color _slotColor() => Color.lerp(
    widget.inactiveColor,
    widget.activeColor,
    widget.focusOf(widget.index),
  )!;

  void _onSliderChanged() {
    final next = _slotColor();
    if (next != _color) setState(() => _color = next);
  }

  @override
  void initState() {
    super.initState();
    _color = _slotColor();
    widget.listenable.addListener(_onSliderChanged);
  }

  @override
  void didUpdateWidget(covariant _BottomBarSlot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.listenable != widget.listenable) {
      oldWidget.listenable.removeListener(_onSliderChanged);
      widget.listenable.addListener(_onSliderChanged);
    }
    _color = _slotColor();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_onSliderChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 固定强调字重：选中与未选中只插值颜色，避免切换瞬间字宽跳变引起重排。
    final baseLabelStyle = theme.text.labelSmall.copyWith(
      fontWeight: FontWeight.w600,
    );

    return ZhixinNavAction(
      selected: widget.selected,
      label: widget.item.label,
      onTap: widget.onTap,
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              widget.item.icon,
              size: ZhixinBottomBar._iconSize,
              color: _color,
            ),
            const SizedBox(height: 3),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                widget.item.label,
                maxLines: 1,
                softWrap: false,
                style: baseLabelStyle.copyWith(color: _color),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 底栏、侧栏和新建共用同一套键盘与读屏操作。只有栏目参与互斥选择。
class ZhixinNavAction extends StatefulWidget {
  const ZhixinNavAction({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
    this.selected,
    this.onVerticalStep,
  });

  final String label;
  final VoidCallback onTap;
  final Widget child;
  final bool? selected;
  final ValueChanged<int>? onVerticalStep;

  @override
  State<ZhixinNavAction> createState() => _ZhixinNavActionState();
}

class _ZhixinNavActionState extends State<ZhixinNavAction> {
  bool _focused = false;
  bool _focusHighlight = false;

  @override
  Widget build(BuildContext context) {
    final step = widget.onVerticalStep;
    return Semantics(
      button: true,
      selected: widget.selected,
      inMutuallyExclusiveGroup: widget.selected != null,
      label: widget.label,
      focusable: true,
      focused: _focused,
      excludeSemantics: true,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        includeFocusSemantics: false,
        mouseCursor: SystemMouseCursors.click,
        shortcuts: {
          const SingleActivator(LogicalKeyboardKey.enter):
              const ActivateIntent(),
          const SingleActivator(LogicalKeyboardKey.space):
              const ActivateIntent(),
          if (step != null) ...{
            const SingleActivator(LogicalKeyboardKey.arrowUp):
                const _StepIntent(-1),
            const SingleActivator(LogicalKeyboardKey.arrowDown):
                const _StepIntent(1),
          },
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
          if (step != null)
            _StepIntent: CallbackAction<_StepIntent>(
              onInvoke: (intent) {
                step(intent.delta);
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
            color: context.zhixin.colors.onSurface,
            borderRadius: kCapsuleRadius,
            width: 2,
            spacing: -2,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _StepIntent extends Intent {
  const _StepIntent(this.delta);

  final int delta;
}
