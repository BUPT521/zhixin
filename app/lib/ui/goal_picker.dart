import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_sheet.dart';
import 'zhixin_sheet_options.dart';

import '../domain/models/study.dart';

/// 没有归属时的统一写法；00 与 02 文档都写“无归属”，界面不再写“单独记录”。
const goalUnassigned = '无归属';

/// 归属的目标已经删除时的统一写法。
const goalDeleted = '目标已删除';

/// 表单里选择归属时的标签；选项本身见 [goalChoiceOptions]。
const goalSelectLabel = '目标（可选）';

/// 一条内容归属的目标名称：没有归属、目标已删除与正常三种情况各一句。
///
/// 记录页、安排页、两个查找页与材料页原先各写一份，同一个已经删除的目标会读出
/// “目标已删除”与“已删除的目标”两种说法，材料页还把它当成“无归属”。名称只从
/// 这里取，页面不再自己拼。
String goalNameOf(Iterable<LearningGoal> goals, String? goalId) {
  if (goalId == null) return goalUnassigned;
  for (final goal in goals) {
    if (goal.id == goalId) return goal.title;
  }
  return goalDeleted;
}

/// 一条内容归属目标在标签上的写法：正常目标是“目标：名称”，没有归属与已经
/// 删除各用 [goalNameOf] 给的那一句，不再在前面重复“目标：”。
String goalTagLabel(Iterable<LearningGoal> goals, String? goalId) {
  final name = goalNameOf(goals, goalId);
  return name == goalUnassigned || name == goalDeleted ? name : '目标：$name';
}

/// 一次明确的归属选择；`goalId` 为空表示不归属任何目标。
///
/// 选择器、下拉与提交都用这一个容器，页面不再各自用 0 当哨兵。
class GoalChoice {
  const GoalChoice(this.goalId);

  /// 不归属任何目标。
  static const unassigned = GoalChoice(null);

  final String? goalId;

  @override
  bool operator ==(Object other) =>
      other is GoalChoice && other.goalId == goalId;

  @override
  int get hashCode => goalId.hashCode;
}

/// 一个归属选择器的选项：未归属在前，随后是目标。
Map<GoalChoice, String> goalChoiceOptions(Iterable<LearningGoal> goals) => {
  GoalChoice.unassigned: goalUnassigned,
  for (final goal in goals) GoalChoice(goal.id): goal.title,
};

/// 材料导入等处只缓存目标的编号、名称与是否有效，选项只列仍然有效的目标。
Map<GoalChoice, String> goalChoiceOptionsFrom(
  Iterable<({String id, String title, bool active})> goals,
) => {
  GoalChoice.unassigned: goalUnassigned,
  for (final goal in goals)
    if (goal.active) GoalChoice(goal.id): goal.title,
};

/// 让用户选择这次内容的归属；列表里始终保留“不归属任何目标”。
///
/// 返回空表示没有选择、直接关掉，调用方不写入任何归属。
Future<GoalChoice?> showGoalChoice(
  BuildContext context, {
  required List<LearningGoal> goals,
  String? initialGoalId,
  String title = '选择目标',
  String note = '可选择一个目标，也可将内容单独保存在记录中。',
}) {
  return showZhixinSheet<GoalChoice>(
    context: context,
    title: title,
    subtitle: note,
    detents: const [0.6, 0.9],
    builder: (context) {
      final theme = context.zhixin;
      return ListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(bottom: theme.space.lg),
        children: [
          GroupCard(
            children: [
              ZhixinSheetOption(
                title: goalUnassigned,
                subtitle: '独立问题与讨论可直接回答和继续',
                selected: initialGoalId == null,
                onPress: () => Navigator.of(context).pop(GoalChoice.unassigned),
              ),
              for (final goal in goals)
                ZhixinSheetOption(
                  title: goal.title,
                  subtitle:
                      '${goal.status.label}${goal.dueDate == null ? '' : ' · 截止 ${goal.dueDate}'}',
                  selected: initialGoalId == goal.id,
                  onPress: goal.active
                      ? () => Navigator.of(context).pop(GoalChoice(goal.id))
                      : null,
                ),
            ],
          ),
        ],
      );
    },
  );
}
