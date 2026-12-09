import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'workspace_widgets.dart';

/// 抽屉里一组选项的标题与说明；第一组不额外留上方的间隔。
class ZhixinSheetSection extends StatelessWidget {
  const ZhixinSheetSection({
    super.key,
    required this.title,
    this.description,
    this.first = false,
  });

  final String title;
  final String? description;
  final bool first;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(top: first ? 0 : theme.space.lg),
      child: SectionHeading(first: true, title: title, subtitle: description),
    );
  }
}

/// 抽屉里的一个单选项：选中时整行铺一层很淡的主色，行尾画对勾。
///
/// 触发器与浮层菜单里的选中写法一致（对勾放在行尾），比左侧圆点在长列表里更
/// 容易扫读；行的排版仍交给 [GroupRow]，与列表、菜单的行高和对齐保持同一套。
class ZhixinSheetOption extends StatelessWidget {
  const ZhixinSheetOption({
    super.key,
    required this.title,
    required this.onPress,
    this.subtitle,
    this.icon,
    this.selected = false,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool selected;

  /// 为空时整行不可点，标题改用次要文字色。
  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final light = Theme.of(context).brightness == Brightness.light;
    final row = GroupRow(
      icon: icon,
      title: title,
      subtitleWidget: subtitle == null
          ? null
          : Text(subtitle!, maxLines: 2, overflow: TextOverflow.ellipsis),
      onPress: onPress,
      chevron: false,
      suffix: selected
          ? Icon(FLucideIcons.check, size: 20, color: theme.colors.primary)
          : null,
    );
    if (!selected) return row;
    return ColoredBox(
      color: theme.colors.primary.withValues(alpha: light ? 0.07 : 0.13),
      child: row,
    );
  }
}
