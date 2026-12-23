import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:zhixin/data/backup/backup_manifest.dart' show BackupException;
import 'package:zhixin/data/backup/restore_validation.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// 恢复预检对坏包的拒绝：版本、对象白名单、表、必需字段与 app_meta 记录的
/// 版本不匹配都给出具体类别与说明，并且只接受当前 schema 的整库。
void main() {
  late Directory dir;
  late String seededPath;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_restore_check_');
    seededPath = p.join(dir.path, 'seeded.db');
    final db = await openZhixinDatabase(path: seededPath);
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    await db.close();
  });

  tearDown(() async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄稍后释放，清理报错不影响断言。
    }
  });

  /// 复制一份当前版本的库，供各用例改坏其中一处。
  String copyAs(String name) {
    final target = p.join(dir.path, name);
    File(seededPath).copySync(target);
    return target;
  }

  void tamper(String path, void Function(Database db) change) {
    final db = sqlite3.open(path);
    try {
      change(db);
    } finally {
      db.close();
    }
  }

  Future<void> expectRejected(
    String path, {
    int? manifestSchemaVersion,
    required String category,
    required String detail,
  }) async {
    final validator = StagedRestoreValidator(
      schemaVersion: zhixinSchemaVersion,
    );
    await expectLater(
      validator.validate(
        path: path,
        manifestSchemaVersion: manifestSchemaVersion ?? zhixinSchemaVersion,
      ),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          allOf(contains('恢复校验未通过（$category）'), contains(detail)),
        ),
      ),
    );
  }

  test('当前版本的完整库通过校验', () async {
    await StagedRestoreValidator(schemaVersion: zhixinSchemaVersion)
        .validate(path: seededPath, manifestSchemaVersion: zhixinSchemaVersion);
  });

  test('数据库文件打不开时按版本类别拒绝', () async {
    // 传入目录：只读打开会直接失败，走到“数据库无法读取”这一支。
    await expectRejected(dir.path, category: '版本', detail: '数据库无法读取');
  });

  test('没有版本信息的库不被接受', () async {
    final path = p.join(dir.path, 'no-version.db');
    final db = sqlite3.open(path);
    try {
      db.execute('CREATE TABLE demo (id TEXT)');
    } finally {
      db.close();
    }
    await expectRejected(path, category: '版本', detail: '数据库没有版本信息');
  });

  test('库版本与当前程序不一致时说明实际版本', () async {
    final path = copyAs('v41.db');
    tamper(path, (db) => db.execute('PRAGMA user_version = 41'));
    await expectRejected(
      path,
      category: '版本',
      detail: '数据库是 v41，当前只接受 v$zhixinSchemaVersion。',
    );
  });

  test('manifest 记录的版本与库实际版本不一致时拒绝', () async {
    await expectRejected(
      copyAs('manifest-mismatch.db'),
      manifestSchemaVersion: zhixinSchemaVersion - 1,
      category: '版本',
      detail: '无法确认这份包记录的是同一份数据',
    );
  });

  test('包里的库带有当前程序不认识的表时拒绝', () async {
    final path = copyAs('extra-table.db');
    tamper(path, (db) => db.execute('CREATE TABLE rev_stage_demo (id TEXT)'));
    await expectRejected(path, category: '对象', detail: '表 rev_stage_demo');
  });

  test('缺少业务表的库按当前结构打开后被拒绝', () async {
    final path = copyAs('missing-table.db');
    tamper(path, (db) => db.execute('DROP TABLE question'));
    await expectRejected(path, category: '表结构', detail: '数据库缺少表 question');
  });

  test('恢复预检拒绝未登记的列', () async {
    final path = copyAs('extra-column.db');
    tamper(
      path,
      (db) => db.execute('ALTER TABLE question ADD COLUMN extra TEXT'),
    );
    await expectRejected(
      path,
      category: '表结构',
      detail: 'question 含有未知字段 extra',
    );
  });

  test('恢复预检拒绝其他同步协议版本', () async {
    final path = copyAs('protocol.db');
    tamper(
      path,
      (db) => db.execute(
        "UPDATE app_meta SET value = '0' WHERE key = 'sync_protocol_version'",
      ),
    );
    await expectRejected(path, category: '版本', detail: '同步协议版本与当前版本不一致');
  });

  test('app_meta 记录的版本与结构版本不一致时拒绝', () async {
    final path = copyAs('meta-version.db');
    tamper(
      path,
      (db) => db.execute(
        "UPDATE app_meta SET value = '99' WHERE key = 'schema_version'",
      ),
    );
    await expectRejected(
      path,
      category: '表结构',
      detail: 'app_meta.schema_version 与 v$zhixinSchemaVersion 不一致',
    );
  });

  test('业务表缺少必需字段时拒绝', () async {
    final path = copyAs('missing-column.db');
    tamper(
      path,
      (db) => db.execute('ALTER TABLE question DROP COLUMN reference_solution'),
    );
    await expectRejected(
      path,
      category: '表结构',
      detail: 'question 缺少字段 reference_solution',
    );
  });
}
