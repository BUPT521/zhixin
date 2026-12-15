/// 单流对话工作区（01 `conversation`）。
library;

import '../rules/text.dart';

/// 一次连续学习主题工作区（01 `conversation`）。
class ConversationRecord {
  const ConversationRecord({
    required this.id,
    this.goalId,
    this.materialId,
    this.title = '',
    this.endedAt,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
    this.materialTitle,
    this.messageCount = 0,
    this.questionCount = 0,
    this.preview,
    this.lastUserMessage,
    this.lastMessageAt,
  });

  final String id;
  final String? goalId;
  final String? materialId;
  final String title;
  final DateTime? endedAt;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  // 只读派生展示字段，不入 conversation 表：
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? preview;
  final String? lastUserMessage;
  final DateTime? lastMessageAt;

  bool get open => endedAt == null;
  bool get deleted => deletedAt != null;

  /// 对话在列表中展示的标题；空标题时回落到第一句或最后一句消息摘要。
  String get displayTitle {
    final clean = title.trim();
    if (clean.isNotEmpty) return truncateCodePoints(clean, 40);
    final msg = (lastUserMessage ?? preview ?? '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (msg.isNotEmpty) return truncateCodePoints(msg, 40);
    return '未命名学习';
  }
}
