import 'dart:convert' show jsonEncode;

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/sql.dart';
import '../db/write_transactions.dart';

import '../../domain/models/question.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 作答（01 `attempt`）：挂在确定的题目下，一次练习一行。
///
/// 未提交的草稿直接写在同一行的 `draft_text` 里（`submitted_at` 为空），提交时
/// 写入 `answer_text`、对错判断、批改结论与 `submitted_at`；提示层级只记录本次
/// 实际交付的最高等级。
class AttemptRepository {
  AttemptRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static Attempt fromRow(AttemptRow row) => Attempt(
    id: row.id,
    questionId: row.questionId,
    sourceMessageId: row.sourceMessageId,
    answerText: row.answerText,
    draftText: row.draftText,
    solutionNote: row.solutionNote,
    isCorrect: row.isCorrect,
    maxHintLevel: row.maxHintLevel,
    feedback: row.feedback,
    modelResult: row.modelResult == null
        ? null
        : AttemptModelResult.fromValue(row.modelResult),
    modelBasis: row.modelBasis,
    userBasis: row.userBasis,
    redoOfAttemptId: row.redoOfAttemptId,
    submittedAt: optionalDateTime(row.submittedAt),
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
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
    String? sourceMessageId,
    String? redoOfAttemptId,
    String draftText = '',
    String solutionNote = '',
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
          sourceMessageId,
          draftText,
          solutionNote,
          redoOfAttemptId,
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
  /// 同一道题仍只保留一条未提交尝试：已有草稿时在原行上清掉作答、反馈、自评、
  /// 模型批改与提示等级，并记下重做对象；没有草稿时新建一条。草稿正文与旧提示
  /// 消息留在各自的表里，重做只从这一行重新开始。
  Future<Attempt> restartAsRedo(
    String questionId, {
    String? redoOfAttemptId,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final existing = await txn.executor.selectGenerated(
      (db) => db.openAttemptForQuestion(questionId).getSingleOrNull(),
    );
    if (existing == null) {
      return ensureOpen(
        questionId,
        redoOfAttemptId: redoOfAttemptId,
        transaction: txn,
      );
    }
    await updateRow(
      txn.executor,
      'attempt',
      {
        'answer_text': '',
        'draft_text': '',
        'solution_note': '',
        'is_correct': null,
        'max_hint_level': 0,
        'feedback': '',
        'model_result': null,
        'model_basis': null,
        'user_basis': null,
        'redo_of_attempt_id': redoOfAttemptId,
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
    String solutionNote = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.saveOpenAttemptDraft(
        draftText.trim(),
        solutionNote.trim(),
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 模型批改结论；不改变题目的掌握度，掌握度由提交路径统一结算。
  Future<void> setModelAssessment(
    String attemptId, {
    required AttemptModelResult result,
    String? modelBasis,
    String feedback = '',
    bool? isCorrect,
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.setAttemptModelAssessment(
        result.value,
        modelBasis?.trim().isEmpty ?? true ? null : modelBasis!.trim(),
        feedback.trim(),
        isCorrect,
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 用户自己改对错判断与依据；与模型结论分开保存，界面以用户判断为准。
  Future<void> setUserJudgment(
    String attemptId, {
    bool? isCorrect,
    String? userBasis,
    String feedback = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.setAttemptUserJudgment(
        isCorrect,
        userBasis?.trim().isEmpty ?? true ? null : userBasis!.trim(),
        feedback.trim(),
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 提交这次作答：写答案、参考解法、对错、依据与提交时刻，草稿清空。
  Future<void> submit(
    String attemptId, {
    required String answerText,
    String solutionNote = '',
    bool? isCorrect,
    String? userBasis,
    String feedback = '',
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.submitAttempt(
        answerText.trim(),
        solutionNote.trim(),
        isCorrect,
        feedback.trim(),
        userBasis?.trim().isEmpty ?? true ? null : userBasis!.trim(),
        txn.stamp,
        attemptId,
      ),
    );
    await txn.enqueueOutbox('attempt', attemptId);
  });

  /// 本次实际交付的有效提示层级。
  Future<void> raiseHintLevel(
    String attemptId,
    int level, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    await txn.executor.writeGenerated(
      (db) => db.setAttemptMaxHintLevel(
        level.clamp(minHintLevel, maxHintLevelLimit),
        txn.stamp,
        attemptId,
      ),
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
}
