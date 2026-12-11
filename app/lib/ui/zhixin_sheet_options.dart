import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../domain/models/study.dart';
import 'goal_picker.dart';
import 'theme.dart';
import 'workspace_widgets.dart';

/// 一次目标归属的选择：编号为空且没有选中“无归属”时表示全部。
typedef GoalFilterChoice = ({String? goalId, bool unassigned});

/// 抽屉标题右侧的“清除”：已经筛过时才由调用方摆出来，点一下收起面板并清掉
/// 全部筛选条件。
///
/// 收起面板由按钮自己做，调用方只接 [onCleared]；两处筛选面板原先各写一层
/// [Builder] 只为拿到面板内的 `context` 来 pop，现在不必再包。
class ZhixinSheetClearButton extends StatelessWidget {
  const ZhixinSheetClearButton({super.key, required this.onCleared});

  /// 面板收起之后调用，清掉调用方手里的筛选条件。
  final VoidCallback onCleared;

  @override
  Widget build(BuildContext context) => forui.FButton(
    variant: forui.FButtonVariant.ghost,
    size: forui.FButtonSizeVariant.sm,
    mainAxisSize: MainAxisSize.min,
    onPress: () {
      Navigator.of(context).pop();
      onCleared();
    },
    child: const Text('清除'),
  );
}

/// 目标归属的一组单选：全部、无归属与每个目标。
///
/// 记录与安排的筛选面板都要这一组，选项顺序、键前缀与“无归属”的写法只在这里
/// 维护；两个面板的状态类型不同，选中之后由调用方转成自己的一份条件。
class ZhixinSheetGoalGroup extends StatelessWidget {
  const ZhixinSheetGoalGroup({
    super.key,
    required this.goals,
    required this.goalId,
    required this.unassignedOnly,
    required this.keyPrefix,
    required this.onSelected,
  });

  final List<LearningGoal> goals;

  /// 当前选中的目标；为空表示全部或无归属，由 [unassignedOnly] 区分。
  final String? goalId;
  final bool unassignedOnly;

  /// 选项键的前缀，形如 `plan-filter-goal`；两个面板各自保留原来的键，用例
  /// 与调试入口不用跟着改。
  final String keyPrefix;

  final ValueChanged<GoalFilterChoice> onSelected;

  @override
  Widget build(BuildContext context) {
    return GroupCard(
      children: [
        ZhixinSheetOption(
          key: ValueKey('$keyPrefix-all'),
          title: '全部',
          selected: goalId == null && !unassignedOnly,
          onPress: () => onSelected((goalId: null, unassigned: false)),
        ),
        ZhixinSheetOption(
          key: ValueKey('$keyPrefix-unassigned'),
          title: goalUnassigned,
          selected: unassignedOnly,
          onPress: () => onSelected((goalId: null, unassigned: true)),
        ),
        for (final goal in goals)
          ZhixinSheetOption(
            key: ValueKey('$keyPrefix-${goal.id}'),
            title: goal.title,
            selected: goalId == goal.id,
            onPress: () => onSelected((goalId: goal.id, unassigned: false)),
          ),
      ],
    );
  }
}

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
