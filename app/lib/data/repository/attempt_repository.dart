import 'dart:convert' show jsonEncode;

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/sql.dart';
import '../db/write_transactions.dart';

import 'attempt_mapping.dart';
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
      await txn.executor.writeGenerated(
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
      await txn.enqueueOutbox('attempt', created.id);
      return fromRow(created);
    });
  }

  /// 把这道题当前的开放草稿转成一次新的独立重做。
  ///
  /// 同一道题仍只保留一条未提交尝试：已有草稿时在原行上清掉作答、反馈、用户改判
  /// 的对错与模型批改；没有草稿时新建一条。草稿正文与旧提示消息留在各自的表里，
  /// 重新开始只从这一行重新来。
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
    await updateRow(
      txn.executor,
      'attempt',
      {
        'answer_text': '',
        'image_hashes_json': '[]',
        'approach': '',
        'is_correct': null,
        'used_hint': 0,
        'feedback': '',
        'grading_json': null,
        'submitted_at': null,
        'updated_at': txn.stamp,
      },
      where: 'id = ? AND deleted_at IS NULL',
      whereArgs: [existing.id],
    );
    txn.touchTable('attempt');
    await txn.enqueueOutbox('attempt', existing.id);
    final updated = await txn.executor.selectGenerated(
      (db) => db.attemptById(existing.id).getSingleOrNull(),
    );
    if (updated == null) {
      throw StateError('这次重做没有建立草稿，请重新打开题目');
    }
    return fromRow(updated);
  });

  /// 保存整份未提交草稿；空值写回空串，不留下一次已经清掉的内容。
  Future<void> saveDraft(
    String attemptId, {
    required String draftText,
    List<String> imageHashes = const [],
    String approach = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.saveOpenAttemptDraft(
        draftText.trim(),
        jsonEncode(_cleanHashes(imageHashes)),
        approach.trim(),
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 模型批改结论与反馈；不改写用户改判 `is_correct` 或题目掌握度。
  Future<void> setModelAssessment(
    String attemptId, {
    required AttemptModelResult result,
    String? modelBasis,
    String? firstErrorPoint,
    QuestionMastery? suggestedMastery,
    List<String> suggestedTags = const [],
    String? model,
    String feedback = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final current = await txn.executor.selectGenerated(
      (db) => db.attemptById(attemptId).getSingleOrNull(),
    );
    final change = AttemptGrading(
      result: result,
      basis: modelBasis?.trim().isEmpty ?? true ? null : modelBasis!.trim(),
      firstErrorPoint: firstErrorPoint?.trim().isEmpty ?? true
          ? null
          : firstErrorPoint!.trim(),
      suggestedMastery: suggestedMastery,
      suggestedTags: [
        for (final tag in suggestedTags)
          if (tag.trim().isNotEmpty) tag.trim(),
      ],
      model: model,
      gradedAt: txn.now.toUtc(),
    );
    final grading =
        (AttemptGrading.decode(current?.gradingJson) ?? const AttemptGrading())
            .merge(change);
    await txn.executor.writeGenerated(
      (db) => db.setAttemptModelAssessment(
        jsonEncode(grading.toJson()),
        feedback.trim(),
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 用户自己改对错判断；与模型批改结论 `model_result` 分开保存。
  Future<void> setUserJudgment(
    String attemptId, {
    bool? isCorrect,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.setAttemptUserJudgment(isCorrect, txn.stamp, attemptId),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 提交这次作答：写最终答案、思路、图片、用户改判的对错与提交时刻，保留模型批改反馈。
  Future<void> submit(
    String attemptId, {
    required String answerText,
    List<String> imageHashes = const [],
    String approach = '',
    bool? isCorrect,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.submitAttempt(
        answerText.trim(),
        jsonEncode(_cleanHashes(imageHashes)),
        approach.trim(),
        isCorrect,
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 本次作答借助过提示或讲解；提示正文实际交付后才标记。
  Future<void> markUsedHint(
    String attemptId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.markAttemptUsedHint(txn.stamp, attemptId),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  Future<void> delete(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeleteAttempt(txn.stamp, id),
        );
        await txn.enqueueOutbox('attempt', id);
      });

  Future<void> restore(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.restoreAttempt(txn.stamp, id),
        );
        await txn.enqueueOutbox('attempt', id);
      });

  /// 去掉空白与重复的附件哈希，保持出现顺序。
  static List<String> _cleanHashes(Iterable<String> hashes) => [
    for (final hash in {for (final hash in hashes) hash.trim()})
      if (hash.isNotEmpty) hash,
  ];
}
