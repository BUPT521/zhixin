import '../rules/coded_enum.dart';
import '../rules/content_identity.dart' as identity;
import '../rules/time_format.dart';
import 'memory.dart';

/// 记忆草案：模型提议、管理工具有待确认或手工编辑共用。
class MemoryDraft {
  const MemoryDraft({
    required this.content,
    this.goalId,
    this.materialId,
    this.isPinned = false,
    this.validUntil,
    this.source = MemorySource.inferred,
    this.action = MemoryCardAction.add,
    this.targetId,
    this.previousContent,
    this.previous,
    this.id = '',
    this.status = MemoryCardStatus.pending,
    this.receiptId,
  });

  final String? goalId;
  final String? materialId;
  final bool isPinned;
  final String content;
  final DateTime? validUntil;
  final MemorySource source;
  final MemoryCardAction action;
  final String? targetId;
  final String? previousContent;

  /// 建议生成时目标记忆的完整状态：生成之后任何一项被改过，都先提示冲突。
  final MemoryDraftSnapshot? previous;

  final String id;
  final MemoryCardStatus status;

  /// 写入后生成的撤销回执编号（`action_receipt.id`），撤销后清空。
  final String? receiptId;

  bool get tooLong =>
      action != MemoryCardAction.delete &&
      content.trim().runes.length > memoryContentLimit;

  String get validLabel => formatMemoryValidUntil(validUntil);

  String get contentId => identity.contentId('memory', [
    action.value,
    targetId,
    goalId,
    materialId,
    isPinned,
    content.trim(),
    validUntil?.toUtc().toIso8601String(),
    source.value,
  ]);

  MemoryDraft copyWith({
    MemoryCardStatus? status,
    String? receiptId,
    bool clearReceiptId = false,
  }) => MemoryDraft(
    content: content,
    goalId: goalId,
    materialId: materialId,
    isPinned: isPinned,
    validUntil: validUntil,
    source: source,
    action: action,
    targetId: targetId,
    previousContent: previousContent,
    previous: previous,
    id: id,
    status: status ?? this.status,
    receiptId: clearReceiptId ? null : (receiptId ?? this.receiptId),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    if (goalId != null) 'goal_id': goalId,
    if (materialId != null) 'material_id': materialId,
    'is_pinned': isPinned,
    'content': content,
    'valid_until': validUntil == null ? null : formatDateTime(validUntil!),
    'source': source.value,
    if (action != MemoryCardAction.add) 'action': action.value,
    if (targetId != null) 'target_id': targetId,
    if (previousContent != null) 'previous_content': previousContent,
    if (previous != null) 'previous_state': previous!.toJson(),
    'status': status.value,
    if (receiptId != null) 'receipt_id': receiptId,
  };

  static MemoryDraft? fromJson(Object? value) {
    if (value is! Map) return null;
    final content = value['content'];
    if (content is! String || content.trim().isEmpty) return null;
    final id = value['id'];
    final status = value['status'];
    final validUntil = value['valid_until'];
    final source = value['source'];
    final action = value['action'];
    final targetId = value['target_id'];
    final previousContent = value['previous_content'];
    final previous = MemoryDraftSnapshot.fromJson(value['previous_state']);
    final receiptId = value['receipt_id'];
    final goalId = value['goal_id'];
    final materialId = value['material_id'];
    final DateTime? parsedUntil;
    try {
      parsedUntil = validUntil is String ? optionalDateTime(validUntil) : null;
    } on FormatException {
      return null;
    }
    return MemoryDraft(
      id: id is String ? id : '',
      goalId: goalId is String && goalId.isNotEmpty ? goalId : null,
      materialId: materialId is String && materialId.isNotEmpty
          ? materialId
          : null,
      isPinned: value['is_pinned'] == true,
      content: content.trim(),
      validUntil: parsedUntil,
      source: source == MemorySource.user.value
          ? MemorySource.user
          : MemorySource.inferred,
      action: MemoryCardAction.fromValue(action is String ? action : null),
      targetId: targetId is String && targetId.isNotEmpty ? targetId : null,
      previousContent: previousContent is String ? previousContent : null,
      previous: previous,
      status: MemoryCardStatus.fromValue(status is String ? status : null),
      receiptId: receiptId is String && receiptId.isNotEmpty ? receiptId : null,
    );
  }

  static List<MemoryDraft> decodeList(Object? value) => [
    if (value is List)
      for (final item in value) ?fromJson(item),
  ];
}

/// 建议生成时目标记忆的状态。
///
/// 只要内容、归属、常驻或有效期有一项在生成之后被改过，就说明用户已经动过
/// 这条记忆，应用建议之前要先提示冲突，不能按旧状态覆盖。
class MemoryDraftSnapshot {
  const MemoryDraftSnapshot({
    required this.content,
    this.goalId,
    this.materialId,
    this.isPinned = false,
    this.validUntil,
  });

  factory MemoryDraftSnapshot.of(Memory memory) => MemoryDraftSnapshot(
    content: memory.content,
    goalId: memory.goalId,
    materialId: memory.materialId,
    isPinned: memory.isPinned,
    validUntil: memory.validUntil,
  );

  final String content;
  final String? goalId;
  final String? materialId;
  final bool isPinned;
  final DateTime? validUntil;

  bool matches(Memory memory) {
    if (memory.content.trim() != content.trim()) return false;
    if (memory.goalId != goalId || memory.materialId != materialId) {
      return false;
    }
    if (memory.isPinned != isPinned) return false;
    return _sameValidUntil(memory.validUntil, validUntil);
  }

  Map<String, Object?> toJson() => {
    'content': content,
    'goal_id': goalId,
    'material_id': materialId,
    'is_pinned': isPinned,
    'valid_until': validUntil == null ? null : formatDateTime(validUntil!),
  };

  static MemoryDraftSnapshot? fromJson(Object? value) {
    if (value is! Map) return null;
    final content = value['content'];
    final validUntil = value['valid_until'];
    final DateTime? parsedUntil;
    try {
      parsedUntil = validUntil is String ? optionalDateTime(validUntil) : null;
    } on FormatException {
      return null;
    }
    final goalId = value['goal_id'];
    final materialId = value['material_id'];
    return MemoryDraftSnapshot(
      content: content is String ? content : '',
      goalId: goalId is String && goalId.isNotEmpty ? goalId : null,
      materialId: materialId is String && materialId.isNotEmpty
          ? materialId
          : null,
      isPinned: value['is_pinned'] == true,
      validUntil: parsedUntil,
    );
  }
}

bool _sameValidUntil(DateTime? left, DateTime? right) {
  if (left == null || right == null) return left == right;
  return left.toUtc() == right.toUtc();
}

enum MemorySource {
  user('user'),
  inferred('inferred');

  const MemorySource(this.value);

  final String value;
}

enum MemoryCardAction implements CodedEnum {
  add('add', '新增'),
  update('update', '修改'),
  delete('delete', '删除');

  const MemoryCardAction(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static MemoryCardAction fromValue(String? value) => switch (value) {
    'update' => update,
    'delete' => delete,
    _ => add,
  };
}

enum MemoryCardStatus implements CodedEnum {
  pending('pending', '待确认'),
  accepted('accepted', '已记下'),
  dismissed('dismissed', '不记'),
  unknown('', '状态未知');

  const MemoryCardStatus(this.value, this.label);

  @override
  final String value;

  @override
  final String label;

  static MemoryCardStatus fromValue(String? value) =>
      codedValueOr(MemoryCardStatus.values, value, unknown: unknown);
}

/// 单条记忆允许写入的长度上限（与 `memory` 及工具描述共用）。
const int memoryContentLimit = 2000;
