import 'dart:convert';

import '../data/db/write_transactions.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/uuid_v7.dart';
import 'paged_result.dart';
import 'plan_search.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'todo_merge.dart';
import 'user_failure.dart';

/// 首屏待办区块与已完成待办的事项（ADR-0154 决定 3）。
class PlanOverview {
  const PlanOverview({
    required this.items,
    this.goals = const [],
    this.doneItemCount = 0,
  });

  final List<PlanItem> items;
  final List<LearningGoal> goals;
  final int doneItemCount;
}

/// 极简待办事项与学习目标管理（ADR-0121、ADR-0154）。
class PlanService {
  PlanService({
    required this.tasks,
    required this.runtime,
    required this.transactions,
    this.receipts,
  });

  final TaskRepository tasks;
  final ServiceRuntime runtime;
  final WriteTransactions transactions;
  final ActionReceiptRepository? receipts;

  Future<List<LearningGoal>> goals() => tasks.goals();
  Future<List<LearningGoal>> activeGoals() => tasks.activeGoals();

  /// 对话首屏待办区块订阅：未完成的待办与到期题由 [ContinueService] 一起读出，
  /// 这里只负责人工待办这一侧的固定顺序。
  Stream<List<PlanItem>> watchTodo({int limit = 5}) => runtime.watch(
    tables: ScreenTables.planItems,
    read: () => todoItems(limit: limit),
  );

  /// 未完成的待办，按开始日期升序、没有开始日期的排在后面。
  Future<List<PlanItem>> todoItems({int limit = 5}) async {
    if (limit <= 0) return const [];
    final open = await tasks.items(includeDone: false);
    return orderedTodoItems(open).take(limit).toList(growable: false);
  }

  Stream<PlanOverview> watchOverview({PlanFilter filter = PlanFilter.none}) =>
      runtime.watch(
        tables: ScreenTables.planOverview,
        read: () => loadOverview(filter: filter),
      );

  Stream<List<LearningGoal>> watchGoals() =>
      runtime.watch(tables: ScreenTables.goals, read: goals);

  Stream<List<PlanItem>> watchDoneItems({
    int limit = 30,
    PlanFilter filter = PlanFilter.none,
  }) => runtime.watch(
    tables: ScreenTables.planItems,
    read: () => doneItems(limit: limit, filter: filter),
  );

  Future<PlanOverview> loadOverview({
    PlanFilter filter = PlanFilter.none,
  }) async {
    final (items, goals, doneCount) = await (
      tasks.items(status: filter.status, includeDone: false),
      tasks.goals(),
      filter.status == null || filter.status == PlanItemStatus.done
          ? tasks.countDone()
          : Future.value(0),
    ).wait;
    return PlanOverview(items: items, goals: goals, doneItemCount: doneCount);
  }

  Future<List<PlanItem>> doneItems({
    int limit = 30,
    PlanItem? after,
    PlanFilter filter = PlanFilter.none,
  }) {
    if (filter.status != null && filter.status != PlanItemStatus.done) {
      return Future.value(const []);
    }
    return tasks.doneItems(
      limit: limit,
      after: after == null ? null : _doneCursor(after),
    );
  }

  static ({String updatedAt, String id}) _doneCursor(PlanItem item) => (
    updatedAt: item.updatedAt == null ? '' : formatDateTime(item.updatedAt!),
    id: item.id,
  );

  Future<PagedResult<PlanSearchHit>> searchPage(
    PlanSearchQuery query, {
    int offset = 0,
    int pageSize = kSearchPageSize,
  }) async {
    if (query.isEmpty) return const PagedResult<PlanSearchHit>();
    final items = await tasks.searchItems(status: query.status);
    final hits = <PlanSearchHit>[
      for (final item in items)
        if (planSearchMatches(query.keyword, title: item.title))
          PlanSearchHit.item(item),
    ];
    return pagePlanSearchHits(hits, offset: offset, pageSize: pageSize);
  }

  Future<PlanItem?> itemById(String id) => tasks.byId(id);

  Future<WriteResult> addItem({
    String? questionId,
    required String title,
    DateTime? startAt,
  }) {
    return transactions.run((txn) async {
      final id = newUuidV7();
      await tasks.createItem(
        id: id,
        questionId: questionId,
        title: title,
        startAt: startAt,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'add_plan_item',
        summary: '添加待办：${title.trim()}',
        undoPayloadJson: jsonEncode({
          'op': 'undo_create',
          'table': 'plan_item',
          'row_id': id,
        }),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> addGoal({required String title, String? targetDate}) {
    return transactions.run((txn) async {
      final id = newUuidV7();
      await tasks.createGoal(
        id: id,
        title: title,
        targetDate: targetDate,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'add_goal',
        summary: '新建目标：${title.trim()}',
        undoPayloadJson: jsonEncode({
          'op': 'undo_create',
          'table': 'learning_goal',
          'row_id': id,
        }),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> setStatus(String id, PlanItemStatus status) =>
      transactions.run((txn) async {
        final current = await tasks.byId(id, transaction: txn);
        if (current == null) return const WriteResult.skipped('这项事项已不存在');
        if (current.status == status) {
          return const WriteResult.skipped('事项已经是这个状态');
        }
        await tasks.setItemStatus(id, status, transaction: txn);
        await receipts?.create(
          actionKind: 'plan_item_status',
          summary: '${status.label}：${current.title}',
          undoPayloadJson: jsonEncode({
            'op': 'restore_values',
            'table': 'plan_item',
            'row_id': id,
            'values': {'status': current.status.value},
          }),
          transaction: txn,
        );
        return txn.result();
      });

  Future<WriteResult> updateItem({
    required String id,
    required String title,
    String? questionId,
    DateTime? startAt,
  }) {
    return transactions.run((txn) async {
      final current = await tasks.byId(id, transaction: txn);
      if (current == null) return const WriteResult.skipped('这项事项已不存在');
      await tasks.updateItem(
        id,
        title: title,
        questionId: questionId,
        startAt: startAt,
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> deleteItem(String id) => transactions.run((txn) async {
    final current = await tasks.byId(id, transaction: txn);
    if (current == null) return const WriteResult.skipped('这项事项已不存在');
    await tasks.deleteItem(id, transaction: txn);
    await receipts?.create(
      actionKind: 'delete_plan_item',
      summary: '删除待办：${current.title}',
      undoPayloadJson: jsonEncode({
        'op': 'soft_delete',
        'table': 'plan_item',
        'row_id': id,
      }),
      transaction: txn,
    );
    return txn.result();
  });

  Future<WriteResult> updateGoal({
    required String id,
    required String title,
    String? targetDate,
  }) {
    return transactions.run((txn) async {
      final goal = await tasks.goalById(id, transaction: txn);
      if (goal == null) throw const UserFailure('未找到这个目标');
      await tasks.updateGoal(
        id,
        title: title,
        targetDate: targetDate,
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> deleteGoal(String id) => transactions.run((txn) async {
    final goal = await tasks.goalById(id, transaction: txn);
    if (goal == null) return const WriteResult.skipped('这个目标已不存在');
    await tasks.deleteGoal(id, transaction: txn);
    await receipts?.create(
      actionKind: 'delete_goal',
      summary: '删除目标：${goal.title}',
      undoPayloadJson: jsonEncode({
        'op': 'soft_delete',
        'table': 'learning_goal',
        'row_id': id,
      }),
      transaction: txn,
    );
    return txn.result();
  });

  Future<WriteResult> linkTarget(String itemId, {String? questionId}) =>
      transactions.run((txn) async {
        final current = await tasks.byId(itemId, transaction: txn);
        if (current == null) throw const UserFailure('这条事项已不存在');
        final nextQuestion = questionId ?? current.questionId;
        if (nextQuestion == current.questionId) {
          return const WriteResult.skipped('已经关联过这一条内容');
        }
        await txn.updateValues('plan_item', itemId, {
          'question_id': nextQuestion,
        });
        final receiptId = await receipts?.create(
          actionKind: 'link_plan_target',
          summary: '关联学习事项：${current.title}',
          undoPayloadJson: jsonEncode({
            'op': 'restore_values',
            'table': 'plan_item',
            'row_id': itemId,
            'values': {'question_id': current.questionId},
          }),
          transaction: txn,
        );
        return receiptId == null
            ? txn.result()
            : WriteResult.applied(receiptId: receiptId);
      });
}
