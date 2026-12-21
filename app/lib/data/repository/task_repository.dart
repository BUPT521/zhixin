import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import 'link_repository.dart' as links;
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 标签与极简待办（01 `tag` / `plan_item`，ADR-0154 决定 3、清单 B5）。
///
/// 原“课程”是常用标签：只承载名称与可选截止日期，显示在学习库筛选条上；
/// 事项只保留标题、待办与已完成两态、可选开始日期以及与题目或材料的关联，
/// 关联写在 `link` 表里。
class TaskRepository {
  TaskRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  /// 常用标签按原“课程”的领域模型返回，界面字段保持不变。
  static LearningGoal goalFromRow(TagRow row) => LearningGoal(
    id: row.id,
    title: row.name,
    targetDate: row.targetDate,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  static PlanItem itemFromRow(PlanItemRow row, {String? questionId}) =>
      PlanItem(
        id: row.id,
        questionId: questionId,
        title: row.title,
        status: PlanItemStatus.fromValue(row.status),
        startAt: optionalDateTime(row.startAt),
        createdAt: optionalDateTime(row.createdAt),
        updatedAt: optionalDateTime(row.updatedAt),
        deletedAt: optionalDateTime(row.deletedAt),
      );

  /// 给一批待办补上 `about` 指向的题目。
  Future<List<PlanItem>> _withRelations(
    List<PlanItem> items, {
    WriteTransaction? transaction,
  }) async {
    if (items.isEmpty) return items;
    final executor = writeExecutor(transaction, _db);
    final related = await links.relations(
      executor,
      'plan_item',
      items.map((item) => item.id),
    );
    return [
      for (final item in items)
        PlanItem(
          id: item.id,
          questionId: related[item.id]?.questions.firstOrNull,
          title: item.title,
          status: item.status,
          startAt: item.startAt,
          createdAt: item.createdAt,
          updatedAt: item.updatedAt,
          deletedAt: item.deletedAt,
        ),
    ];
  }

  // ---- 常用标签（原“课程”） ----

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
      await txn.enqueueOutbox('tag', goalId);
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
    (txn) => txn.updateValues('tag', id, {
      'name': title.trim(),
      'target_date': targetDate,
    }),
  );

  Future<void> deleteGoal(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.softDeleteLearningGoal(txn.stamp, id),
        );
        await txn.enqueueOutbox('tag', id);
      });

  Future<void> restoreGoal(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.restoreLearningGoal(txn.stamp, id),
        );
        await txn.enqueueOutbox('tag', id);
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
    return _withRelations(
      rows.map((row) => itemFromRow(row)).toList(growable: false),
      transaction: transaction,
    );
  }

  Future<PlanItem?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.itemById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    final items = await _withRelations([
      itemFromRow(row),
    ], transaction: transaction);
    return items.first;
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
          title.trim(),
          status.value,
          startAt == null ? null : formatDateTime(startAt),
          txn.stamp,
        ),
      );
      if (questionId != null) {
        await links.replaceLinks(txn, 'plan_item', itemId, 'about', {
          ('question', questionId),
        });
      }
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
  }) => _scope(transaction, (txn) async {
    await txn.updateValues('plan_item', id, {
      'title': title.trim(),
      'start_at': startAt == null ? null : formatDateTime(startAt),
    });
    await links.replaceLinks(txn, 'plan_item', id, 'about', {
      if (questionId != null) ('question', questionId),
    });
    await txn.enqueueOutbox('plan_item', id);
  });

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

  /// 一条待办通过 `about` 关联的题目与材料。
  ///
  /// 作答自动完成待办之前用它判断：关联多道题或同时关联材料的待办不随其中
  /// 一道题自动完成（清单 B22）。
  Future<({List<String> questions, int materials})> linksOf(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final related = await links.relations(executor, 'plan_item', [id]);
    final item = related[id];
    return (
      questions: item?.questions ?? const <String>[],
      materials: item?.materials.length ?? 0,
    );
  }
}
