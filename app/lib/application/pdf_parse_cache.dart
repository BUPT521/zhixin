import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/models/server_models.dart';

/// 云端 PDF 按页精细解析回执的本机缓存。
///
/// 精细解析按请求页数计费，同一份文件同一页范围在页图下载失败、本机写入中断
/// 或重新登录之后重试时不该再次解析。回执按账号、文件哈希和闭区间页范围存放，
/// 写入成功后即删除；最多保留 [maxEntries] 份，超出时删掉最久未用的。
/// 一次范围任务会把最多 64 页的整批回执逐页写入，默认保留两批的余量。
class PdfParseCache {
  PdfParseCache({required this.filesDir, this.maxEntries = 128});

  final String Function() filesDir;
  final int maxEntries;

  Directory get _directory => Directory(p.join(filesDir(), 'pdf_parse_cache'));

  File _file(String account, String hash, int pageFrom, int pageTo) => File(
    p.join(
      _directory.path,
      '${_accountKey(account)}_${hash}_$pageFrom-$pageTo.json',
    ),
  );

  String _accountKey(String account) =>
      account.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');

  Future<ServerPdfParseResult?> read(
    String account,
    String hash,
    int pageFrom,
    int pageTo,
  ) async {
    final file = _file(account, hash, pageFrom, pageTo);
    try {
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) return null;
      return ServerPdfParseResult.fromJson(decoded.cast<String, Object?>());
    } catch (_) {
      return null;
    }
  }

  Future<void> write(
    String account,
    String hash,
    int pageFrom,
    int pageTo,
    ServerPdfParseResult result,
  ) async {
    try {
      final directory = _directory;
      await directory.create(recursive: true);
      final file = _file(account, hash, pageFrom, pageTo);
      final temp = File('${file.path}.tmp');
      await temp.writeAsString(jsonEncode(result.toJson()), flush: true);
      if (await file.exists()) await file.delete();
      await temp.rename(file.path);
      await _prune();
    } catch (_) {
      // 缓存写不进去只影响下次是否重新解析，不阻断本次导入。
    }
  }

  Future<void> remove(
    String account,
    String hash,
    int pageFrom,
    int pageTo,
  ) async {
    try {
      final file = _file(account, hash, pageFrom, pageTo);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 删除失败不影响已经完成的导入；下次写入时会按数量淘汰。
    }
  }

  Future<void> _prune() async {
    final directory = _directory;
    if (!await directory.exists()) return;
    final files = await directory
        .list()
        .where((entry) => entry is File && entry.path.endsWith('.json'))
        .cast<File>()
        .toList();
    if (files.length <= maxEntries) return;
    final dated = <({File file, DateTime modified})>[];
    for (final file in files) {
      try {
        dated.add((file: file, modified: (await file.stat()).modified));
      } catch (_) {
        // 统计期间被删除的文件不算在内。
      }
    }
    dated.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in dated.take(dated.length - maxEntries)) {
      try {
        await entry.file.delete();
      } catch (_) {
        // 淘汰失败留到下次。
      }
    }
  }
}
