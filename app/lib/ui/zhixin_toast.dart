import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';

/// 页面底部的短提示统一走 Forui 的 FToaster，外形为悬浮液态玻璃胶囊。
///
/// 原来各页直接调 ScaffoldMessenger.showSnackBar，提示随 Material 的 SnackBar
/// 样式走；现在浮在悬浮底栏正上方，与底栏共用同一套高圆角、背景模糊、
/// 切面高光描边与纯净外投影；系统开启“减少透明度”或“高对比度”时退回
/// 不透明实色胶囊。测试里单独构建页面时要自己补一个 FToaster。
void showToast(BuildContext context, String message) {
  _showGlassToast(
    context,
    message: message,
    verticalInset: _textToastInset,
    duration: toastDuration(context),
  );
}

/// 纯文字提示的上下内边距：一行文字 16 高，加上两边各 16，提示高 48。
const double _textToastInset = 16;

/// 带按钮提示的上下内边距：按钮本身 44 高，上下各留 2，提示与文字那条同为 48。
///
/// Forui 默认的上下内边距是 14，纯文字提示 44 高，带按钮的会被按钮撑到 72，
/// 同一页先后出现的两条提示一高一矮，所以这里只改上下内边距，左右配合胶囊曲率留白。
const double _actionToastInset = 2;

void _showGlassToast(
  BuildContext context, {
  required String message,
  required double verticalInset,
  required Duration duration,
  Widget Function(BuildContext context, forui.FToasterEntry entry)?
  suffixBuilder,
}) {
  final reduceTransparency = context.reduceTransparency;
  final styleDelta = _toastStyle(
    context,
    vertical: verticalInset,
    hasSuffix: suffixBuilder != null,
    reduceTransparency: reduceTransparency,
  );
  forui.showRawFToast(
    context: context,
    style: styleDelta,
    duration: duration,
    builder: (toastContext, entry) => ZhixinLiquidGlass(
      subtleShadow: true,
      child: forui.FToast(
        title: Text(message),
        style: styleDelta,
        suffix: suffixBuilder?.call(toastContext, entry),
      ),
    ),
  );
}

forui.FToastStyleDelta _toastStyle(
  BuildContext context, {
  required double vertical,
  required bool hasSuffix,
  required bool reduceTransparency,
}) {
  return forui.FToastStyleDelta.delta(
    decoration: const forui.DecorationDelta.value(BoxDecoration()),
    padding: forui.EdgeInsetsGeometryDelta.value(
      EdgeInsets.fromLTRB(20, vertical, hasSuffix ? 10 : 20, vertical),
    ),
    motion: reduceTransparency
        ? const forui.FToastMotionDelta.context()
        : const forui.FToastMotionDelta.delta(
            // 进出场保持合成层不透明度为 1，避免 Opacity SaveLayer 在入场末帧触发毛玻璃闪烁。
            entranceDismissFadeTween: forui.FImmutableTween(
              begin: 1.0,
              end: 1.0,
            ),
          ),
  );
}

forui.FButtonStyleDelta _actionButtonStyle(BuildContext context) {
  final theme = context.zhixin;
  final light = Theme.of(context).brightness == Brightness.light;
  final pressedBg = context.reduceTransparency
      ? theme.colors.surfaceContainerHigh
      : (light
            ? const Color(0xFF000000).withValues(alpha: 0.06)
            : const Color(0xFFFFFFFF).withValues(alpha: 0.10));
  final pillShape = RoundedSuperellipseBorder(
    borderRadius: BorderRadius.circular(999),
  );
  return forui.FButtonStyleDelta.delta(
    decoration: .delta([
      .base(forui.DecorationDelta.value(ShapeDecoration(shape: pillShape))),
      .exact({.hovered, .pressed}, .shapeDelta(color: pressedBg)),
    ]),
  );
}

/// 短提示自动收起的时长：手机上 3 秒，桌面上 5 秒。
///
/// 提示落在下方之后挡住的内容少，手机上读完一句用不了几秒，收起得早一些；
/// 桌面上鼠标可以移到提示上展开再看，保留 Forui 默认的 5 秒。带按钮的提示
/// 不按这个时长，见 [showActionToast]。
Duration toastDuration(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => const Duration(seconds: 3),
      _ => const Duration(seconds: 5),
    };

/// 带一个操作按钮的提示，用在可以撤销的提交与需要补一步配置的失败上。
///
/// 按钮放在提示的尾部；点过之后先收起提示，再执行原来的动作。带按钮的提示
/// 要留出看清提示再点按钮的时间，手机上同样按 Forui 默认的 5 秒收起。
void showActionToast(
  BuildContext context,
  String message, {
  required String label,
  required VoidCallback onPressed,
}) {
  _showGlassToast(
    context,
    message: message,
    verticalInset: _actionToastInset,
    duration: const Duration(seconds: 5),
    suffixBuilder: (toastContext, entry) => forui.FButton(
      variant: forui.FButtonVariant.ghost,
      size: forui.FButtonSizeVariant.sm,
      mainAxisSize: MainAxisSize.min,
      style: _actionButtonStyle(toastContext),
      onPress: () {
        entry.dismiss();
        onPressed();
      },
      child: Text(label),
    ),
  );
}
