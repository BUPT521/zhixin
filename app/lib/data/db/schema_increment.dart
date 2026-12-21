import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../domain/rules/time_format.dart';
import 'sqlite_settings.dart';

/// 43 起冻结后的一次原地增量升级（清单第 7 节第 6 条）。
///
/// 每次升级只登记这个版本新增的行为：`ALTER TABLE … ADD COLUMN`、`CREATE TABLE`、
/// `CREATE INDEX`、`DROP INDEX` 与必要的回填 `UPDATE`。不拷贝整库，不重建云端。
class FrozenSchemaIncrement {
  const FrozenSchemaIncrement({
    required this.version,
    required this.statements,
    this.syncedColumns = const {},
    this.syncedTables = const {},
  });

  /// 升级完成后的结构版本号。
  final int version;

  /// 在本机库上原地执行的语句，按顺序执行。
  final List<String> statements;

  /// 本次给同步表新增的列，写成 `表名.列名`；非空时升级后重置拉取游标。
  final Set<String> syncedColumns;

  /// 本次新增的同步表；非空时升级后重置拉取游标。
  final Set<String> syncedTables;
}

/// 已登记的全部增量升级；44 起在这里追加一条，不修改已发布的条目。
const List<FrozenSchemaIncrement> frozenSchemaIncrements = [];

/// 在旧库上原地执行 43 之后的增量升级。
///
/// 升级完成后写回 `app_meta.schema_version` 与 `PRAGMA user_version`。本次给
/// 同步表加了列或表时，把 `sync_last_seq` 清零：升级前这台设备拉到新列时按
/// 规则丢掉了它，本机行缺的值只在服务端，重新拉取按 LWW 覆盖即可补齐，本机
/// 未推送的改动仍留在 `sync_outbox`。重新拉取不动云端数据。
void upgradeFrozenSchema(
  String path, {
  required int targetVersion,
  required DateTime now,
}) {
  final db = sqlite.sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
    final current = _userVersion(db);
    if (current >= targetVersion) return;
    db.execute('BEGIN IMMEDIATE');
    try {
      var resetCursor = false;
      for (final step in frozenSchemaIncrements) {
        if (step.version <= current || step.version > targetVersion) continue;
        for (final statement in step.statements) {
          db.execute(statement);
        }
        resetCursor =
            resetCursor ||
            step.syncedColumns.isNotEmpty ||
            step.syncedTables.isNotEmpty;
      }
      final stamp = formatDateTime(now);
      db.execute(
        'INSERT INTO app_meta (key, value, updated_at) VALUES (?, ?, ?) '
        'ON CONFLICT (key) DO UPDATE SET value = excluded.value, '
        'updated_at = excluded.updated_at',
        ['schema_version', '$targetVersion', stamp],
      );
      if (resetCursor) {
        db.execute(
          'INSERT INTO app_meta (key, value, updated_at) VALUES (?, ?, ?) '
          'ON CONFLICT (key) DO UPDATE SET value = excluded.value, '
          'updated_at = excluded.updated_at',
          ['sync_last_seq', '0', stamp],
        );
      }
      db.execute('PRAGMA user_version = $targetVersion');
      db.execute('COMMIT');
    } catch (_) {
      db.execute('ROLLBACK');
      rethrow;
    }
  } finally {
    db.close();
  }
}

int _userVersion(sqlite.Database db) {
  final rows = db.select('PRAGMA user_version');
  if (rows.isEmpty) return 0;
  final value = rows.first.values.first;
  return value is int ? value : 0;
}
