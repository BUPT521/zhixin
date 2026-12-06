import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

/// 表单字段的标题与错误行，样式与 [forui.FTextField] 的 label、error 保持一致。
///
/// 文本字段直接用 `FTextField` 的 `label` 与 `error`；日期、选择这类没有内建
/// 标题与错误行的控件用这一层包起来，各表单的字段标题与错误文字因此同一字号、
/// 同一颜色、同一间距，字段的校验问题都写在字段下方，不另起一条说明。
class ZhixinFormField extends StatelessWidget {
  const ZhixinFormField({
    super.key,
    this.label,
    required this.child,
    this.error,
  });

  final String? label;
  final Widget child;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label case final label?) ...[
          Text(label, style: theme.text.labelLarge),
          SizedBox(height: theme.space.xs),
        ],
        child,
        if (error case final error?) ...[
          SizedBox(height: theme.space.xs),
          Text(
            error,
            style: theme.text.bodySmall.copyWith(color: theme.colors.error),
          ),
        ],
      ],
    );
  }
}

/// 表单里选日期的一行：上方是字段标题，下面是带日历图标的 outline 小按钮，
/// 右侧可以再放一个清除动作；校验问题写在按钮下方。
///
/// 新建目标、新建事项与记忆的有效期原先各写一套日期按钮，标题、图标与按钮
/// 样式都不相同；现在只留这一处，字段标题与错误行由 [ZhixinFormField] 给出。
class ZhixinDateField extends StatelessWidget {
  const ZhixinDateField({
    super.key,
    required this.label,
    required this.text,
    required this.onPressed,
    this.onCleared,
    this.clearLabel = '清除',
    this.error,
    this.icon = FLucideIcons.calendarDays,
  });

  final String label;

  /// 按钮上的文字：还没选日期时是“选择日期”这样的占位写法，选好之后回显日期。
  final String text;
  final VoidCallback? onPressed;

  /// 清除已选日期；为空时不显示清除按钮。
  final VoidCallback? onCleared;
  final String clearLabel;
  final String? error;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinFormField(
      label: label,
      error: error,
      child: Wrap(
        spacing: theme.space.xs,
        runSpacing: theme.space.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: onPressed,
            prefix: Icon(icon, size: 16),
            child: Text(text),
          ),
          if (onCleared case final onCleared?)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: onCleared,
              child: Text(clearLabel),
            ),
        ],
      ),
    );
  }
}
