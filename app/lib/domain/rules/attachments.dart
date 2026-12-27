import 'dart:convert';

import 'package:path/path.dart' as p;

/// 题目与讨论图片的目录名；导出包与数据库路径都以它为准。
const String questionImagesDirName = 'question_images';

/// 图片识别与模型附件使用同一份发送副本，限制按实际字节计算。
const maxUploadImageBytes = 4 * 1024 * 1024;

/// 保存后的文件名可能统一带 .jpg 后缀，系统分享的小图则仍保留原编码。
String? uploadImageMime(List<int> bytes) => switch (bytes) {
  [0xff, 0xd8, 0xff, ...] => 'image/jpeg',
  [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, ...] => 'image/png',
  [71, 73, 70, 56, 55 || 57, 97, ...] => 'image/gif',
  [82, 73, 70, 70, _, _, _, _, 87, 69, 66, 80, ...] => 'image/webp',
  _ => null,
};

/// PDF 精细解析待校验、入库的临时页图目录。
const String pdfPageImagesDirName = 'pdf_page_images';

/// 按内容哈希分目录保存的附件对象目录名；与业务库放在同一个数据目录下。
const String assetsDirName = 'assets';

/// 回收站保留期，从 `deleted_at` 起算（01 第 8.2 节）。
///
/// 保留期内软删除行仍参与附件保活与缓存重建；过了保留期，行还在（清理后成为
/// 只留删除事实的轻量墓碑）但原件可以回收，导出与恢复校验也不再要求带着这些
/// 图片。
const Duration trashRetention = Duration(days: 14);

/// 附件在 `assets/` 目录下的两级相对路径：前两位十六进制哈希作分桶目录，
/// 避免单目录文件过多时检索退化（ADR-0103）。
String assetRelativePath(String hash) {
  final cleaned = hash.trim();
  final prefix = cleaned.length >= 2 ? cleaned.substring(0, 2) : '__';
  return p.join(prefix, cleaned);
}

/// 归档包内附件条目的统一正斜杠路径（跨平台兼容 Windows 与 Unix）。
String assetZipPath(String hash) {
  final cleaned = hash.trim();
  final prefix = cleaned.length >= 2 ? cleaned.substring(0, 2) : '__';
  return '$assetsDirName/$prefix/$cleaned';
}

/// 解析数据库里的图片字段：值是文件名的 JSON 数组，空值与坏值都按没有图片处理。
List<String> decodeStoredAttachmentPaths(String? raw) {
  if (raw == null || raw.trim().isEmpty) return const [];
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];
    return {
      for (final item in decoded)
        if (item is String && item.trim().isNotEmpty) item,
    }.toList(growable: false);
  } catch (_) {
    return const [];
  }
}

/// 数据库里只存文件名，读取时再拼应用私有目录。
///
/// 这样导出包换到新设备恢复后，附件仍能按同一个相对位置找到。
String resolveAttachment(String filesDir, String stored) {
  final value = stored.trim();
  if (value.isEmpty) return value;
  return p.join(filesDir, questionImagesDirName, value);
}
