import 'package:flutter_test/flutter_test.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:zhixin/data/repository/literal_match.dart';
import 'package:zhixin/domain/rules/search_terms.dart';

/// 字面命中在 SQL 与内存里各有一份写法（审查 §6），逐条核对两份结果一致。
///
/// SQL 条件负责记录检索与材料查找，内存函数负责给命中结果写原因；边界与
/// 后续位置的处理只改一处时，这里会先失败。
void main() {
  late Database db;

  const texts = <String>[
    '例 3-20，见例 3-2',
    '例 3-2，见例 3-20',
    'a_bc 和 a_b',
    'a_b 和 a_bc',
    '例 3-20 与例 3-2 和例 3-2x',
    'a_b1 a_b_ a_b',
    '结尾是例 3-2',
    '例 3-2',
    '例 3-20',
    '含 [方括号] 与 a*b、a?b',
    'axb 不是 a_b，a_b 才是',
    'f(x) 与 F(X)',
  ];

  const queries = <String>[
    '例 3-2',
    '例 3-20',
    'a_b',
    'A_B',
    'f(x)',
    '[方括号]',
    'a*b',
    'a?b',
    '例',
    '   ',
  ];

  setUp(() {
    db = sqlite3.openInMemory();
    db.execute(
      'CREATE TABLE sample (id INTEGER PRIMARY KEY, content TEXT NOT NULL)',
    );
    for (var index = 0; index < texts.length; index++) {
      db.execute('INSERT INTO sample (id, content) VALUES (?, ?)', [
        index,
        texts[index],
      ]);
    }
  });

  tearDown(() => db.close());

  test('SQL 条件与内存规则逐条一致', () {
    for (final query in queries) {
      final match = literalMatchSql('content', query);
      for (var index = 0; index < texts.length; index++) {
        final rows = db.select(
          'SELECT 1 FROM sample WHERE id = ? AND (${match.sql})',
          [index, ...match.values],
        );
        expect(
          rows.isNotEmpty,
          literalMatchIndex(texts[index], query) >= 0,
          reason: '查询“$query”与文本“${texts[index]}”',
        );
      }
    }
  });

  test('首处被近似写法挡住时继续找后续位置', () {
    // 文档 §6 给出的四组样本。
    expect(_sqlMatch(db, '例 3-2', '例 3-20，见例 3-2'), isTrue);
    expect(_sqlMatch(db, '例 3-2', '例 3-20'), isFalse);
    expect(_sqlMatch(db, 'a_b', 'a_bc 和 a_b'), isTrue);
    expect(_sqlMatch(db, 'a_b', 'a_bc'), isFalse);
  });

  test('查询里的 GLOB 元字符按原样匹配', () {
    expect(_sqlMatch(db, 'a*b', 'axb 与 a*b'), isTrue);
    expect(_sqlMatch(db, 'a*b', 'axb'), isFalse);
    expect(_sqlMatch(db, '[方括号]', '含 [方括号] 的写法'), isTrue);
    expect(_sqlMatch(db, '*', '没有星号'), isFalse);
  });
}

bool _sqlMatch(Database db, String query, String text) {
  final match = literalMatchSql('content', query);
  final rows = db.select(
    'SELECT (${match.sql}) AS hit FROM (SELECT ? AS content)',
    [...match.values, text],
  );
  return rows.first['hit'] == 1;
}
