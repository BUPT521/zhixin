import 'dart:convert';

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import 'link_repository.dart' as links;
import '../../domain/models/material.dart' show MaterialSourceKind;
import '../../domain/models/question.dart' show QuestionText;
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 标签与极简待办（01 `tag` / `plan_item`，ADR-0154 决定 3、清单 B5）。
///
/// 常用标签是原来课程一级的分组：只承载名称与可选截止日期，显示在学习库筛选条上；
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

  /// 常用标签按原课程的领域模型返回，界面字段保持不变。
  static Tag goalFromRow(TagRow row) => Tag(
    id: row.id,
    title: row.name,
    targetDate: row.targetDate,
    isPinned: row.isPinned,
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  static PlanItem itemFromRow(
    PlanItemRow row, {
    List<PlanTarget?> targets = const [],
  }) => PlanItem(
    id: row.id,
    targets: List.unmodifiable(targets.nonNulls),
    hasUnavailableTargets: targets.contains(null),
    title: row.title,
    status: PlanItemStatus.fromValue(row.status),
    startAt: _planStartAt(row.startAt),
    createdAt: optionalDateTime(row.createdAt),
    updatedAt: optionalDateTime(row.updatedAt),
    deletedAt: optionalDateTime(row.deletedAt),
  );

  /// 每批待办只查一次关联。暂时读不到目标时用空值保留这条关联，不能按无关联处理。
  Future<Map<String, List<PlanTarget?>>> _targets(
    RawExecutor executor,
    List<String> ids,
  ) async {
    if (ids.isEmpty) return const {};
    final related = <String, List<PlanTarget?>>{};
    final rows = await executor.selectGenerated(
      (db) => db.planTargets(jsonEncode(ids)).get(),
    );
    for (final row in rows) {
      final targets = related.putIfAbsent(row.sourceId, () => []);
      if (row.questionId case final id?) {
        final text = QuestionText.decode(row.questionText ?? '');
        final name = text.title.isEmpty ? text.stem.trim() : text.title;
        targets.add(PlanTarget.question(id, name));
      } else if (row.materialId case final id?) {
        targets.add(
          PlanTarget.material(
            id,
            row.materialTitle ?? '',
            pageNo: row.pageNo,
            isFragment: row.materialKind == MaterialSourceKind.docx.value,
          ),
        );
      } else {
        targets.add(null);
      }
    }
    return related;
  }

  // ---- 常用标签（原课程） ----

  Future<List<Tag>> activeGoals() async {
    final rows = await _db.selectGenerated((db) => db.activeGoals().get());
    return rows.map(goalFromRow).toList(growable: false);
  }

  Future<List<Tag>> goals() async {
    final rows = await _db.selectGenerated((db) => db.goals().get());
    return rows.map(goalFromRow).toList(growable: false);
  }

  /// 全部活跃标签，常用在前、名称升序；多选标签选择器与“未使用标签”使用。
  Future<List<Tag>> allTags() async {
    final rows = await _db.selectGenerated((db) => db.allActiveTags().get());

    return rows.map(goalFromRow).toList(growable: false);
  }

  /// 没有任何活跃关联的标签主键；选择器把它们排在末尾并允许删除。
  Future<Set<String>> unusedTagIds({WriteTransaction? transaction}) async {
    final rows = await writeExecutor(
      transaction,
      _db,
    ).selectGenerated((db) => db.unusedTagIds().get());

    return rows.toSet();
  }

  /// 最近使用的标签，按更新时间倒序，最多 [limit] 个。
  ///
  /// 模型上下文的 `system.tags_header` 只列这一批，几百个细标签不整份送进去。
  Future<List<Tag>> recentTags({int limit = 20}) async {
    if (limit <= 0) return const [];
    final rows = await _db.selectGenerated((db) => db.recentTags(limit).get());

    return rows.map(goalFromRow).toList(growable: false);
  }

  /// 普通标签只提供名称。当前标签和常用标签还提供截止日期，复核时不扩大到其他标签。
  Future<bool> tagsCurrentForAnswer({
    required Tag? goal,
    required List<Tag> goals,
    required List<Tag> recent,
  }) async {
    final ids = {
      if (goal != null) goal.id,
      for (final tag in [...goals, ...recent]) tag.id,
    };
    if (ids.isEmpty) return true;
    final rows = await _db.selectGenerated(
      (db) => db.tagsForAnswer(jsonEncode(ids.toList())).get(),
    );
    if (rows.length != ids.length) return false;
    final current = {for (final row in rows) row.id: row};
    for (final tag in [?goal, ...goals]) {
      final row = current[tag.id]!;
      if (row.name != tag.title ||
          row.targetDate != tag.targetDate ||
          (tag.isPinned && !row.isPinned)) {
        return false;
      }
    }
    return recent.every(
      (tag) => current[tag.id]!.name.trim() == tag.title.trim(),
    );
  }

  Future<Tag?> goalById(String id, {WriteTransaction? transaction}) async {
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
    bool pinned = true,
    WriteTransaction? transaction,
  }) async {
    if (id != null) {
      await _scope(transaction, (txn) async {
        await txn.writeSynced(
          'tag',
          id,
          (db) => db.insertLearningGoal(
            id,
            title.trim(),
            targetDate,
            pinned,
            txn.stamp,
          ),
        );
      });
      return id;
    }
    // 不带主键时按规范化名称复用活跃标签（清单 B5）：同名新建得到同一行，
    // 该名称的 UUIDv5 已被改名或删除的标签占用时由 ensureTag 改用 UUIDv7。
    return _scope(
      transaction,
      (txn) =>
          links.ensureTag(txn, title, pinned: pinned, targetDate: targetDate),
    );
  }

  /// 设为常用或取消常用；常用标签显示在学习库筛选条上（清单 B5）。
  Future<void> setPinned(
    String id,
    bool pinned, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.writeSynced(
      'tag',
      id,
      (db) => db.setTagPinned(pinned, txn.stamp, id),
    ),
  );

  Future<void> updateGoal(
    String id, {
    required String title,
    String? targetDate,
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.writeSynced(
      'tag',
      id,
      (db) => db.updateLearningGoal(title.trim(), targetDate, txn.stamp, id),
    ),
  );

  Future<void> deleteGoal(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'tag',
          id,
          (db) => db.softDeleteLearningGoal(txn.stamp, id),
        );
      });

  Future<void> restoreGoal(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'tag',
          id,
          (db) => db.restoreLearningGoal(txn.stamp, id),
        );
      });

  // ---- 事项 ----

  /// 按最近修改顺序读取已完成的待办及其关联，不推断具体的完成时刻。
  Future<List<PlanItem>> completedItems({required int limit}) async {
    if (limit <= 0) return const [];
    final rows = await _db.selectGenerated(
      (db) => db.completedItems(limit).get(),
    );
    return _withTargets(_db, rows);
  }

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
    final items = await _withTargets(executor, rows);
    // 只选日期的开始时间在库里是 `YYYY-MM-DD`，排在时刻写法之前时文本比较
    // 不一定等于真实先后（例如本地零点落在前一个 UTC 日期），这里按读回的
    // 时间重排一遍，日期按当天开始处理（清单 B10）。
    return items..sort(_byItemOrder);
  }

  Future<List<PlanItem>> _withTargets(
    RawExecutor executor,
    List<PlanItemRow> rows,
  ) async {
    final related = await _targets(executor, [for (final row in rows) row.id]);
    return [
      for (final row in rows)
        itemFromRow(row, targets: related[row.id] ?? const []),
    ];
  }

  /// 只复核本轮实际列出的待办，不因清单中的其他事项变化而中断回答。
  Future<bool> currentForAnswer(
    Iterable<PlanItem> selected, {
    required bool Function(PlanItem) includes,
  }) async {
    final expected = {for (final item in selected) item.id: item};
    if (expected.isEmpty) return true;
    final rows = await _db.selectGenerated(
      (db) => db.openItemsForAnswer(jsonEncode(expected.keys.toList())).get(),
    );
    if (rows.length != expected.length) return false;
    final current = await _withTargets(_db, rows);
    return current.every((item) {
      final original = expected[item.id]!;
      return item.title == original.title &&
          item.startAt == original.startAt &&
          includes(item);
    });
  }

  Future<PlanItem?> byId(String id, {WriteTransaction? transaction}) async {
    final executor = writeExecutor(transaction, _db);
    final row = await executor.selectGenerated(
      (db) => db.itemById(id).getSingleOrNull(),
    );
    if (row == null) return null;
    final related = await _targets(executor, [id]);
    return itemFromRow(row, targets: related[id] ?? const []);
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
      await txn.writeSynced(
        'plan_item',
        itemId,
        (db) => db.insertPlanItem(
          itemId,
          title.trim(),
          status.value,
          _planStartText(startAt),
          txn.stamp,
        ),
      );
      if (questionId != null) {
        await links.replaceLinks(txn, 'plan_item', itemId, 'about', {
          ('question', questionId),
        });
      }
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
    await txn.writeSynced(
      'plan_item',
      id,
      (db) => db.updatePlanItem(
        title.trim(),
        _planStartText(startAt),
        txn.stamp,
        id,
      ),
    );
    // 名称和时间编辑不涉及关联，保留已有的题目、材料等全部目标。
    if (questionId != null) {
      await links.replaceLinks(txn, 'plan_item', id, 'about', {
        ('question', questionId),
      });
    }
  });

  Future<void> linkQuestion(
    WriteTransaction txn,
    String id,
    String questionId,
  ) async {
    await links.putLink(txn, 'about', 'plan_item', id, 'question', questionId);
    await txn.writeSynced(
      'plan_item',
      id,
      (db) => db.touchPlanItem(txn.stamp, id),
    );
  }

  Future<void> setItemStatus(
    String id,
    PlanItemStatus status, {
    WriteTransaction? transaction,
  }) => _scope(
    transaction,
    (txn) => txn.writeSynced(
      'plan_item',
      id,
      (db) => db.setPlanItemStatus(status.value, txn.stamp, id),
    ),
  );

  Future<void> deleteItem(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'plan_item',
          id,
          (db) => db.softDeletePlanItem(txn.stamp, id),
        );
      });

  Future<void> restoreItem(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.writeSynced(
          'plan_item',
          id,
          (db) => db.restorePlanItem(txn.stamp, id),
        );
      });

  /// 首页最近开始的一条待办事项。
  Future<PlanItem?> nextDue() async {
    final open = await items(includeDone: false);
    return open.firstOrNull;
  }

  /// 作答只完成单独关联本题的待办。先取候选编号，再批量核对仍有效的题目和材料。
  Future<List<String>> todosForSingleQuestion(
    String questionId, {
    WriteTransaction? transaction,
  }) async {
    final executor = writeExecutor(transaction, _db);
    final ids = await executor.selectGenerated(
      (db) => db.openItemIdsForQuestion(questionId).get(),
    );
    final related = await _targets(executor, ids);
    return [
      for (final id in ids)
        if (related[id] case [final target?])
          if (target.isQuestion && target.id == questionId) id,
    ];
  }

  /// 未完成与已完成混排时的固定顺序：待办在前、没有开始时间的在后、开始时间
  /// 升序，同一时刻按更新时间倒序、编号倒序；与 drift 查询里的 ORDER BY 一致。
  static int _byItemOrder(PlanItem left, PlanItem right) {
    final byStatus = _statusRank(left).compareTo(_statusRank(right));
    if (byStatus != 0) return byStatus;
    final leftAt = left.startAt;
    final rightAt = right.startAt;
    if (leftAt == null && rightAt != null) return 1;
    if (leftAt != null && rightAt == null) return -1;
    if (leftAt != null && rightAt != null) {
      final byStart = leftAt.compareTo(rightAt);
      if (byStart != 0) return byStart;
    }
    final leftUpdated =
        left.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final rightUpdated =
        right.updatedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final byUpdated = rightUpdated.compareTo(leftUpdated);
    if (byUpdated != 0) return byUpdated;
    return right.id.compareTo(left.id);
  }

  static int _statusRank(PlanItem item) =>
      item.status == PlanItemStatus.todo ? 0 : 1;
}

/// 待办开始时间的读取（清单 B10）：只选日期时是 `YYYY-MM-DD`，读成设备本地
/// 当天零点，选了时刻时是 UTC 毫秒时刻，按时刻读回。
DateTime? _planStartAt(String? value) {
  final text = value?.trim();
  if (text == null || text.isEmpty) return null;
  if (text.length == 10) {
    final date = DateTime.tryParse(text);
    if (date == null) throw FormatException('无效的开始日期：$text');
    return date;
  }
  return requiredDateTime(text);
}

/// 待办开始时间的存储写法（清单 B10）：只选日期时存 `YYYY-MM-DD`，选了时刻时
/// 存 UTC 毫秒时刻。
///
/// 界面上“只选日期”用设备本地当天零点表示，选了时刻则给出带时分的时刻（UTC
/// 或本地写法都算时刻）；同步回写的时刻保留原有语义。
String? _planStartText(DateTime? startAt) {
  if (startAt == null) return null;
  final local = startAt.toLocal();
  final timed =
      startAt.isUtc ||
      local.hour != 0 ||
      local.minute != 0 ||
      local.second != 0 ||
      local.millisecond != 0 ||
      local.microsecond != 0;
  return timed ? formatDateTime(startAt) : formatDate(startAt);
}
