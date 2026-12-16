import 'dart:io';

import 'package:path/path.dart' as p;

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

/// 图片缓存与原件共用的图片引用来源：消息、题目与材料页的图片列，只取保活
/// 范围内的行；回收站里的行在保留期内仍需要本机图片。
Future<Set<String>> retainedImageReferences(
  RawExecutor executor, {
  required DateTime now,
}) async {
  final refs = <String>{};
  for (final table in const ['message', 'question']) {
    final (:sql, :args) = retainedAttachmentRowCondition(table, now);
    final rows = await selectRows(
      executor,
      table,
      columns: ['image_hashes_json'],
      where: 'image_hashes_json IS NOT NULL AND $sql',
      whereArgs: args,
    );
    for (final row in rows) {
      refs.addAll(
        decodeStoredAttachmentPaths(row['image_hashes_json'] as String?),
      );
    }
  }
  final (:sql, :args) = retainedAttachmentRowCondition('material_page', now);
  final pages = await selectRows(
    executor,
    'material_page',
    columns: ['image_hash'],
    where: "image_hash IS NOT NULL AND image_hash != '' AND $sql",
    whereArgs: args,
  );
  for (final row in pages) {
    final value = row['image_hash'];
    if (value is String && value.trim().isNotEmpty) refs.add(value.trim());
  }
  return refs;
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
    var referenced = await referencedPaths(executor);
    final candidates = <String>[];
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final path = p.normalize(p.absolute(entity.path));
      if (!p.isWithin(rootPath, path) ||
          referenced.contains(path) ||
          _protected(path)) {
        continue;
      }
      candidates.add(path);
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
