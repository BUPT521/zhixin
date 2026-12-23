import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/models/server_models.dart';

/// 一次整批回执记录：对应 `pdf_parse_cache/` 里的单个 JSON 文件。
typedef PdfBatchReceipt = ({
  int pageFrom,
  int pageTo,
  ServerPdfParseResult result,
});

/// 云端 PDF 按页或按批精细解析回执的本机缓存。
///
/// 精细解析按请求页数计费，同一份文件同一页范围在页图下载失败、本机写入中断
/// 或重新登录之后重试时不该再次解析。范围任务每批只写一份回执文件，避免最多
/// 64 页逐页落盘并反复扫描目录；单页入口仍沿用原文件名格式。最多保留
/// [maxEntries] 份文件，超出时删掉最久未用的。
class PdfParseCache {
  PdfParseCache({
    required this.filesDir,
    this.maxEntries = 128,
    this.maxBytes = 128 * 1024 * 1024,
  });

  final String Function() filesDir;
  final int maxEntries;
  final int maxBytes;

  static final RegExp _rangePattern = RegExp(r'^(\d+)-(\d+)\.json$');

  Directory get _directory => Directory(p.join(filesDir(), 'pdf_parse_cache'));

  String _prefix(String account, String hash) =>
      '${_accountKey(account)}_${hash}_';

  File _file(String account, String hash, int pageFrom, int pageTo) => File(
    p.join(_directory.path, '${_prefix(account, hash)}$pageFrom-$pageTo.json'),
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

  /// 查找覆盖 [pageNo] 的单页或整批回执文件；命中时连同该文件的页范围一并返回，
  /// 调用方可在整批提交完后再一次删掉这份回执文件。
  Future<PdfBatchReceipt?> readBatchCovering(
    String account,
    String hash,
    int pageNo,
  ) async {
    final single = await read(account, hash, pageNo, pageNo);
    if (single != null) {
      return (pageFrom: pageNo, pageTo: pageNo, result: single);
    }
    final directory = _directory;
    try {
      if (!await directory.exists()) return null;
      final prefix = _prefix(account, hash);
      final matches = <({int from, int to, File file})>[];
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is! File) continue;
        final name = p.basename(entry.path);
        if (!name.startsWith(prefix)) continue;
        final match = _rangePattern.firstMatch(name.substring(prefix.length));
        if (match == null) continue;
        final from = int.tryParse(match.group(1)!);
        final to = int.tryParse(match.group(2)!);
        if (from == null || to == null || pageNo < from || pageNo > to) {
          continue;
        }
        matches.add((from: from, to: to, file: entry));
      }
      matches.sort((a, b) {
        final byWidth = (a.to - a.from).compareTo(b.to - b.from);
        return byWidth != 0 ? byWidth : a.file.path.compareTo(b.file.path);
      });
      for (final (:from, :to, :file) in matches) {
        try {
          if (await file.length() > maxBytes) continue;
          final decoded = jsonDecode(await file.readAsString());
          if (decoded is! Map) continue;
          return (
            pageFrom: from,
            pageTo: to,
            result: ServerPdfParseResult.fromJson(
              decoded.cast<String, Object?>(),
            ),
          );
        } catch (_) {
          continue;
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// 写入一份单页或整批回执；范围任务传整批区间，只执行一次原子写盘与淘汰扫描。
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
      final bytes = utf8.encode(jsonEncode(result.toJson()));
      if (bytes.length > maxBytes) return;
      await temp.writeAsBytes(bytes, flush: true);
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
    var bytes = 0;
    final dated = <({File file, DateTime modified, int size})>[];
    for (final file in files) {
      try {
        final stat = await file.stat();
        bytes += stat.size;
        dated.add((file: file, modified: stat.modified, size: stat.size));
      } catch (_) {
        // 统计期间被删除的文件不算在内。
      }
    }
    dated.sort((a, b) => a.modified.compareTo(b.modified));
    var count = dated.length;
    for (final entry in dated) {
      if (count <= maxEntries && bytes <= maxBytes) break;
      try {
        await entry.file.delete();
        count--;
        bytes -= entry.size;
      } catch (_) {
        // 淘汰失败留到下次。
      }
    }
  }
}
