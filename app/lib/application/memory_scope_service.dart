import '../data/repository/conversation_repository.dart';
import '../domain/models/conversation.dart';

/// 一条讨论或一次作答的记忆适用范围（`goalId` 与 `materialId`）。
///
/// 只认记录上明确写下的目标与材料，两者都没有时不沿用历史场次。
class MemoryScopeService {
  MemoryScopeService({required this.conversations});

  final ConversationRepository conversations;

  /// 本次回答的归属与记忆适用范围；传入已读到的 [record] 时不再重查。
  Future<({String? goalId, String? materialId})> resolve(
    String conversationId, {
    ConversationRecord? record,
  }) async {
    final current = record ?? await conversations.byId(conversationId);
    return (goalId: current?.goalId, materialId: current?.materialId);
  }
}
