import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 学习目标与极简待办（01 `learning_goal` / `plan_item`，ADR-0154 决定 3）。
///
/// 目标只承载名称与可选截止日期；事项只保留题目关联、标题、待办与已完成两态
/// 以及可选开始日期，不再承载目标、讨论、材料、页码、备注与完成时间。
class TaskRepository {
  TaskRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static LearningGoal goalFromRow(LearningGoalRow row) => LearningGoal(
    id: row.id,
    title: row.title,
    targetDate: row.targetDate,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  static PlanItem itemFromRow(PlanItemRow row) => PlanItem(
    id: row.id,
    questionId: row.questionId,
    title: row.title,
    status: PlanItemStatus.fromValue(row.status),
    startAt: optionalDateTime(row.startAt),
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  // ---- 目标 ----

  Future<List<LearningGoal>> activeGoals() async {
    final rows = await _db.selectGenerated((db) => db.activeGoals().get());
    return rows.map(goalFromRow).toList(growable: false);
  }

  Future<List<LearningGoal>> goals() async {
    final rows = await _db.selectGenerated((db) => db.goals().get());
    return rows.map(goalFromRow).toList(growable: false);
  }

  Future<LearningGoal?> goalById(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.goalById(id).getSingleOrNull(),
    );
    return row == null ? null : goalFromRow(row);
  }

  Future<String> createGoal({
    String? id,
    required String title,
    String? targetDate,
    WriteTransaction? transaction,
  }) async {
    final goalId = id ?? newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) =>
            db.insertLearningGoal(goalId, title.trim(), targetDate, txn.stamp),
      );
      await txn.enqueueOutbox('learning_goal', goalId);
    });
    return goalId;
  }

  Future<void> updateGoal(
    String id, {
    required String title,
    String? targetDate,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('learning_goal', id, {
      'title': title.trim(),
      'target_date': targetDate,
    }),
  );

  Future<void> deleteGoal(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeleteLearningGoal(txn.stamp, id),
        );
        await txn.enqueueOutbox('learning_goal', id);
      });

  Future<void> restoreGoal(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.restoreLearningGoal(txn.stamp, id),
        );
        await txn.enqueueOutbox('learning_goal', id);
      });

  // ---- 事项 ----

  Future<List<PlanItem>> items({
    PlanItemStatus? status,
    bool includeDone = false,
    String? startFrom,
    String? startTo,
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final rows = await executor.selectGenerated(
      (db) => db
          .items(status?.value, includeDone ? 1 : 0, startFrom, startTo)
          .get(),
    );
    return rows.map(itemFromRow).toList(growable: false);
  }

  Future<PlanItem?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.itemById(id).getSingleOrNull(),
    );
    return row == null ? null : itemFromRow(row);
  }

  Future<String> createItem({
    String? id,
    String? questionId,
    required String title,
    PlanItemStatus status = PlanItemStatus.todo,
    DateTime? startAt,
    WriteTransaction? transaction,
  }) async {
    final itemId = id ?? newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertPlanItem(
          itemId,
          questionId,
          title.trim(),
          status.value,
          startAt == null ? null : formatDateTime(startAt),
          txn.stamp,
        ),
      );
      await txn.enqueueOutbox('plan_item', itemId);
    });
    return itemId;
  }

  Future<void> updateItem(
    String id, {
    required String title,
    String? questionId,
    DateTime? startAt,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('plan_item', id, {
      'title': title.trim(),
      'question_id': questionId,
      'start_at': startAt == null ? null : formatDateTime(startAt),
    }),
  );

  Future<void> setItemStatus(
    String id,
    PlanItemStatus status, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('plan_item', id, {'status': status.value}),
  );

  Future<void> deleteItem(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeletePlanItem(txn.stamp, id),
        );
        await txn.enqueueOutbox('plan_item', id);
      });

  Future<void> restoreItem(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.restorePlanItem(txn.stamp, id),
        );
        await txn.enqueueOutbox('plan_item', id);
      });

  /// 首页最近开始的一条待办事项。
  Future<PlanItem?> nextDue() async {
    final open = await items(includeDone: false);
    return open.firstOrNull;
  }

  Future<int> countDone() async =>
      await _db.selectGenerated((db) => db.donePlanItemCount().getSingle());

  Future<List<PlanItem>> doneItems({
    int limit = 30,
    ({String updatedAt, String id})? after,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.donePlanItems(after?.updatedAt, after?.id, limit).get(),
    );
    return rows.map(itemFromRow).toList(growable: false);
  }

  Future<List<PlanItem>> searchItems({
    PlanItemStatus? status,
    String? dayStart,
    String? dayEnd,
  }) => items(
    status: status,
    includeDone: status == null || status == PlanItemStatus.done,
    startFrom: dayStart,
    startTo: dayEnd,
  );
}
