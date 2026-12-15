import 'dart:convert';

import '../rules/coded_enum.dart';
import '../rules/notices.dart';
import 'chat_message_payload.dart';

/// 一条消息的作者角色（01 `message.role`）。
enum MessageRole implements CodedEnum {
  user('user', '你'),
  assistant('assistant', '搭子'),
  unknown('', '角色未知');

  const MessageRole(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static MessageRole fromValue(String? value) =>
      codedValueOr(MessageRole.values, value, unknown: unknown);
}

/// 一条协助或批改消息的帮助种类（01 `message.help_kind`）。
enum MessageHelpKind implements CodedEnum {
  hint('hint', '分级提示'),
  explain('explain', '分步讲解'),
  check('check', '过程检查'),
  grade('grade', '正式批改'),
  unknown('', '普通讨论');

  const MessageHelpKind(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static MessageHelpKind? fromNullableValue(String? value) =>
      codedValueOrNull(MessageHelpKind.values, value);
}

/// 单流对话消息（01 `message`）。
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.conversationId,
    this.questionId,
    this.attemptId,
    required this.role,
    this.helpKind,
    required this.content,
    this.imageHashes = const [],
    this.payload,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String conversationId;
  final String? questionId;
  final String? attemptId;
  final MessageRole role;
  final MessageHelpKind? helpKind;
  final String content;
  final List<String> imageHashes;
  final ChatMessagePayload? payload;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  String get identity => 'message:$conversationId:$id';
  bool get isUser => role == MessageRole.user;
  bool get hasImages => imageHashes.isNotEmpty;
  bool get deleted => deletedAt != null;

  bool get stopped => payload?.stopped == true;
  bool get interrupted => payload?.interrupted == true;
  bool get truncated =>
      payload?.notices.contains(Notice.answerTruncated) == true;

  static String encodeHashes(List<String> hashes) {
    final cleaned = hashes
        .map((h) => h.trim())
        .where((h) => h.isNotEmpty)
        .toSet()
        .toList(growable: false);
    return jsonEncode(cleaned);
  }

  static List<String> decodeHashes(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return [
        for (final item in decoded)
          if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
    } catch (_) {
      return const [];
    }
  }

  ChatMessage copyWith({
    String? content,
    List<String>? imageHashes,
    ChatMessagePayload? payload,
    MessageHelpKind? helpKind,
    String? questionId,
    String? attemptId,
    DateTime? updatedAt,
  }) => ChatMessage(
    id: id,
    conversationId: conversationId,
    questionId: questionId ?? this.questionId,
    attemptId: attemptId ?? this.attemptId,
    role: role,
    helpKind: helpKind ?? this.helpKind,
    content: content ?? this.content,
    imageHashes: imageHashes ?? this.imageHashes,
    payload: payload ?? this.payload,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt,
  );
}
