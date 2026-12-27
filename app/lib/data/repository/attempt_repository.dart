import 'dart:convert' show jsonEncode;

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';

import '../db/write_transactions.dart';

import 'attempt_mapping.dart';
import '../../domain/models/answer_draft.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 作答（01 `attempt`）：挂在确定的题目下，一次练习一行。
///
/// 未提交的草稿直接写在同一行的 `answer_text` 里（`submitted_at` 为空），提交时
/// 写入最终答案、用户改判的对错与 `submitted_at`；`feedback` 仅保存模型批改反馈，
/// 借助过提示或讲解时把 `used_hint` 置为 1。
class AttemptRepository {
  AttemptRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static Attempt fromRow(AttemptRow row) => attemptFromFields(
    id: row.id,
    questionId: row.questionId,
    answerText: row.answerText,
    imageHashesJson: row.imageHashesJson,
    approach: row.approach,
    isCorrect: row.isCorrect,
    usedHint: row.usedHint,
    feedback: row.feedback,
    gradingJson: row.gradingJson,
    submittedAt: row.submittedAt,
    createdAt: row.createdAt,
    updatedAt: row.updatedAt,
    deletedAt: row.deletedAt,
  );

  Future<List<Attempt>> forQuestion(String questionId) async {
    final rows = await _db.selectGenerated(
      (db) => db.attemptsForQuestion(questionId).get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  Future<Map<String, Attempt>> currentForAnswer(Iterable<String> ids) async {
    if (ids.isEmpty) return const {};
    final rows = await _db.selectGenerated(
      (db) => db.attemptsForAnswer(jsonEncode(ids.toList())).get(),
    );
    return {for (final row in rows) row.id: fromRow(row)};
  }

  Future<List<Attempt>> submittedForQuestion(
    String questionId, {
    int? limit,
    WriteTransaction? transaction,
  }) async {
    final rows = await writeExecutor(transaction, _db).selectGenerated(
      (db) => db.submittedAttemptsForQuestion(questionId, limit).get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  /// 一段归属时间内已经提交的作答；统计页按它算做题数量与正确率。
  Future<List<Attempt>> submittedBetween(
    DateTime start,
    DateTime endExclusive,
  ) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .submittedAttemptsInRange(
            formatDateTime(start),
            formatDateTime(endExclusive),
          )
          .get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  Future<Attempt?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.attemptById(id).getSingleOrNull(),
    );
    return row == null ? null : fromRow(row);
  }

  Future<Attempt?> openFor(
    String questionId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.openAttemptForQuestion(questionId).getSingleOrNull(),
    );
    return row == null ? null : fromRow(row);
  }

  Future<Attempt?> latestSubmitted(String questionId) async {
    final row = await _db.selectGenerated(
      (db) =>
          db.latestSubmittedAttemptForQuestion(questionId).getSingleOrNull(),
    );
    return row == null ? null : fromRow(row);
  }

  /// 整页题目的最近一次已提交作答，按题目主键索引；一条语句取完。
  Future<Map<String, Attempt>> latestSubmittedByQuestion(
    Iterable<String> questionIds,
  ) async {
    final ids = questionIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final rows = await _db.selectGenerated(
      (db) => db.latestSubmittedAttemptsForQuestions(jsonEncode(ids)).get(),
    );
    return {for (final row in rows) row.questionId: fromRow(row)};
  }

  /// 整页题目当前未提交的草稿，按题目主键索引；一条语句取完。
  Future<Map<String, Attempt>> openByQuestion(
    Iterable<String> questionIds,
  ) async {
    final ids = questionIds.toSet().toList(growable: false);
    if (ids.isEmpty) return const {};
    final rows = await _db.selectGenerated(
      (db) => db.openAttemptsForQuestions(jsonEncode(ids)).get(),
    );
    return {for (final row in rows) row.questionId: fromRow(row)};
  }

  /// 取这道题未提交的作答，没有就建一条；同题并发开始作答只会留下一条草稿。
  Future<Attempt> ensureOpen(
    String questionId, {
    String draftText = '',
    List<String> imageHashes = const [],
    String approach = '',
    WriteTransaction? transaction,
  }) async {
    return _scope(transaction, (txn) async {
      final existing = await txn.executor.selectGenerated(
        (db) => db.openAttemptForQuestion(questionId).getSingleOrNull(),
      );
      if (existing != null) return fromRow(existing);
      final id = newUuidV7();
      await txn.writeSynced(
        'attempt',
        id,
        (db) => db.insertOpenAttempt(
          id,
          questionId,
          draftText,
          jsonEncode(_cleanHashes(imageHashes)),
          approach,
          txn.stamp,
        ),
      );
      final created = await txn.executor.selectGenerated(
        (db) => db.openAttemptForQuestion(questionId).getSingleOrNull(),
      );
      if (created == null) {
        throw StateError('这次作答没有建立草稿，请重新打开题目');
      }
      return fromRow(created);
    });
  }

  /// 用户明确放弃当前草稿时，清除这一行的作答、判定、批改和求助标记。
  /// 已提交的记录和历史提示消息保留。普通重做入口使用 [ensureOpen]。
  Future<Attempt> restartAsRedo(
    String questionId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final existing = await txn.executor.selectGenerated(
      (db) => db.openAttemptForQuestion(questionId).getSingleOrNull(),
    );
    if (existing == null) {
      return ensureOpen(questionId, transaction: txn);
    }
    await txn.writeSynced(
      'attempt',
      existing.id,
      (db) => db.resetOpenAttempt(txn.stamp, existing.id),
    );

    final updated = await txn.executor.selectGenerated(
      (db) => db.attemptById(existing.id).getSingleOrNull(),
    );
    if (updated == null) {
      throw StateError('这次重做没有建立草稿，请重新打开题目');
    }
    return fromRow(updated);
  });

  /// 批改只属于当时的图文。合并旧版的“思路”栏或规范化重复图片不改变内容。
  /// 未识别的扩展字段继续随作答保存，不参与当前判定和建议。
  Future<(String?, String)> _assessmentForAnswer(
    WriteTransaction txn,
    String id,
    String text,
    String approach,
    List<String> images,
  ) async {
    final row = await txn.executor.selectGenerated(
      (db) => db.attemptById(id).getSingleOrNull(),
    );
    if (row == null || row.submittedAt != null) {
      throw StateError('题目或草稿已不可编辑');
    }
    if (row.gradingJson == null && row.feedback.isEmpty) return (null, '');
    final current = fromRow(row);
    final next = current.copyWith(
      answerText: text,
      approach: approach,
      imageHashes: images,
    );
    if (AnswerDraft.forEditing(current) == AnswerDraft.forEditing(next)) {
      return (row.gradingJson, row.feedback);
    }
    final extra = current.grading?.extra;
    if (extra == null) return (row.gradingJson, '');
    return (extra.isEmpty ? null : jsonEncode(extra), '');
  }

  /// 保存整份未提交草稿；空值写回空串，不留下一次已经清掉的内容。
  Future<void> saveDraft(
    String attemptId, {
    required String draftText,
    List<String> imageHashes = const [],
    String approach = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final images = _cleanHashes(imageHashes);
    final (grading, feedback) = await _assessmentForAnswer(
      txn,
      attemptId,
      draftText,
      approach,
      images,
    );
    await txn.writeSynced(
      'attempt',
      attemptId,
      (db) => db.saveOpenAttemptDraft(
        draftText.trim(),
        jsonEncode(images),
        approach.trim(),
        grading,
        feedback,
        txn.stamp,
        attemptId,
      ),
    );
  });

  /// 模型批改结论与反馈；不改写用户改判 `is_correct` 或题目掌握度。
  Future<void> setModelAssessment(
    String attemptId, {
    required AttemptModelResult result,
    String? modelBasis,
    String? firstErrorPoint,
    int? errorLine,
    QuestionMastery? suggestedMastery,
    List<String> suggestedTags = const [],
    String? model,
    String feedback = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final current = await txn.executor.selectGenerated(
      (db) => db.attemptById(attemptId).getSingleOrNull(),
    );
    if (current == null) throw StateError('题目或作答已不可用');
    // 重批会替换整份模型结论。未返回的错点、行号和建议不能沿用上一轮。
    final grading = AttemptGrading(
      result: result,
      basis: modelBasis?.trim().isEmpty ?? true ? null : modelBasis!.trim(),
      firstErrorPoint: firstErrorPoint?.trim().isEmpty ?? true
          ? null
          : firstErrorPoint!.trim(),
      errorLine: errorLine != null && errorLine >= 1 ? errorLine : null,
      suggestedMastery: suggestedMastery,
      suggestedTags: [
        for (final tag in suggestedTags)
          if (tag.trim().isNotEmpty) tag.trim(),
      ],
      model: model,
      gradedAt: txn.now.toUtc(),
      extra: AttemptGrading.decode(current.gradingJson)?.extra ?? const {},
    );
    await txn.writeSynced(
      'attempt',
      attemptId,
      (db) => db.setAttemptModelAssessment(
        jsonEncode(grading.toJson()),
        feedback.trim(),
        txn.stamp,
        attemptId,
      ),
    );
  });

  /// 提交时同样核对最终图文，直接提交不经过自动保存也不能沿用别的答案的批改。
  Future<void> submit(
    String attemptId, {
    required String answerText,
    List<String> imageHashes = const [],
    String approach = '',
    bool? isCorrect,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final images = _cleanHashes(imageHashes);
    final (grading, feedback) = await _assessmentForAnswer(
      txn,
      attemptId,
      answerText,
      approach,
      images,
    );
    await txn.writeSynced(
      'attempt',
      attemptId,
      (db) => db.submitAttempt(
        answerText.trim(),
        jsonEncode(images),
        approach.trim(),
        grading,
        feedback,
        isCorrect,
        txn.stamp,
        attemptId,
      ),
    );
  });

  /// 本次作答借助过提示或讲解；提示正文实际交付后才标记。
  Future<void> markUsedHint(
    String attemptId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.writeSynced(
      'attempt',
      attemptId,
      (db) => db.markAttemptUsedHint(txn.stamp, attemptId),
    );
  });

  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'attempt',
          id,
          (db) => db.softDeleteAttempt(txn.stamp, id),
        );
      });

  Future<void> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'attempt',
          id,
          (db) => db.restoreAttempt(txn.stamp, id),
        );
      });

  /// 去掉空白与重复的附件哈希，保持出现顺序。
  static List<String> _cleanHashes(Iterable<String> hashes) => [
    for (final hash in {for (final hash in hashes) hash.trim()})
      if (hash.isNotEmpty) hash,
  ];
}
