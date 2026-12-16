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
/// （ADR-0120 决定第 5 条）。
class ActionReceiptRepository {
  ActionReceiptRepository(this._db, {this._clock = systemClock});

  final RawDatabase _db;
  final Clock _clock;

  late final WriteTransactions _tx = WriteTransactions(_db, clock: _clock);

  late final Duration retention = const Duration(hours: 24);

  Future<T> _scope<T>(
    WriteTransaction? transaction,
    Future<T> Function(WriteTransaction txn) action,
  ) => transaction == null ? _tx.run(action) : action(transaction);

  static ActionReceipt fromRow(ActionReceiptRow row) => ActionReceipt(
    id: row.id,
    actionKind: row.actionKind,
    summary: row.summary,
    undoPayloadJson: row.undoPayloadJson,
    conversationId: row.conversationId,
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
    String? conversationId,
    DateTime? expiresAt,
    WriteTransaction? transaction,
  }) async {
    final id = receiptId ?? newUuidV7();
    final created = _clock();
    final expiry = expiresAt ?? created.add(retention);
    await _scope(transaction, (txn) async {
      await txn.executor.writeGenerated(
        (db) => db.insertActionReceipt(
          id,
          actionKind,
          summary,
          undoPayloadJson,
          conversationId,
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
}
