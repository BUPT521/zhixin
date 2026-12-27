import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// [read] 必须等文件读完再返回。取消、校验失败或页面退出也要释放本次选择的副本。
Future<T?> readPickedFile<T>(
  PlatformFile? file,
  Future<T?> Function(PlatformFile file) read,
) => readWithPickerCache(
  file,
  read,
  androidCache: Platform.isAndroid ? getApplicationCacheDirectory : null,
);

@visibleForTesting
Future<T?> readWithPickerCache<T>(
  PlatformFile? file,
  Future<T?> Function(PlatformFile file) read, {
  required Future<Directory> Function()? androidCache,
}) async {
  if (file == null) return null;
  try {
    return await read(file);
  } finally {
    if (androidCache != null) await _removeCopy(file, androidCache);
  }
}

// android_file_picker 2.4.1 的 PickerPaths.uniqueCachedFile 每次用新的 UUID v4。
final _pickId = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

Future<void> _removeCopy(
  PlatformFile picked,
  Future<Directory> Function() androidCache,
) async {
  try {
    final path = picked.path;
    if (path == null || !p.isAbsolute(path) || p.normalize(path) != path) {
      return;
    }
    final parent = p.dirname(path);
    if (!_pickId.hasMatch(p.basename(parent)) ||
        p.basename(path) != picked.name) {
      return;
    }
    final cache = await androidCache();
    if (p.dirname(parent) != p.join(cache.path, 'file_picker')) return;
    final copy = File(path);
    // 插件返回的是规范路径。中间任一目录或文件本身是链接时都不动。
    if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.file ||
        await copy.resolveSymbolicLinks() != path) {
      return;
    }
    final stat = await copy.stat();
    if (stat.type != FileSystemEntityType.file ||
        stat.size != picked.lengthSync()) {
      return;
    }
    await copy.delete();
    // 只处理本次分配的目录。检查后如又有文件写入，非递归删除也会拒绝。
    final folder = Directory(parent);
    if (await folder.resolveSymbolicLinks() == parent &&
        await folder.list(followLinks: false).isEmpty) {
      await folder.delete();
    }
  } catch (_) {
    // 系统可能已清理缓存，或当前无法确认路径。保留读取本身的结果。
  }
}
