import 'package:flutter/widgets.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import '../../application/user_failure.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/text.dart';
import '../shared/failure_feedback.dart';
import '../shared/undo_feedback.dart';
import '../design/zhixin_toast.dart';

/// 题目页的“存为笔记”：把题干、最近一次作答、思路与批改要点整理成一份笔记。
///
/// 写入一份 `source_kind=note` 的材料与正文所在的第 1 页，并写一条 `origin`
/// 关联指向这道题（清单 B18、B4）；回执 72 小时内可撤销，撤销之后这份笔记进入
/// 回收站。题目被删除、取不到作答或写库失败时只给一句可行动的说明，不改动题
/// 目、作答与已有材料。题目页只在更多菜单里接这个入口，读取与写入都在这里。
Future<void> openSaveQuestionAsNote(
  BuildContext context,
  String questionId,
) async {
  final scope = AppScope.of(context);
  final QuestionView view;
  try {
    view = await scope.chat.learning.loadQuestion(questionId);
  } on UserFailure catch (error) {
    if (context.mounted) showToast(context, error.message);
    return;
  } catch (error, stack) {
    if (!context.mounted) return;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取这道题',
        kind: 'question_note_read',
        kept: '题目、作答与材料没有改动',
        next: retryAgain,
      ),
    );
    return;
  }
  if (!context.mounted) return;
  final question = view.question;
  final draft = view.openAttempt;
  final hasDraft =
      draft != null &&
      (draft.answerText.trim().isNotEmpty ||
          draft.approach.trim().isNotEmpty ||
          draft.imageHashes.isNotEmpty);
  final attempt = hasDraft
      ? draft
      : view.attempts
            .where((item) => item.submitted && item.deletedAt == null)
            .firstOrNull;
  final title = questionNoteTitle(question);
  final content = questionNoteContent(question, attempt);
  try {
    final written = await scope.library.material.writeNote(
      title: title,
      content: content,
      imageHashes: {...question.imageHashes, ...?attempt?.imageHashes}.toList(),
      goalId: question.goalId,
      originTable: 'question',
      originId: question.id,
      summary: '存为笔记：$title',
    );
    if (!context.mounted) return;
    final receiptId = written.receiptId;
    if (receiptId == null) {
      showToast(context, '已存为笔记，可在学习库 → 材料查看');
      return;
    }
    showActionToast(
      context,
      '已存为笔记，可在学习库 → 材料查看',
      label: '撤销',
      onPressed: () => undoCommitWithFeedback(context, receiptId),
    );
  } catch (error, stack) {
    if (!context.mounted) return;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '存为笔记',
        kind: 'question_save_note',
        kept: '题目、作答与材料没有改动',
        next: retryNext,
      ),
    );
  }
}

/// 笔记标题：题干首个有文字的行；题干为空（图片题）时用“题目笔记”加当天日期。
String questionNoteTitle(Question question) {
  for (final raw in question.stem.split('\n')) {
    final line = raw.trim();
    if (line.isEmpty) continue;
    return truncateCodePoints(line, 40);
  }
  final now = question.updatedAt ?? question.createdAt;
  final date = now == null
      ? ''
      : '${now.year}-${now.month.toString().padLeft(2, '0')}-'
            '${now.day.toString().padLeft(2, '0')}';
  return truncateCodePoints('题目笔记 ${date.trim()}'.trim(), 60);
}

/// 笔记正文：题干、最近一次作答、思路与批改要点。
///
/// 没有作答时只写题干，并说明这份笔记记的是题目本身；作答里的判定按用户改判
/// 后的结论写，批改要点只取模型给出的首个错点、依据与建议掌握度，空着的项目
/// 不写占位。
String questionNoteContent(Question question, Attempt? attempt) {
  final buffer = StringBuffer();
  final stem = question.stem.trim();
  buffer.write('题干\n');
  buffer.write(stem.isEmpty ? '（见附图）' : stem);
  if (attempt == null) {
    buffer.write('\n\n这份笔记记的是题目本身，还没有提交过作答。');
    return buffer.toString();
  }
  final answer = attempt.answerText.trim();
  buffer.write(attempt.submitted ? '\n\n我的作答\n' : '\n\n作答草稿\n');
  buffer.write(
    answer.isEmpty && attempt.imageHashes.isNotEmpty ? '（见附图）' : answer,
  );
  final approach = attempt.approach.trim();
  if (approach.isNotEmpty) {
    buffer.write('\n\n思路\n');
    buffer.write(approach);
  }
  if (!attempt.submitted) return buffer.toString();
  final points = <String>[];
  final modelResult = attempt.modelResult;
  if (modelResult != null && modelResult != AttemptModelResult.unknown) {
    points.add('模型批改：${modelResult.label}');
  }
  final firstError = attempt.firstErrorPoint?.trim() ?? '';
  if (firstError.isNotEmpty) points.add('首个错点：$firstError');
  final basis = attempt.modelBasis?.trim() ?? '';
  if (basis.isNotEmpty) points.add('依据：$basis');
  final feedback = attempt.feedback.trim();
  if (feedback.isNotEmpty) points.add('反馈：$feedback');
  buffer.write('\n\n批改要点\n');
  buffer.write('- 判定：${attempt.judgmentLabel}');
  for (final point in points) {
    buffer.write('\n- $point');
  }
  return buffer.toString();
}
