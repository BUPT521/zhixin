import 'dart:ui' show ImageFilter;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'voice_input_button.dart';
import 'zhixin_icon_button.dart';

/// 提问输入条的外框：卡片底色、feature 圆角与聚焦时的描边。
///
/// 首页与讨论页原先各有一份：首页用 `BoxDecoration` 的胶囊圆角、1 像素边框，
/// 讨论页用超椭圆圆角、毛玻璃与 0.8/1.2 像素描边。现在只留这一份，两处的
/// 外框、材质、聚焦反馈与内边距因此一致；来源说明与待发图片这类附加行由调用方
/// 放进 [child] 的顶部。
class ComposerFrame extends StatefulWidget {
  const ComposerFrame({super.key, required this.child});

  final Widget child;

  @override
  State<ComposerFrame> createState() => _ComposerFrameState();
}

class _ComposerFrameState extends State<ComposerFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light =
        forui.FTheme.of(context).colors.brightness == Brightness.light;
    final reduceTransparency = context.reduceTransparency;
    final surfaceColor = reduceTransparency
        ? colors.card
        : colors.card.withValues(alpha: light ? 0.90 : 0.86);
    final borderColor = _focused
        ? colors.primary
        : colors.outlineVariant.withValues(alpha: light ? 0.9 : 0.75);
    Widget panel = AnimatedContainer(
      duration: context.motionOf(theme.motion.fast),
      curve: theme.motion.move,
      // 内边距让行内按钮与外框同心；聚焦只插值描边颜色与阴影，宽度固定，
      // 输入区的位置与大小全程不变。
      padding: EdgeInsets.all(theme.space.xs + 2),
      decoration: ShapeDecoration(
        color: surfaceColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: theme.radius.feature,
          side: BorderSide(color: borderColor, width: _focused ? 1.2 : 0.8),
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
    if (!reduceTransparency) {
      panel = ClipRSuperellipse(
        borderRadius: theme.radius.feature,
        child: BackdropFilter(
          filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
          child: panel,
        ),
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

  /// 添加图片；为空时不显示图片入口。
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
            tooltip: '添加图片',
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
                EdgeInsets.symmetric(horizontal: 4, vertical: 12),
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
        Padding(
          // 视觉尺寸收成 36×36，外围留 4 像素与左侧图标按钮、单行输入框同高对齐。
          padding: EdgeInsets.all(theme.space.xs),
          child: forui.FButton.icon(
            variant: forui.FButtonVariant.primary,
            size: forui.FButtonSizeVariant.md,
            semanticsLabel: sending ? stopTooltip : sendTooltip,
            semanticsTooltip: sending ? stopTooltip : sendTooltip,
            onPress: buttonPressed,
            style: const .delta(
              contentStyle: .delta(
                constraints: BoxConstraints.tightFor(width: 36, height: 36),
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
