/// 备份包里的引用检查报告（清单 B11、B23）。
///
/// 导出前与恢复预检各跑一次同样的检查：库的外键，以及 `link` 的两端是否都
/// 存在。检查结果只作说明，不拒绝整包：拉取追平时外键检查是关着的，本机可能
/// 本来就有悬空引用，这样的备份也必须能恢复（B23）。
library;

/// 一处引用问题来自哪一类检查。
enum ReferenceIssueKind {
  /// `PRAGMA foreign_key_check` 报出的外键缺失。
  foreignKey('foreign_key', '外键'),

  /// `link` 的 `source` 或 `target` 端在库里找不到对应行。
  link('link', '关联');

  const ReferenceIssueKind(this.value, this.label);

  final String value;
  final String label;

  /// 认不出的类别按关联处理：报告只用于说明，不需要为此拒绝整包。
  static ReferenceIssueKind fromValue(String? value) =>
      value == foreignKey.value ? foreignKey : link;
}

/// 一处引用问题：哪张表的哪一行缺了引用的对象。
class ReferenceIssue {
  const ReferenceIssue({
    required this.kind,
    required this.table,
    required this.id,
    required this.detail,
  });

  final ReferenceIssueKind kind;

  /// 问题所在的表：外键问题是被检查的行，关联问题是 `link`。
  final String table;
  final String id;

  /// 可读说明，例如“source 端 question/q-1 不存在”。
  final String detail;

  /// 界面上的单行说法：类别、对象与原因。
  String get describe => '${kind.label}：$table/$id，$detail';

  Map<String, Object?> toJson() => {
    'kind': kind.value,
    'table': table,
    'id': id,
    'detail': detail,
  };

  /// 读取一条报告项；字段不全或类型不对时返回空，报告本身不作为拒绝依据。
  static ReferenceIssue? fromJson(Object? value) {
    if (value is! Map) return null;
    final table = value['table'];
    final id = value['id'];
    final detail = value['detail'];
    if (table is! String || id is! String || detail is! String) return null;
    return ReferenceIssue(
      kind: ReferenceIssueKind.fromValue(
        value['kind'] is String ? value['kind'] as String : null,
      ),
      table: table,
      id: id,
      detail: detail,
    );
  }
}

/// 一次引用检查的结果；`manifest.json` 的 `reference_report` 只存这一份结构。
///
/// 行数可能很多，报告只列出前 [maxListedIssues] 处，用 [count] 与 [truncated]
/// 说明实际数量；旧清单没有这个字段时按空报告读取。
class ReferenceReport {
  const ReferenceReport({
    this.issues = const [],
    this.total,
    this.truncated = false,
  });

  /// 没有发现引用问题，也用于旧清单与读取失败时的缺省值。
  static const empty = ReferenceReport();

  /// 报告里最多列出的问题数量；只影响说明体积，不改变检查本身。
  static const maxListedIssues = 50;

  final List<ReferenceIssue> issues;

  /// 实际发现的问题总数；为空表示与 [issues] 数量一致。
  final int? total;

  /// 问题数量超过 [maxListedIssues]、只列出了前几处。
  final bool truncated;

  int get count => total ?? issues.length;

  bool get isEmpty => count == 0;

  /// 已列出的外键问题数量；截断时只统计列出的部分。
  int get listedForeignKeyCount => issues
      .where((issue) => issue.kind == ReferenceIssueKind.foreignKey)
      .length;

  /// 已列出的关联问题数量；截断时只统计列出的部分。
  int get listedLinkCount =>
      issues.where((issue) => issue.kind == ReferenceIssueKind.link).length;

  /// 确认框与恢复结果里的一句话说明。
  String get summary {
    if (isEmpty) return '未发现引用问题';
    if (issues.isEmpty) return '发现 $count 处引用问题（明细未列出）';
    final tail = truncated ? '，仅列出前 ${issues.length} 处' : '';
    return '发现 $count 处引用问题'
        '（外键 $listedForeignKeyCount 处、关联 $listedLinkCount 处$tail）';
  }

  /// 最多前 [limit] 处的单行说明，供界面列明细。
  List<String> briefLines({int limit = 3}) => [
    for (final issue in issues.take(limit)) issue.describe,
  ];

  Map<String, Object?> toJson() => {
    'issues': [for (final issue in issues) issue.toJson()],
    'total': count,
    'truncated': truncated,
  };

  /// 宽容读取清单里的报告：缺字段、类型不对或未知键都按空报告处理。
  static ReferenceReport fromJson(Object? value) {
    if (value is! Map) return empty;
    final rawIssues = value['issues'];
    final issues = <ReferenceIssue>[
      if (rawIssues is List)
        for (final raw in rawIssues) ?ReferenceIssue.fromJson(raw),
    ];
    final rawTotal = value['total'];
    final total = rawTotal is int && rawTotal >= issues.length
        ? rawTotal
        : issues.length;
    final truncated = value['truncated'] == true || total > issues.length;
    if (issues.isEmpty && total == 0) return const ReferenceReport();
    return ReferenceReport(issues: issues, total: total, truncated: truncated);
  }
}
