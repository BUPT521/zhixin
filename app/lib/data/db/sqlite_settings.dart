import 'package:sqlite3/sqlite3.dart' as sqlite;

/// 本机库连接的有限等待时间。业务连接与备份导出共用这一档，
/// 避免并发检查点、导出或短时占用时立即报数据库被锁。
const int zhixinSqliteBusyTimeoutMillis = 5000;

/// 维护段一轮最多归还的空闲页数。4 KiB 页大小下 256 页约 1 MiB，单轮只占用
/// 写锁几毫秒到几十毫秒；其余空闲页留到下一次维护继续归还（ADR-0102 决定 7）。
const int zhixinIncrementalVacuumPages = 256;

/// 新库在首次建表前开启增量空闲页回收，之后随 `PRAGMA incremental_vacuum`
/// 在线归还页空间而不必整库重建（ADR-0019 / 批 5 Z4）。
void configureZhixinSqliteDatabase(sqlite.Database db) {
  db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
  if (db.userVersion != 0) return;
  final objects = db.select(
    "SELECT 1 FROM sqlite_master "
    "WHERE name NOT LIKE 'sqlite_%' LIMIT 1",
  );
  if (objects.isEmpty) {
    db.execute('PRAGMA auto_vacuum = INCREMENTAL');
  }
}

/// 维护段执行的有限步空闲页回收语句；页数上限见
/// [zhixinIncrementalVacuumPages]。
String incrementalVacuumStatement({int pages = zhixinIncrementalVacuumPages}) =>
    'PRAGMA incremental_vacuum($pages)';
