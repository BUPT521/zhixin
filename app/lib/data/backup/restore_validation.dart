import '../../domain/rules/schema_version.dart';
import '../../domain/rules/time_format.dart';
import '../../domain/rules/time_policy.dart';
import '../db/app_database.dart';
import '../db/raw_executor.dart';
import '../db/schema.dart';
import '../db/schema_objects.dart';
import '../db/drift/tables.dart' show syncedTableNames;
import 'backup_manifest.dart';

/// 暂存库校验发现的第一处问题；[category] 用来说明是哪一类检查。
typedef StagedValidationProblem = ({String category, String detail});

/// 版本化业务表的行数；两处预检与恢复后的核对共用这一份统计。
///
/// 只比行数，不比内容：包里的库在替换或复制时被截断、或打开时落到新建的空库，
/// 行数变少就能发现。
Future<Map<String, int>> versionedRowCounts(RawExecutor db) async {
  final counts = <String, int>{};
  for (final table in syncedTableNames) {
    final rows = await db.rawQuery('SELECT COUNT(*) AS n FROM $table');
    counts[table] = (rows.first['n'] as int?) ?? 0;
  }
  return counts;
}

/// 先只读检查暂存库，再按当前结构打开并核对表和字段。
/// 外键与关联的悬空引用由恢复报告说明，不阻断同版恢复。
class StagedDatabaseValidator {
  const StagedDatabaseValidator({required this.schemaVersion});

  final int schemaVersion;

  /// 只读核对版本、对象白名单与物理完整性。
  Future<StagedValidationProblem?> readOnlyProblem(
    String path, {
    int? manifestSchemaVersion,
  }) async {
    RawDatabase db;
    try {
      db = openReadOnlyDatabase(path);
    } catch (_) {
      return (category: '版本', detail: '数据库无法读取');
    }
    try {
      final versionRows = await db.rawQuery('PRAGMA user_version');
      final actual = versionRows.isEmpty ? 0 : versionRows.first.values.first;
      if (actual is! int || actual <= 0) {
        return (category: '版本', detail: '数据库没有版本信息');
      }
      if (actual != schemaVersion) {
        return (category: '版本', detail: '数据库是 v$actual，当前只接受 v$schemaVersion。');
      }
      if (manifestSchemaVersion != null && actual != manifestSchemaVersion) {
        return (
          category: '版本',
          detail:
              'manifest 记录 v$manifestSchemaVersion，数据库实际是 v$actual，'
              '无法确认这份包记录的是同一份数据。',
        );
      }

      final unexpected = await unexpectedDatabaseObjects(db);
      if (unexpected.isNotEmpty) {
        return (
          category: '对象',
          detail: '数据库带有当前程序不认识的${_joinObjects(unexpected)}',
        );
      }

      final integrity = await db.rawQuery('PRAGMA integrity_check');
      final result = integrity.isEmpty ? null : integrity.first.values.first;
      if (result != 'ok') {
        return (category: '完整性', detail: '数据库检查返回 $result');
      }

      return null;
    } finally {
      await db.close();
    }
  }

  /// 按当前结构打开之后核对版本、对象白名单、表、必需列与版本记录。
  Future<StagedValidationProblem?> openedProblem(RawDatabase db) async {
    final versionRows = await db.rawQuery('PRAGMA user_version');
    final version = versionRows.isEmpty ? 0 : versionRows.first.values.first;
    if (version != schemaVersion) {
      return (category: '版本', detail: '打开后的库是 v$version，应当是 v$schemaVersion');
    }

    final unexpected = await unexpectedDatabaseObjects(db);
    if (unexpected.isNotEmpty) {
      return (
        category: '对象',
        detail: '数据库带有当前程序不认识的${_joinObjects(unexpected)}',
      );
    }

    final tableRows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table'",
    );
    final present = {for (final row in tableRows) row['name']! as String};
    for (final table in schemaTableNames()) {
      if (!present.contains(table)) {
        return (category: '表结构', detail: '数据库缺少表 $table');
      }
    }

    final metaRows = await db.rawQuery(
      'SELECT value FROM app_meta WHERE key = ? LIMIT 1',
      ['schema_version'],
    );
    if (metaRows.isEmpty ||
        metaRows.first['value'] != schemaVersion.toString()) {
      return (
        category: '表结构',
        detail: 'app_meta.schema_version 与 v$schemaVersion 不一致',
      );
    }

    final protocol = await db.rawQuery(
      'SELECT value FROM app_meta WHERE key = ?',
      [syncProtocolVersionMetaKey],
    );
    if (protocol.isNotEmpty &&
        protocol.single['value'] != '$zhixinSyncProtocolVersion') {
      return (category: '版本', detail: '同步协议版本与当前版本不一致');
    }
    for (final entry in requiredColumns.entries) {
      final info = await db.rawQuery('PRAGMA table_info("${entry.key}")');
      final columns = {for (final row in info) row['name']! as String};
      final extra = columns.difference(entry.value.toSet());
      if (extra.isNotEmpty) {
        return (category: '表结构', detail: '${entry.key} 含有未知字段 ${extra.first}');
      }
      for (final column in entry.value) {
        if (!columns.contains(column)) {
          return (category: '表结构', detail: '${entry.key} 缺少字段 $column');
        }
      }
    }
    return null;
  }
}

String _joinObjects(List<String> names) =>
    '${names.take(5).join('、')}${names.length > 5 ? ' 等' : ''}';

/// 在暂存处校验数据包里的库：先只读核对，再按当前结构打开核对。
///
/// 恢复入口只接受当前 schema 的包：manifest 与库的 `user_version` 必须一致且
/// 等于当前版本；这里再核对物理完整性、对象白名单、表与字段。外键与关联的
/// 引用问题不参与校验结果，由调用方跑 [checkReferences] 后写进恢复报告（B23）。
class StagedRestoreValidator {
  StagedRestoreValidator({required this.schemaVersion});

  final int schemaVersion;

  late final _validator = StagedDatabaseValidator(schemaVersion: schemaVersion);

  Future<void> validate({
    required String path,
    required int manifestSchemaVersion,
  }) async {
    final readOnly = await _validator.readOnlyProblem(
      path,
      manifestSchemaVersion: manifestSchemaVersion,
    );
    if (readOnly != null) {
      throw BackupException('恢复校验未通过（${readOnly.category}）：${readOnly.detail}');
    }
    final db = await _open(path);
    try {
      final opened = await _validator.openedProblem(db);
      if (opened != null) {
        throw BackupException('恢复校验未通过（${opened.category}）：${opened.detail}');
      }
      // 导出时清除了设备的同步状态。只在通过校验的恢复副本上初始化协议和写入水位，
      // 防止时钟较慢的设备恢复后写出早于包内最新记录的时间。
      final now = formatDateTime(systemClock());
      await db.execute(
        "INSERT OR IGNORE INTO app_meta (key, value, updated_at) VALUES (?, ?, ?)",
        [syncProtocolVersionMetaKey, '$zhixinSyncProtocolVersion', now],
      );
      final maxima = [
        for (final table in syncedTableNames)
          for (final column in ['updated_at', 'deleted_at'])
            'SELECT max(julianday($column)) AS jd FROM $table',
      ].join(' UNION ALL ');
      await db.execute(
        "INSERT OR REPLACE INTO app_meta (key,value,updated_at) "
        "SELECT 'hlc_last_ms', CAST(round((max(jd) - 2440587.5) * 86400000) AS INTEGER), ? "
        "FROM ($maxima) HAVING max(jd) IS NOT NULL",
        [now],
      );
      await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    } finally {
      await db.close();
    }
  }

  Future<RawDatabase> _open(String path) async {
    try {
      return await openZhixinDatabaseInCurrentIsolate(path: path);
    } catch (error) {
      throw BackupException('恢复校验未通过（打开）：打开数据包中的数据库时失败。', detail: '$error');
    }
  }
}
