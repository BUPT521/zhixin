import 'raw_executor.dart';
import 'schema.dart';

/// 当前数据库允许出现的对象（Schema 37 严格等于 17 张表与 33 个索引）。
///
/// S2 移除类 Git 版本引擎后，本地库不再动态创建 `rev_stage_*` 暂存表、
/// `rev_capture_*` 触发器或任何视图，恢复预检拒绝一切计划外的数据库对象。
Set<String> allowedDatabaseTableNames() => {...schemaTableNames()};

Set<String> allowedDatabaseIndexNames() => {...schemaIndexNames()};

Set<String> allowedDatabaseTriggerNames() => const {};

/// 列出不在允许清单里的数据库对象；空表示结构与当前程序一致。
Future<List<String>> unexpectedDatabaseObjects(RawExecutor db) async {
  final rows = await db.rawQuery(
    "SELECT type, name FROM sqlite_master "
    "WHERE name NOT LIKE 'sqlite_%' "
    "AND type IN ('table', 'index', 'trigger', 'view')",
  );
  final tables = allowedDatabaseTableNames();
  final indexes = allowedDatabaseIndexNames();
  final unexpected = <String>[];
  for (final row in rows) {
    final type = row['type']?.toString();
    final name = row['name']?.toString();
    if (type == null || name == null) continue;
    final allowed = switch (type) {
      'table' => tables.contains(name),
      'index' => indexes.contains(name),
      _ => false,
    };
    if (!allowed) {
      final label = switch (type) {
        'table' => '表',
        'index' => '索引',
        'trigger' => '触发器',
        'view' => '视图',
        _ => type,
      };
      unexpected.add('$label $name');
    }
  }
  return unexpected;
}
