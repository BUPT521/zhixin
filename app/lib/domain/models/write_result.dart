/// 一次写操作的结果：是否产生了实际变更、可选的轻量撤销回执，以及跳过原因。
class WriteResult {
  const WriteResult.applied({this.receiptId})
    : changed = true,
      skippedReason = null,
      pending = false;

  const WriteResult.skipped([this.skippedReason])
    : receiptId = null,
      changed = false,
      pending = false;

  const WriteResult.pending([this.skippedReason])
    : receiptId = null,
      changed = false,
      pending = true;

  /// 这次写入在 `action_receipt` 生成的撤销回执标识；无撤销回执时为空。
  final String? receiptId;

  /// 是否实际改变了业务数据。
  final bool changed;

  /// 没有写入时的原因，供界面提示。
  final String? skippedReason;

  /// 事务尚未结束时的占位结果。
  final bool pending;
}
