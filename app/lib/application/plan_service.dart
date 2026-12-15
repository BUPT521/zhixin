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
import 'user_failure.dart';

/// 安排页的事项与目标。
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

/// 轻量待办事项与学习目标管理（ADR-0121：废除 `study_plan` 逐页计划）。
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
    final range = _filterDayRange(filter);
    final dueFrom = range == null ? null : formatDateTime(range.start);
    final dueTo = range == null ? null : formatDateTime(range.endExclusive);
    final doneCount =
        filter.status == null || filter.status == PlanItemStatus.done
        ? tasks.countDone(
            goalId: filter.goalId,
            unassignedOnly: filter.unassignedOnly,
            dueFrom: dueFrom,
            dueTo: dueTo,
          )
        : Future.value(0);
    final (rawItems, goals, done) = await (
      tasks.items(
        goalId: filter.unassignedOnly ? null : filter.goalId,
        status: filter.status,
        includeDone: false,
        includeDeferred: true,
        dueFrom: dueFrom,
        dueTo: dueTo,
      ),
      tasks.goals(),
      doneCount,
    ).wait;
    final items = filter.unassignedOnly
        ? rawItems.where((item) => item.goalId == null).toList(growable: false)
        : rawItems;
    return PlanOverview(items: items, goals: goals, doneItemCount: done);
  }

  Future<List<PlanItem>> doneItems({
    int limit = 30,
    PlanItem? after,
    PlanFilter filter = PlanFilter.none,
  }) {
    if (filter.status != null && filter.status != PlanItemStatus.done) {
      return Future.value(const []);
    }
    final range = _filterDayRange(filter);
    return tasks.doneItems(
      limit: limit,
      after: after == null ? null : _doneCursor(after),
      goalId: filter.goalId,
      unassignedOnly: filter.unassignedOnly,
      dueFrom: range == null ? null : formatDateTime(range.start),
      dueTo: range == null ? null : formatDateTime(range.endExclusive),
    );
  }

  static ({String completedAt, String id}) _doneCursor(PlanItem item) => (
    completedAt: item.completedAt == null
        ? ''
        : formatDateTime(item.completedAt!),
    id: item.id,
  );

  ({DateTime start, DateTime endExclusive})? _filterDayRange(
    PlanFilter filter,
  ) {
    final day = filter.day;
    return day == null ? null : runtime.policy.naturalDayRange(day);
  }

  Future<PagedResult<PlanSearchHit>> searchPage(
    PlanSearchQuery query, {
    int offset = 0,
    int pageSize = kSearchPageSize,
  }) async {
    if (query.isEmpty) return const PagedResult<PlanSearchHit>();
    final day = query.day;
    final range = day == null ? null : runtime.policy.naturalDayRange(day);
    final items = await tasks.searchItems(
      goalId: query.unassignedOnly ? null : query.goalId,
      status: query.status,
      dayStart: range == null ? null : formatDateTime(range.start),
      dayEnd: range == null ? null : formatDateTime(range.endExclusive),
    );
    final hits = <PlanSearchHit>[
      for (final item in items)
        if ((!query.unassignedOnly || item.goalId == null) &&
            planSearchMatches(
              query.keyword,
              title: item.title,
              note: item.note,
            ))
          PlanSearchHit.item(item),
    ];
    return pagePlanSearchHits(hits, offset: offset, pageSize: pageSize);
  }

  Future<PlanItem?> itemById(String id) => tasks.byId(id);

  Future<WriteResult> addItem({
    String? conversationId,
    String? questionId,
    String? materialId,
    int? pageNo,
    required String title,
    String? goalId,
    String? note,
    DateTime? dueAt,
    int? minutes,
  }) {
    _checkMinutes(minutes);
    return transactions.run((txn) async {
      final id = newUuidV7();
      await tasks.createItem(
        id: id,
        conversationId: conversationId,
        questionId: questionId,
        materialId: materialId,
        pageNo: pageNo,
        title: title,
        goalId: goalId,
        note: note ?? '',
        dueAt: dueAt,
        estimatedMinutes: minutes,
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
        conversationId: conversationId,
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> addGoal({
    required String title,
    String? description,
    String? targetDate,
  }) {
    return transactions.run((txn) async {
      final id = newUuidV7();
      await tasks.createGoal(
        id: id,
        title: title,
        description: description ?? '',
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

  Future<WriteResult> pauseGoal(String id) =>
      _changeGoalStatus(id, LearningGoalStatus.paused);

  Future<WriteResult> resumeGoal(String id) =>
      _changeGoalStatus(id, LearningGoalStatus.active);

  Future<WriteResult> closeGoal(String id) =>
      _changeGoalStatus(id, LearningGoalStatus.done);

  Future<WriteResult> _changeGoalStatus(String id, LearningGoalStatus status) {
    return transactions.run((txn) async {
      final goal = await tasks.goalById(id, transaction: txn);
      if (goal == null) return const WriteResult.skipped('这个目标已不存在');
      if (goal.status == status) {
        return const WriteResult.skipped('目标已经是这个状态');
      }
      await tasks.setGoalStatus(id, status, transaction: txn);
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
        final completedAt = status == PlanItemStatus.done
            ? runtime.policy.now
            : null;
        await tasks.setItemStatus(
          id,
          status,
          completedAt: completedAt,
          transaction: txn,
        );
        await receipts?.create(
          actionKind: 'plan_item_status',
          summary: '${status.label}：${current.title}',
          undoPayloadJson: jsonEncode({
            'op': 'restore_values',
            'table': 'plan_item',
            'row_id': id,
            'values': {
              'status': current.status.value,
              'completed_at': current.completedAt == null
                  ? null
                  : formatDateTime(current.completedAt!),
            },
          }),
          transaction: txn,
        );
        return txn.result();
      });

  Future<WriteResult> setPriority(String id, int priority) =>
      transactions.run((txn) async {
        await tasks.setItemPriority(id, priority, transaction: txn);
        return txn.result();
      });

  Future<WriteResult> updateItem({
    required String id,
    required String title,
    String? goalId,
    String? note,
    DateTime? dueAt,
    int? estimatedMinutes,
  }) {
    return transactions.run((txn) async {
      final current = await tasks.byId(id, transaction: txn);
      if (current == null) return const WriteResult.skipped('这项事项已不存在');
      _checkMinutes(estimatedMinutes);
      await tasks.updateItem(
        id,
        title: title,
        goalId: goalId,
        note: note ?? '',
        dueAt: dueAt,
        estimatedMinutes: estimatedMinutes,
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
    String? description,
    String? targetDate,
  }) {
    return transactions.run((txn) async {
      final goal = await tasks.goalById(id, transaction: txn);
      if (goal == null) throw const UserFailure('未找到这个目标');
      await tasks.updateGoal(
        id,
        title: title,
        description: description ?? '',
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

  Future<WriteResult> linkTarget(
    String itemId, {
    String? questionId,
    String? conversationId,
  }) => transactions.run((txn) async {
    final current = await tasks.byId(itemId, transaction: txn);
    if (current == null) throw const UserFailure('这条事项已不存在');
    final nextQuestion = questionId ?? current.questionId;
    final nextConversation = conversationId ?? current.conversationId;
    if (nextQuestion == current.questionId &&
        nextConversation == current.conversationId) {
      return const WriteResult.skipped('已经关联过这一条内容');
    }
    await txn.updateValues('plan_item', itemId, {
      'question_id': nextQuestion,
      'conversation_id': nextConversation,
    });
    final receiptId = await receipts?.create(
      actionKind: 'link_plan_target',
      summary: '关联学习事项：${current.title}',
      undoPayloadJson: jsonEncode({
        'op': 'restore_values',
        'table': 'plan_item',
        'row_id': itemId,
        'values': {
          'question_id': current.questionId,
          'conversation_id': current.conversationId,
        },
      }),
      transaction: txn,
    );
    return receiptId == null
        ? txn.result()
        : WriteResult.applied(receiptId: receiptId);
  });

  static void _checkMinutes(int? minutes) {
    if (minutes == null) return;
    if (minutes < 5 || minutes > 240) {
      throw const UserFailure('预计时长在 5 到 240 分钟之间');
    }
  }
}
