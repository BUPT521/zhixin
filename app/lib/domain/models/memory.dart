import '../rules/coded_enum.dart';
import '../rules/time_format.dart';

/// 一轮提示词里记忆的总字数预算与常驻层字数预算（01 §3.3、ADR-0051）。
const int memoryPromptBudgetChars = 4000;
const int memoryResidentBudgetChars = 2000;

/// 记忆来源类型（01 `memory.source_kind`）。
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

/// 记忆使用统计：不按设备聚类、不上云同步，只随 `.zhixin.zip` 迁移（01 `memory_usage`）。
class MemoryUsage {
  const MemoryUsage({
    required this.memoryId,
    this.recallCount = 0,
    this.searchCount = 0,
    this.lastUsedAt,
  });

  final String memoryId;
  final int recallCount;
  final int searchCount;
  final DateTime? lastUsedAt;
}

/// 搭子记得的一条扁平自由文本记忆（01 `memory`）。
class Memory {
  const Memory({
    required this.id,
    required this.content,
    this.goalId,
    this.materialId,
    this.isPinned = false,
    this.validUntil,
    this.sourceKind = MemorySourceKind.user,
    this.sourceId,
    this.createdAt,
    this.updatedAt,
    this.deletedAt,
    this.recallCount = 0,
    this.searchCount = 0,
    this.lastUsedAt,
  });

  final String id;
  final String? goalId;
  final String? materialId;
  final String content;

  /// 为真且归属全局（[goalId] 与 [materialId] 均为空）时优先进入常驻上下文。
  final bool isPinned;
  final DateTime? validUntil;
  final MemorySourceKind sourceKind;
  final String? sourceId;
  final DateTime? createdAt;
  final DateTime? updatedAt;
  final DateTime? deletedAt;

  /// 关联本机 `memory_usage` 统计热度，仅供检索排序与展示。
  final int recallCount;
  final int searchCount;
  final DateTime? lastUsedAt;

  bool get active => deletedAt == null;
  bool get deleted => deletedAt != null;

  /// 固定常驻全局记忆：有效、置顶且未限定目标或材料。
  bool get resident =>
      active && isPinned && goalId == null && materialId == null;

  bool isValidAt(DateTime now) {
    if (!active) return false;
    final until = validUntil;
    return until == null || until.toUtc().isAfter(now.toUtc());
  }

  /// 是否适用于当前目标/材料范围：全局条目总是适用，限定条目标配对应上下文。
  bool appliesTo({String? goalId, String? materialId}) {
    if (this.goalId == null && this.materialId == null) return true;
    if (this.goalId != null && this.goalId != goalId) return false;
    if (this.materialId != null && this.materialId != materialId) {
      return false;
    }
    return true;
  }

  String get scopeLabel {
    if (goalId == null && materialId == null) return '全局';
    if (goalId != null && materialId != null) return '当前目标与材料';
    if (goalId != null) return '限定目标';
    return '限定材料';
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
