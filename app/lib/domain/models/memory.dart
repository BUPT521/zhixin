import '../rules/time_format.dart';
import 'zhixin_link.dart';

/// 一轮提示词里记忆的总字数预算与常驻层字数预算（01 §3.3）。
const int memoryPromptBudgetChars = 4000;
const int memoryResidentBudgetChars = 2000;

/// 搭子记得的一条扁平自由文本记忆（01 `memory`）。
class Memory {
  const Memory({
    required this.id,
    required this.content,
    this.isPinned = false,
    this.validUntil,
    this.link,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String content;

  /// 为真且未过期时优先进入常驻上下文。
  final bool isPinned;
  final DateTime? validUntil;

  /// 记忆出处（01 `memory.link`）：站内链接，目标删除后显示“来源已删除”。
  final ZhixinLink? link;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get active => deletedAt == null;
  bool get deleted => deletedAt != null;

  /// 固定常驻记忆：未删除且置顶。
  bool get resident => active && isPinned;

  Memory copyWith({
    String? content,
    bool? isPinned,
    DateTime? validUntil,
    ZhixinLink? link,
    DateTime? updatedAt,
  }) => Memory(
    id: id,
    content: content ?? this.content,
    isPinned: isPinned ?? this.isPinned,
    validUntil: validUntil ?? this.validUntil,
    link: link ?? this.link,
    createdAt: createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt,
  );

  bool isValidAt(DateTime now) {
    if (!active) return false;
    final until = validUntil;
    return until == null || until.toUtc().isAfter(now.toUtc());
  }

  /// 来源展示名；没有出处时显示本机整理。
  String get sourceLabel =>
      link == null ? '手动整理' : '来自${_kindLabel(link!.kind)}';
  bool get hasLink => link != null;
  String get validLabel => formatMemoryValidUntil(validUntil);

  static String _kindLabel(ZhixinLinkKind kind) => switch (kind) {
    ZhixinLinkKind.conversation => '讨论',
    ZhixinLinkKind.question => '题目',
    ZhixinLinkKind.attempt => '作答',
    ZhixinLinkKind.material => '材料',
    ZhixinLinkKind.materialPage => '材料页',
    ZhixinLinkKind.learningGoal => '标签',
    ZhixinLinkKind.message => '消息',
    ZhixinLinkKind.planItem => '待办',
    ZhixinLinkKind.memory => '记忆',
  };
}

String formatMemoryValidUntil(DateTime? validUntil) {
  if (validUntil == null) return '长期有效';
  return '有效至 ${formatDate(validUntil)}';
}

DateTime latestMemoryExpiry(DateTime now) {
  final utc = now.toUtc();
  return DateTime.utc(utc.year + 10, utc.month, utc.day);
}

/// 有效期允许的范围：晚于 [now]，且不超过十年后。
String? memoryValidUntilProblem(DateTime? until, DateTime now) {
  if (until == null) return null;
  final utcUntil = until.toUtc();
  final utcNow = now.toUtc();
  if (!utcUntil.isAfter(utcNow)) return '有效期要晚于当前时间';
  final maxUntil = latestMemoryExpiry(utcNow);
  if (utcUntil.isAfter(maxUntil)) return '有效期最多到十年后';
  return null;
}
