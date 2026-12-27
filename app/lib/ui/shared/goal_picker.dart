import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import 'copy.dart' show materialFileImportNotice;
import 'workspace_widgets.dart';

/// 没有归属时的统一写法；00 与 02 文档都写“无归属”，界面不再写“单独记录”。
const goalUnassigned = '无归属';

/// 归属的标签已经删除时的统一写法。
const goalDeleted = '标签已删除';

/// 表单里选择归属时的标签；选项本身见 [goalChoiceOptionsFrom]。
const goalSelectLabel = '标签（可选）';

/// 一条内容归属的标签名称：没有归属、标签已删除与正常三种情况各一句。
///
/// 记录页、安排页、两个查找页与材料页原先各写一份，同一个已经删除的标签会读出
/// “标签已删除”与“已删除的标签”两种说法，材料页还把它当成“无归属”。名称只从
/// 这里取，页面不再自己拼。
String goalNameOf(Iterable<Tag> goals, String? goalId) {
  if (goalId == null) return goalUnassigned;
  for (final goal in goals) {
    if (goal.id == goalId) return goal.title;
  }
  return goalDeleted;
}

/// 一条内容在标签胶囊上的写法：正常标签是“标签：名称”，没有归属与已经
/// 删除各用 [goalNameOf] 给的那一句，不再在前面重复“标签：”。
String goalTagLabel(Iterable<Tag> goals, String? goalId) {
  final name = goalNameOf(goals, goalId);
  return name == goalUnassigned || name == goalDeleted ? name : '标签：$name';
}

/// 一次明确的归属选择；`goalId` 为空表示不归属任何标签。
///
/// 选择器、下拉与提交都用这一个容器，页面不再各自用 0 当哨兵。
class GoalChoice {
  const GoalChoice(this.goalId);

  /// 不归属任何标签。
  static const unassigned = GoalChoice(null);

  final String? goalId;

  @override
  bool operator ==(Object other) =>
      other is GoalChoice && other.goalId == goalId;

  @override
  int get hashCode => goalId.hashCode;
}

/// 材料导入等处只缓存标签的编号、名称与是否有效，选项只列仍然有效的标签。
Map<GoalChoice, String> goalChoiceOptionsFrom(
  Iterable<({String id, String title, bool active})> goals,
) => {
  GoalChoice.unassigned: goalUnassigned,
  for (final goal in goals)
    if (goal.active) GoalChoice(goal.id): goal.title,
};

/// 选好文件后确认导入。取消返回 null，直接导入返回 [GoalChoice.unassigned]。
/// 标签筛选只决定用户正在看的列表，不能替用户给新材料加标签。
Future<GoalChoice?> showFileImportSheet(
  BuildContext context, {
  required List<Tag> goals,
  required String title,
  required String fileName,
  required String summary,
}) {
  final tags = goals.where((tag) => tag.active).toList();
  return showZhixinSheet<GoalChoice>(
    context: context,
    title: title,
    trailing: Builder(builder: cancelZhixinButton),
    builder: (context) {
      final theme = context.zhixin;
      final secondary = theme.text.bodySmall.copyWith(
        color: theme.colors.onSurfaceVariant,
      );
      // 文件名和告知与操作一起滚动，矮屏或放大字体时仍可读完再确认。
      return ZhixinSheetList(
        padding: EdgeInsets.zero,
        children: [
          Text(fileName, style: theme.text.labelLarge),
          SizedBox(height: theme.space.xs),
          Text(summary, style: secondary),
          SizedBox(height: theme.space.sm),
          Text(materialFileImportNotice, style: secondary),
          SizedBox(height: theme.space.lg),
          confirmZhixinButton(
            context,
            label: tags.isEmpty ? '导入材料' : '不加标签导入',
            onPress: () => Navigator.of(context).pop(GoalChoice.unassigned),
          ),
          if (tags.isNotEmpty) ...[
            const ZhixinSheetSection(title: '选择标签并导入'),
            for (final (index, tag) in tags.indexed)
              GroupCardSlice(
                index: index,
                count: tags.length,
                child: GroupRow(
                  title: tag.title,
                  subtitle: tag.targetDate == null
                      ? null
                      : '截止 ${tag.targetDate}',
                  suffix: Text(
                    '导入',
                    style: theme.text.labelLarge.copyWith(
                      color: theme.colors.primary,
                    ),
                  ),
                  onPress: () => Navigator.of(context).pop(GoalChoice(tag.id)),
                ),
              ),
          ],
        ],
      );
    },
  );
}
