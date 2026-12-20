/// 单流对话工作区（01 `conversation`）。
library;

import '../rules/search_terms.dart';
import '../rules/text.dart';

/// 一次连续学习主题工作区（01 `conversation`）。
class ConversationRecord {
  const ConversationRecord({
    required this.id,
    this.goalId,
    this.materialId,
    this.attemptId,
    this.title = '',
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

  /// 非空时表示该次作答的专属求助线程，为空时表示自由讨论（ADR-0155）。
  final String? attemptId;
  final String title;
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

  /// 是否为某次作答的专属求助线程。
  bool get isHelpThread => attemptId != null;
  bool get deleted => deletedAt != null;
  bool get hasMaterial => materialId != null;

  /// 材料标签：优先显示材料标题，未命名时显示“已带入材料”。
  String get materialLabel => materialTitle?.trim().isNotEmpty == true
      ? materialTitle!.trim()
      : '已带入材料';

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

/// 检索到的一条较早讨论或记录片段；只用于带入上下文，不改变原记录。
class RelatedRecord {
  const RelatedRecord({
    required this.conversationId,
    required this.content,
    this.title,
    this.createdAt,
    this.snippetText,
  });

  final String conversationId;
  final String content;
  final String? title;
  final DateTime? createdAt;
  final String? snippetText;

  String get snippet =>
      snippetText ?? searchSnippet(content, const <String>[], limit: 80);
}
