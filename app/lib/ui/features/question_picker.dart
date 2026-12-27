import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/text.dart';
import '../design/theme.dart';
import 'navigation.dart';
import '../design/zhixin_ticks.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/image_preview.dart';
import '../shared/workspace_widgets.dart';

const _proposalHint = '这条建议会关联到原题，已有作答会保留。';

/// 返回时取消本次操作，空字符串表示另存新题，其余值为选中的原题编号。
Future<String?> chooseDuplicateQuestion(
  BuildContext context,
  List<Question> candidates,
  String stem, {
  bool fromProposal = false,
}) {
  if (!context.mounted) return Future.value();
  return showTaskPage<String>(
    context: context,
    title: '发现可能重复的题目',
    subtitle: fromProposal ? _proposalHint : '选择原题可继续作答，本次录入的内容不会保存。',
    builder: (sheet) => Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(child: QuestionPicker(questions: candidates)),
        forui.FButton(
          onPress: () => Navigator.of(sheet).pop(''),
          child: const Text('另存为新题'),
        ),
      ],
    ),
  );
}

/// 选一道已有题目，供题目提案“追加到已有题目”使用（02 第 3.2 节）。
///
/// 打开时读一次题库，按题干在本机过滤，不调用模型，也不改任何数据；返回选中
/// 题目的编号，取消或题库为空时返回空。[proposalStem] 只用来写页面说明，让
/// 用户对照着找原题。
Future<String?> showQuestionPicker(
  BuildContext context, {
  required String proposalStem,
}) async {
  final List<Question> questions;
  try {
    questions = await AppScope.of(context).chat.learning.listQuestions();
  } catch (error, stack) {
    if (!context.mounted) return null;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取题库',
        kind: 'question_picker_read',
        next: retryReopen,
      ),
    );
    return null;
  }
  if (!context.mounted) return null;
  if (questions.isEmpty) {
    showToast(context, '还没有可选的题目，请先保存为新题');
    return null;
  }
  final stem = proposalStem.trim();
  return showTaskPage<String>(
    context: context,
    title: '追加到哪道题',
    subtitle: stem.isEmpty
        ? _proposalHint
        : '“${_clip(stem, 24)}”\n$_proposalHint',
    builder: (_) => QuestionPicker(questions: questions),
  );
}

String _clip(String text, int max) {
  final flat = text.replaceAll(RegExp(r'\s+'), ' ');
  return truncateCodePoints(flat, max);
}

/// 题目候选：按题干与标签在本机过滤，输入变化即时生效。
class QuestionPicker extends StatefulWidget {
  const QuestionPicker({super.key, required this.questions});

  /// 打开页面时读到的题目，按题库默认顺序（最近更新在前）列出。
  final List<Question> questions;

  @override
  State<QuestionPicker> createState() => _QuestionPickerState();
}

class _QuestionPickerState extends State<QuestionPicker> {
  final TextEditingController _query = TextEditingController();
  String _applied = '';

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  static final _whitespace = RegExp(r'\s+');
  static String _normalize(String text) =>
      text.toLowerCase().replaceAll(_whitespace, '');

  List<Question> get _matches {
    final query = _normalize(_applied);
    if (query.isEmpty) return widget.questions;
    return [
      for (final question in widget.questions)
        if (_normalize(question.title).contains(query) ||
            _normalize(question.stem).contains(query) ||
            question.tags.any((tag) => _normalize(tag.title).contains(query)))
          question,
    ];
  }

  void _apply(String text) => setState(() => _applied = text.trim());

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final matches = _matches;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZhixinSearchField(
          key: const ValueKey('question-picker-search'),
          controller: _query,
          hint: '查找标题、题干或标签',
          onChanged: _apply,
          onSubmitted: _apply,
          onCleared: () => _apply(''),
        ),
        SizedBox(height: theme.space.gap),
        Flexible(
          child: matches.isEmpty
              ? SingleChildScrollView(
                  primary: true,
                  child: EmptyState(
                    icon: FLucideIcons.searchX,
                    title: '没有找到匹配的题目',
                    action: forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () {
                        _query.clear();
                        _apply('');
                      },
                      child: const Text('清除查询'),
                    ),
                  ),
                )
              : ListView.builder(
                  key: const ValueKey('question-picker-list'),
                  primary: true,
                  shrinkWrap: true,
                  padding: EdgeInsets.zero,
                  itemCount: matches.length,
                  itemBuilder: (context, index) => GroupCardSlice(
                    index: index,
                    count: matches.length,
                    child: _row(theme, matches[index]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _row(ZhixinTheme theme, Question question) {
    final tags = question.tagNames.join('、');
    final path = question.imageHashes.isEmpty
        ? null
        : AppScope.of(context).paths.resolveImage(question.imageHashes.first);
    return GroupRow(
      leading: path == null
          ? null
          : SuppressRowHighlight(
              child: GestureDetector(
                onTap: () => showImagePreview(context, path),
                child: PressFeedback.scale(
                  child: ImageThumbnail(path: path, width: 48, height: 48),
                ),
              ),
            ),
      key: ValueKey('question-picker-${question.id}'),
      title: question.displayTitle,
      subtitleWidget: !question.mastery.isRated && tags.isEmpty
          ? null
          : Row(
              children: [
                if (question.mastery.isRated) ...[
                  ZhixinMasteryTicks(
                    mastery: question.mastery,
                    compact: true,
                    width: 8,
                  ),
                  SizedBox(width: theme.space.xs),
                ],
                Flexible(
                  child: Text(
                    [
                      if (question.mastery.isRated) question.mastery.label,
                      if (tags.isNotEmpty) tags,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
      onPress: () => Navigator.of(context).pop(question.id),
    );
  }
}
