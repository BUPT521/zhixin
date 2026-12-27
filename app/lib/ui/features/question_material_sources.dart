import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/material.dart' show materialPosition;
import '../../domain/models/question.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_sheet.dart';
import '../shared/workspace_widgets.dart';

sealed class QuestionSourceAction {
  const QuestionSourceAction();
}

final class AddQuestionSource extends QuestionSourceAction {
  const AddQuestionSource();
}

final class OpenQuestionSource extends QuestionSourceAction {
  const OpenQuestionSource(this.source);
  final QuestionMaterialSource source;
}

final class RemoveQuestionSource extends QuestionSourceAction {
  const RemoveQuestionSource(this.source);
  final QuestionMaterialSource source;
}

/// 只返回用户点过的出处。查看另一个位置不会改动题目求助所用的页面。
Future<QuestionSourceAction?> showQuestionSources(
  BuildContext context,
  List<QuestionMaterialSource> sources,
) => showZhixinSheet<QuestionSourceAction>(
  context: context,
  title: '材料出处',
  subtitle: '移除出处会保留材料。',
  trailing: Builder(
    builder: (context) => forui.FButton(
      variant: forui.FButtonVariant.ghost,
      mainAxisSize: MainAxisSize.min,
      onPress: () => Navigator.of(context).pop(const AddQuestionSource()),
      child: const Text('添加'),
    ),
  ),
  builder: (context) => ZhixinSheetList(
    children: [
      GroupCard(
        children: [
          for (final source in sources)
            _sourceRow(context, source, current: source == sources.first),
        ],
      ),
    ],
  ),
);

Widget _sourceRow(
  BuildContext context,
  QuestionMaterialSource source, {
  required bool current,
}) {
  final position = materialPosition(source.pageNo);
  final detail = [
    if (position.isNotEmpty) position else source.sourceKind.label,
    if (current && position.isNotEmpty) '题目求助时参考',
    if (source.label.isNotEmpty) source.label,
  ].join(' · ');
  return GroupRow(
    title: source.title,
    subtitle: detail,
    onPress: () => Navigator.of(context).pop(OpenQuestionSource(source)),
    suffix: ZhixinIconButton(
      icon: FLucideIcons.x,
      tooltip: '移除出处《${source.title}》$position',
      onPressed: () => Navigator.of(context).pop(RemoveQuestionSource(source)),
    ),
  );
}
