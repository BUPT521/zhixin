import '../rules/coded_enum.dart';
import '../rules/content_identity.dart' as identity;
import '../rules/time_format.dart';
import 'memory.dart';

/// 一条记忆进入库、消息或帮助之前的草案形态；模型推断与用户明说都走这里。
///
/// 讨论里存进回答消息的 `memory_items`、作答里随帮助存进 `help_json` 的
/// `memories`，以及模型工具给出的记忆，原先分别是三个类、两套序列化；现在
/// 卡片编号、处理状态与提交编号也放在这里，存储与读取只认这一份。
class MemoryDraft {
  const MemoryDraft({
    required this.kind,
    required this.content,
    this.validUntil,
    this.source = MemorySource.inferred,
    this.action = MemoryCardAction.add,
    this.targetId,
    this.previousContent,
    this.searchTerms = '',
    this.id = '',
    this.status = MemoryCardStatus.pending,
    this.commitId,
  });

  final MemoryKind kind;
  final String content;
  final DateTime? validUntil;

  /// 这句话是用户明确说的，还是模型根据记录推断的。
  final MemorySource source;

  /// 这一条要新增、修改还是删除；修改与删除用 [targetId] 指向原条目。
  final MemoryCardAction action;

  /// 修改与删除的目标记忆编号；新增为空。
  final String? targetId;

  /// 修改与删除的原文，卡片上显示“改了什么”“删的是什么”。
  final String? previousContent;

  /// 写入时顺带给出的检索线索，只进全文索引，不在界面显示。
  final String searchTerms;

  /// 卡片在所属消息或帮助里的编号；只在存储后使用，模型给出的草案为空。
  final String id;

  /// 卡片当前的处理状态；写入后带回执，撤销后回到待确认。
  final MemoryCardStatus status;

  /// 写入记忆的那次提交；撤销之后这条卡片回到待确认并清掉编号。
  final int? commitId;

  /// 内容是否超过写入上限；超长的记忆不截半句，直接不写。
  ///
  /// 按码位计数，与界面、工具参数校验和表的 `CHECK`（SQLite `length()` 数码位）
  /// 使用同一个口径；按 UTF-16 码元数会把表情和扩展区汉字算成两倍。
  bool get tooLong =>
      action != MemoryCardAction.delete &&
      content.trim().runes.length > memoryContentLimit;

  String get validLabel => formatMemoryValidUntil(validUntil);

  String get contentId => identity.contentId('memory', [
    action.value,
    targetId,
    kind.value,
    content.trim(),
    validUntil?.toUtc().toIso8601String(),
    source.value,
  ]);

  MemoryDraft copyWith({
    MemoryCardStatus? status,
    int? commitId,
    bool clearCommitId = false,
  }) => MemoryDraft(
    kind: kind,
    content: content,
    validUntil: validUntil,
    source: source,
    action: action,
    targetId: targetId,
    previousContent: previousContent,
    searchTerms: searchTerms,
    id: id,
    status: status ?? this.status,
    commitId: clearCommitId ? null : (commitId ?? this.commitId),
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'kind': kind.value,
    'content': content,
    if (validUntil != null) 'valid_until': formatDateTime(validUntil!),
    'source': source.value,
    if (action != MemoryCardAction.add) 'action': action.value,
    if (targetId != null) 'target_id': targetId,
    if (previousContent != null) 'previous_content': previousContent,
    if (searchTerms.isNotEmpty) 'search_terms': searchTerms,
    'status': status.value,
    if (commitId != null) 'commit_id': commitId,
  };

  /// 读回一条草案；内容为空、类型或时刻坏掉的条目整条丢弃。
  static MemoryDraft? fromJson(Object? value) {
    if (value is! Map) return null;
    final kind = value['kind'];
    final content = value['content'];
    if (kind is! String || content is! String || content.trim().isEmpty) {
      return null;
    }
    final id = value['id'];
    final status = value['status'];
    final validUntil = value['valid_until'];
    final source = value['source'];
    final action = value['action'];
    final targetId = value['target_id'];
    final previousContent = value['previous_content'];
    final searchTerms = value['search_terms'];
    final commitId = value['commit_id'];
    final DateTime? parsedUntil;
    try {
      parsedUntil = validUntil is String ? optionalDateTime(validUntil) : null;
    } on FormatException {
      // 模型给出的时刻坏了只当作没有期限，不让整条回答失败。
      return null;
    }
    return MemoryDraft(
      id: id is String ? id : '',
      kind: MemoryKind.fromValue(kind),
      content: content.trim(),
      validUntil: parsedUntil,
      source: source == MemorySource.user.value
          ? MemorySource.user
          : MemorySource.inferred,
      action: MemoryCardAction.fromValue(action is String ? action : null),
      targetId: targetId is String && targetId.isNotEmpty ? targetId : null,
      previousContent: previousContent is String ? previousContent : null,
      searchTerms: searchTerms is String ? searchTerms : '',
      status: MemoryCardStatus.fromValue(status is String ? status : null),
      commitId: commitId is int ? commitId : null,
    );
  }

  static List<MemoryDraft> decodeList(Object? value) => [
    if (value is List)
      for (final item in value) ?fromJson(item),
  ];
}

/// 记忆是用户明确说的，还是模型根据记录推断的；两者进入卡片的方式不同。
enum MemorySource {
  user('user'),
  inferred('inferred');

  const MemorySource(this.value);

  final String value;
}

/// 一条记忆卡片要做的事：新增、修改或删除。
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

/// 一条记忆卡片的处理状态；只在草案所属的消息或帮助里记录。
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

/// 单条记忆允许写入的长度；讨论、作答与模型工具描述共用这一个上限。
///
/// 表的 `CHECK` 同样是 2000 字。召回按总字数预算挑选条目，不再对单条截断，
/// 所以这里与表的上限一致（ADR-0051 决定第 6 条）。
const int memoryContentLimit = 2000;
