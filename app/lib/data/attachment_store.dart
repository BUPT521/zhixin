import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'db/raw_executor.dart';
import 'db/sql.dart';

import '../domain/rules/attachments.dart';

/// 按数据库中的图片引用读取或回收附件文件。
class AttachmentStore {
  AttachmentStore({required this.filesDir});

  final String filesDir;

  /// 题库与消息两处 `image_hashes_json` 共同决定 `question_images/` 里的缓存
  /// 是否仍被引用；旧实现只扫描消息表，会误删只被题干引用的题目图片。
  Future<Set<String>> referencedPaths(RawExecutor executor) async {
    final rows = <Map<String, Object?>>[];
    for (final table in const ['message', 'question']) {
      rows.addAll(
        await selectRows(
          executor,
          table,
          columns: ['image_hashes_json'],
          where: 'image_hashes_json IS NOT NULL',
        ),
      );
    }
    final root = p.normalize(
      p.absolute(p.join(filesDir, questionImagesDirName)),
    );
    final paths = <String>{};
    for (final row in rows) {
      final encoded = row['image_hashes_json'] as String?;
      if (encoded == null || encoded.isEmpty) continue;
      try {
        final decoded = jsonDecode(encoded);
        if (decoded is! List) continue;
        for (final value in decoded.whereType<String>()) {
          final path = p.normalize(
            p.absolute(resolveAttachment(filesDir, value)),
          );
          if (p.isWithin(root, path)) paths.add(path);
        }
      } catch (_) {
        // 无法解析的路径记录不影响恢复或应用启动，也不会被当作有效引用。
      }
    }
    return paths;
  }

  Future<void> cleanupUnreferenced(RawExecutor executor) async {
    final root = Directory(p.join(filesDir, questionImagesDirName));
    if (!await root.exists()) return;
    final rootPath = p.normalize(p.absolute(root.path));
    final referenced = await referencedPaths(executor);
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final path = p.normalize(p.absolute(entity.path));
      if (!p.isWithin(rootPath, path) || referenced.contains(path)) continue;
      await entity.delete();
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
    final referenced = await referencedPaths(executor);
    for (final candidate in candidatePaths) {
      final path = p.normalize(
        p.absolute(resolveAttachment(filesDir, candidate)),
      );
      if (!p.isWithin(rootPath, path) || referenced.contains(path)) continue;
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
  }
}
