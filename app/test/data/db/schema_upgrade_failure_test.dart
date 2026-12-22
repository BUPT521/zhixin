import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;
import 'package:zhixin/data/db/schema_upgrade.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// 升级入口的版本判定与失败处理：能升的升，升不了的保留原库并说明原因。
///
/// 所有用例都在临时目录里复制或新建旧库，升级一律 `inCurrentIsolate: true`，
/// 不经过后台 isolate。
void main() {
  const samplesDirectory = 'test/data/samples';
  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_upgrade_guard_');
  });

  tearDown(() {
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  String samplesDbPath([String name = 'zhixin.db']) => p.join(dir.path, name);

  String assetsDirOf(String dbPath) => p.join(p.dirname(dbPath), 'assets');

  /// 用仓库里的 schema 42 建表语句建一个 v42 旧库；返回库路径。
  String v42Database({String name = 'zhixin.db'}) {
    final path = samplesDbPath(name);
    final db = sqlite.sqlite3.open(path);
    try {
      db.execute(
        File(p.join(samplesDirectory, 'schema_42.sql')).readAsStringSync(),
      );
      db.execute('PRAGMA user_version = 42');
    } finally {
      db.close();
    }
    return path;
  }

  Set<String> tableNamesOf(String path) {
    final db = sqlite.sqlite3.open(path, mode: sqlite.OpenMode.readOnly);
    try {
      return {
        for (final row in db.select(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name NOT LIKE 'sqlite_%'",
        ))
          row['name'] as String,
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

  List<String> upgradeArtifacts() {
    const suffixes = [
      '.upgrade.tmp',
      '.upgrade.tmp-wal',
      '.upgrade.tmp-shm',
      '.upgrade.tmp-journal',
      '.upgrade.snapshot',
      '.upgrade.snapshot-wal',
      '.upgrade.snapshot-shm',
      '.upgrade.snapshot-journal',
    ];
    return [
      for (final name in dir.listSync().map((entry) => p.basename(entry.path)))
        if (suffixes.any(name.endsWith)) name,
    ];
  }

  test('库版本高于当前应用时拒绝降级打开并说明两个版本号', () async {
    final path = v42Database();
    final futureVersion = zhixinSchemaVersion + 1;
    final db = sqlite.sqlite3.open(path);
    try {
      db.execute('PRAGMA user_version = $futureVersion');
    } finally {
      db.close();
    }

    await expectLater(
      upgradeClientDatabaseIfNeeded(path: path, inCurrentIsolate: true),
      throwsA(
        isA<ClientSchemaDowngradeUnsupported>()
            .having(
              (error) => error.databaseVersion,
              'databaseVersion',
              futureVersion,
            )
            .having(
              (error) => error.supportedVersion,
              'supportedVersion',
              zhixinSchemaVersion,
            )
            .having(
              (error) => error.toString(),
              'toString',
              allOf(
                contains('v$futureVersion'),
                contains('v$zhixinSchemaVersion'),
              ),
            ),
      ),
    );

    expect(userVersionOf(path), futureVersion, reason: '拒绝降级时原库必须原样保留');
    expect(tableNamesOf(path), contains('question'));
    expect(upgradeArtifacts(), isEmpty);
  });

  test('升级中途失败时把底层原因包进异常，原库与旧结构保留', () async {
    final path = v42Database();
    // 占住升级临时库的文件名：临时库打不开，升级走到写临时库这一步失败。
    Directory('$path.upgrade.tmp').createSync();

    await expectLater(
      upgradeClientDatabaseIfNeeded(path: path, inCurrentIsolate: true),
      throwsA(
        isA<ClientSchemaUpgradeFailed>()
            .having(
              (error) => error.message,
              'message',
              '本地数据库从 v42 升级失败，已保留原库',
            )
            .having((error) => error.cause, 'cause', isNotNull)
            .having((error) => error.toString(), 'toString', contains('（')),
      ),
      reason: '原生错误要留给诊断，不能只报一句“升级失败”',
    );

    expect(userVersionOf(path), 42);
    expect(tableNamesOf(path), containsAll(['question', 'attempt', 'memory']));
  });

  test('没有业务表的库不做转换，也不留下升级临时文件', () async {
    final path = samplesDbPath();
    // 建库再删表：文件有 SQLite 头、user_version 为 0，但没有业务表。
    final db = sqlite.sqlite3.open(path);
    try {
      db.execute('CREATE TABLE scratch (id TEXT NOT NULL PRIMARY KEY)');
      db.execute('DROP TABLE scratch');
    } finally {
      db.close();
    }
    expect(tableNamesOf(path), isEmpty);

    await upgradeClientDatabaseIfNeeded(path: path, inCurrentIsolate: true);

    expect(tableNamesOf(path), isEmpty);
    expect(userVersionOf(path), 0);
    expect(upgradeArtifacts(), isEmpty);
  });

  test('旧库缺少业务表时指出缺的是哪一张', () async {
    final path = v42Database();
    final db = sqlite.sqlite3.open(path);
    try {
      db.execute('DROP TABLE question');
    } finally {
      db.close();
    }

    await expectLater(
      upgradeClientDatabaseIfNeeded(path: path, inCurrentIsolate: true),
      throwsA(
        isA<ClientSchemaUpgradeFailed>().having(
          (error) => error.message,
          'message',
          contains('旧数据库缺少业务表 question'),
        ),
      ),
    );

    expect(userVersionOf(path), 42);
    expect(tableNamesOf(path), contains('attempt'));
  });

  test('旧库引用的附件缺失时拒绝升级并保留原库', () async {
    final path = v42Database();
    // 56 个字符的十六进制串是合法的附件哈希形状，但没有对应文件。
    const missingHash =
        '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
    final db = sqlite.sqlite3.open(path);
    try {
      db.execute(
        'INSERT INTO question (id, stem, image_hashes_json, created_at, '
        "updated_at) VALUES ('q1', '配图题', ?, "
        "'2026-12-19T10:00:00.000Z', '2026-12-19T10:00:00.000Z')",
        ['["$missingHash"]'],
      );
    } finally {
      db.close();
    }

    await expectLater(
      upgradeClientDatabaseIfNeeded(
        path: path,
        assetsDir: assetsDirOf(path),
        inCurrentIsolate: true,
      ),
      throwsA(
        isA<ClientSchemaUpgradeFailed>().having(
          (error) => error.message,
          'message',
          allOf(contains(missingHash), contains('缺失或校验失败')),
        ),
      ),
    );

    expect(userVersionOf(path), 42);
    expect(tableNamesOf(path), contains('question'));
    expect(upgradeArtifacts(), isEmpty);
  });

  test('升级失败异常按有没有原因给出两种可读说明', () {
    expect(
      const ClientSchemaUpgradeFailed('本地数据库结构过低').toString(),
      '本地数据库结构过低',
    );
    expect(
      const ClientSchemaUpgradeFailed('升级失败', 'database is locked').toString(),
      '升级失败（database is locked）',
    );
  });
}
