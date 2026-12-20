/// 站内链接值类型（01 `question.origin_link`、`memory.link`，ADR-0155）。
///
/// 统一格式为 `zhixin://<kind>/<id>`，需要精确到消息时追加 `#<messageId>`，
/// 例如 `zhixin://conversation/<conversation_id>#<message_id>`。链接不设外键，
/// 目标被删除后由上层显示“来源已删除”，保留来源事实本身。
library;

/// 链接可以指向的业务表；名称与 `tables.dart` 的同步表名一致。
enum ZhixinLinkKind {
  learningGoal('learning_goal'),
  material('material'),
  materialPage('material_page'),
  question('question'),
  attempt('attempt'),
  conversation('conversation'),
  message('message'),
  planItem('plan_item'),
  memory('memory');

  const ZhixinLinkKind(this.value);

  /// 出现在链接里的复数表名。
  final String value;

  static ZhixinLinkKind? fromValue(String value) {
    for (final kind in ZhixinLinkKind.values) {
      if (kind.value == value) return kind;
    }
    return null;
  }
}

/// `zhixin://<kind>/<id>[#<messageId>]` 的解析与生成。
class ZhixinLink {
  const ZhixinLink({required this.kind, required this.id, this.messageId});

  final ZhixinLinkKind kind;

  /// 目标业务行主键（UUIDv7）。
  final String id;

  /// 会话链接中可选的精确消息主键；其他目标类型为空。
  final String? messageId;

  static const String _scheme = 'zhixin';

  /// 生成链接；主键不合法时抛 [FormatException]，避免把坏值写进库。
  factory ZhixinLink.of(ZhixinLinkKind kind, String id, {String? messageId}) {
    _requireSegment(id, 'id');
    if (messageId != null) _requireSegment(messageId, 'messageId');
    return ZhixinLink(kind: kind, id: id, messageId: messageId);
  }

  /// 生成讨论链接（可选精确到某条消息）。
  factory ZhixinLink.conversation(String conversationId, {String? messageId}) =>
      ZhixinLink.of(
        ZhixinLinkKind.conversation,
        conversationId,
        messageId: messageId,
      );

  /// 解析站内链接；不是合法链接时返回 `null`。
  static ZhixinLink? tryParse(String? raw) {
    if (raw == null) return null;
    final text = raw.trim();
    if (text.isEmpty) return null;
    final uri = Uri.tryParse(text);
    if (uri == null || uri.scheme != _scheme) return null;
    final kind = ZhixinLinkKind.fromValue(uri.host);
    if (kind == null) return null;
    if (uri.hasQuery || uri.hasPort || uri.userInfo.isNotEmpty) return null;
    final segments = uri.pathSegments;
    if (segments.length != 1 || segments.single.isEmpty) return null;
    final id = segments.single;
    final fragment = uri.fragment;
    if (fragment.isEmpty && text.contains('#')) return null;
    try {
      return ZhixinLink.of(
        kind,
        id,
        messageId: fragment.isEmpty ? null : fragment,
      );
    } on FormatException {
      return null;
    }
  }

  /// 解析站内链接；不合法时抛 [FormatException]。
  static ZhixinLink parse(String raw) {
    final parsed = tryParse(raw);
    if (parsed == null) {
      throw FormatException('不是合法的知新站内链接', raw);
    }
    return parsed;
  }

  /// 链接指向讨论时返回会话主键，否则为空。
  String? get conversationId => kind == ZhixinLinkKind.conversation ? id : null;

  /// 会话链接精确到消息时返回该消息主键。
  String? get conversationMessageId =>
      conversationId == null ? null : messageId;

  /// 链接文本；写入 `question.origin_link` 与 `memory.link` 的就是它。
  String get uri {
    final buffer = StringBuffer('$_scheme://${kind.value}/$id');
    final fragment = messageId;
    if (fragment != null) buffer.write('#$fragment');
    return buffer.toString();
  }

  @override
  String toString() => uri;

  @override
  bool operator ==(Object other) =>
      other is ZhixinLink &&
      other.kind == kind &&
      other.id == id &&
      other.messageId == messageId;

  @override
  int get hashCode => Object.hash(kind, id, messageId);

  static void _requireSegment(String value, String field) {
    if (value.isEmpty ||
        value.contains('/') ||
        value.contains('#') ||
        value.contains('?') ||
        value.contains(RegExp(r'\s'))) {
      throw FormatException('站内链接的 $field 不合法', value);
    }
  }
}
