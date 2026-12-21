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
  hint('hint', '提示'),
  explain('explain', '分步讲解'),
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
    required this.role,
    this.helpKind,
    required this.content,
    this.imageHashes = const [],
    this.payload,
    this.attemptIdOverride,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String conversationId;
  final MessageRole role;
  final MessageHelpKind? helpKind;
  final String content;
  final List<String> imageHashes;
  final ChatMessagePayload? payload;

  /// 读取时由所属求助线程补上的作答主键（B20）。
  ///
  /// 43 起消息 JSON 不再写 `attempt_id`，读端按 `conversation.attempt_id`
  /// 补上；旧消息仍可从 JSON 读到，[attemptId] 优先用这一份。
  final String? attemptIdOverride;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  String get identity => 'message:$conversationId:$id';
  bool get isUser => role == MessageRole.user;
  bool get hasImages => imageHashes.isNotEmpty;
  bool get deleted => deletedAt != null;

  bool get stopped => payload?.stopped == true;
  bool get interrupted => payload?.interrupted == true;

  /// 聚焦的题目主键；schema 42 起存在 `structured_json` 里（ADR-0155）。
  String? get questionId => payload?.questionId;

  /// 聚焦的作答主键；优先用求助线程的归属，旧消息回落到 `structured_json`。
  String? get attemptId => attemptIdOverride ?? payload?.attemptId;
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
    DateTime? updatedAt,
  }) => ChatMessage(
    id: id,
    conversationId: conversationId,
    role: role,
    helpKind: helpKind ?? this.helpKind,
    content: content ?? this.content,
    imageHashes: imageHashes ?? this.imageHashes,
    payload: payload ?? this.payload,
    attemptIdOverride: attemptIdOverride,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt,
  );
}
