import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/raw_executor.dart';

/// `sqlite3` 直连执行器（`SqliteRawDatabase`）：副本、恢复预检与只读校验共用这一份
/// 实现，事务、外键开关与“不支持仓库查询”的行为要和 drift 主库一致。
void main() {
  late Directory dir;
  late String dbPath;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_sqlite_executor_');
    dbPath = p.join(dir.path, 'copy.db');
    final db = sqlite.sqlite3.open(dbPath);
    try {
      db.execute(
        'CREATE TABLE note (id TEXT NOT NULL PRIMARY KEY, body TEXT '
        'NOT NULL DEFAULT \'\')',
      );
      db.execute(
        'CREATE TABLE child (id TEXT NOT NULL PRIMARY KEY, '
        'parent_id TEXT NOT NULL REFERENCES parent (id))',
      );
      db.execute('CREATE TABLE parent (id TEXT NOT NULL PRIMARY KEY)');
      db.execute("INSERT INTO parent (id) VALUES ('p1')");
    } finally {
      db.close();
    }
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  SqliteRawDatabase openCopy() =>
      SqliteRawDatabase(sqlite.sqlite3.open(dbPath));

  /// 副本上的行数；用另开的一次性连接读，避免受被测执行器的事务状态影响。
  int noteCount() {
    final db = sqlite.sqlite3.open(dbPath, mode: sqlite.OpenMode.readOnly);
    try {
      return db.select('SELECT COUNT(*) AS n FROM note').single['n']! as int;
    } finally {
      db.close();
    }
  }

  test('执行带参数的语句：插入返回新行编号，更新与删除返回受影响行数', () async {
    final raw = openCopy();
    addTearDown(raw.close);

    expect(
      await raw.execute("INSERT INTO note (id, body) VALUES (?, ?)", [
        'n1',
        '第一条',
      ]),
      1,
      reason: '插入返回新行的编号',
    );
    expect(
      await raw.execute("INSERT INTO note (id, body) VALUES ('n2', '')"),
      2,
    );
    expect(
      await raw.execute("UPDATE note SET body = ? WHERE id = ?", ['改过', 'n1']),
      1,
    );
    expect(
      await raw.execute("DELETE FROM note WHERE id = ?", ['n2']),
      1,
      reason: '删除与更新一样返回受影响的行数',
    );
    expect(
      await raw.execute('PRAGMA foreign_keys'),
      0,
      reason: '没有行数概念的语句一律返回 0',
    );
    expect(await raw.rawQuery('SELECT body FROM note WHERE id = ?', ['n1']), [
      {'body': '改过'},
    ]);
    expect(raw.driftConnection, isNull, reason: '只读副本没有 drift 连接');
  });

  test('事务提交后写入保留，动作抛错时整笔回滚', () async {
    final raw = openCopy();
    addTearDown(raw.close);

    expect(
      await raw.transaction((txn) async {
        await txn.execute("INSERT INTO note (id, body) VALUES ('c1', '提交')");
        return 'done';
      }),
      'done',
    );
    expect(noteCount(), 1);

    await expectLater(
      raw.transaction((txn) async {
        await txn.execute("INSERT INTO note (id, body) VALUES ('c2', '回滚')");
        throw StateError('写入失败');
      }),
      throwsStateError,
    );
    expect(noteCount(), 1, reason: '动作抛错时事务整体回滚');
    expect(await raw.rawQuery("SELECT id FROM note WHERE id = 'c2'"), isEmpty);
  });

  test('暂时关掉外键检查，动作结束后恢复', () async {
    final raw = openCopy();
    addTearDown(raw.close);
    await raw.execute('PRAGMA foreign_keys = ON');

    // 先确认外键检查生效：父行不存在时插入子行被拒绝。
    await expectLater(
      raw.execute("INSERT INTO child (id, parent_id) VALUES ('c1', 'missing')"),
      throwsA(isA<sqlite.SqliteException>()),
    );

    expect(
      await raw.withoutForeignKeys(
        () => raw.execute(
          "INSERT INTO child (id, parent_id) VALUES ('c2', 'missing')",
        ),
      ),
      1,
    );
    expect(await raw.rawQuery("SELECT id FROM child WHERE id = 'c2'"), [
      {'id': 'c2'},
    ]);

    // 动作结束后外键检查已经恢复，下一笔违规写入仍会被拒绝。
    await expectLater(
      raw.execute("INSERT INTO child (id, parent_id) VALUES ('c3', 'missing')"),
      throwsA(isA<sqlite.SqliteException>()),
    );
    expect(await raw.rawQuery('PRAGMA foreign_keys'), [
      {'foreign_keys': 1},
    ]);
  });

  test('动作抛错时外键检查同样恢复', () async {
    final raw = openCopy();
    addTearDown(raw.close);
    await raw.execute('PRAGMA foreign_keys = ON');

    await expectLater(
      raw.withoutForeignKeys<void>(() async {
        throw StateError('动作失败');
      }),
      throwsStateError,
    );
    expect(await raw.rawQuery('PRAGMA foreign_keys'), [
      {'foreign_keys': 1},
    ], reason: 'finally 里恢复外键检查，失败路径也不例外');
  });

  test('直连执行器不执行仓库查询，按用法错误报出', () async {
    final raw = openCopy();
    addTearDown(raw.close);

    // 两个入口是同步抛出的：只读副本根本没有 drift 连接，不必等到 await。
    expect(
      () => raw.selectGenerated((db) => Future<void>.value()),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          '只读副本不执行仓库查询',
        ),
      ),
    );
    expect(
      () => raw.writeGenerated((db) => Future<void>.value()),
      throwsStateError,
    );
    expect(() => requireAppDatabase(raw), throwsStateError);
  });

  test('只读打开的副本能查询但不能写入', () async {
    final raw = openReadOnlyDatabase(dbPath);
    addTearDown(raw.close);

    expect(await raw.rawQuery('SELECT COUNT(*) AS n FROM parent'), [
      {'n': 1},
    ]);
    await expectLater(
      raw.execute("INSERT INTO parent (id) VALUES ('p2')"),
      throwsA(isA<sqlite.SqliteException>()),
    );
    expect(noteCount(), 0);
  });
}
