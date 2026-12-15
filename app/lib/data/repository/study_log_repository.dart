import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 学习时长记录（01 `study_log`）。
///
/// 三轨记录真实投入：`active` 由前台活跃心跳按节流累计，`focus` 由显式专注
/// 计时器结算，`manual` 由用户补录；专注计时运行期间不得再写活跃心跳，避免
/// 同一段时间被算两次（ADR-0123 决定第 5 条）。
class StudyLogRepository {
  StudyLogRepository(this._db, {Clock clock = systemClock}) : _clock = clock;

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static StudyLog fromRow(StudyLogRow row) => StudyLog(
    id: row.id,
    goalId: row.goalId,
    materialId: row.materialId,
    conversationId: row.conversationId,
    questionId: row.questionId,
    mode: StudyLogMode.fromValue(row.mode),
    startedAt: requiredDateTime(row.startedAt),
    endedAt: requiredDateTime(row.endedAt),
    durationSeconds: row.durationSeconds,
    note: row.note,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  Future<StudyLog?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.studyLogById(id).getSingleOrNull(),
    );
    return row == null ? null : fromRow(row);
  }

  /// 写入一段学习时长；时长必须为正，[endedAt] 不早于 [startedAt]。
  Future<String> insert({
    String? goalId,
    String? materialId,
    String? conversationId,
    String? questionId,
    required StudyLogMode mode,
    required DateTime startedAt,
    required DateTime endedAt,
    required int durationSeconds,
    String note = '',
    WriteTransaction? transaction,
  }) async {
    if (durationSeconds <= 0) throw ArgumentError('学习时长必须大于零');
    final id = newUuidV7();
    await _scope(
      transaction,
      (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.insertStudyLog(
            id,
            goalId,
            materialId,
            conversationId,
            questionId,
            mode.value,
            formatDateTime(startedAt),
            formatDateTime(endedAt),
            durationSeconds,
            note.trim(),
            txn.stamp,
          ),
        );
        await txn.enqueueOutbox('study_log', id);
      },
    );
    return id;
  }

  /// 活跃心跳把当前这一条继续往后延：结束时间与累计秒数一起更新。
  Future<void> extendActive(
    String id, {
    required DateTime endedAt,
    required int durationSeconds,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('study_log', id, {
      'ended_at': formatDateTime(endedAt),
      'duration_seconds': durationSeconds,
    }),
  );

  /// 区间内的记录：与 `[from, to)` 有交集的都算，按开始时间倒序。
  Future<List<StudyLog>> inRange({
    DateTime? from,
    DateTime? to,
    String? goalId,
    StudyLogMode? mode,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db
          .studyLogsInRange(
            from == null ? null : formatDateTime(from),
            to == null ? null : formatDateTime(to),
            goalId,
            mode?.value,
          )
          .get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  Future<void> delete(
    String id, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.softDeleteStudyLog(txn.stamp, id),
      );
      await txn.enqueueOutbox('study_log', id);
    },
  );

  Future<void> restore(
    String id, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.restoreStudyLog(txn.stamp, id),
      );
      await txn.enqueueOutbox('study_log', id);
    },
  );
}
