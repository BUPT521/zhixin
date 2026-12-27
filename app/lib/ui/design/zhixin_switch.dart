import 'dart:math' as math;

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart';

import '../shared/workspace_widgets.dart' show GroupRow;
import 'haptics.dart';
import 'theme.dart';

/// 开关：一条轨道加一个圆钮，标签与说明排在左边。
///
/// 拨动时圆钮沿轨道滑过去，途中略微拉长再收回，轨道与圆钮的颜色同步插值；时长
/// 与曲线取 [ZhixinMotion.springSnappy]，与分段控件、底栏选中块同一条弹簧，系统
/// 要求减少动态效果时直接到终态。开关比 Material 的默认尺寸小一档（46×28），与
/// 44 高的按钮排在同一张卡片里不会显得比按钮还厚。
///
/// 传了 [label] 时整行都可以按，按下时整行不变色；只有开关、没有可见标签时用
/// [semanticsLabel] 给读屏一个名称。[ZhixinSwitch.group] 沿用分组行的图标与文字布局。
class ZhixinSwitch extends StatelessWidget {
  const ZhixinSwitch({
    super.key,
    required this.value,
    required this.onChange,
    this.label,
    this.description,
    this.semanticsLabel,
  }) : _groupIcon = null,
       _groupTitle = null;

  const ZhixinSwitch.group({
    super.key,
    required IconData icon,
    required String title,
    this.description,
    required this.value,
    required this.onChange,
  }) : _groupIcon = icon,
       _groupTitle = title,
       label = null,
       semanticsLabel = null;

  final IconData? _groupIcon;
  final String? _groupTitle;

  final bool value;

  /// 为空时开关不可用。
  final ValueChanged<bool>? onChange;

  final Widget? label;

  /// 显示在标签下面的说明。
  final Widget? description;

  /// 没有可见标签时的读屏名称。
  final String? semanticsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final onChanged = withSelectionFeedback(onChange);
    final control = ZhixinSwitchControl(
      value: value,
      onChange: onChanged,
      semanticsLabel: semanticsLabel,
    );
    final label = this.label;
    final title = _groupTitle;
    if (label == null && title == null) return control;
    return MergeSemantics(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onChanged == null ? null : () => onChanged(!value),
        // 点标签行也能切换；反馈只由开关自己的滑动与触感给出，整行不铺底色。
        child: title != null
            ? GroupRow(
                icon: _groupIcon,
                title: title,
                subtitleWidget: description,
                suffix: control,
                // 点按与读屏交给外层开关，行本身不另设操作。
                onPress: null,
                mutedWhenDisabled: false,
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        DefaultTextStyle.merge(
                          style: theme.text.bodyMedium.copyWith(
                            color: theme.colors.onSurface,
                          ),
                          child: label!,
                        ),
                        if (description case final description?) ...[
                          SizedBox(height: theme.space.xs),
                          DefaultTextStyle.merge(
                            style: theme.text.bodySmall.copyWith(
                              color: theme.colors.onSurfaceVariant,
                            ),
                            child: description,
                          ),
                        ],
                      ],
                    ),
                  ),
                  SizedBox(width: theme.space.sm),
                  control,
                ],
              ),
      ),
    );
  }
}

/// 开关的轨道与圆钮，不带头部标签行。
///
/// 拨动先按手指要去的方向播一次动画，再把新值交给 [onChange]：设置页里有些开关
/// 要等写库回来才更新值，若只按父组件的值动画，按下去要停一会儿才动。父组件没接
/// 住这次改动（值没有跟着变）时，动画结束之后自己回到原位。
class ZhixinSwitchControl extends StatefulWidget {
  const ZhixinSwitchControl({
    super.key,
    required this.value,
    required this.onChange,
    this.semanticsLabel,
  });

  final bool value;

  /// 为空时开关不可用。
  final ValueChanged<bool>? onChange;

  final String? semanticsLabel;

  @override
  State<ZhixinSwitchControl> createState() => _ZhixinSwitchControlState();
}

class _ZhixinSwitchControlState extends State<ZhixinSwitchControl>
    with SingleTickerProviderStateMixin {
  /// 可点区域：与 Material 的开关一致取 48 见方，比轨道本身大一圈。
  static const double _hitSize = 48;

  /// 轨道：比 Material 的 52×32 收一档，与 44 高的按钮摆在一起时高度相当。
  static const double _trackWidth = 46;
  static const double _trackHeight = 28;
  static const BorderRadius _trackRadius = BorderRadius.all(
    Radius.circular(_trackHeight / 2),
  );

  /// 圆钮：从轨道上留出 [_inset] 的边。
  static const double _thumbSize = 22;
  static const double _inset = 3;

  /// 圆钮滑到一半时横向拉长的比例，与分段控件拖动时的拉伸同一写法。
  static const double _midStretch = 0.22;

  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: widget.value ? 1 : 0,
  )..addStatusListener(_settle);

  /// 这一次拨动要去的那一头；父组件没有跟着改值时，播完按它回位。
  bool? _pending;

  bool _focused = false;

  @override
  void didUpdateWidget(covariant ZhixinSwitchControl oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value == widget.value) return;
    // 手指拨动已经朝这一头播着时不再从头播一次：父组件在按下的同一帧就把值换
    // 过来时，接上正在走的那一段。
    if (_pending == widget.value && _controller.isAnimating) {
      _pending = null;
      return;
    }
    _pending = null;
    _animateTo(widget.value);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _animateTo(bool value) {
    const motion = ZhixinMotion();
    final duration = context.motionOf(motion.spring);
    if (duration == Duration.zero) {
      _controller.value = value ? 1 : 0;
      return;
    }
    _controller.animateTo(
      value ? 1.0 : 0.0,
      duration: duration,
      curve: motion.springSnappy,
    );
  }

  /// 播完回位：父组件没把值换成这一次要去的那一头时，按它现在的值再走一遍。
  void _settle(AnimationStatus status) {
    if (status != AnimationStatus.completed &&
        status != AnimationStatus.dismissed) {
      return;
    }
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    if (widget.value != pending) _animateTo(widget.value);
  }

  void _toggle() {
    final onChange = widget.onChange;
    if (onChange == null) return;
    final next = !widget.value;
    _pending = next;
    _animateTo(next);
    onChange(next);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final enabled = widget.onChange != null;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    // 关闭时的轨道取控件色 [ZhixinColors.outline]，开启时取主色。
    final offTrack = enabled
        ? colors.outline
        : colors.outline.withValues(alpha: 0.38);
    final onTrack = enabled
        ? colors.primary
        : colors.primary.withValues(alpha: 0.38);
    // 关闭时圆钮取次要文字色而不是卡片底色：深色外观下卡片底色与轨道几乎同色，
    // 圆钮的位置看不出来。
    final offThumb = enabled
        ? colors.onSurfaceVariant
        : colors.onSurfaceVariant.withValues(alpha: 0.38);
    final onThumb = enabled
        ? colors.onPrimary
        : colors.onPrimary.withValues(alpha: 0.38);

    final thumb = RepaintBoundary(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = _controller.value.clamp(0.0, 1.0);
          final stretch = 1.0 + _midStretch * math.sin(math.pi * t);
          final width = _thumbSize * stretch;
          final travel = _trackWidth - _inset * 2 - width;
          final offset = rtl
              ? _trackWidth - _inset - width - travel * t
              : _inset + travel * t;
          // 固定圆钮布局盒，只用位移与横向缩放推动，避免动画期间逐帧触发 Stack 重排。
          final dx = offset + (width - _thumbSize) / 2;
          return Stack(
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Color.lerp(offTrack, onTrack, t),
                    borderRadius: _trackRadius,
                  ),
                ),
              ),
              Positioned(
                left: 0,
                top: (_trackHeight - _thumbSize) / 2,
                width: _thumbSize,
                height: _thumbSize,
                child: Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.translationValues(dx, 0, 0)
                    ..scaleByDouble(stretch, 1.0, 1.0, 1.0),
                  child: DecoratedBox(
                    // 用例据此量圆钮在轨道上的位置。
                    key: const ValueKey('zhixin-switch-thumb'),
                    decoration: BoxDecoration(
                      color: Color.lerp(offThumb, onThumb, t),
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );

    return Semantics(
      label: widget.semanticsLabel,
      toggled: widget.value,
      enabled: enabled,
      onTap: enabled ? _toggle : null,
      child: ExcludeSemantics(
        child: FocusableActionDetector(
          enabled: enabled,
          mouseCursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
          },
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                _toggle();
                return null;
              },
            ),
          },
          onShowFocusHighlight: (value) {
            if (_focused != value) setState(() => _focused = value);
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? _toggle : null,
            child: SizedBox(
              width: _hitSize,
              height: _hitSize,
              child: Center(
                child: SizedBox(
                  width: _trackWidth,
                  height: _trackHeight,
                  child: Stack(
                    children: [
                      Positioned.fill(child: thumb),
                      // 键盘聚焦时在轨道外面压一圈描边；只画在轨道上，不挤小轨道。
                      if (_focused)
                        Positioned.fill(
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                borderRadius: _trackRadius,
                                border: Border.all(
                                  color: colors.onSurface,
                                  width: 2,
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
          ),
        ),
      ),
    );
  }
}
