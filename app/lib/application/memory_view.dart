import '../domain/models/action_receipt.dart' show ReceiptState;
import '../domain/models/memory.dart' show Memory;
import '../domain/models/memory_draft.dart';
import 'buddy_actions.dart';

/// 一条记忆卡片：待确认的记忆提案，或已经写入、保留事实并按回执状态决定能否撤销的记忆。
class MemoryItemView {
  const MemoryItemView.message({
    required String this.messageId,
    required this.draft,
    this.receiptState = ReceiptState.active,
    this.similarMemories = const [],
  });

  final String? messageId;
  final MemoryDraft draft;
  final ReceiptState receiptState;

  /// 服务层为待确认新增记忆命中的相似旧记忆，供确认条提供合并入口。
  final List<Memory> similarMemories;

  String get itemId => draft.id;
  String? get receiptId => draft.receiptId;

  bool get pending => draft.status == MemoryCardStatus.pending;
  bool get applied => draft.status == MemoryCardStatus.accepted;
  bool get canUndo => receiptId != null && receiptState == ReceiptState.active;
}

/// 用户点“记下”后的结果；重复或过长时没有写入。
class AcceptedMemory {
  const AcceptedMemory({
    required this.applied,
    this.change,
    this.notice,
    this.skip,
  });

  final bool applied;
  final AppliedChange? change;
  final String? notice;
  final MemorySkip? skip;
}
