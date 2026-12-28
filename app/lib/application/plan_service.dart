import '../data/db/write_transactions.dart';
import '../data/db/undo_changes.dart';
import '../data/repository/action_receipt_repository.dart';
import '../data/repository/task_repository.dart';
import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import '../domain/rules/uuid_v5.dart';
import '../domain/rules/uuid_v7.dart';
import 'paged_result.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';
import 'todo_merge.dart';
import 'user_failure.dart';

/// 用户编辑的同一项内容已在别处修改，供表单保留输入并列出最新值。
final class PlanItemConflict implements Exception {
  const PlanItemConflict(this.current);
  final PlanItem current;
}

/// 极简待办事项与标签管理（ADR-0121、ADR-0154）。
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

  Future<List<Tag>> goals() => tasks.goals();
  Future<List<Tag>> activeGoals() => tasks.activeGoals();

  /// 全部活跃标签；多选标签选择器用它列出常用、非常用与未使用标签。
  Future<List<Tag>> allTags() => tasks.allTags();

  Future<Tag?> tagById(String id) => tasks.goalById(id);

  /// 没有任何活跃关联的标签主键；选择器把它们排在末尾并可删除。
  Future<Set<String>> unusedTagIds() => tasks.unusedTagIds();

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

  /// 展开后只订阅用户已翻到的范围，恢复或撤销时从后面补齐。
  Stream<PagedResult<PlanItem>> watchCompleted({required int limit}) =>
      runtime.watch(
        tables: ScreenTables.planItems,
        read: () async {
          if (limit <= 0) return const PagedResult<PlanItem>();
          final rows = await tasks.completedItems(limit: limit + 1);
          final visible = rows.take(limit).toList(growable: false);
          return PagedResult(
            items: visible,
            hasMore: rows.length > limit,
            nextOffset: visible.length,
          );
        },
      );

  Future<PlanItem?> itemById(String id) => tasks.byId(id);

  Future<WriteResult> addItem({
    String? questionId,
    required String title,
    DateTime? startAt,
  }) {
    return transactions.run((txn) async {
      final id = newUuidV7();
      final undo = UndoChanges(txn);
      undo.created('plan_item', id);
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
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> addGoal({
    required String title,
    String? targetDate,
    bool pinned = true,
  }) {
    return transactions.run((txn) async {
      final id = newUuidV7();
      final undo = UndoChanges(txn);
      undo.created('tag', id);
      await tasks.createGoal(
        id: id,
        title: title,
        targetDate: targetDate,
        pinned: pinned,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'add_goal',
        summary: '新建标签：${title.trim()}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 新建一个标签并直接返回主键；多选标签选择器里“新建标签”使用。
  ///
  /// [pinned] 默认 false：从选择器随手建的细标签不挤进学习库筛选条，需要时再
  /// 在筛选条的面板里设为常用。
  Future<({String id, WriteResult result})> createTag({
    required String title,
    String? targetDate,
    bool pinned = false,
  }) {
    return transactions.run((txn) async {
      final normalized = normalizeKnowledgeTagName(title);
      for (final tag in await tasks.allTags()) {
        if (normalizeKnowledgeTagName(tag.title) == normalized) {
          return (id: tag.id, result: const WriteResult.skipped('已有同名标签'));
        }
      }
      final undo = UndoChanges(txn);
      final id = await tasks.createGoal(
        title: title,
        targetDate: targetDate,
        pinned: pinned,
        transaction: txn,
      );
      undo.created('tag', id);
      final receiptId = await receipts?.create(
        actionKind: 'add_goal',
        summary: '新建标签：${title.trim()}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return (
        id: id,
        result: receiptId == null
            ? await txn.result()
            : WriteResult.applied(receiptId: receiptId),
      );
    });
  }

  Future<WriteResult> setStatus(String id, PlanItemStatus status) =>
      transactions.run((txn) async {
        final current = await tasks.byId(id, transaction: txn);
        if (current == null) return const WriteResult.skipped('这条待办已不存在');
        if (current.status == PlanItemStatus.unknown ||
            status == PlanItemStatus.unknown) {
          return const WriteResult.skipped('当前版本无法修改这条待办的状态');
        }
        if (current.status == status) {
          return const WriteResult.skipped('待办已经是这个状态');
        }
        final undo = UndoChanges(txn);
        await undo.capture('plan_item', id, only: {'status'});
        await tasks.setItemStatus(id, status, transaction: txn);
        await receipts?.create(
          actionKind: 'plan_item_status',
          summary: '${status.label}：${current.title}',
          undoPayloadJson: await undo.encode(),
          transaction: txn,
        );
        return txn.result();
      });

  Future<WriteResult> updateItem({
    required String id,
    required String title,
    String? questionId,
    DateTime? startAt,
    PlanItem? initial,
  }) {
    return transactions.run((txn) async {
      final current = await tasks.byId(id, transaction: txn);
      if (current == null) {
        if (initial != null) throw const UserFailure('这条待办已不存在，请保留需要的内容');
        return const WriteResult.skipped('这条待办已不存在');
      }
      // 只应用表单中真正编辑的字段。不同字段可以合并，同一字段交给用户选择。
      final name = title.trim();
      final nextTitle = initial != null && initial.title == name
          ? current.title
          : name;
      final nextStart = initial != null && initial.startAt == startAt
          ? current.startAt
          : startAt;
      final editTitle = current.title != nextTitle;
      final editStart = current.startAt != nextStart;
      if (initial != null &&
          ((editTitle && current.title != initial.title) ||
              (editStart && current.startAt != initial.startAt))) {
        throw PlanItemConflict(current);
      }
      final target = questionId == current.questionId ? null : questionId;
      if (!editTitle && !editStart && target == null) {
        return const WriteResult.skipped('待办没有变化');
      }
      final undo = UndoChanges(txn);
      await undo.capture(
        'plan_item',
        id,
        only: {if (editTitle) 'title', if (editStart) 'start_at'},
      );
      await tasks.updateItem(
        id,
        title: nextTitle,
        questionId: target,
        startAt: nextStart,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'edit_plan_item',
        summary: '修改待办：$nextTitle',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> deleteItem(String id) => transactions.run((txn) async {
    final current = await tasks.byId(id, transaction: txn);
    if (current == null) return const WriteResult.skipped('这条待办已不存在');
    final undo = UndoChanges(txn);
    await undo.capture('plan_item', id, only: {'deleted_at'});
    await tasks.deleteItem(id, transaction: txn);
    await receipts?.create(
      actionKind: 'delete_plan_item',
      summary: '删除待办：${current.title}',
      undoPayloadJson: await undo.encode(),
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
      if (goal == null) throw const UserFailure('未找到这个标签');
      final undo = UndoChanges(txn);
      await undo.capture('tag', id, only: {'name', 'target_date'});
      await tasks.updateGoal(
        id,
        title: title,
        targetDate: targetDate,
        transaction: txn,
      );
      await receipts?.create(
        actionKind: 'update_goal',
        summary: '修改标签：${title.trim()}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  /// 设为常用或取消常用；只改标签行的 `is_pinned`，关联与截止日期不动。
  Future<WriteResult> setGoalPinned(String id, bool pinned) {
    return transactions.run((txn) async {
      final goal = await tasks.goalById(id, transaction: txn);
      if (goal == null) return const WriteResult.skipped('这个标签已不存在');
      if (goal.isPinned == pinned) {
        return const WriteResult.skipped('标签的常用状态没有变化');
      }
      final undo = UndoChanges(txn);
      await undo.capture('tag', id, only: {'is_pinned'});
      await tasks.setPinned(id, pinned, transaction: txn);
      await receipts?.create(
        actionKind: 'set_goal_pinned',
        summary: pinned ? '设为常用标签：${goal.title}' : '取消常用标签：${goal.title}',
        undoPayloadJson: await undo.encode(),
        transaction: txn,
      );
      return txn.result();
    });
  }

  Future<WriteResult> deleteGoal(String id, {bool onlyIfUnused = false}) =>
      transactions.run((txn) async {
        final goal = await tasks.goalById(id, transaction: txn);
        if (goal == null) return const WriteResult.skipped('这个标签已不存在');
        // 多选页只允许删除未使用的标签。确认期间可能已在另一处关联。
        if (onlyIfUnused &&
            !(await tasks.unusedTagIds(transaction: txn)).contains(id)) {
          return const WriteResult.skipped('标签已在使用，未删除');
        }
        final undo = UndoChanges(txn);
        await undo.capture('tag', id, only: {'deleted_at'});
        await tasks.deleteGoal(id, transaction: txn);
        await receipts?.create(
          actionKind: 'delete_goal',
          summary: '删除标签：${goal.title}',
          undoPayloadJson: await undo.encode(),
          transaction: txn,
        );
        return txn.result();
      });

  Future<WriteResult> linkTarget(String itemId, {String? questionId}) =>
      transactions.run((txn) async {
        final current = await tasks.byId(itemId, transaction: txn);
        if (current == null) throw const UserFailure('这条待办已不存在');
        if (questionId == null ||
            current.targets.any(
              (target) => target.isQuestion && target.id == questionId,
            )) {
          return const WriteResult.skipped('已经关联过这一条内容');
        }
        if (!current.open) throw const UserFailure('待办状态已变化，未关联新题目');
        if (current.hasLinks) throw const UserFailure('待办已有其他关联，原来的关联已保留');
        final undo = UndoChanges(txn);
        await undo.capture('plan_item', itemId, only: {'updated_at'});
        await tasks.linkQuestion(txn, itemId, questionId);
        final receiptId = await receipts?.create(
          actionKind: 'link_plan_target',
          summary: '关联待办：${current.title}',
          undoPayloadJson: await undo.encode(),
          transaction: txn,
        );
        return receiptId == null
            ? txn.result()
            : WriteResult.applied(receiptId: receiptId);
      });
}
