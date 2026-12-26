/// 字面命中的 SQL 条件：查询原文出现在这一列里，且命中之后不紧接数字、ASCII
/// 字母或下划线。
///
/// 与 `domain/rules/search_terms.dart` 的 `literalMatchIndex` 是同一条边界规则的
/// 两种写法，一处给 SQL、一处给内存里的材料列表：`例 3-2` 因此不会命中
/// `例 3-20`，`a_b` 不会命中 `a_bc`。第一次出现的位置紧接这些字符时继续找后
/// 面出现的位置，所以“例 3-20，见例 3-2”仍能命中“例 3-2”。改一处要同时改
/// 另一处。
///
/// 查询原文按 GLOB 元字符转义后作为模式绑定，边界写法是“命中之后至少跟一个
/// 非单词字符，后面任意”，另加一条“文本以命中结尾”的模式覆盖末尾命中。
/// 大小写折叠沿用 SQLite 的 `lower()`，与原来的 `instr(lower(..))` 相同，只
/// 处理 ASCII 字母；空白查询与内存规则一致，不命中任何文本。
({String sql, List<Object> values}) literalMatchSql(
  String column,
  String text,
) {
  final needle = text.trim();
  if (needle.isEmpty) return (sql: '0', values: const <Object>[]);
  final pattern = literalGlobPattern(needle);
  return (
    sql:
        "(lower($column) GLOB lower(?) OR "
        "lower($column) GLOB (lower(?) || '[^0-9A-Za-z_]*'))",
    values: <Object>[pattern, pattern],
  );
}

/// 固定的 Drift 查询和动态检索共用同一份字面模式，用户输入的通配符按原文查找。
String literalGlobPattern(String text) => '*${_globLiteral(text.trim())}';

/// 多列任一命中：各列的条件用 OR 连接，整体加括号。
///
/// 绑定参数的顺序与 SQL 里占位符出现的先后一致，逐列拼接。
({String sql, List<Object> values}) literalMatchAny(
  List<String> columns,
  String text,
) {
  final parts = <String>[];
  final values = <Object>[];
  for (final column in columns) {
    final match = literalMatchSql(column, text);
    if (match.values.isEmpty) continue;
    parts.add(match.sql);
    values.addAll(match.values);
  }
  if (parts.isEmpty) return (sql: '0', values: const <Object>[]);
  return (sql: '(${parts.join(' OR ')})', values: values);
}

/// GLOB 没有转义符，元字符要写成只含该字符的字符组：`*` 写成 `[*]`，`[` 写
/// 成 `[[]`，`]` 写成 `[]]`。否则用户查 `a*b` 会按通配符命中 `axb`。
String _globLiteral(String text) {
  final buffer = StringBuffer();
  for (var index = 0; index < text.length; index++) {
    final code = text.codeUnitAt(index);
    switch (code) {
      case 0x2a:
        buffer.write('[*]');
      case 0x3f:
        buffer.write('[?]');
      case 0x5b:
        buffer.write('[[]');
      case 0x5d:
        buffer.write('[]]');
      default:
        buffer.writeCharCode(code);
    }
  }
  return buffer.toString();
}
