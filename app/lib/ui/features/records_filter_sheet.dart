import 'package:material_ui/material_ui.dart';

import '../../domain/models/question.dart';
import '../../domain/models/study.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../shared/workspace_widgets.dart';

/// 学习库题目页签“到期”筛选的四档；只作用于题目，不影响材料与讨论。
enum RecordsDueFilter {
  overdue('已到期'),
  today('今天'),
  threeDays('三天内'),
  unscheduled('不设日期');

  const RecordsDueFilter(this.label);

  final String label;
}

/// 掌握度筛选面板：只筛题目，选一项立即生效并收起。
Future<void> showRecordsMasterySheet(
  BuildContext context, {
  required QuestionMastery? selected,
  required ValueChanged<QuestionMastery?> onSelected,
}) async {
  final picked = await showZhixinSheet<({QuestionMastery? value})>(
    context: context,
    title: '掌握度',
    subtitle: '只筛学习库里的题目，知识点、到期与目标筛选可以同时使用。',
    detents: const [0.6, 0.9],
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('records-filter-mastery-all'),
              title: '全部掌握度',
              selected: selected == null,
              onPress: () => Navigator.of(sheet).pop((value: null)),
            ),
            for (final mastery in const [
              QuestionMastery.unmastered,
              QuestionMastery.vague,
              QuestionMastery.basic,
              QuestionMastery.mastered,
            ])
              ZhixinSheetOption(
                key: ValueKey('records-filter-mastery-${mastery.value}'),
                title: mastery.label,
                selected: selected == mastery,
                onPress: () => Navigator.of(sheet).pop((value: mastery)),
              ),
          ],
        ),
      ],
    ),
  );
  if (picked != null) onSelected(picked.value);
}

/// 知识点筛选面板：选项来自当前目标下已有的标签。
Future<void> showRecordsTagSheet(
  BuildContext context, {
  required List<KnowledgeTag> tags,
  required String? selected,
  required ValueChanged<String?> onSelected,
}) async {
  final picked = await showZhixinSheet<({String? value})>(
    context: context,
    title: '知识点',
    subtitle: '只筛学习库里的题目；标签随所选目标变化。',
    detents: const [0.6, 0.9],
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('records-filter-tag-all'),
              title: '全部知识点',
              selected: selected == null,
              onPress: () => Navigator.of(sheet).pop((value: null)),
            ),
            for (final tag in tags)
              ZhixinSheetOption(
                key: ValueKey('records-filter-tag-${tag.id}'),
                title: tag.name,
                selected: selected == tag.id,
                onPress: () => Navigator.of(sheet).pop((value: tag.id)),
              ),
          ],
        ),
      ],
    ),
  );
  if (picked != null) onSelected(picked.value);
}

/// 到期筛选面板：已到期、今天、三天内与不设日期。
Future<void> showRecordsDueSheet(
  BuildContext context, {
  required RecordsDueFilter? selected,
  required ValueChanged<RecordsDueFilter?> onSelected,
}) async {
  final picked = await showZhixinSheet<({RecordsDueFilter? value})>(
    context: context,
    title: '到期',
    subtitle: '按题目的下次复习日期筛选；只作用于题目。',
    detents: const [0.6, 0.9],
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('records-filter-due-all'),
              title: '全部到期',
              selected: selected == null,
              onPress: () => Navigator.of(sheet).pop((value: null)),
            ),
            for (final due in RecordsDueFilter.values)
              ZhixinSheetOption(
                key: ValueKey('records-filter-due-${due.name}'),
                title: due.label,
                selected: selected == due,
                onPress: () => Navigator.of(sheet).pop((value: due)),
              ),
          ],
        ),
      ],
    ),
  );
  if (picked != null) onSelected(picked.value);
}
