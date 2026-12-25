import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'db/drift/tables.dart' show syncedTableNames;
import 'db/raw_executor.dart';
import 'db/sql.dart';

import '../domain/rules/attachments.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';

/// 附件保活的行条件与参数（01 第 8.2 节）：未删除、软删除尚未过回收站保留期，
/// 或者这一行仍在 `sync_outbox` 里等待同步确认。
///
/// 占位符依次是截止时间与表名。删除还没被回执确认时必须继续保留原件，否则
/// 离线删除在恢复或撤销之前就把图片清掉了。
({String sql, List<Object?> args}) retainedAttachmentRowCondition(
  String table,
  DateTime now,
) {
  final cutoff = formatDateTime(now.subtract(trashRetention));
  return (
    sql:
        '(deleted_at IS NULL OR deleted_at >= ? '
        'OR id IN (SELECT row_id FROM sync_outbox WHERE table_name = ?))',
    args: [cutoff, table],
  );
}

/// 一轮同步共用本机列清单，换库后重新读取。
class AttachmentColumns {
  AttachmentColumns._(this._columns);
  final Map<String, List<String>> _columns;

  static bool isReference(String name) =>
      name.endsWith('_hash') || name.endsWith('_hashes_json');

  static Future<AttachmentColumns> discover(RawExecutor db) async {
    final columns = <String, List<String>>{};
    // 一次往返读取本机同步表的列，保留清单顺序与表内列顺序。
    final info = await db.rawQuery(
      'SELECT t.value AS table_name, c.name '
      'FROM json_each(?) AS t CROSS JOIN pragma_table_info(t.value) AS c '
      'ORDER BY t.key, c.cid',
      [jsonEncode(syncedTableNames.toList(growable: false))],
    );
    for (final row in info) {
      final name = row['name'] as String;
      if (!isReference(name)) continue;
      columns.putIfAbsent(row['table_name'] as String, () => []).add(name);
    }
    return AttachmentColumns._(columns);
  }

  /// 拉取时只下载本机能保存的引用。
  Iterable<String> inPayload(String table, Map<String, Object?> payload) =>
      values(_columns[table] ?? const [], payload);

  static Iterable<String> values(
    Iterable<String> columns,
    Map<String, Object?> row,
  ) sync* {
    for (final name in columns) {
      final raw = row[name];
      if (raw is! String || raw.trim().isEmpty) continue;
      if (name.endsWith('_hash')) {
        yield raw.trim();
      } else {
        for (final item in decodeStoredAttachmentPaths(raw)) {
          yield item.trim();
        }
      }
    }
  }

  static bool _isImageColumn(String name) =>
      name == 'image_hash' || name == 'image_hashes_json';

  Future<Set<String>> scan(
    RawExecutor db, {
    DateTime? retainedAt,
    bool includeDeleted = false,
    bool imagesOnly = false,
  }) async {
    if (imagesOnly) {
      return (await scanWithImages(
        db,
        retainedAt: retainedAt,
        includeDeleted: includeDeleted,
      )).images;
    }
    final refs = <String>{};
    for (final entry in _columns.entries) {
      final table = entry.key;
      final columns = entry.value;
      if (columns.isEmpty) continue;
      final condition = retainedAt == null
          ? (
              sql: includeDeleted ? '1' : 'deleted_at IS NULL',
              args: const <Object?>[],
            )
          : retainedAttachmentRowCondition(table, retainedAt);
      final present = columns
          .map((name) {
            final column = quoteSqlName(name);
            return "$column IS NOT NULL AND $column != ''";
          })
          .join(' OR ');
      final rows = await selectRows(
        db,
        table,
        columns: columns,
        where: '($present) AND ${condition.sql}',
        whereArgs: condition.args,
      );
      for (final row in rows) {
        refs.addAll(values(columns, row));
      }
    }
    return refs;
  }

  /// 一次扫表同时收集全部引用与图片引用，避免附件下载前重复读库。
  Future<({Set<String> all, Set<String> images})> scanWithImages(
    RawExecutor db, {
    DateTime? retainedAt,
    bool includeDeleted = false,
    Set<String>? only,
    Map<String, String>? labels,
  }) async {
    final all = <String>{};
    final images = <String>{};
    for (final entry in _columns.entries) {
      final table = entry.key;
      final columns = entry.value;
      if (columns.isEmpty) continue;
      final imageColumns = columns.where(_isImageColumn).toList();
      final condition = retainedAt == null
          ? (
              sql: includeDeleted ? '1' : 'deleted_at IS NULL',
              args: const <Object?>[],
            )
          : retainedAttachmentRowCondition(table, retainedAt);
      final present = columns
          .map((name) {
            final column = quoteSqlName(name);
            return "$column IS NOT NULL AND $column != ''";
          })
          .join(' OR ');
      final matches = columns
          .map((name) {
            final column = quoteSqlName(name);
            return name.endsWith('_hash')
                ? '$column IN (SELECT value FROM json_each(?))'
                : "EXISTS (SELECT 1 FROM json_each(CASE WHEN json_valid($column) THEN $column ELSE '[]' END) WHERE trim(value) IN (SELECT value FROM json_each(?)))";
          })
          .join(' OR ');
      final rows = await selectRows(
        db,
        table,
        columns: labels != null && table == 'material'
            ? [...columns, 'title']
            : columns,
        where:
            '($present) AND ${condition.sql}${only == null ? "" : " AND ($matches)"}',
        whereArgs: [
          ...condition.args,
          if (only != null)
            ...List.filled(columns.length, jsonEncode(only.toList())),
        ],
      );
      for (final row in rows) {
        all.addAll(values(columns, row));
        if (labels != null && row['title'] is String) {
          for (final hash in values(columns, row)) {
            labels[hash] = row['title'] as String;
          }
        }
        if (imageColumns.isNotEmpty) {
          images.addAll(values(imageColumns, row));
        }
      }
    }
    return (all: all, images: images);
  }
}

Future<Set<String>> retainedImageReferences(
  RawExecutor executor, {
  required DateTime now,
}) async {
  final columns = await AttachmentColumns.discover(executor);
  return columns.scan(executor, retainedAt: now, imagesOnly: true);
}

/// 按数据库中的图片引用读取或回收附件文件。
class AttachmentStore {
  AttachmentStore({
    required this.filesDir,
    this.isProtected,
    this.clock = systemClock,
  });

  final String filesDir;
  final bool Function(String path)? isProtected;
  final Clock clock;

  bool _protected(String path) => isProtected?.call(path) ?? false;

  /// 消息、题目与材料页三处引用共同决定 `question_images/` 里的缓存是否仍被
  /// 引用，软删除行在回收站保留期内也计入。
  Future<Set<String>> referencedPaths(RawExecutor executor) async {
    final root = p.normalize(
      p.absolute(p.join(filesDir, questionImagesDirName)),
    );
    final paths = <String>{};
    for (final value in await retainedImageReferences(executor, now: clock())) {
      final path = p.normalize(p.absolute(resolveAttachment(filesDir, value)));
      if (p.isWithin(root, path)) paths.add(path);
    }
    return paths;
  }

  Future<void> cleanupUnreferenced(RawExecutor executor) async {
    final root = Directory(p.join(filesDir, questionImagesDirName));
    if (!await root.exists()) return;
    final rootPath = p.normalize(p.absolute(root.path));
    Set<String>? referenced;
    final candidates = <String>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final path = p.normalize(p.absolute(entity.path));
      if (!p.isWithin(rootPath, path) || _protected(path)) continue;
      referenced ??= await referencedPaths(executor);
      if (!referenced.contains(path)) candidates.add(path);
    }
    if (candidates.isEmpty) return;
    // 扫描之后、删除之前再读一次引用，配合调用方持有的数据库共享锁，避免把
    // 刚刚提交为引用的文件删掉。
    referenced = await referencedPaths(executor);
    for (final path in candidates) {
      if (referenced.contains(path) || _protected(path)) continue;
      final file = File(path);
      if (!await file.exists()) continue;
      try {
        await file.delete();
      } on FileSystemException {
        // 已被并发删除或正在占用时跳过，留待下次清理。
      }
    }
  }

  /// 仅检查本次操作涉及的文件，避免清理其他页面尚未写入记录的图片。
  Future<void> cleanupCandidates(
    RawExecutor executor,
    Iterable<String> candidates,
  ) async {
    final candidatePaths = candidates.toSet();
    if (candidatePaths.isEmpty) return;

    final rootPath = p.normalize(
      p.absolute(p.join(filesDir, questionImagesDirName)),
    );
    var referenced = await referencedPaths(executor);
    final candidatesToDelete = <String>[];
    for (final candidate in candidatePaths) {
      final path = p.normalize(
        p.absolute(resolveAttachment(filesDir, candidate)),
      );
      if (!p.isWithin(rootPath, path) ||
          referenced.contains(path) ||
          _protected(path)) {
        continue;
      }
      candidatesToDelete.add(path);
    }
    if (candidatesToDelete.isEmpty) return;
    referenced = await referencedPaths(executor);
    for (final path in candidatesToDelete) {
      if (referenced.contains(path) || _protected(path)) continue;
      final file = File(path);
      if (!await file.exists()) continue;
      try {
        await file.delete();
      } on FileSystemException {
        // 已被并发删除或占用时跳过，留待下次清理。
      }
    }
  }
}
