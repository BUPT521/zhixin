import '../../domain/models/write_result.dart';
import '../../domain/rules/time_format.dart';
import 'drift/tables.dart' show syncedTableNames;
import 'guarded_database.dart';
import 'raw_executor.dart';
import 'sql.dart';

/// 一次业务写入拿到的事务上下文；同一命令内的多张表写入共用它，并在提交前登记 `sync_outbox`。
class WriteTransaction {
  WriteTransaction(
    this.executor, {
    required this._changedTables,
    required this._now,
  });

  final RawExecutor executor;
  final Set<String> _changedTables;
  final DateTime _now;
  String? _receiptId;

  /// 本次事务的统一时刻，写库与回执共用。
  DateTime get now => _now;

  /// 毫秒 UTC ISO-8601 文本（01 D7）。
  String get stamp => formatDateTime(_now);

  /// 记录本次事务触及的表名，供 [GuardedDatabase] 在提交后刷新订阅与向量索引。
  void touchTable(String table) => _changedTables.add(table);

  /// 记录本次事务改到的一行，供提交后的索引待处理队列只处理变化的来源。
  void touchRow(String table, String rowId) {
    touchTable(table);
    GuardedDatabase.recordTouchedRow(table, rowId);
  }

  /// 登记单行待同步进 `sync_outbox`（仅对 syncedTableNames 生效）。
  Future<void> enqueueOutbox(String tableName, String rowId) async {
    if (!syncedTableNames.contains(tableName)) return;
    _changedTables.add(tableName);
    _changedTables.add('sync_outbox');
    GuardedDatabase.recordTouchedRow(tableName, rowId);
    final nowIso = stamp;
    await executor.execute(
      'INSERT INTO sync_outbox (table_name, row_id, queued_at) VALUES (?, ?, ?) '
      'ON CONFLICT (table_name, row_id) DO UPDATE SET queued_at = excluded.queued_at',
      [tableName, rowId, nowIso],
    );
  }

  /// 登记同一表下的多行待同步进 `sync_outbox`。
  Future<void> enqueueOutboxBatch(
    String tableName,
    Iterable<String> rowIds,
  ) async {
    for (final rowId in rowIds) {
      await enqueueOutbox(tableName, rowId);
    }
  }

  /// 插入业务表的一行：`values` 里带主键，写入后登记到同步队列。
  Future<void> insertValues(String table, Map<String, Object?> values) async {
    if (!values.containsKey('updated_at')) {
      values = {...values, 'updated_at': stamp};
    }
    if (!values.containsKey('created_at')) {
      values = {...values, 'created_at': stamp};
    }
    await insertRow(executor, table, values);
    touchTable(table);
    final rowId = values['id'];
    if (rowId is String) await enqueueOutbox(table, rowId);
  }

  /// 按主键改写业务表的一行，自动补 `updated_at` 并登记到同步队列。
  Future<void> updateValues(
    String table,
    String rowId,
    Map<String, Object?> values,
  ) async {
    if (values.isEmpty) return;
    final payload = {...values};
    payload['updated_at'] ??= stamp;
    await updateRow(
      executor,
      table,
      payload,
      where: 'id = ?',
      whereArgs: [rowId],
    );
    touchTable(table);
    await enqueueOutbox(table, rowId);
  }

  /// 软删除一行：只写 `deleted_at` 与 `updated_at`，删除事实本身也要同步。
  Future<void> softDeleteValues(String table, String rowId) async {
    final nowIso = stamp;
    await updateRow(
      executor,
      table,
      {'deleted_at': nowIso, 'updated_at': nowIso},
      where: 'id = ?',
      whereArgs: [rowId],
    );
    touchTable(table);
    await enqueueOutbox(table, rowId);
  }

  /// 撤销软删除。
  Future<void> restoreValues(String table, String rowId) async {
    await updateRow(
      executor,
      table,
      {'deleted_at': null, 'updated_at': stamp},
      where: 'id = ?',
      whereArgs: [rowId],
    );
    touchTable(table);
    await enqueueOutbox(table, rowId);
  }

  /// 写本机辅助表：只广播表变更，不登记同步队列。
  Future<void> writeLocal(
    String table,
    Map<String, Object?> values, {
    required String where,
    List<Object?>? whereArgs,
  }) async {
    if (values.isEmpty) return;
    await updateRow(
      executor,
      table,
      {...values, 'updated_at': stamp},
      where: where,
      whereArgs: whereArgs,
    );
    touchTable(table);
  }

  /// 本次事务在 `action_receipt` 记下的撤销回执标识。
  void recordReceipt(String receiptId) {
    _receiptId = receiptId;
  }

  String? get receiptId => _receiptId;

  /// 事务末尾返回写入结果：由 [WriteTransactions.run] 按表变更和回执定稿。
  Future<WriteResult> result({String? skippedReason}) async =>
      WriteResult.pending(skippedReason);
}

class WriteTransactions {
  WriteTransactions(this._db, {DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final RawDatabase _db;
  final DateTime Function() _clock;

  /// 执行一次事务性业务写入：收集涉及的表并在提交后广播变更通知。
  Future<T> run<T>(
    Future<T> Function(WriteTransaction txn) action, {
    Iterable<String> tables = const [],
  }) async {
    final db = _db;
    final touched = <String>{...tables};
    late final T value;
    String? receiptId;
    Future<T> perform(RawExecutor executor, [Set<String>? notifyTables]) async {
      // 多个仓储共用同一库，由 SQLite 在写事务中分配毫秒，回滚时一起撤销。
      final wall = _clock();
      final rows = await executor.rawQuery(
        "INSERT INTO app_meta (key,value,updated_at) VALUES ('hlc_last_ms',?,?) "
        "ON CONFLICT(key) DO UPDATE SET value = "
        "max(CAST(app_meta.value AS INTEGER) + 1, CAST(excluded.value AS INTEGER)), "
        "updated_at = excluded.updated_at RETURNING value",
        ['${wall.millisecondsSinceEpoch}', formatDateTime(wall)],
      );
      final wt = WriteTransaction(
        executor,
        changedTables: touched,
        now: DateTime.fromMillisecondsSinceEpoch(
          int.parse(rows.single['value'] as String),
          isUtc: wall.isUtc,
        ),
      );
      final res = await action(wt);
      receiptId = wt.receiptId;
      notifyTables?.addAll(touched);
      return res;
    }

    value = db is GuardedDatabase
        ? await db.runWrite(perform)
        : await db.transaction(perform);
    return _settle(value, changed: touched.isNotEmpty, receiptId: receiptId);
  }

  static T _settle<T>(T value, {required bool changed, String? receiptId}) {
    if (value is! WriteResult) return value;
    final WriteResult result = value;
    if (result.pending) {
      return (changed
              ? WriteResult.applied(receiptId: receiptId)
              : WriteResult.skipped(result.skippedReason))
          as T;
    }
    return result as T;
  }
}

RawExecutor writeExecutor(WriteTransaction? transaction, RawExecutor db) =>
    transaction?.executor ?? db;
