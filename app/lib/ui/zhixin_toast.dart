import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

/// 页面底部的短提示统一走 Forui 的 FToast。
///
/// 原来各页直接调 ScaffoldMessenger.showSnackBar，提示随 Material 的 SnackBar
/// 样式走；改成 FToast 之后，提示的底色、圆角与关闭方式与页面共用同一套
/// Forui 主题。FToast 需要上层有 FToaster，应用根已经装好；测试里单独构建
/// 页面时要自己补一个 FToaster。
void showToast(BuildContext context, String message) {
  forui.showFToast(
    context: context,
    title: Text(message),
    style: _toastStyle(context, vertical: _textToastInset),
    duration: toastDuration(context),
  );
}

/// 纯文字提示的上下内边距：一行文字 16 高，加上两边各 16，提示高 48。
const double _textToastInset = 16;

/// 带按钮提示的上下内边距：按钮本身 44 高，上下各留 2，提示与文字那条同为 48。
///
/// Forui 默认的上下内边距是 14，纯文字提示 44 高，带按钮的会被按钮撑到 72，
/// 同一页先后出现的两条提示一高一矮，所以这里只改上下内边距，左右仍取主题。
const double _actionToastInset = 2;

forui.FToastStyleDelta _toastStyle(
  BuildContext context, {
  required double vertical,
}) {
  final base = forui.FTheme.of(context).toasterStyle.toastStyles.primary.padding
      .resolve(Directionality.of(context));
  return forui.FToastStyleDelta.delta(
    padding: forui.EdgeInsetsGeometryDelta.value(
      EdgeInsets.fromLTRB(base.left, vertical, base.right, vertical),
    ),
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
  forui.showFToast(
    context: context,
    title: Text(message),
    style: _toastStyle(context, vertical: _actionToastInset),
    suffixBuilder: (context, entry) => forui.FButton(
      variant: forui.FButtonVariant.ghost,
      size: forui.FButtonSizeVariant.sm,
      mainAxisSize: MainAxisSize.min,
      onPress: () {
        entry.dismiss();
        onPressed();
      },
      child: Text(label),
    ),
  );
}
