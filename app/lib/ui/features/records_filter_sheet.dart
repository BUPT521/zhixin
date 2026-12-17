import 'package:material_ui/material_ui.dart';

import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';

/// 一次目标归属筛选的选择；与安排面板共用同一种写法。
typedef RecordsGoalFilter = GoalFilterChoice;

const _masteryFilters = [
  QuestionMastery.unmastered,
  QuestionMastery.vague,
  QuestionMastery.basic,
  QuestionMastery.mastered,
];

/// 记录页的筛选面板：掌握度、知识点标签与目标归属。
Future<void> showRecordsFilterSheet(
  BuildContext context, {
  required List<LearningGoal> goals,
  required List<KnowledgeTag> tags,
  required QuestionMastery? masteryFilter,
  required String? tagIdFilter,
  required String? goalId,
  required bool unassignedOnly,
  required ValueChanged<QuestionMastery?> onMasterySelected,
  required ValueChanged<String?> onTagSelected,
  required ValueChanged<RecordsGoalFilter> onGoalSelected,
  required VoidCallback onCleared,
}) async {
  final filtered =
      masteryFilter != null ||
      tagIdFilter != null ||
      goalId != null ||
      unassignedOnly;
  await showZhixinSheet<void>(
    context: context,
    title: '筛选学习记录',
    subtitle: '按题目掌握度、知识点标签与目标归属筛选。',
    trailing: filtered
        ? ZhixinSheetClearButton(
            key: const ValueKey('records-filter-clear'),
            onCleared: onCleared,
          )
        : null,
    detents: const [0.7, 0.92],
    builder: (sheetContext) {
      void close() => Navigator.of(sheetContext).pop();
      return ZhixinSheetList(
        children: [
          const ZhixinSheetSection(first: true, title: '题目掌握度'),
          GroupCard(
            children: [
              ZhixinSheetOption(
                key: const ValueKey('records-filter-mastery-all'),
                title: '全部记录',
                selected: masteryFilter == null,
                onPress: () {
                  close();
                  onMasterySelected(null);
                },
              ),
              for (final mastery in _masteryFilters)
                ZhixinSheetOption(
                  key: ValueKey('records-filter-mastery-${mastery.value}'),
                  title: mastery.label,
                  selected: masteryFilter == mastery,
                  onPress: () {
                    close();
                    onMasterySelected(mastery);
                  },
                ),
            ],
          ),
          if (tags.isNotEmpty) ...[
            const ZhixinSheetSection(title: '知识点标签'),
            GroupCard(
              children: [
                ZhixinSheetOption(
                  key: const ValueKey('records-filter-tag-all'),
                  title: '全部知识点',
                  selected: tagIdFilter == null,
                  onPress: () {
                    close();
                    onTagSelected(null);
                  },
                ),
                for (final tag in tags)
                  ZhixinSheetOption(
                    key: ValueKey('records-filter-tag-${tag.id}'),
                    title: tag.name,
                    selected: tagIdFilter == tag.id,
                    onPress: () {
                      close();
                      onTagSelected(tag.id);
                    },
                  ),
              ],
            ),
          ],
          const ZhixinSheetSection(title: '目标归属'),
          ZhixinSheetGoalGroup(
            goals: goals,
            goalId: goalId,
            unassignedOnly: unassignedOnly,
            keyPrefix: 'records-filter-goal',
            onSelected: (choice) {
              close();
              onGoalSelected(choice);
            },
          ),
        ],
      );
    },
  );
}
