part of 'workspace_widgets.dart';

// 共用搜索框与过渡结束后的聚焦入口。

/// 等页面进入过渡结束后再给搜索框请求焦点；若期间已经有浮层打开或框体已
/// 聚焦则跳过，免得键盘与过渡动画或筛选菜单打架。
Future<void> focusSearchAfterTransition(
  BuildContext context,
  FocusNode focusNode, {
  bool Function()? skip,
}) async {
  if (!context.mounted) return;
  await context.afterTransition();
  if (!context.mounted || focusNode.hasFocus || (skip?.call() ?? false)) return;
  focusNode.requestFocus();
}

/// 共用搜索框：支持独立查找页、页签内就地查找与主栏只读入口三种用法。
///
/// 左侧固定放大镜图标，右侧在非空且可编辑时显示清除按钮；内部监听 [controller]
/// 切换清除按钮显隐，调用方不必为按钮状态整页重建。
class ZhixinSearchField extends StatelessWidget {
  const ZhixinSearchField({
    super.key,
    required this.controller,
    required this.hint,
    this.focusNode,
    this.readOnly = false,
    this.onTap,
    this.onChanged,
    this.onSubmitted,
    this.onCleared,
    this.clearTooltip = '清除查询',
    this.clearButtonKey,
  });

  final TextEditingController controller;
  final String hint;
  final FocusNode? focusNode;
  final bool readOnly;
  final VoidCallback? onTap;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;
  final VoidCallback? onCleared;
  final String clearTooltip;
  final Key? clearButtonKey;

  void _clear() {
    controller.clear();
    final clear = onCleared;
    if (clear != null) {
      clear();
    } else {
      onSubmitted?.call('');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 搜索框多数落在页面底色上，输入框多数落在卡片里：两面正好相反。这里把
    // 底面取成卡片色，灰底页面上才浮得出来；表单里的输入框用主题给的那一档
    // 填充面，嵌在卡片里。两种框都只在错误态画描边，聚焦不换底色也不换描边。
    // 形状与高度走主题里的同一档：搜索框和表单输入框在页面上只有一种外观。
    final color = theme.colors;
    InputBorder border(Color side) => OutlineInputBorder(
      borderSide: BorderSide(color: side),
      borderRadius: theme.radius.field,
    );
    return forui.FTextField(
      style: forui.FTextFieldStyleDelta.delta(
        color: forui.FVariantsValueDelta.delta([.all(color.card)]),
        border: forui.FVariantsValueDelta.delta([
          .all(border(color.card)),
          .exact({forui.FTextFieldVariant.error}, border(color.error)),
        ]),
      ),
      focusNode: focusNode,
      control: .managed(
        controller: controller,
        onChange: readOnly || onChanged == null
            ? null
            : (value) => onChanged!(value.text),
      ),
      readOnly: readOnly,
      onTap: onTap,
      textAlignVertical: TextAlignVertical.center,
      textInputAction: TextInputAction.search,
      onSubmit: readOnly ? null : onSubmitted,
      hint: hint,
      prefixBuilder: (context, style, variants) =>
          forui.FTextField.prefixIconBuilder(
            context,
            style,
            variants,
            const Icon(FLucideIcons.search, size: 16),
          ),
      suffixBuilder: readOnly
          ? null
          : (_, style, _) => ValueListenableBuilder<TextEditingValue>(
              valueListenable: controller,
              builder: (context, value, _) => value.text.isEmpty
                  ? const SizedBox.shrink()
                  : ZhixinIconButton(
                      key: clearButtonKey,
                      tooltip: clearTooltip,
                      onPressed: _clear,
                      icon: FLucideIcons.x,
                      size: forui.FButtonSizeVariant.sm,
                      style: style.clearButtonStyle,
                    ),
            ),
    );
  }
}

/// 清空只移除输入，取消才离开查找。页内查找与独立查找页沿用同一按钮。
Widget searchCancelButton(
  BuildContext context, {
  required Key key,
  required VoidCallback onCancel,
}) {
  final theme = context.zhixin;
  return forui.FButton(
    key: key,
    variant: forui.FButtonVariant.ghost,
    size: forui.FButtonSizeVariant.sm,
    mainAxisSize: MainAxisSize.min,
    onPress: onCancel,
    style: forui.FButtonStyleDelta.delta(
      decoration: .delta([
        .all(const forui.DecorationDelta.value(BoxDecoration())),
      ]),
      contentStyle: .delta(
        padding: const .value(
          EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
        textStyle: .delta([
          .all(
            forui.TextStyleDelta.value(
              theme.text.control.copyWith(
                fontWeight: FontWeight.w500,
                color: theme.colors.primary,
              ),
            ),
          ),
        ]),
      ),
    ),
    child: const Text('取消'),
  );
}
