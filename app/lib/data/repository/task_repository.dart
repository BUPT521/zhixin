import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 学习目标与轻量待办（01 `learning_goal` / `plan_item`）。
///
/// 目标只承载标题、说明、状态与可选截止日期；事项可以关联目标、讨论、题目或
/// 材料页，不再承载逐页切片序号与来源类型。
class TaskRepository {
  TaskRepository(this._db, {Clock clock = systemClock}) : _clock = clock;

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
    description: row.description,
    status: LearningGoalStatus.fromValue(row.status),
    targetDate: row.targetDate,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  static PlanItem itemFromRow(PlanItemRow row) => PlanItem(
    id: row.id,
    goalId: row.goalId,
    conversationId: row.conversationId,
    questionId: row.questionId,
    materialId: row.materialId,
    pageNo: row.pageNo,
    title: row.title,
    note: row.note,
    status: PlanItemStatus.fromValue(row.status),
    priority: row.priority,
    estimatedMinutes: row.estimatedMinutes,
    dueAt: optionalDateTime(row.dueAt),
    completedAt: optionalDateTime(row.completedAt),
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  // ---- 目标 ----

  Future<List<LearningGoal>> activeGoals() async {
    final rows = await _db.selectGenerated(
      (db) => db.activeGoals(LearningGoalStatus.active.value).get(),
    );
    return rows.map(goalFromRow).toList(growable: false);
  }

  Future<List<LearningGoal>> goals() async {
    final rows = await _db.selectGenerated(
      (db) => db
          .goals(
            LearningGoalStatus.active.value,
            LearningGoalStatus.paused.value,
            LearningGoalStatus.done.value,
          )
          .get(),
    );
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
    String description = '',
    String? targetDate,
    WriteTransaction? transaction,
  }) async {
    final goalId = id ?? newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertLearningGoal(
          goalId,
          title.trim(),
          description.trim(),
          LearningGoalStatus.active.value,
          targetDate,
          txn.stamp,
        ),
      );
      await txn.enqueueOutbox('learning_goal', goalId);
    });
    return goalId;
  }

  Future<void> updateGoal(
    String id, {
    required String title,
    String description = '',
    String? targetDate,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('learning_goal', id, {
      'title': title.trim(),
      'description': description.trim(),
      'target_date': targetDate,
    }),
  );

  Future<void> setGoalStatus(
    String id,
    LearningGoalStatus status, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('learning_goal', id, {'status': status.value}),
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
    String? goalId,
    PlanItemStatus? status,
    bool includeDone = false,
    bool includeDeferred = true,
    String? dueFrom,
    String? dueTo,
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final rows = await executor.selectGenerated(
      (db) => db
          .items(
            goalId,
            status?.value,
            includeDone ? 1 : 0,
            includeDeferred ? 1 : 0,
            dueFrom,
            dueTo,
          )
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
    String? goalId,
    String? conversationId,
    String? questionId,
    String? materialId,
    int? pageNo,
    required String title,
    String note = '',
    PlanItemStatus status = PlanItemStatus.todo,
    int priority = 0,
    int? estimatedMinutes,
    DateTime? dueAt,
    WriteTransaction? transaction,
  }) async {
    final itemId = id ?? newUuidV7();
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertPlanItem(
          itemId,
          goalId,
          conversationId,
          questionId,
          materialId,
          pageNo,
          title.trim(),
          note.trim(),
          status.value,
          priority,
          estimatedMinutes,
          dueAt == null ? null : formatDateTime(dueAt),
          null,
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
    String? goalId,
    String note = '',
    int priority = 0,
    int? estimatedMinutes,
    DateTime? dueAt,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('plan_item', id, {
      'title': title.trim(),
      'goal_id': goalId,
      'note': note.trim(),
      'priority': priority,
      'estimated_minutes': estimatedMinutes,
      'due_at': dueAt == null ? null : formatDateTime(dueAt),
    }),
  );

  Future<void> setItemStatus(
    String id,
    PlanItemStatus status, {
    DateTime? completedAt,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('plan_item', id, {
      'status': status.value,
      'completed_at': completedAt == null ? null : formatDateTime(completedAt),
    }),
  );

  Future<void> setItemPriority(
    String id,
    int priority, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.updateValues('plan_item', id, {'priority': priority}),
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

  /// 首页最近到期的一条未完成事项（含正在进行、不包含已暂缓）。
  Future<PlanItem?> nextDue() async {
    final open = await items(includeDone: false, includeDeferred: false);
    return open.firstOrNull;
  }

  /// 当前仍在进行中的目标及其下未分配目标的未完成事项。
  Future<List<PlanItem>> openForActiveGoals() async {
    final activeIds = {for (final goal in await activeGoals()) goal.id};
    final open = await items(includeDone: false, includeDeferred: false);
    return [
      for (final item in open)
        if (item.goalId == null || activeIds.contains(item.goalId)) item,
    ];
  }

  Future<PlanItem?> byConversation(String conversationId) async {
    final all = await items(includeDone: true, includeDeferred: true);
    for (final item in all) {
      if (item.conversationId == conversationId) return item;
    }
    return null;
  }

  Future<int> countDone({
    String? goalId,
    bool unassignedOnly = false,
    String? dueFrom,
    String? dueTo,
  }) async {
    final done = await items(
      goalId: unassignedOnly ? null : goalId,
      status: PlanItemStatus.done,
      includeDone: true,
      includeDeferred: true,
      dueFrom: dueFrom,
      dueTo: dueTo,
    );
    if (!unassignedOnly) return done.length;
    return done.where((item) => item.goalId == null).length;
  }

  Future<List<PlanItem>> doneItems({
    int limit = 30,
    ({String completedAt, String id})? after,
    String? goalId,
    bool unassignedOnly = false,
    String? dueFrom,
    String? dueTo,
  }) async {
    final rows = await items(
      goalId: unassignedOnly ? null : goalId,
      status: PlanItemStatus.done,
      includeDone: true,
      includeDeferred: true,
      dueFrom: dueFrom,
      dueTo: dueTo,
    );
    final filtered = unassignedOnly
        ? rows.where((item) => item.goalId == null).toList(growable: false)
        : rows;
    final sorted = [...filtered]
      ..sort((left, right) {
        final leftAt = left.completedAt == null
            ? ''
            : formatDateTime(left.completedAt!);
        final rightAt = right.completedAt == null
            ? ''
            : formatDateTime(right.completedAt!);
        final byTime = rightAt.compareTo(leftAt);
        if (byTime != 0) return byTime;
        return right.id.compareTo(left.id);
      });
    final afterCursor = after;
    final page = afterCursor == null
        ? sorted
        : sorted.where((item) {
            final stamp = item.completedAt == null
                ? ''
                : formatDateTime(item.completedAt!);
            final cmp = stamp.compareTo(afterCursor.completedAt);
            if (cmp < 0) return true;
            if (cmp > 0) return false;
            return item.id.compareTo(afterCursor.id) < 0;
          });
    return page.take(limit).toList(growable: false);
  }

  Future<List<PlanItem>> searchItems({
    String? goalId,
    PlanItemStatus? status,
    String? dayStart,
    String? dayEnd,
  }) => items(
    goalId: goalId,
    status: status,
    includeDone: status == null || status == PlanItemStatus.done,
    includeDeferred: true,
    dueFrom: dayStart,
    dueTo: dayEnd,
  );
}
