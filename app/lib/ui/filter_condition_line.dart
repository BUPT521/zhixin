import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:flutter/widgets.dart';

import 'theme.dart';

/// 筛选生效时的一行说明：现在筛的是什么，并给一个清除入口。
///
/// 列表页与查找页共用这一种写法：标题栏右侧那一枚筛选按钮只表示“有没有筛”，
/// 具体条件写在这一行里，用户不必点开面板才知道结果为什么变少。它不提供选项，
/// 选项在筛选面板里；没有筛选时整行不出现，也就不占位置。
class FilterConditionLine extends StatelessWidget {
  const FilterConditionLine({
    super.key,
    required this.text,
    required this.onClear,
  });

  final String text;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      children: [
        Icon(FLucideIcons.listFilter, size: 16, color: theme.colors.primary),
        SizedBox(width: theme.space.xs),
        Expanded(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.text.bodySmall,
          ),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: onClear,
          child: const Text('清除'),
        ),
      ],
    );
  }
}
