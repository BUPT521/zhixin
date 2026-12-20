import '../rules/coded_enum.dart';
import '../rules/time_format.dart';

/// 一轮提示词里记忆的总字数预算与常驻层字数预算（01 §3.3）。
const int memoryPromptBudgetChars = 4000;
const int memoryResidentBudgetChars = 2000;

/// 记忆来源类型（01 `memory.source_kind`）；供复习防剧透隔离按来源排除。
enum MemorySourceKind implements CodedEnum {
  user('user', '你说的'),
  conversation('conversation', '来自讨论'),
  question('question', '来自题目'),
  attempt('attempt', '来自作答'),
  manual('manual', '手动整理'),
  unknown('', '来自本机');

  const MemorySourceKind(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static MemorySourceKind fromValue(String? value) =>
      codedValueOr(MemorySourceKind.values, value, unknown: unknown);
}

/// 搭子记得的一条扁平自由文本记忆（01 `memory`）。
class Memory {
  const Memory({
    required this.id,
    required this.content,
    this.isPinned = false,
    this.validUntil,
    this.sourceKind = MemorySourceKind.user,
    this.sourceId,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
  });

  final String id;
  final String content;

  /// 为真且未过期时优先进入常驻上下文。
  final bool isPinned;
  final DateTime? validUntil;
  final MemorySourceKind sourceKind;
  final String? sourceId;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  bool get active => deletedAt == null;
  bool get deleted => deletedAt != null;

  /// 固定常驻记忆：未删除且置顶。
  bool get resident => active && isPinned;

  bool isValidAt(DateTime now) {
    if (!active) return false;
    final until = validUntil;
    return until == null || until.toUtc().isAfter(now.toUtc());
  }

  String get sourceLabel => sourceKind.label;
  String get validLabel => formatMemoryValidUntil(validUntil);
}

String formatMemoryValidUntil(DateTime? validUntil) {
  if (validUntil == null) return '长期有效';
  return '有效至 ${formatDate(validUntil)}';
}

/// 有效期允许的范围：晚于 [now]，且不超过十年后。
String? memoryValidUntilProblem(DateTime? until, DateTime now) {
  if (until == null) return null;
  final utcUntil = until.toUtc();
  final utcNow = now.toUtc();
  if (!utcUntil.isAfter(utcNow)) return '有效期要晚于当前时间';
  final maxUntil = DateTime.utc(utcNow.year + 10, utcNow.month, utcNow.day);
  if (utcUntil.isAfter(maxUntil)) return '有效期最多到十年后';
  return null;
}
