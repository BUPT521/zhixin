import 'package:cupertino_ui/cupertino_ui.dart'
    show
        CupertinoActionSheet,
        CupertinoActionSheetAction,
        showCupertinoModalPopup;
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'haptics.dart';
import 'theme.dart';
import 'zhixin_glass.dart';

/// 弹出一个 Forui 对话框。
///
/// 原来的页面直接 showDialog + AlertDialog，标题、正文与操作按钮由 Material
/// 排；改成 showFDialog + [ZhixinDialogLayout] 之后，遮罩、进出动画、圆角与
/// 按钮都跟页面共用 Forui 主题。返回值与 Navigator.pop 传的值一致。
///
/// [barrierDismissible] 为假时点遮罩不关闭对话框，只留按钮这一个出口；同意
/// 对话框用它，避免没读完就关掉。
///
/// 常规宽度沿用主题边距。窄屏的日期与清除按钮需要并排，优先收小两侧留白。
/// 日历等较宽的对话框可单独设置 [insetPadding]。
///
/// 遮罩的整屏模糊与长按快捷菜单同一档，按动画分成四档复用现成的滤镜
/// （[ZhixinGlass.dialogBarrierFilter]）：forui 默认每帧新建一个整屏高斯核，
/// 关闭时与页面自己的工作挤在一起会掉帧。卡片的底色与长按快捷菜单同取
/// [ZhixinGlass.dialogStyle] 的磨砂底面，卡片自己不再补一次模糊。
Future<T?> showZhixinDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  EdgeInsetsGeometry? insetPadding,
}) {
  return forui.showFDialog<T>(
    context: context,
    useSafeArea: true,
    barrierDismissible: barrierDismissible,
    routeStyle: forui.FDialogRouteStyleDelta.delta(
      barrierFilter: () => ZhixinGlass.dialogBarrierFilter,
    ),
    builder: (context, style, animation) {
      final window = MediaQuery.sizeOf(context);
      final landscape = window.width > window.height && window.height < 480;
      // 横屏的系统输入法可能只留 80 dp，给一整行正文让出高度。
      final inset =
          insetPadding ??
          (landscape
              ? const EdgeInsets.symmetric(horizontal: 24, vertical: 4)
              : (window.width <= 340
                    ? const EdgeInsets.symmetric(horizontal: 14, vertical: 12)
                    : null));
      return forui.FDialog(
        animation: animation,
        style: inset == null
            ? ZhixinGlass.dialogStyle(context)
            : forui.FDialogStyleDelta.delta(
                decoration: forui.DecorationDelta.value(
                  ZhixinGlass.frostedCard(context),
                ),
                insetPadding: forui.EdgeInsetsGeometryDelta.value(inset),
              ),
        builder: (context, style) => builder(context),
      );
    },
  );
}

/// 对话框里的取消按钮：透明无底色、无阴影，靠右排在这一组的最前面，点了返回空值。
///
/// 确认框与输入框都用这一份，不再各写一遍 `FButton(variant: ghost)`。
forui.FButton cancelZhixinButton(
  BuildContext context, {
  String label = '取消',
  bool enabled = true,
}) {
  final theme = context.zhixin;
  final fColors = forui.FTheme.of(context).colors;
  final baseText = theme.text.control.copyWith(
    fontWeight: theme.text.labelLarge.fontWeight,
    color: theme.colors.primary,
  );
  return forui.FButton(
    variant: forui.FButtonVariant.ghost,
    mainAxisSize: MainAxisSize.min,
    onPress: enabled ? () => Navigator.of(context).pop() : null,
    style: forui.FButtonStyleDelta.delta(
      decoration: .delta([
        .all(const forui.DecorationDelta.value(BoxDecoration())),
      ]),
      contentStyle: .delta(
        textStyle: .delta([
          .all(forui.TextStyleDelta.value(baseText)),
          .exact(
            {.disabled},
            forui.TextStyleDelta.value(
              baseText.copyWith(
                color: fColors.disable(fColors.secondaryForeground),
              ),
            ),
          ),
        ]),
      ),
    ),
    child: Text(label),
  );
}

/// 对话框里的确认按钮：主按钮，排在取消之后，点了返回真值。
///
/// [onPress] 为空时直接关闭并返回 `true`，只需确认一次的对话框用它；需要先
/// 校验再提交的对话框传自己的回调，由回调决定什么时候关闭。[destructive]
/// 为真时改用破坏性样式，与 [confirmZhixin] 的判断一致。
forui.FButton confirmZhixinButton(
  BuildContext context, {
  required String label,
  VoidCallback? onPress,
  bool destructive = false,
}) => forui.FButton(
  variant: destructive
      ? forui.FButtonVariant.destructive
      : forui.FButtonVariant.primary,
  mainAxisSize: MainAxisSize.min,
  onPress: onPress ?? () => Navigator.of(context).pop(true),
  child: Text(label),
);

/// 只需一句标题、一段正文与几个动作的对话框。
///
/// 页面里大部分确认框都按 [ZhixinDialogLayout] 排，调用方只写标题、正文与
/// 按钮即可，不必每次都展开一遍 builder 与布局。[cancelLabel] 非空时最前面
/// 自动加一个默认形状的取消按钮，调用方不再自己拼。
Future<T?> showZhixinAlert<T>({
  required BuildContext context,
  required String title,
  required Widget content,
  required List<Widget> actions,
  String? cancelLabel,
}) {
  return showZhixinDialog<T>(
    context: context,
    builder: (context) => ZhixinDialogLayout(
      title: Text(title),
      content: content,
      actions: [
        if (cancelLabel != null)
          cancelZhixinButton(context, label: cancelLabel),
        ...actions,
      ],
    ),
  );
}

/// 一次是否继续的确认：取消固定为幽灵按钮，确认按 [destructive] 选择样式。
///
/// iOS 平台的破坏性确认走底部 [CupertinoActionSheet]（红字警示 + 底部独立取消），
/// Android 与桌面端走居中 [FDialog]。返回 true 表示用户点了确认；关闭对话框或点
/// 取消都返回 false。输入型对话框仍直接使用 [showZhixinAlert]。
Future<bool> confirmZhixin({
  required BuildContext context,
  required String title,
  required Widget content,
  String confirmLabel = '确定',
  bool destructive = false,
}) async {
  if (destructive) {
    ZhixinHaptics.warning();
    if (defaultTargetPlatform == TargetPlatform.iOS) {
      final result = await showCupertinoModalPopup<bool>(
        context: context,
        builder: (context) => CupertinoActionSheet(
          title: Text(title),
          message: content,
          actions: [
            CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(confirmLabel),
            ),
          ],
          cancelButton: CupertinoActionSheetAction(
            isDefaultAction: true,
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
        ),
      );
      return result ?? false;
    }
  }
  final result = await showZhixinAlert<bool>(
    context: context,
    title: title,
    content: content,
    cancelLabel: '取消',
    actions: [
      confirmZhixinButton(
        context,
        label: confirmLabel,
        destructive: destructive,
        onPress: () => Navigator.of(context).pop(true),
      ),
    ],
  );
  return result ?? false;
}

/// 对话框的标题、正文与操作按钮的排法。
///
/// 标题用 FDialog 的标题字号，正文可以滚动，操作按钮靠右换行排列。宽度交给
/// 外层 FDialog 的约束，手机上不会超出屏幕，平板上停在 560。
class ZhixinDialogLayout extends StatelessWidget {
  const ZhixinDialogLayout({
    required this.title,
    required this.content,
    required this.actions,
    super.key,
  });

  final Widget title;
  final Widget content;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final style = context.theme.dialogStyle;
    // 间距取 space 令牌，和各页面、各面板用同一套数字，不再各写 24、20、16。
    final space = context.zhixin.space;
    final size = MediaQuery.sizeOf(context);
    final wide = size.height < 480 && size.width > size.height;
    final inset = size.width <= 340 ? space.md : space.xl;
    final heading = DefaultTextStyle(
      style: style.titleTextStyle,
      maxLines: wide ? 2 : null,
      overflow: wide ? TextOverflow.ellipsis : TextOverflow.clip,
      child: title,
    );
    final buttons = Wrap(
      alignment: WrapAlignment.end,
      spacing: space.sm,
      runSpacing: space.sm,
      children: actions,
    );
    // 横屏时标题与操作共用一行，按钮折行后只占实际宽度。
    final header = wide
        ? LayoutBuilder(
            builder: (context, bounds) => Row(
              children: [
                Expanded(child: heading),
                SizedBox(width: space.md),
                ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: bounds.maxWidth / 2),
                  child: buttons,
                ),
              ],
            ),
          )
        : heading;
    return LayoutBuilder(
      builder: (context, bounds) {
        // 键盘展开后，可用高度可能只够一个输入框。此时允许整张表单滚动。
        // 输入字段始终在同一棵子树里，键盘升降时保留焦点、选区和草稿。
        final scrollAll = bounds.maxHeight < (wide ? 180 : 260);
        final gap = wide || scrollAll ? space.sm : space.md;
        final scrollInset = bounds.maxHeight < 96 ? space.xs : space.sm;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            inset,
            scrollAll ? scrollInset : (wide ? space.lg : space.page),
            inset,
            scrollAll ? scrollInset : (wide ? space.md : space.lg),
          ),
          child: SizedBox(
            width: double.maxFinite,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!scrollAll) ...[header, SizedBox(height: gap)],
                Flexible(
                  key: const ValueKey('dialog-scroll'),
                  child: NotificationListener<ScrollMetricsNotification>(
                    onNotification: (event) {
                      // 横屏键盘可能只留一行。标题移入滚动区后，原先位于
                      // 顶部的光标会被挤到视口外，按新的可见高度重新定位。
                      if (scrollAll && event.depth == 0) {
                        final field =
                            FocusManager.instance.primaryFocus?.context;
                        if (field != null &&
                            field.mounted &&
                            field
                                    .findAncestorWidgetOfExactType<
                                      ZhixinDialogLayout
                                    >() ==
                                this) {
                          Scrollable.ensureVisible(field, alignment: 0.5);
                        }
                      }
                      return false;
                    },
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (scrollAll) ...[header, SizedBox(height: gap)],
                          DefaultTextStyle(
                            key: const ValueKey('dialog-content'),
                            style: style.bodyTextStyle,
                            child: content,
                          ),
                          if (scrollAll && !wide) ...[
                            SizedBox(height: gap),
                            buttons,
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
                if (!scrollAll && !wide) ...[
                  SizedBox(height: space.page),
                  buttons,
                ],
              ],
            ),
          ),
        );
      },
    );
  }
}
