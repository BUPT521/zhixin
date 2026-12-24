/// PDF 首次导入的端侧轻量解析：只取 PDFium 已嵌入的文字层。
///
/// 这一层不渲染页图、不做 OCR、版面或公式还原，也不重排阅读顺序。页面没有
/// 文字层时仍保留一页空正文，由之后的按页精细解析补齐。
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:io';

import 'package:pdfrx/pdfrx.dart';

import '../domain/models/user_format_exception.dart';
import '../domain/models/material.dart';
import '../domain/rules/content_identity.dart';

/// 单份 PDF 文件大小上限（512 MiB，与附件上限一致）。
const int maxPdfBytes = 512 * 1024 * 1024;

bool isPdfFile(String name) =>
    name.trim().toLowerCase().endsWith('.pdf') &&
    !name.contains(RegExp(r'[/\\\x00-\x1f]'));

/// 本次轻量解析被用户取消。
class PdfImportCancelled implements Exception {
  const PdfImportCancelled();

  @override
  String toString() => '已取消 PDF 导入';
}

/// 一次 PDF 导入的取消信号，覆盖暂存、提取与写入前的检查。
///
/// 已经开始的原生提取不能中断，但 PDFium 会丢弃取消后的结果；逐页循环在
/// 下一页开始前停下并释放文档。
class PdfImportTask {
  bool _cancelled = false;
  PdfPageRenderCancellationToken? _current;

  bool get isCancelled => _cancelled;

  void throwIfCancelled() {
    if (_cancelled) throw const PdfImportCancelled();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _current?.cancel();
  }

  void _begin(PdfPageRenderCancellationToken token) {
    _current = token;
    if (_cancelled) token.cancel();
  }

  void _end() {
    _current = null;
  }
}

/// 读好的 PDF：原文件、按页正文与书签目录。
class PdfImport {
  const PdfImport._(
    this.fileName,
    this.bytes,
    this.hash,
    this.outlineJson,
    this.pages,
  );

  final String fileName;
  final Uint8List? bytes;
  final String hash;
  final String outlineJson;
  final List<MaterialPageDraft> pages;

  /// PDF 优先从暂存文件读取，已有字节的调用方仍可直接传入。
  ///
  /// 调用前要先初始化 PDFium：应用启动时调用 `pdfrxFlutterInitialize`，只跑
  /// Dart 的测试调用 `pdfrxInitialize`。这里的文本提取在原生工作线程执行，
  /// 本函数只保留每页正文并逐页丢弃原始文字与几何对象。
  static Future<PdfImport> read(
    String fileName,
    Uint8List? bytes, {
    File? file,
    String? hash,
    PdfImportTask? task,
    void Function(int loaded, int total)? onProgress,
  }) async {
    final name = fileName.trim();
    if (!isPdfFile(name)) {
      throw const UserFormatException('请选择扩展名为 .pdf 的 PDF 文件');
    }
    task?.throwIfCancelled();
    final length = bytes?.length ?? await file!.length();
    task?.throwIfCancelled();
    if (length == 0) {
      throw const UserFormatException('PDF 文件为空');
    }
    if (length > maxPdfBytes) {
      throw const UserFormatException('PDF 文件超过 512 MB 限制');
    }
    PdfDocument? document;
    try {
      document = bytes == null
          ? await PdfDocument.openFile(file!.path)
          : await PdfDocument.openData(bytes, sourceName: name);
      final total = document.pages.length;
      if (total > 5000) throw const UserFormatException('PDF 文件超过 5000 页限制');
      if (total < 1) {
        throw const UserFormatException('PDF 文件里没有可读取的页面');
      }
      final outlineJson = await _readOutline(document, total, task);
      final pages = <MaterialPageDraft>[];
      for (final page in document.pages) {
        task?.throwIfCancelled();
        final token = page.createCancellationToken();
        task?._begin(token);
        final raw = await page.loadTextCancellable(token);
        task?._end();
        task?.throwIfCancelled();
        final content = _plainText(raw?.fullText ?? '');
        pages.add((
          pageNo: page.pageNumber,
          content: content,
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ));
        onProgress?.call(pages.length, total);
        // 原始文字和字符几何框在这里就失效，不跨页积累。
      }
      // 最后一页的进度回调也可以取消，此时不会再进入下一轮检查。
      task?.throwIfCancelled();
      return PdfImport._(
        name,
        bytes,
        hash ?? contentHash(bytes!),
        outlineJson,
        List.unmodifiable(pages),
      );
    } on PdfPasswordException {
      throw const UserFormatException('PDF 文件已加密，无法直接导入');
    } on PdfException {
      throw const UserFormatException('无法读取 PDF 文件，请确认文件完整且未加密');
    } finally {
      task?._end();
      await document?.dispose();
    }
  }
}

String _plainText(String raw) =>
    raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();

Future<String> _readOutline(
  PdfDocument document,
  int pageCount,
  PdfImportTask? task,
) async {
  if (task?.isCancelled ?? false) return '[]';
  try {
    final nodes = await document.loadOutline();
    return jsonEncode(_outlineNodes(nodes, pageCount));
  } catch (_) {
    // 损坏的书签不应让已经可读的正文无法导入。
    return '[]';
  }
}

List<Map<String, Object?>> _outlineNodes(
  List<PdfOutlineNode> nodes,
  int pageCount,
) {
  final result = <Map<String, Object?>>[];
  for (final node in nodes) {
    final page = node.dest?.pageNumber;
    final children = _outlineNodes(node.children, pageCount);
    final title = node.title.trim();
    if (title.isEmpty && children.isEmpty) continue;
    result.add({
      'title': title,
      if (page != null && page >= 1 && page <= pageCount) 'page': page,
      if (children.isNotEmpty) 'children': children,
    });
  }
  return result;
}
