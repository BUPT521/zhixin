/// 单流对话工作区（01 `conversation`）。
library;

import '../rules/search_terms.dart';
import '../rules/text.dart';
import 'chat_message.dart';
import 'study.dart' show Tag, orderedTags;

/// 一次连续讨论工作区（01 `conversation`）。
class ConversationRecord {
  const ConversationRecord({
    required this.id,
    this.goalId,
    this.tags = const [],
    this.materialId,
    this.pageNo,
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

  /// 常用标签主键；标签列表见 [tags]。
  final String? goalId;

  /// 讨论上的全部标签（01 `link.kind = tag`，清单 B5）。
  final List<Tag> tags;
  final String? materialId;

  /// 用户为讨论选中的材料页。只关联整份材料的讨论没有指定页码。
  final int? pageNo;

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

  /// 全部标签的显示名，按关联建立时间从新到旧。
  List<String> get tagNames => [for (final tag in orderedTags(tags)) tag.title];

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

  ConversationRecord copyWith({List<Tag>? tags, int? pageNo}) =>
      ConversationRecord(
        id: id,
        goalId: goalId,
        tags: tags ?? this.tags,
        materialId: materialId,
        pageNo: pageNo ?? this.pageNo,
        attemptId: attemptId,
        title: title,
        createdAt: createdAt,
        updatedAt: updatedAt,
        deletedAt: deletedAt,
        materialTitle: materialTitle,
        messageCount: messageCount,
        questionCount: questionCount,
        preview: preview,
        lastUserMessage: lastUserMessage,
        lastMessageAt: lastMessageAt,
      );
}

/// 检索到的一条较早讨论或记录片段；只用于带入上下文，不改变原记录。
class RelatedRecord {
  const RelatedRecord({
    required this.conversationId,
    required this.content,
    this.messageId,
    this.messageRole,
    this.title,
    this.createdAt,
    this.snippetText,
  });

  final String conversationId;
  final String content;
  final String? messageId;
  final MessageRole? messageRole;
  final String? title;
  final DateTime? createdAt;
  final String? snippetText;

  String get snippet =>
      snippetText ?? searchSnippet(content, const <String>[], limit: 80);
}
