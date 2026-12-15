import '../domain/models/memory_draft.dart';
import 'buddy_actions.dart';

/// 一条记忆卡片：待确认的记忆提案，或已经写入、可经回执撤销的记忆。
class MemoryItemView {
  const MemoryItemView.message({
    required String this.messageId,
    required this.draft,
  });

  final String? messageId;
  final MemoryDraft draft;

  String get itemId => draft.id;
  String? get receiptId => draft.receiptId;

  bool get pending => draft.status == MemoryCardStatus.pending;
  bool get applied => draft.status == MemoryCardStatus.accepted;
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
