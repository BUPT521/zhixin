import 'package:sqlite3/sqlite3.dart' as sqlite;

/// 本机库连接的有限等待时间。业务连接、升级检查与备份导出共用这一档，
/// 避免并发检查点、导出或短时占用时立即报数据库被锁。
const int zhixinSqliteBusyTimeoutMillis = 5000;

/// 新库在首次建表前开启增量空闲页回收，之后随 `PRAGMA incremental_vacuum`
/// 在线归还页空间而不必整库重建（ADR-0019 / 批 5 Z4）。
void configureZhixinSqliteDatabase(sqlite.Database db) {
  db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
  final hasTables = db.select(
    "SELECT 1 FROM sqlite_master WHERE type = 'table' "
    "AND name NOT LIKE 'sqlite_%' LIMIT 1",
  );
  if (hasTables.isEmpty) {
    db.execute('PRAGMA auto_vacuum = INCREMENTAL');
  }
}
