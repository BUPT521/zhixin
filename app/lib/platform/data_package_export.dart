import 'dart:io';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

const _channel = MethodChannel('com.zhixin.app/data_package');

/// 保存已经生成的备份。调用方保留源文件，等系统完成写入或取消后再清理。
Future<String?> saveExistingDataPackage({
  required String path,
  required String fileName,
}) =>
    _channel.invokeMethod<String>('save', {'path': path, 'fileName': fileName});

/// 暂存完整压缩包，再由 Android 分块写入用户选择的文档。
Future<String?> saveDataPackage({
  required String fileName,
  required Future<void> Function(String path) writePackage,
  Future<bool> Function()? beforeSave,
}) async {
  final temporary = await Directory.systemTemp.createTemp('zhixin-export-');
  try {
    final path = p.join(temporary.path, 'zhixin.zip');
    await writePackage(path);
    if (beforeSave != null && !await beforeSave()) return null;
    return await saveExistingDataPackage(path: path, fileName: fileName);
  } finally {
    await temporary.delete(recursive: true);
  }
}
