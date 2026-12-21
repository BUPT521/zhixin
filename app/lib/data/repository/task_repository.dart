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
  static LearningGoal goalFromRow(TagRow row) => LearningGoal(
    id: row.id,
    title: row.name,
    targetDate: row.targetDate,
    isPinned: row.isPinned,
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
        startAt: _planStartAt(row.startAt),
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

  // ---- 常用标签（原课程） ----

  Future<List<LearningGoal>> activeGoals() async {
    final rows = await _db.selectGenerated((db) => db.activeGoals().get());
    return rows.map(goalFromRow).toList(growable: false);
  }

  Future<List<LearningGoal>> goals() async {
    final rows = await _db.selectGenerated((db) => db.goals().get());
    return rows.map(goalFromRow).toList(growable: false);
  }

  /// 全部活跃标签，常用在前、名称升序；多选标签选择器与“未使用标签”使用。
  Future<List<LearningGoal>> allTags() async {
    final rows = await _db.rawQuery(
      'SELECT * FROM tag WHERE deleted_at IS NULL '
      'ORDER BY is_pinned DESC, name COLLATE NOCASE, id',
    );
    return [
      for (final row in rows)
        LearningGoal(
          id: row['id'] as String,
          title: row['name'] as String,
          targetDate: row['target_date'] as String?,
          isPinned: row['is_pinned'] == 1,
          createdAt: optionalDateTime(row['created_at'] as String?),
          updatedAt: optionalDateTime(row['updated_at'] as String?),
        ),
    ];
  }

  /// 没有任何活跃关联的标签主键；选择器把它们排在末尾并允许删除。
  Future<Set<String>> unusedTagIds() async {
    final rows = await _db.rawQuery(
      '''SELECT t.id FROM tag t WHERE t.deleted_at IS NULL AND NOT EXISTS (
        SELECT 1 FROM link l WHERE l.kind = 'tag' AND l.target_table = 'tag'
        AND l.target_id = t.id AND l.deleted_at IS NULL
      )''',
    );
    return {for (final row in rows) row['id'] as String};
  }

  /// 最近使用的标签，按更新时间倒序，最多 [limit] 个。
  ///
  /// 模型上下文的 `system.tags_header` 只列这一批，几百个细标签不整份送进去。
  Future<List<LearningGoal>> recentTags({int limit = 20}) async {
    if (limit <= 0) return const [];
    final rows = await _db.rawQuery(
      'SELECT * FROM tag WHERE deleted_at IS NULL '
      'ORDER BY updated_at DESC, id DESC LIMIT ?',
      [limit],
    );
    return [
      for (final row in rows)
        LearningGoal(
          id: row['id'] as String,
          title: row['name'] as String,
          targetDate: row['target_date'] as String?,
          isPinned: row['is_pinned'] == 1,
          createdAt: optionalDateTime(row['created_at'] as String?),
          updatedAt: optionalDateTime(row['updated_at'] as String?),
        ),
    ];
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
    bool pinned = true,
    WriteTransaction? transaction,
  }) async {
    if (id != null) {
      await _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) =>
              db.insertLearningGoal(id, title.trim(), targetDate, txn.stamp),
        );
        await txn.enqueueOutbox('tag', id);
        if (!pinned) {
          await txn.updateValues('tag', id, {'is_pinned': 0});
        }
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
    (txn) => txn.updateValues('tag', id, {'is_pinned': pinned ? 1 : 0}),
  );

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
    final items = await _withRelations(
      rows.map((row) => itemFromRow(row)).toList(growable: false),
      transaction: transaction,
    );
    // 只选日期的开始时间在库里是 `YYYY-MM-DD`，排在时刻写法之前时文本比较
    // 不一定等于真实先后（例如本地零点落在前一个 UTC 日期），这里按读回的
    // 时间重排一遍，日期按当天开始处理（清单 B10）。
    return items..sort(_byItemOrder);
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
          _planStartText(startAt),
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
      'start_at': _planStartText(startAt),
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
/// 当天零点；选了时刻时是 UTC 毫秒时刻，按时刻读回。42 的旧数据都是时刻写法，
/// 长度不是 10 时照旧按时刻处理。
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
