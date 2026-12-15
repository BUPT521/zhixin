import 'dart:io';

import 'package:path/path.dart' as p;

import '../../domain/rules/attachments.dart';
import 'app_database.dart';
import '../backup/restore_journal.dart';

/// 删除本机全部学习数据。
///
/// 调用前须先关闭数据库与 zvec 向量索引句柄；删除范围包括主库及 WAL/SHM、
/// 附件目录与图片缓存、zvec 单集合索引目录、旧版遗留目录与未完成恢复目录。
Future<void> deleteLocalStudyData({
  required String filesDir,
  required String dbPath,
  required String vectorIndexPath,
}) async {
  final root = p.normalize(p.absolute(filesDir));
  final vectorIndex = Directory(p.normalize(p.absolute(vectorIndexPath)));
  if (!p.isWithin(root, vectorIndex.path)) {
    throw ArgumentError.value(
      vectorIndexPath,
      'vectorIndexPath',
      '语义索引目录必须位于本机数据目录下',
    );
  }

  for (final suffix in const ['', ...zhixinDbSideFiles]) {
    final file = File('$dbPath$suffix');
    if (await file.exists()) {
      await file.delete();
    }
  }

  for (final dirName in const [questionImagesDirName, assetsDirName]) {
    final dir = Directory(p.join(filesDir, dirName));
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  if (await vectorIndex.exists()) {
    try {
      await vectorIndex.delete(recursive: true);
    } on FileSystemException {
      // 删除失败时不阻断其余目录清理。
    }
  }

  // 一并清理历史 beta 版本可能残留的旧目录（memory_index、data_versions、restore_points）。
  for (final legacyName in const [
    'memory_index',
    'data_versions',
    'restore_points',
  ]) {
    final legacyDir = Directory(p.join(filesDir, legacyName));
    if (await legacyDir.exists()) {
      try {
        await legacyDir.delete(recursive: true);
      } on FileSystemException {
        // 旧目录删除失败时不阻断其余目录清理。
      }
    }
  }
  final parentMemoryIndex = Directory(
    p.join(p.dirname(vectorIndex.path), 'memory_index'),
  );
  if (await parentMemoryIndex.exists()) {
    try {
      await parentMemoryIndex.delete(recursive: true);
    } on FileSystemException {
      // 旧目录删除失败时不阻断其余目录清理。
    }
  }

  await RestoreJournal(filesDir).clear();

  final dir = Directory(filesDir);
  if (!await dir.exists()) return;
  await for (final entity in dir.list()) {
    if (entity is Directory &&
        p.basename(entity.path).startsWith('.restore-')) {
      await entity.delete(recursive: true);
    }
  }
}
