/// 本地操作撤销回执与待同步队列条目（01 `action_receipt`、`sync_outbox`）。
library;

/// 回执在界面的有效状态：有效（可撤销）、已主动撤销、已过期或已清理（保留事实文字、隐藏撤销）。
enum ReceiptState { active, reverted, expired }

/// 一条短周期操作撤销回执；不进入云端同步。
class ActionReceipt {
  const ActionReceipt({
    required this.id,
    required this.actionKind,
    required this.summary,
    required this.undoPayloadJson,
    this.revertedAt,
    required this.createdAt,
    required this.expiresAt,
  });

  final String id;
  final String actionKind;
  final String summary;
  final String undoPayloadJson;
  final DateTime? revertedAt;
  final DateTime createdAt;
  final DateTime expiresAt;

  bool get reverted => revertedAt != null;
  bool isExpiredAt(DateTime now) => !expiresAt.isAfter(now.toUtc());
}

/// 本地待推送行变更队列条目（`(table_name, row_id)` 主键去重）。
class SyncOutboxEntry {
  const SyncOutboxEntry({
    required this.tableName,
    required this.rowId,
    required this.queuedAt,
  });

  final String tableName;
  final String rowId;
  final DateTime queuedAt;
}
