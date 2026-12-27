import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart' show QuestionView;
import '../../application/user_failure.dart';
import '../../domain/models/evidence.dart';
import '../../domain/models/question.dart' show Attempt;
import '../../domain/rules/question_search.dart';
import '../../domain/rules/time_format.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';
import '../shared/search_result_widgets.dart';
import 'learning_question_parts.dart' show attemptSummary;
import 'learning_question_widgets.dart' show QuizAttemptImages;

/// 查找和记忆共用只读来源。换库、读取失败或题目删除后不沿用旧快照。
Future<T?> _readQuestion<T>(
  BuildContext context,
  String questionId,
  String title,
  Widget Function(BuildContext, QuestionView) body,
) {
  final scope = AppScope.of(context);
  final version = scope.dataVersion.value;
  final stream = scope.chat.learning.watchQuestion(questionId);
  return showZhixinSheet<T>(
    context: context,
    title: title,
    builder: (_) => ValueListenableBuilder<int>(
      valueListenable: scope.dataVersion,
      builder: (_, current, child) =>
          current == version ? child! : const Text('学习数据已更换，请重新查找'),
      child: StreamBuilder<QuestionView>(
        stream: stream,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Text(
              snapshot.error is UserFailure ? '来源已删除' : '暂时无法读取来源，请稍后再试。',
            );
          }
          final view = snapshot.data;
          if (view == null) return const forui.FCircularProgress();
          if (view.question.id != questionId || view.question.deleted) {
            return const Text('来源已删除');
          }
          return body(context, view);
        },
      ),
    ),
  );
}

/// 同一分钟里也能有两次相同的回答。按可见提交的时间从早到晚编号，
/// 只用编号帮助辨认，永远按提交 ID 打开原文。
Map<String, ({int order, Attempt value})> _submissions(QuestionView view) {
  final records = view.attempts.reversed.where(
    (a) => a.questionId == view.question.id && a.submitted && !a.deleted,
  );
  return {
    for (final (index, a) in records.indexed)
      a.id: (order: index + 1, value: a),
  };
}

/// 一处直接打开。多处先分清提交和说话人，再读那一处的上下文。
/// 回看和带入回答共用原文选择。只有一处命中时直接采用这一处。
Future<QuestionMatch?> selectQuestionMatch(
  BuildContext context,
  String questionId,
  List<QuestionMatch> matches,
  String query, {
  String title = '这道题里的原文',
}) async {
  final scope = AppScope.of(context);
  final version = scope.dataVersion.value;
  final selected = matches.length == 1
      ? matches.single
      : await _readQuestion<QuestionMatch>(context, questionId, title, (
          context,
          view,
        ) {
          final question = view.question;
          final fields = questionFields(
            question.storedStem,
            question.referenceSolution,
          );
          final submissions = _submissions(view);
          final now = scope.timePolicy.now;
          final rows = <Widget>[];
          for (final match in matches) {
            final hit = match.hit;
            if (hit.location.questionId != questionId) continue;
            final submission = submissions[hit.location.attemptId];
            final attempt = submission?.value;
            if (hit.kind == EvidenceKind.answer && attempt == null) continue;
            final current = attempt == null
                ? fields
                : answerFields(
                    attempt.answerText,
                    attempt.approach,
                    attempt.feedback,
                  );
            if (current[match.field] != hit.questionFields[match.field]) {
              continue;
            }
            rows.add(
              SearchResultRow(
                key: ValueKey(
                  'question-match-${hit.identity}-${match.field.name}',
                ),
                title: Text(
                  match.label(now, submission: submission?.order),
                  style: context.zhixin.text.labelLarge,
                ),
                subtitle: SearchHighlightText(
                  match.excerpt,
                  query: query,
                  literal: match.literal,
                ),
                onTap: () => Navigator.of(context).pop(match),
              ),
            );
          }
          if (rows.isEmpty) return const Text('来源已变化，请重新查找');
          return ZhixinSheetList(children: rows);
        });
  if (selected == null ||
      !context.mounted ||
      scope.dataVersion.value != version ||
      selected.hit.location.questionId != questionId) {
    return null;
  }
  return selected;
}

/// 返回 true 时才需要调用方打开题目页。
Future<bool> reviewQuestionMatches(
  BuildContext context,
  String questionId,
  List<QuestionMatch> matches,
  String query,
) async {
  final selected = await selectQuestionMatch(
    context,
    questionId,
    matches,
    query,
  );
  if (!context.mounted || selected == null) return false;
  final attemptId = selected.hit.location.attemptId;
  if (attemptId != null) {
    return showAttemptSource(
      context,
      questionId,
      attemptId,
      selected: selected,
      query: query,
    );
  }
  if (selected.field != QuestionField.referenceSolution) return true;
  return await _readQuestion<bool>(context, questionId, '参考解法', (
        context,
        view,
      ) {
        final solution = view.question.referenceSolution;
        if (solution != selected.hit.questionFields[selected.field]) {
          return const Text('参考解法已变化，请重新查找');
        }
        return _sourceContent(context, view, [
          _highlight(solution, query, selected.literal),
        ]);
      }) ??
      false;
}

/// 提交、当时的判断和搭子的意见各自保留。这里不创建尝试，也不保存草稿。
Future<bool> showAttemptSource(
  BuildContext context,
  String questionId,
  String attemptId, {
  QuestionMatch? selected,
  String query = '',
}) async {
  return await _readQuestion<bool>(context, questionId, '当时的作答', (
        context,
        view,
      ) {
        final submission = _submissions(view)[attemptId];
        if (submission == null) return const Text('来源已删除');
        final attempt = submission.value;
        final fields = answerFields(
          attempt.answerText,
          attempt.approach,
          attempt.feedback,
        );
        if (selected != null &&
            fields[selected.field] !=
                selected.hit.questionFields[selected.field]) {
          return const Text('这次作答的内容已变化，请重新查找');
        }
        final theme = context.zhixin;
        final submitted = sourceTime(
          attempt.submittedAt!,
          now: AppScope.of(context).timePolicy.now,
        );
        return _sourceContent(context, view, [
          for (final field in {
            if (selected != null) selected.field,
            ...fields.keys,
          })
            if (fields[field] case final text?) ...[
              Text(field.label, style: theme.text.labelLarge),
              if (field == selected?.field)
                _highlight(text, query, selected!.literal)
              else
                SelectableText(text),
              SizedBox(height: theme.space.sm),
            ],
          if (attempt.imageHashes.isNotEmpty)
            QuizAttemptImages(hashes: attempt.imageHashes),
          Text('当时的判断 · ${attemptSummary(attempt)}'),
          if (attempt.modelResult case final result?)
            Text('AI 批改建议 · ${result.label}'),
          if (attempt.modelBasis case final basis?
              when basis.isNotEmpty && basis != attempt.feedback)
            SelectableText('建议依据 · $basis'),
        ], subtitle: '第 ${submission.order} 次提交 · $submitted');
      }) ??
      false;
}

Widget _highlight(String text, String query, bool literal) => SelectionArea(
  child: SearchHighlightText(
    text,
    query: query,
    literal: literal,
    overflow: TextOverflow.visible,
  ),
);

Widget _sourceContent(
  BuildContext context,
  QuestionView view,
  List<Widget> body, {
  String? subtitle,
}) {
  final theme = context.zhixin;
  return ZhixinSheetList(
    children: [
      Text(
        view.question.displayTitle,
        style: theme.text.labelLarge,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      if (subtitle != null)
        Text(
          subtitle,
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
      SizedBox(height: theme.space.md),
      ...body,
      SizedBox(height: theme.space.md),
      forui.FButton(
        onPress: () => Navigator.of(context).pop(true),
        child: const Text('查看原题'),
      ),
    ],
  );
}
