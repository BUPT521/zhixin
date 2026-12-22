import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/schema_increment.dart';
import 'package:zhixin/domain/rules/time_format.dart';

/// 43 起冻结后的原地增量升级：不拷整库，只执行本版新增的语句并写回版本戳。
///
/// 这里用一个最小的旧库直接调 [upgradeFrozenSchema]，把“版本判定”“版本戳与
/// 拉取游标怎么写”“写失败时整笔回滚”分开验；投影升级（v33–v42）另有
/// `schema_upgrade_*_test.dart` 覆盖。
void main() {
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_schema_increment_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  /// 建一个带 `app_meta` 与一张业务表的旧库；`withAppMeta` 为假时只留业务表，
  /// 用来让升级里的版本戳写入失败。
  String legacyDatabase({
    required int userVersion,
    Map<String, String> meta = const {},
    bool withAppMeta = true,
  }) {
    final path = p.join(dir.path, 'zhixin.db');
    final db = sqlite.sqlite3.open(path);
    try {
      if (withAppMeta) {
        db.execute(
          'CREATE TABLE app_meta ('
          'key TEXT NOT NULL PRIMARY KEY, value TEXT NOT NULL, '
          'updated_at TEXT NOT NULL)',
        );
      }
      db.execute('CREATE TABLE note (id TEXT NOT NULL PRIMARY KEY)');
      db.execute("INSERT INTO note (id) VALUES ('keep')");
      for (final entry in meta.entries) {
        db.execute(
          'INSERT INTO app_meta (key, value, updated_at) VALUES (?, ?, ?)',
          [entry.key, entry.value, '2026-12-01T00:00:00.000Z'],
        );
      }
      db.execute('PRAGMA user_version = $userVersion');
    } finally {
      db.close();
    }
    return path;
  }

  Map<String, String> metaOf(String path) {
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    try {
      return {
        for (final row in db.select('SELECT key, value FROM app_meta'))
          row['key'] as String: row['value'] as String,
      };
    } finally {
      db.close();
    }
  }

  int userVersionOf(String path) {
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    try {
      return db.select('PRAGMA user_version').single.values.single as int;
    } finally {
      db.close();
    }
  }

  test('库已到目标版本时不再写版本戳，拉取游标保持原值', () {
    final path = legacyDatabase(
      userVersion: 43,
      meta: {'schema_version': '43', 'sync_last_seq': '251'},
    );

    upgradeFrozenSchema(
      path,
      targetVersion: 43,
      now: DateTime.utc(2027, 1, 5, 9),
    );

    expect(userVersionOf(path), 43);
    expect(metaOf(path), {'schema_version': '43', 'sync_last_seq': '251'});
  });

  test('库版本高于目标版本时原地不动', () {
    final path = legacyDatabase(
      userVersion: 44,
      meta: {'schema_version': '44'},
    );

    // 版本判定只看 PRAGMA user_version，低于它的目标版本一律不做任何事。
    upgradeFrozenSchema(
      path,
      targetVersion: 43,
      now: DateTime.utc(2027, 1, 5, 9),
    );

    expect(userVersionOf(path), 44);
    expect(metaOf(path), {'schema_version': '44'});
  });

  test('升级到目标版本：写回版本号与时间戳，未登记新同步列时不动拉取游标', () {
    final path = legacyDatabase(
      userVersion: 43,
      meta: {'schema_version': '43', 'sync_last_seq': '17', 'keep_key': '1'},
    );
    final now = DateTime.utc(2027, 1, 5, 9, 30);
    // 44 的增量条目还没有登记；登记之后这个用例的期望要跟着改成“按条目执行”。
    expect(
      frozenSchemaIncrements.where((step) => step.version == 44),
      isEmpty,
      reason: '44 登记增量语句之后，本用例的期望需要同步更新',
    );

    upgradeFrozenSchema(path, targetVersion: 44, now: now);

    expect(userVersionOf(path), 44);
    final meta = metaOf(path);
    expect(meta['schema_version'], '44');
    expect(meta['sync_last_seq'], '17', reason: '没有新增同步列或同步表时不重置游标');
    expect(meta['keep_key'], '1');
    // 状态行的时间戳统一写成 UTC ISO 文本，升级时刻由调用方给的时钟决定。
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    try {
      expect(
        db
            .select(
              "SELECT updated_at FROM app_meta WHERE key = 'schema_version'",
            )
            .single['updated_at'],
        formatDateTime(now),
      );
    } finally {
      db.close();
    }
  });

  test('版本戳写不进时整笔回滚，版本号与既有数据保持原样', () {
    final path = legacyDatabase(userVersion: 43, withAppMeta: false);

    expect(
      () => upgradeFrozenSchema(
        path,
        targetVersion: 44,
        now: DateTime.utc(2027, 1, 5, 9),
      ),
      throwsA(isA<sqlite.SqliteException>()),
    );

    // 事务里先写 schema_version 再改 PRAGMA user_version：中途失败必须整笔
    // 回滚，不能留下“版本记成 44 但语句没执行”的库。
    expect(userVersionOf(path), 43);
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    try {
      expect(db.select("SELECT id FROM note").map((row) => row['id']), [
        'keep',
      ]);
    } finally {
      db.close();
    }
  });
}
