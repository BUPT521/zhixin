import 'dart:convert';

import '../db/drift/app_database.dart';
import '../db/raw_executor.dart';
import '../db/write_transactions.dart';

import '../../domain/models/action_receipt.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../../domain/rules/uuid_v7.dart';

/// 轻量操作撤销回执（01 `action_receipt`）。
///
/// 回执只存本机，不进 Sync v2：它记录一次 AI 写入或关键业务修改的反向恢复
/// 载荷，供界面在原位一键撤销；过期或已经撤销的回执由维护任务清理
/// （ADR-0120 决定第 5 条）。保留期按 ADR-0154 的定稿从 24 小时延长到 72 小时。
class ActionReceiptRepository {
  ActionReceiptRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  late final Duration retention = const Duration(hours: 72);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static ActionReceipt fromRow(ActionReceiptRow row) => ActionReceipt(
    id: row.id,
    actionKind: row.actionKind,
    summary: row.summary,
    undoPayloadJson: row.undoPayloadJson,
    revertedAt: optionalDateTime(row.revertedAt),
    createdAt: requiredDateTime(row.createdAt),
    expiresAt: requiredDateTime(row.expiresAt),
  );

  /// 在写入事务里登记一条回执，并把它记成本次写入的结果。
  Future<String> create({
    String? receiptId,
    required String actionKind,
    required String summary,
    required String undoPayloadJson,
    DateTime? expiresAt,
    WriteTransaction? transaction,
  }) async {
    final id = receiptId ?? newUuidV7();
    await _scope(transaction, (txn) async {
      final expiry = expiresAt ?? txn.now.add(retention);
      await txn.executor.writeGenerated(
        (db) => db.insertActionReceipt(
          id,
          actionKind,
          summary,
          undoPayloadJson,
          txn.stamp,
          formatDateTime(expiry),
        ),
      );
      txn.touchTable('action_receipt');
      txn.recordReceipt(id);
    });
    return id;
  }

  Future<ActionReceipt?> byId(
    String id, {
    WriteTransaction? transaction,
  }) async {
    final row = transaction == null
        ? await _db.selectGenerated(
            (db) => db.actionReceiptById(id).getSingleOrNull(),
          )
        : await transaction.executor.selectGenerated(
            (db) => db.actionReceiptById(id).getSingleOrNull(),
          );
    return row == null ? null : fromRow(row);
  }

  /// 仍然可以撤销的回执，按写入时间倒序。
  Future<List<ActionReceipt>> active() async {
    final rows = await _db.selectGenerated(
      (db) => db.activeActionReceipts(formatDateTime(_clock())).get(),
    );
    return rows.map(fromRow).toList(growable: false);
  }

  /// 批量判定一组回执编号的状态：未撤销且未过期为 active，已撤销为 reverted，
  /// 超过保留期或已被清理为 expired。
  Future<Map<String, ReceiptState>> statesForIds(Iterable<String> ids) async {
    final unique = ids.toSet();
    if (unique.isEmpty) return const {};
    final nowUtc = _clock().toUtc();
    final rows = await _db.rawQuery(
      'SELECT id, reverted_at, expires_at FROM action_receipt '
      'WHERE id IN (SELECT value FROM json_each(?))',
      [jsonEncode(unique.toList(growable: false))],
    );
    final byId = {for (final row in rows) row['id'] as String: row};
    final result = <String, ReceiptState>{};
    for (final id in unique) {
      final row = byId[id];
      if (row == null) {
        result[id] = ReceiptState.expired;
      } else if (row['reverted_at'] != null) {
        result[id] = ReceiptState.reverted;
      } else {
        final expiresAt = requiredDateTime(row['expires_at'] as String);
        result[id] = !expiresAt.isAfter(nowUtc)
            ? ReceiptState.expired
            : ReceiptState.active;
      }
    }
    return result;
  }

  /// 仍然可以撤销、且撤销载荷指向 [table] 中 [rowId] 那一行的回执，按写入时间倒序。
  ///
  /// [actionKind] 给出时只返回这一种操作。载荷先解析成 JSON 再核对 `table` 与
  /// `row_id`，不按行编号是否出现在载荷文本里判断，因此正文里恰好带着同一串
  /// 字符、或者别的表的记录，都不会被当成这个对象的回执。
  Future<List<ActionReceipt>> activeForTarget({
    required String table,
    required String rowId,
    String? actionKind,
  }) async {
    final rows = await _db.selectGenerated(
      (db) => db.activeActionReceipts(formatDateTime(_clock())).get(),
    );
    final result = <ActionReceipt>[];
    for (final row in rows) {
      if (actionKind != null && row.actionKind != actionKind) continue;
      if (!_targetsRow(row.undoPayloadJson, table, rowId)) continue;
      result.add(fromRow(row));
    }
    return result;
  }

  Future<void> markReverted(String id, {WriteTransaction? transaction}) =>
      _scope(transaction, (txn) async {
        await txn.executor.writeGenerated(
          (db) => db.markActionReceiptReverted(txn.stamp, id),
        );
        txn.touchTable('action_receipt');
      });

  /// 清理过期与已撤销的回执；由后台维护任务周期调用。
  Future<void> prune() async {
    await _tx.run((txn) async {
      await txn.executor.writeGenerated(
        (db) => db.pruneExpiredActionReceipts(txn.stamp),
      );
      txn.touchTable('action_receipt');
    });
  }

  /// 永久清理一行正文前删除指向它的回执，避免撤销入口指向已经不存在的对象。
  ///
  /// 回执载荷是一份很小的 JSON，先按行编号粗筛再解析确认表名，不把模糊匹配
  /// 当成最终判据。
  Future<int> deleteForTarget(
    String table,
    String rowId, {
    WriteTransaction? transaction,
  }) => _scope(transaction, (txn) async {
    final rows = await txn.executor.selectGenerated(
      (db) => db.receiptCandidates('%$rowId%').get(),
    );

    final ids = <String>[];
    for (final row in rows) {
      if (_targetsRow(row.undoPayloadJson, table, rowId)) ids.add(row.id);
    }
    for (final id in ids) {
      await txn.executor.writeGenerated((db) => db.deleteReceipt(id));
    }
    if (ids.isNotEmpty) txn.touchTable('action_receipt');
    return ids.length;
  });

  /// 撤销载荷是否指向 [table] 里编号为 [rowId] 的一行；损坏的载荷不算命中。
  ///
  /// 回执在 changes 中记录目标行的前后像。
  static bool _targetsRow(String payload, String table, String rowId) {
    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map) return false;
      if (decoded['version'] != 2) return false;
      final rows = decoded['changes'];
      return rows is List &&
          rows.any(
            (row) => row is Map && row['table'] == table && row['id'] == rowId,
          );
    } on FormatException {
      return false;
    }
  }
}
