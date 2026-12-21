import 'dart:io';

import 'package:path/path.dart' as p;

import '../../domain/rules/attachments.dart';
import 'app_database.dart';
import '../backup/restore_journal.dart';

/// 删除一条路径；[directory] 为真时按目录递归删除，路径本来不存在时视为已删除。
///
/// 生产实现只把“不存在”当作成功，其余文件系统错误都交给调用方汇总；测试注入它
/// 可以模拟删除失败，不必依赖平台上的文件占用行为。
typedef LocalDataPathDeleter = Future<void> Function(
  String path, {
  required bool directory,
});

/// 清空本机学习数据时，用户数据没有删干净。
///
/// 抛出之前所有能删的对象都已经尝试过，调用方仍应重建空库并把这条说明交给用户：
/// 已经删掉的部分不会回来，没有删掉的部分可以重试清空。
class LocalDataResetFailure implements Exception {
  const LocalDataResetFailure(this.problems);

  /// 每一项写成“对象名：底层错误”，顺序与删除顺序一致。
  final List<String> problems;

  /// 给界面看的主句：哪几项没有删掉；保留状态与下一步由调用方补。
  String get message {
    final shown = problems.take(3).join('；');
    final rest = problems.length > 3 ? ' 等 ${problems.length} 项' : '';
    return '本机数据没有全部清除（$shown$rest）';
  }

  @override
  String toString() => message;
}

/// 删除本机全部学习数据。
///
/// 调用前须先关闭数据库与 zvec 向量索引句柄；删除范围包括主库及 WAL/SHM、
/// 恢复替换用的临时文件、附件目录与图片缓存、zvec 单集合索引目录、旧版遗留
/// 目录、恢复阶段记录与未完成恢复目录。
///
/// 删除按尽力而为：某一项失败不影响其余对象，全部尝试完之后再抛出
/// [LocalDataResetFailure]；调用方必须保证随后重新打开空库，不能让连接停在空。
/// 主库、附件与恢复副本的删除失败会进入异常，派生索引与旧版遗留目录删不掉只
/// 影响磁盘占用，按旧口径跳过。
Future<void> deleteLocalStudyData({
  required String filesDir,
  required String dbPath,
  required String vectorIndexPath,
  LocalDataPathDeleter? deletePath,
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

  final delete = deletePath ?? _deleteLocalPath;
  final problems = <String>[];

  Future<void> remove(
    String label,
    String path, {
    bool directory = false,
  }) async {
    try {
      await delete(path, directory: directory);
    } catch (error) {
      problems.add('$label：${_deleteReason(error)}');
    }
  }

  Future<void> removeQuietly(String path, {bool directory = false}) async {
    try {
      await delete(path, directory: directory);
    } catch (_) {
      // 派生目录与旧版遗留目录删不掉时只影响磁盘占用，不阻断其余清理。
    }
  }

  await remove('主库', dbPath);
  for (final suffix in zhixinDbSideFiles) {
    await remove('数据库旁文件', '$dbPath$suffix');
  }
  // 恢复替换时写的临时库；留在原处会让下一次打开误以为还有未完成的恢复。
  await remove('恢复替换的临时文件', '$dbPath.incoming');
  await remove(
    '图片缓存',
    p.join(filesDir, questionImagesDirName),
    directory: true,
  );
  await remove('附件目录', p.join(filesDir, assetsDirName), directory: true);

  await removeQuietly(vectorIndex.path, directory: true);
  // 一并清理历史 beta 版本可能残留的旧目录（memory_index、data_versions、restore_points）。
  for (final legacyName in const [
    'memory_index',
    'data_versions',
    'restore_points',
  ]) {
    await removeQuietly(p.join(filesDir, legacyName), directory: true);
  }
  await removeQuietly(
    p.join(p.dirname(vectorIndex.path), 'memory_index'),
    directory: true,
  );

  // 阶段记录必须删掉：记录损坏或写不进去时如果留下，下一次启动会按旧阶段回滚
  // 一份已经清掉的数据。
  if (!await RestoreJournal(filesDir).discard()) {
    problems.add('恢复阶段记录：无法删除');
  }

  final dir = Directory(filesDir);
  if (await dir.exists()) {
    await for (final entity in dir.list()) {
      if (entity is Directory &&
          p.basename(entity.path).startsWith('.restore-')) {
        await remove('未完成恢复目录', entity.path, directory: true);
      }
    }
  }

  if (problems.isNotEmpty) {
    throw LocalDataResetFailure(problems);
  }
}

Future<void> _deleteLocalPath(String path, {required bool directory}) async {
  try {
    if (directory) {
      await Directory(path).delete(recursive: true);
    } else {
      await File(path).delete();
    }
  } on PathNotFoundException {
    // 本来就不存在，视为已经删除。
  }
}

/// 删除失败的原因：优先取系统错误说明，避免把异常类型写进给用户看的句子。
String _deleteReason(Object error) => switch (error) {
  FileSystemException(osError: final osError?) => osError.message,
  FileSystemException(:final message) when message.isNotEmpty => message,
  _ => '$error',
};
