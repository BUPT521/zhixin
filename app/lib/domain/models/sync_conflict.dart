/// 本机最多保留的隔离记录条数；超出时丢弃最旧的一条并标记截断。
const int syncConflictLimit = 50;

/// 同步与撤销冲突提示中使用的记录名称。
const syncTableLabels = {
  'tag': '标签',
  'setting': '设置',
  'material': '材料',
  'material_page': '材料页',
  'question': '题目',
  'attempt': '作答',
  'conversation': '讨论',
  'message': '消息',
  'plan_item': '待办',
  'memory': '记忆',
  'link': '关联',
};

/// 一条因本机约束失败而没有写入的远端行。
///
/// 隔离记录只用于本机查看与按需重试：它不参与同步、不改写本机业务行，也不
/// 让游标停在页前；重试与忽略由用户在账号卡打开的面板里决定。
class SyncConflict {
  const SyncConflict({
    required this.tableName,
    required this.rowId,
    required this.serverSeq,
    required this.reason,
    required this.recordedAt,
  });

  factory SyncConflict.fromJson(Map<String, Object?> json) => SyncConflict(
    tableName: json['table_name'] as String? ?? '',
    rowId: json['row_id'] as String? ?? '',
    serverSeq: (json['server_seq'] as num?)?.toInt() ?? 0,
    reason: json['reason'] as String? ?? '',
    recordedAt: json['recorded_at'] as String? ?? '',
  );

  final String tableName;
  final String rowId;
  final int serverSeq;

  /// 面向用户的约束说明，例如“唯一键与本机已有记录重复”。
  final String reason;

  /// 记下这条冲突的时刻（UTC 毫秒 ISO-8601）。
  final String recordedAt;

  Map<String, Object?> toJson() => {
    'table_name': tableName,
    'row_id': rowId,
    'server_seq': serverSeq,
    'reason': reason,
    'recorded_at': recordedAt,
  };
}

/// 本机隔离记录的概览；[items] 按记录先后排列，最新一条在末尾。
class SyncConflictSummary {
  const SyncConflictSummary({this.items = const [], this.truncated = false});

  final List<SyncConflict> items;

  /// 记录曾经超过 [syncConflictLimit] 条，更早的记录已经丢弃。
  final bool truncated;

  int get count => items.length;

  SyncConflict? get latest => items.isEmpty ? null : items.last;

  /// 最早一条冲突的 `server_seq`；重试时游标回退到它的前一条。
  int? get earliestServerSeq => items.isEmpty
      ? null
      : items
            .map((item) => item.serverSeq)
            .reduce((earliest, seq) => seq < earliest ? seq : earliest);
}
