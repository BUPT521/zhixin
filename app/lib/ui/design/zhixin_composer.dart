import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';

/// 材料页与讨论页共用的提问范围。两行放不下完整标题时先写页码，
/// 让用户在发送之前仍能核对位置，读屏保留完整材料名。
class ComposerPageLabel extends StatelessWidget {
  const ComposerPageLabel({super.key, required this.source});

  final ({String title, int pageNo}) source;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final style = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final page = '第 ${source.pageNo} 页';
    final label = '关于《${source.title}》$page';
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: label, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 2,
          ellipsis: '…',
        )..layout(maxWidth: constraints.maxWidth);
        final short = painter.didExceedMaxLines;
        painter.dispose();
        return Text(
          short ? '$page · 《${source.title}》' : label,
          semanticsLabel: label,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: style,
        );
      },
    );
  }
}

/// 提问输入条的外框：支持纯色画布与悬浮液态玻璃胶囊两种表面。
///
/// 首页与讨论页的底部输入条都悬浮在滚动内容上方，现在都用纯色白胶囊：底色是
/// 页面底色，输入条靠圆角、投影与内部留白从内容上浮起来，不叠一层毛玻璃。
/// 若确需玻璃表面，可设 [glass] 为真；减少透明度或高对比度模式下仍退回实色卡片。
///
/// 两种表面都不随聚焦改变外框：正在输入哪一条由光标、选区与键盘说明，外框再
/// 换一次颜色只是重复。
class ComposerFrame extends StatelessWidget {
  const ComposerFrame({super.key, required this.child, this.glass = false});

  /// 单行输入行高 44 加上下各 4 的内边距共 52，圆角取一半 26（与 [kFieldRadius] 同档），
  /// 两侧因此收成完整半圆，与左右圆形按钮同心。
  static final BorderRadius _frameRadius = kFieldRadius;

  final Widget child;

  /// 为真时以悬浮液态玻璃胶囊承载输入条；为假时维持纯色卡片。
  final bool glass;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light = context.isLight;
    final innerPadding = EdgeInsets.all(theme.space.xs);
    // 浅色用纯白卡片配合柔和投影浮起；深色用比内容卡片亮一档的输入表面，滚动卡片经过
    // 背后时仍能自然分层，不依赖描边。
    final surfaceColor = light ? colors.card : colors.field;

    final Widget panel;
    if (glass) {
      panel = ZhixinLiquidGlass(
        borderRadius: _frameRadius,
        child: Padding(padding: innerPadding, child: child),
      );
    } else {
      // 描边取底面同色，看不出边，与表单里的输入框同一条规则；聚焦不换描边。
      // AnimatedContainer 会把 ShapeDecoration 的 1 宽描边计入内边距，这里减掉 1，
      // 实际留白仍是 4，单行总高恰好落在 52。
      panel = AnimatedContainer(
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        // 内边距让行内按钮与外框同心。
        padding: EdgeInsets.all(theme.space.xs - 1),
        decoration: ShapeDecoration(
          color: surfaceColor,
          shape: RoundedSuperellipseBorder(
            borderRadius: _frameRadius,
            side: BorderSide(color: surfaceColor, width: 1.0),
          ),
          shadows: light
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.07),
                    blurRadius: 16,
                    offset: const Offset(0, 4),
                  ),
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.03),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ]
              : const [],
        ),
        child: child,
      );
    }
    return panel;
  }
}

/// 输入条里的一行：添加内容入口、无边框输入框与右侧圆形主动作按钮。
///
/// 首页与讨论页共用这同一行：左侧是 44 见方的透明加号入口，中间是单行 44 高、
/// 最多长到 [maxLines] 行的无边框输入框，右侧是与外框圆角同心的 44 见方主色圆形
/// 按钮。正在发送时右侧换成停止生成；未发送且传了 [onEmptyAction]、输入为空时
/// 显示空态动作（默认相机拍题），输入内容后换成发送箭头；[onSend] 为空或
/// [enabled] 为假时按钮不可点。
class ComposerBar extends StatelessWidget {
  const ComposerBar({
    super.key,
    required this.controller,
    required this.hint,
    this.leadingKey,
    this.fieldKey,
    this.focusNode,
    this.enabled = true,
    this.maxLines = 5,
    this.textInputAction = TextInputAction.newline,
    this.onSubmit,
    this.onSend,
    this.sendKey,
    this.sending = false,
    this.onStop,
    this.onPickImage,
    this.pickingImage = false,
    this.onEmptyAction,
    this.emptyIcon,
    this.emptyTooltip,
    this.emptyActionKey,
    this.sendTooltip = '发送',
    this.stopTooltip = '停止生成',
  });

  final TextEditingController controller;

  /// 输入框的占位说明；讨论页与首页各写自己的引导语。
  final String hint;

  /// 左侧添加内容按钮、输入框、发送按钮与空态按钮的可选定位键。
  final Key? leadingKey;
  final Key? fieldKey;
  final Key? sendKey;
  final Key? emptyActionKey;

  final FocusNode? focusNode;

  /// 为假时整行控件不可交互；仍保留当前应该显示的按钮图标。
  final bool enabled;
  final int maxLines;
  final TextInputAction textInputAction;
  final ValueChanged<String>? onSubmit;

  /// 为空时发送按钮不可点。
  final VoidCallback? onSend;

  /// 正在发送回答：右侧按钮换成停止，点按走 [onStop]。
  final bool sending;
  final VoidCallback? onStop;

  /// 添加内容；为空时不显示这个入口。
  final VoidCallback? onPickImage;

  /// 正在选图：添加内容入口先不可点，避免同时开两个相机。
  final bool pickingImage;

  /// 输入为空且未在发送时的右侧动作；传入后会在空态与发送态之间自动切换。
  final VoidCallback? onEmptyAction;
  final IconData? emptyIcon;
  final String? emptyTooltip;
  final String sendTooltip;
  final String stopTooltip;

  Widget _buildTrailingButton(BuildContext context, {required bool showEmpty}) {
    final theme = context.zhixin;
    final isStop = sending;
    final isEmpty = !isStop && showEmpty && onEmptyAction != null;
    final key = isStop ? null : (isEmpty ? emptyActionKey : sendKey);
    final tooltip = isStop
        ? stopTooltip
        : (isEmpty ? (emptyTooltip ?? '拍题') : sendTooltip);
    final icon = isStop
        ? FLucideIcons.square
        : (isEmpty ? (emptyIcon ?? FLucideIcons.camera) : FLucideIcons.arrowUp);
    final iconSize = isStop ? 16.0 : 20.0;
    final onPressed = !enabled
        ? null
        : (isStop ? onStop : (isEmpty ? onEmptyAction : onSend));
    return _ComposerCircleButton(
      key: key,
      tooltip: tooltip,
      icon: icon,
      iconSize: iconSize,
      onPressed: onPressed,
      filled: true,
      animateIcon: true,
      animationDuration: context.motionOf(theme.motion.fast),
      switchInCurve: theme.motion.springSnappy,
      switchOutCurve: theme.motion.exit,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final onPickImage = this.onPickImage;
    final trailing = !sending && onEmptyAction != null
        ? ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) => _buildTrailingButton(
              context,
              showEmpty: value.text.trim().isEmpty,
            ),
          )
        : _buildTrailingButton(context, showEmpty: false);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (onPickImage != null) ...[
          _ComposerCircleButton(
            key: leadingKey,
            tooltip: '添加内容',
            icon: FLucideIcons.plus,
            iconSize: 20,
            onPressed: !enabled || sending || pickingImage ? null : onPickImage,
            filled: false,
          ),
          SizedBox(width: theme.space.xs),
        ],
        Expanded(
          child: forui.FTextField(
            key: fieldKey,
            control: .managed(controller: controller),
            focusNode: focusNode,
            enabled: enabled,
            minLines: 1,
            maxLines: maxLines,
            textAlignVertical: TextAlignVertical.center,
            textInputAction: textInputAction,
            onSubmit: enabled ? onSubmit : null,
            hint: hint,
            style: .delta(
              constraints: const BoxConstraints(minHeight: 44),
              border: .delta([.all(InputBorder.none)]),
              color: .delta([.all(Colors.transparent)]),
              contentPadding: const .value(
                EdgeInsets.symmetric(horizontal: 4, vertical: 10),
              ),
            ),
          ),
        ),
        SizedBox(width: theme.space.xs),
        trailing,
      ],
    );
  }
}

/// 输入条里的一枚圆形图标按钮：固定 44 见方，与 52 高外框的半圆端同心。
class _ComposerCircleButton extends StatelessWidget {
  const _ComposerCircleButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.iconSize,
    required this.onPressed,
    required this.filled,
    this.animateIcon = false,
    this.animationDuration = Duration.zero,
    this.switchInCurve = Curves.linear,
    this.switchOutCurve = Curves.linear,
  });

  final String tooltip;
  final IconData icon;
  final double iconSize;
  final VoidCallback? onPressed;
  final bool filled;
  final bool animateIcon;
  final Duration animationDuration;
  final Curve switchInCurve;
  final Curve switchOutCurve;

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    final fColors = forui.FTheme.of(context).colors;
    final enabled = onPressed != null;
    final backgroundColor = filled
        ? (enabled ? colors.primary : fColors.disable(colors.primary))
        : Colors.transparent;
    final iconColor = filled
        ? (enabled ? colors.onPrimary : fColors.disable(colors.onPrimary))
        : (enabled
              ? colors.onSurfaceVariant
              : colors.onSurfaceVariant.withValues(alpha: 0.38));
    final glyph = Icon(
      icon,
      key: animateIcon ? ValueKey(icon) : null,
      size: iconSize,
      color: iconColor,
    );
    final child = animateIcon
        ? AnimatedSwitcher(
            duration: animationDuration,
            switchInCurve: switchInCurve,
            switchOutCurve: switchOutCurve,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: ScaleTransition(
                scale: Tween<double>(begin: 0.72, end: 1.0).animate(animation),
                child: child,
              ),
            ),
            child: glyph,
          )
        : glyph;
    return Semantics(
      container: true,
      button: true,
      enabled: enabled,
      label: tooltip,
      onTap: onPressed,
      excludeSemantics: true,
      child: PressFeedback.scale(
        enabled: enabled,
        child: Material(
          color: backgroundColor,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            child: SizedBox(width: 44, height: 44, child: Center(child: child)),
          ),
        ),
      ),
    );
  }
}
