import 'package:material_ui/material_ui.dart';

import '../../domain/models/question.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../shared/workspace_widgets.dart';

export '../../domain/models/question.dart' show RecordsDueFilter;

/// 掌握度筛选面板：只筛题目，选一项立即生效并收起。
Future<void> showRecordsMasterySheet(
  BuildContext context, {
  required QuestionMastery? selected,
  bool editing = false,
  required ValueChanged<QuestionMastery?> onSelected,
}) async {
  final picked = await showZhixinSheet<({QuestionMastery? value})>(
    context: context,
    title: editing ? '调整掌握度' : '掌握度',
    subtitle: editing
        ? '选择后立即更新复习安排，已掌握的题目不再自动复习。'
        : '只筛学习库里的题目，标签、到期与标签筛选可以同时使用。',
    detents: const [0.6, 0.9],
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            if (!editing)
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

/// 标签筛选面板：选项来自当前已读题目的标签名称（schema 42 起是字符串数组）。
Future<void> showRecordsTagSheet(
  BuildContext context, {
  required List<String> tags,
  required String? selected,
  required ValueChanged<String?> onSelected,
}) async {
  final picked = await showZhixinSheet<({String? value})>(
    context: context,
    title: '标签',
    subtitle: '只筛学习库里的题目；标签随所选标签变化。',
    detents: const [0.6, 0.9],
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('records-filter-tag-all'),
              title: '全部标签',
              selected: selected == null,
              onPress: () => Navigator.of(sheet).pop((value: null)),
            ),
            for (final tag in tags)
              ZhixinSheetOption(
                key: ValueKey('records-filter-tag-$tag'),
                title: tag,
                selected: selected == tag,
                onPress: () => Navigator.of(sheet).pop((value: tag)),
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
