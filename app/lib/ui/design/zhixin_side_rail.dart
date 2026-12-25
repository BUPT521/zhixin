import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_bottom_bar.dart';
import 'zhixin_glass.dart';

/// 宽屏导航（界面重设计方案第 6 节）：宽度达到 [wideBreakpoint] 时底栏移到左侧
/// 竖排，栏目与底栏相同。
///
/// 竖排胶囊贴左缘、竖直居中，仍是悬浮液态玻璃；选中块与底栏静息态同一块平底，
/// 主题色只给图标与文字。宽屏多半有键盘与指针，这里不做底栏那种横向拖动切栏，
/// 只接点按、方向键与回车。系统开减少动态效果时选中块直接跳位。
class ZhixinSideRail extends StatelessWidget {
  const ZhixinSideRail({
    super.key,
    required this.index,
    required this.items,
    required this.onChange,
    this.onCreate,
  }) : assert(items.length > 0);

  /// 左侧竖排导航与分栏布局共用的宽度门槛，与对话页分栏同一档。
  static const double wideBreakpoint = 740;

  /// 当前窗口是否按宽屏排：分屏变窄时回到底栏与单栏。
  static bool isWide(BuildContext context) =>
      MediaQuery.sizeOf(context).width >= wideBreakpoint;

  /// 胶囊宽度。
  static const double railWidth = 56;

  /// 胶囊离屏幕左缘的距离。
  static const double _edgeMargin = 12;

  /// 胶囊右侧到内容区的留白。
  static const double _contentGap = 8;

  /// 每一栏的高度；不小于 48 的点按区域，留出图标与两字标签。
  static const double _slotHeight = 64;

  /// 胶囊与内部选中块之间的内边距。
  static const double _innerPadding = 4;

  /// 窗口高到这个尺寸时竖排胶囊顶对齐，否则竖直居中。
  static const double tallHeight = 600;

  /// 顶对齐时胶囊离安全区上沿的距离：让过一行标题栏（56）再留 8。
  static const double _tallTopOffset = 64;

  /// 内容区左侧需要让出的宽度（不含系统左侧安全区）。
  static const double clearance = _edgeMargin + railWidth + _contentGap;

  final int index;
  final List<ZhixinBottomBarItem> items;
  final ValueChanged<int> onChange;
  final VoidCallback? onCreate;

  void _step(int from, int delta) {
    final next = from + delta;
    if (next < 0 || next >= items.length) return;
    // 焦点和选中项一起移动，下一次方向键从新栏目继续。
    final focus = FocusManager.instance.primaryFocus;
    if (delta > 0) {
      focus?.nextFocus();
    } else {
      focus?.previousFocus();
    }
    onChange(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = context.isLight;
    final reduceTransparency = context.reduceTransparency;
    final safe = MediaQuery.viewPaddingOf(context);
    final duration = context.motionOf(const ZhixinMotion().emphasized);
    final count = items.length;
    final trackHeight = _slotHeight * count;
    final targetY = _slotHeight * index.clamp(0, count - 1);
    final selectionPill = IgnorePointer(
      child: DecoratedBox(
        key: const ValueKey('side-rail-selection'),
        decoration: ShapeDecoration(
          color: reduceTransparency
              ? (light
                    ? theme.colors.surfaceContainerHigh
                    : theme.colors.surfaceSelected)
              // 与底栏静息态同一块平底：不带投影与切面。
              : ZhixinGlassLens.platterOnGlass(theme),
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(
              (railWidth - _innerPadding * 2) / 2,
            ),
            side: reduceTransparency
                ? BorderSide(color: theme.colors.outlineVariant, width: 0.75)
                : BorderSide.none,
          ),
        ),
      ),
    );
    // 高窗口（平板）里竖排胶囊从标题栏下方排起，和页面内容同一个起点，
    // 不悬在半屏高的位置；手机横屏这种矮窗口仍竖直居中。
    final tall = MediaQuery.sizeOf(context).height >= tallHeight;
    return Padding(
      padding: EdgeInsets.only(
        left: safe.left + _edgeMargin,
        top: safe.top + (tall ? _tallTopOffset : 0),
        bottom: safe.bottom,
      ),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: railWidth,
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: Column(
                  mainAxisAlignment: tall
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: railWidth,
                      height: trackHeight + _innerPadding * 2,
                      child: RepaintBoundary(
                        child: ZhixinLiquidGlass(
                          borderRadius: BorderRadius.circular(railWidth / 2),
                          child: Padding(
                            padding: const EdgeInsets.all(_innerPadding),
                            child: Stack(
                              children: [
                                Positioned.fill(
                                  child: RepaintBoundary(
                                    child: Align(
                                      alignment: Alignment.topCenter,
                                      child: SizedBox(
                                        width: double.infinity,
                                        height: _slotHeight,
                                        child: duration == Duration.zero
                                            ? Transform.translate(
                                                offset: Offset(0, targetY),
                                                child: selectionPill,
                                              )
                                            : TweenAnimationBuilder<double>(
                                                tween: Tween<double>(
                                                  end: targetY,
                                                ),
                                                duration: duration,
                                                curve: const ZhixinMotion()
                                                    .springSnappy,
                                                child: selectionPill,
                                                builder: (context, y, child) =>
                                                    Transform.translate(
                                                      offset: Offset(0, y),
                                                      child: child,
                                                    ),
                                              ),
                                      ),
                                    ),
                                  ),
                                ),
                                FocusTraversalGroup(
                                  child: Column(
                                    children: [
                                      for (final (i, item) in items.indexed)
                                        SizedBox(
                                          height: _slotHeight,
                                          width: double.infinity,
                                          child: _RailSlot(
                                            key: ValueKey('side-rail-$i'),
                                            item: item,
                                            selected: i == index,
                                            onTap: () => onChange(i),
                                            onStep: (delta) => _step(i, delta),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (onCreate != null) ...[
                      const SizedBox(height: 8),
                      ZhixinNavCreateButton(
                        onPressed: onCreate!,
                        hitKey: const ValueKey('side-rail-create'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _RailSlot extends StatefulWidget {
  const _RailSlot({
    super.key,
    required this.item,
    required this.selected,
    required this.onTap,
    required this.onStep,
  });

  final ZhixinBottomBarItem item;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<int> onStep;

  @override
  State<_RailSlot> createState() => _RailSlotState();
}

class _RailSlotState extends State<_RailSlot> {
  bool _focused = false;
  bool _focusHighlight = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final color = widget.selected
        ? theme.colors.primary
        : theme.colors.onSurfaceVariant;
    final duration = context.motionOf(const ZhixinMotion().fast);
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
          SingleActivator(LogicalKeyboardKey.arrowUp): _StepIntent(-1),
          SingleActivator(LogicalKeyboardKey.arrowDown): _StepIntent(1),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onTap();
              return null;
            },
          ),
          _StepIntent: CallbackAction<_StepIntent>(
            onInvoke: (intent) {
              widget.onStep(intent.delta);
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
            borderRadius: BorderRadius.circular(ZhixinSideRail.railWidth / 2),
            width: 2,
            spacing: -2,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                duration == Duration.zero
                    ? Icon(widget.item.icon, size: 22, color: color)
                    : TweenAnimationBuilder<Color?>(
                        tween: ColorTween(end: color),
                        duration: duration,
                        builder: (context, value, _) =>
                            Icon(widget.item.icon, size: 22, color: value),
                      ),
                const SizedBox(height: 3),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: Text(
                      widget.item.label,
                      maxLines: 1,
                      softWrap: false,
                      style: theme.text.labelSmall.copyWith(
                        fontWeight: FontWeight.w600,
                        color: color,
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
}

class _StepIntent extends Intent {
  const _StepIntent(this.delta);

  final int delta;
}
