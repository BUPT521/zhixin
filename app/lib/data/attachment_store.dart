import 'dart:io';

import 'package:path/path.dart' as p;

import 'db/raw_executor.dart';
import 'db/sql.dart';

import '../domain/rules/attachments.dart';

/// 图片缓存与原件共用的图片引用来源：消息、题目与材料页的图片列。
///
/// 不按 deleted_at 过滤，回收站中的行在保留期内仍需要本机图片；同步与原件
/// 回收是否排除软删除行由各自调用方决定。
Future<Set<String>> attachmentImageReferences(RawExecutor executor) async {
  final refs = <String>{};
  for (final table in const ['message', 'question']) {
    final rows = await selectRows(
      executor,
      table,
      columns: ['image_hashes_json'],
      where: 'image_hashes_json IS NOT NULL',
    );
    for (final row in rows) {
      refs.addAll(
        decodeStoredAttachmentPaths(row['image_hashes_json'] as String?),
      );
    }
  }
  final pages = await selectRows(
    executor,
    'material_page',
    columns: ['image_hash'],
    where: "image_hash IS NOT NULL AND image_hash != ''",
  );
  for (final row in pages) {
    final value = row['image_hash'];
    if (value is String && value.trim().isNotEmpty) refs.add(value.trim());
  }
  return refs;
}

/// 按数据库中的图片引用读取或回收附件文件。
class AttachmentStore {
  AttachmentStore({required this.filesDir, this.isProtected});

  final String filesDir;
  final bool Function(String path)? isProtected;

  bool _protected(String path) => isProtected?.call(path) ?? false;

  /// 消息、题目与材料页三处引用共同决定 `question_images/` 里的缓存是否仍被
  /// 引用，软删除行在回收站保留期内也计入。
  Future<Set<String>> referencedPaths(RawExecutor executor) async {
    final root = p.normalize(
      p.absolute(p.join(filesDir, questionImagesDirName)),
    );
    final paths = <String>{};
    for (final value in await attachmentImageReferences(executor)) {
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
