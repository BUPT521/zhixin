import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../domain/models/study.dart';
import 'format.dart';
import 'workspace_widgets.dart';
import 'zhixin_sheet.dart';
import 'zhixin_sheet_options.dart';

/// 一次目标归属筛选的选择：编号为空且没有选中“无归属”时表示全部。
typedef RecordsGoalFilter = ({String? goalId, bool unassigned});

/// 作答状态筛选项的顺序：“全部记录”之后依次是待处理、未判断、做对过与未作答。
const recordsAnswerFilters = ['wrong', 'unjudged', 'correct', 'open'];

/// 记录页的筛选面板：作答状态与目标归属各一组单选，选中一项就生效并收起。
///
/// 两个条件放在同一张面板里，用户不必先判断该去哪一枚筛选按钮；标题栏上的筛选
/// 按钮由调用方按“是否生效”着色，面板里则用行尾对勾与淡主色底画出现在选中的
/// 那一项。选中即关闭，与原来的筛选菜单一样，改一个条件不需要再点一次“完成”；
/// 已经筛过时，面板标题右侧给出“清除”。
Future<void> showRecordsFilterSheet(
  BuildContext context, {
  required List<LearningGoal> goals,
  required String? answerFilter,
  required String? goalId,
  required bool unassignedOnly,
  required ValueChanged<String?> onAnswerSelected,
  required ValueChanged<RecordsGoalFilter> onGoalSelected,
  required VoidCallback onCleared,
}) async {
  final filtered = answerFilter != null || goalId != null || unassignedOnly;
  await showZhixinSheet<void>(
    context: context,
    title: '筛选学习记录',
    subtitle: '按作答状态与目标归属筛选；讨论没有作答状态。',
    trailing: filtered
        ? Builder(
            builder: (sheetContext) => forui.FButton(
              key: const ValueKey('records-filter-clear'),
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: () {
                Navigator.of(sheetContext).pop();
                onCleared();
              },
              child: const Text('清除'),
            ),
          )
        : null,
    detents: const [0.7, 0.92],
    builder: (sheetContext) {
      final theme = sheetContext.zhixin;
      void close() => Navigator.of(sheetContext).pop();
      return ListView(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(bottom: theme.space.lg),
        children: [
          const ZhixinSheetSection(first: true, title: '作答状态'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('records-filter-answer-all'),
                title: '全部记录',
                selected: answerFilter == null,
                onPress: () {
                  close();
                  onAnswerSelected(null);
                },
              ),
              for (final status in recordsAnswerFilters)
                ZhixinSheetOption(
                  key: ValueKey('records-filter-answer-$status'),
                  title: statusLabel(status),
                  selected: answerFilter == status,
                  onPress: () {
                    close();
                    onAnswerSelected(status);
                  },
                ),
            ],
          ),
          const ZhixinSheetSection(title: '目标归属'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('records-filter-goal-all'),
                title: '全部',
                selected: goalId == null && !unassignedOnly,
                onPress: () {
                  close();
                  onGoalSelected((goalId: null, unassigned: false));
                },
              ),
              ZhixinSheetOption(
                key: const ValueKey('records-filter-goal-unassigned'),
                title: '无归属',
                selected: unassignedOnly,
                onPress: () {
                  close();
                  onGoalSelected((goalId: null, unassigned: true));
                },
              ),
              for (final goal in goals)
                ZhixinSheetOption(
                  key: ValueKey('records-filter-goal-${goal.id}'),
                  title: goal.title,
                  selected: goalId == goal.id,
                  onPress: () {
                    close();
                    onGoalSelected((goalId: goal.id, unassigned: false));
                  },
                ),
            ],
          ),
        ],
      );
    },
  );
}
