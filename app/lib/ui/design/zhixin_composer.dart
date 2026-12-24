import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';
import 'zhixin_icon_button.dart';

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

/// 输入条里的一行：添加内容入口、无边框输入框与发送按钮。
///
/// 输入框默认单行 44 高并垂直居中，文字变多时向上长到五行，左侧功能按钮与发送按钮
/// 保持贴底。左侧添加内容入口取次要文字色、圆形点击反馈；发送按钮视觉采用与外框
/// 同心的 40 见方圆形主色按钮，点击区域保持 44 见方：正在发送时换成停止生成，
/// [onSend] 为空时不可点。首页与讨论页的差别只在传进来的回调与上方附加行，这一行本身
/// 不再各写一份。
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

  /// 输入框的占位说明；讨论页与首页各写自己的引导语。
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

  static forui.FButtonStyleDelta _circleIconStyle(double size) => .delta(
    decoration: .delta([.all(.shapeDelta(shape: const CircleBorder()))]),
    iconContentStyle: .delta(
      constraints: BoxConstraints.tightFor(width: size, height: size),
      padding: const .value(EdgeInsets.zero),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final onPickImage = this.onPickImage;
    final buttonPressed = sending ? onStop : onSend;
    final accessoryColor = theme.colors.onSurfaceVariant;
    final disabledAccessoryColor = accessoryColor.withValues(alpha: 0.38);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        if (onPickImage != null) ...[
          ZhixinIconButton(
            tooltip: '添加内容',
            variant: forui.FButtonVariant.ghost,
            onPressed: sending || pickingImage ? null : onPickImage,
            icon: FLucideIcons.imagePlus,
            iconSize: 20,
            iconColor: sending || pickingImage
                ? disabledAccessoryColor
                : accessoryColor,
            style: _circleIconStyle(44),
          ),
          SizedBox(width: theme.space.xs),
        ],
        Expanded(
          child: forui.FTextField(
            control: .managed(controller: controller),
            minLines: 1,
            maxLines: 5,
            textAlignVertical: TextAlignVertical.center,
            textInputAction: TextInputAction.newline,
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
        // 视觉仍保持 40 见方正圆以与外框圆角同心，外层点击热区补足到 44 见方。
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onTap: buttonPressed,
          child: SizedBox.square(
            dimension: 44,
            child: Center(
              child: forui.FButton.icon(
                variant: forui.FButtonVariant.primary,
                size: forui.FButtonSizeVariant.sm,
                semanticsLabel: sending ? stopTooltip : sendTooltip,
                semanticsTooltip: sending ? stopTooltip : sendTooltip,
                onPress: buttonPressed,
                style: _circleIconStyle(40),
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
                    size: sending ? 15 : 18,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
