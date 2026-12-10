import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'voice_input_button.dart';
import 'zhixin_glass.dart';
import 'zhixin_icon_button.dart';

/// 提问输入条的外框：支持纯色画布与悬浮液态玻璃胶囊两种表面。
///
/// 首页输入条落在纯色画布中，维持现行纯色卡片（[glass] 为假），不叠加无效的
/// 离屏毛玻璃；讨论页输入条悬浮在消息流上方（[glass] 为真），使用与底栏同源的
/// 液态玻璃胶囊，上滑查看历史消息时内容会从输入条背后自然透出，减少透明度或
/// 高对比度模式下退回实色卡片。来源说明与待发图片这类附加行由调用方放进
/// [child] 的顶部。
class ComposerFrame extends StatefulWidget {
  const ComposerFrame({super.key, required this.child, this.glass = false});

  final Widget child;

  /// 为真时以悬浮液态玻璃胶囊承载输入条；为假时维持纯色卡片。
  final bool glass;

  @override
  State<ComposerFrame> createState() => _ComposerFrameState();
}

class _ComposerFrameState extends State<ComposerFrame> {
  static final BorderRadius _glassRadius = BorderRadius.circular(28);
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light =
        forui.FTheme.of(context).colors.brightness == Brightness.light;
    final innerPadding = EdgeInsets.all(theme.space.xs);

    final Widget panel;
    if (widget.glass) {
      final reduceTransparency = context.reduceTransparency;
      final focusColor = _focused
          ? colors.primary.withValues(
              alpha: reduceTransparency ? 1.0 : (light ? 0.80 : 0.88),
            )
          : null;
      panel = ZhixinLiquidGlass(
        borderRadius: _glassRadius,
        borderColorOverride: focusColor,
        borderWidth: _focused ? 1.2 : 1.0,
        child: Padding(padding: innerPadding, child: widget.child),
      );
    } else {
      // 未聚焦时描边取底面同色，看不出边，与表单里的输入框同一条规则；聚焦之后
      // 描边转主色，正在输入的那一条从画布里亮出来。
      final borderColor = _focused ? colors.primary : colors.card;
      panel = AnimatedContainer(
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        // 内边距让行内按钮与外框同心；聚焦只插值描边颜色与阴影，宽度固定，
        // 输入区的位置与大小全程不变。
        padding: innerPadding,
        decoration: ShapeDecoration(
          color: colors.card,
          shape: RoundedSuperellipseBorder(
            borderRadius: theme.radius.feature,
            side: BorderSide(color: borderColor, width: 1.0),
          ),
          shadows: light
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.06),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                ]
              : const [],
        ),
        child: widget.child,
      );
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (value) => setState(() => _focused = value),
      child: panel,
    );
  }
}

/// 输入条里的一行：图片入口、无边框输入框与发送按钮。
///
/// 输入框右侧固定语音输入，文字变多时向上长到五行，两侧按钮贴着底边。发送按钮
/// 采用与外框同心的紧凑圆角主色按钮：正在发送时换成停止生成，[onSend] 为空时不可点。
/// 首页与讨论页的差别只在传进来的回调与上方附加行，这一行本身不再各写一份。
class ComposerBar extends StatelessWidget {
  const ComposerBar({
    super.key,
    required this.controller,
    required this.hint,
    this.onSend,
    this.sending = false,
    this.onStop,
    this.onPickImage,
    this.pickingImage = false,
    this.sendTooltip = '发送',
    this.stopTooltip = '停止生成',
  });

  final TextEditingController controller;

  /// 输入框的占位说明；讨论已结束时由调用方换成对应的提示。
  final String hint;

  /// 为空时发送按钮不可点。
  final VoidCallback? onSend;

  /// 正在发送回答：右侧按钮换成停止，点按走 [onStop]。
  final bool sending;
  final VoidCallback? onStop;

  /// 添加内容；为空时不显示这个入口。
  final VoidCallback? onPickImage;

  /// 正在选图：图片入口先不可点，避免同时开两个相机。
  final bool pickingImage;
  final String sendTooltip;
  final String stopTooltip;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final onPickImage = this.onPickImage;
    final buttonPressed = sending ? onStop : onSend;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (onPickImage != null) ...[
          ZhixinIconButton(
            tooltip: '添加内容',
            variant: forui.FButtonVariant.ghost,
            onPressed: sending || pickingImage ? null : onPickImage,
            icon: FLucideIcons.imagePlus,
          ),
          SizedBox(width: theme.space.xs),
        ],
        Expanded(
          child: forui.FTextField(
            control: .managed(controller: controller),
            minLines: 1,
            maxLines: 5,
            textInputAction: TextInputAction.newline,
            hint: hint,
            style: .delta(
              border: .delta([.all(InputBorder.none)]),
              color: .delta([.all(Colors.transparent)]),
              contentPadding: const .value(
                EdgeInsets.symmetric(horizontal: 4, vertical: 9),
              ),
            ),
            suffixBuilder: (_, style, _) => VoiceInputButton(
              controller: controller,
              iconSize: 20,
              style: style.clearButtonStyle,
            ),
          ),
        ),
        SizedBox(width: theme.space.xs),
        // 发送按钮取 40 见方，在 44 的行高里上下各留 2；输入条因此比原来矮一档，
        // 主色块缩到 40 之后也不再是整条里最重的一块。
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: forui.FButton.icon(
            variant: forui.FButtonVariant.primary,
            size: forui.FButtonSizeVariant.sm,
            semanticsLabel: sending ? stopTooltip : sendTooltip,
            semanticsTooltip: sending ? stopTooltip : sendTooltip,
            onPress: buttonPressed,
            style: const .delta(
              contentStyle: .delta(
                constraints: BoxConstraints.tightFor(width: 40, height: 40),
                padding: .value(EdgeInsets.zero),
              ),
            ),
            child: AnimatedSwitcher(
              duration: context.motionOf(theme.motion.fast),
              switchInCurve: theme.motion.springSnappy,
              switchOutCurve: theme.motion.exit,
              transitionBuilder: (child, animation) => FadeTransition(
                opacity: animation,
                child: ScaleTransition(
                  scale: Tween<double>(
                    begin: 0.72,
                    end: 1.0,
                  ).animate(animation),
                  child: child,
                ),
              ),
              child: Icon(
                sending ? FLucideIcons.square : FLucideIcons.arrowUp,
                key: ValueKey(sending),
                size: sending ? 16 : 18,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
