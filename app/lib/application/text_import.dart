/// 纯文本与 Markdown 文件读成可以按片段引用的材料正文。
///
/// 与 Word 导入同一套口径：一个片段不超过 [textSectionLimit] 个码位，Markdown
/// 按标题分片段并把标题记成片段标签，纯文本只按空行分段再装箱。文件在后台隔离区
/// 解析，超过 [maxTextBytes] 的直接拒绝，读取失败说明由调用方原样显示。
library;

import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import '../domain/models/user_format_exception.dart';
import '../domain/models/material.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/markdown_fence.dart';

/// 单个片段的码位上限；与 Word 导入的分段尺寸取同一个值。
const int textSectionLimit = 1800;

/// 文本文件的大小上限；再大的文件多半是日志或整本书，不适合当一道题的附件。
const int maxTextBytes = 4 * 1024 * 1024;

/// 片段标签（Markdown 标题）的长度上限。
const int _maxLabelLength = 40;

final RegExp _headingPattern = RegExp(r'^#{1,6}\s+(.+)$');
final RegExp _paragraphBreak = RegExp(r'\n\s*\n');
final RegExp _unsafeName = RegExp(r'[/\\\x00-\x1f]');

const _markdownExtensions = ['md', 'markdown'];
const textFileExtensions = ['txt', ..._markdownExtensions];

MaterialSourceKind? _textKind(String? name) {
  final lower = name?.trim().toLowerCase() ?? '';
  if (lower.endsWith('.txt')) return MaterialSourceKind.text;
  if (_markdownExtensions.any((ext) => lower.endsWith('.$ext'))) {
    return MaterialSourceKind.markdown;
  }
  return null;
}

bool isTextFile(String? name) => _textKind(name) != null;

/// 文件原件和阅读正文分开保留。换行、编码与空白的处理只影响阅读正文。
class TextImport {
  const TextImport._(
    this.fileName,
    this.sourceKind,
    this.bytes,
    this.hash,
    this.plainText,
    this.pages,
  );

  final String fileName;
  final MaterialSourceKind sourceKind;
  final Uint8List bytes;
  final String hash;
  final String plainText;
  final List<MaterialPageDraft> pages;

  /// 读一个文本文件；扩展名不对、不是纯文本、空文件或超过上限时抛
  /// [FormatException]，说明可以直接给用户看。
  static Future<TextImport> read(
    String fileName,
    Stream<Uint8List> source,
  ) async {
    final kind = _textKind(fileName);
    if (kind == null || _unsafeName.hasMatch(fileName)) {
      throw const UserFormatException('请选择扩展名为 .txt、.md 或 .markdown 的文本文件');
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in source) {
      if (buffer.length + chunk.length > maxTextBytes) {
        throw const UserFormatException('文本文件超过 4 MB');
      }
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    return Isolate.run(() => _parseText(fileName, kind, bytes));
  }
}

TextImport _parseText(
  String fileName,
  MaterialSourceKind kind,
  Uint8List bytes,
) {
  if (bytes.isEmpty) {
    throw const UserFormatException('这个文件是空的');
  }
  // 带 BOM 的 UTF-8 文件按 UTF-8 读时，BOM 会变成正文开头的零宽字符。
  final start =
      bytes.length >= 3 &&
          bytes[0] == 0xEF &&
          bytes[1] == 0xBB &&
          bytes[2] == 0xBF
      ? 3
      : 0;
  final decoded = utf8.decode(
    start == 0 ? bytes : bytes.sublist(start),
    allowMalformed: true,
  );
  if (decoded.contains('\u0000')) {
    throw const UserFormatException('这个文件不是纯文本，换一个文件再试');
  }
  final text = decoded.replaceAll('\r\n', '\n').replaceAll('\r', '\n').trim();
  if (text.isEmpty) {
    throw const UserFormatException('这个文件里没有可读取的文字');
  }
  final sections = kind == MaterialSourceKind.markdown
      ? _markdownSections(text)
      : _plainSections(text);
  if (sections.isEmpty) {
    throw const UserFormatException('这个文件里没有可读取的文字');
  }
  var pageNo = 0;
  return TextImport._(
    fileName,
    kind,
    bytes.asUnmodifiableView(),
    contentHash(bytes),
    text,
    [
      for (final section in sections)
        (
          pageNo: ++pageNo,
          content: section.content,
          label: section.label,
          imageHash: null,
          semanticBlocks: null,
        ),
    ],
  );
}

typedef _Section = ({String? label, String content});

/// Markdown 按一到六级标题分片段，标题文字做片段标签。
///
/// 只有从正文移除的单个短标题才做页标签。连续、超长或无正文的标题留在原文里，
/// 否则跨页时每一页都能搜到最后一个标题，更正原文后也会留下旧标签。
List<_Section> _markdownSections(String text) {
  final sections = <_Section>[];
  String? shortHeading;
  final buffer = StringBuffer();
  var hasBody = false;
  var headingLength = 0;
  void flush() {
    final label = hasBody ? shortHeading : null;
    final content = buffer
        .toString()
        .substring(label == null ? 0 : headingLength)
        .trim();
    buffer.clear();
    if (content.isNotEmpty) {
      for (final chunk in _splitLong(content)) {
        sections.add((label: label, content: chunk));
      }
    }
    shortHeading = null;
    hasBody = false;
    headingLength = 0;
  }

  MarkdownFence? fence;
  for (final line in text.split('\n')) {
    if (fence != null) {
      if (closesFence(line, fence)) fence = null;
      buffer.writeln(line);
      continue;
    }
    fence = openingFence(line);
    final title = _headingPattern.firstMatch(line)?.group(1)?.trim();
    if (title != null && title.isNotEmpty) {
      if (hasBody) flush();
      shortHeading = buffer.isEmpty && title.runes.skip(_maxLabelLength).isEmpty
          ? title
          : null;
      headingLength = line.length;
      buffer.writeln(line);
      continue;
    }
    if (line.trim().isNotEmpty) hasBody = true;
    buffer.writeln(line);
  }
  flush();
  return sections;
}

/// 纯文本按空行分段，再把段落装箱到不超过 [textSectionLimit] 的片段里。
List<_Section> _plainSections(String text) {
  final sections = <_Section>[];
  final buffer = StringBuffer();
  void flush() {
    final content = buffer.toString().trim();
    buffer.clear();
    if (content.isEmpty) return;
    for (final chunk in _splitLong(content)) {
      sections.add((label: null, content: chunk));
    }
  }

  for (final paragraph in text.split(_paragraphBreak)) {
    final trimmed = paragraph.trim();
    if (trimmed.isEmpty) continue;
    if (buffer.length > 0 &&
        buffer.length + trimmed.length + 2 > textSectionLimit) {
      flush();
    }
    buffer
      ..write(trimmed)
      ..write('\n\n');
    if (buffer.length >= textSectionLimit) flush();
  }
  flush();
  return sections;
}

/// 把一段文字切成不超过 [textSectionLimit] 的片段。
///
/// 优先在换行处断开；没有换行或换行太靠前时按码位硬切，切点落在代理对中间时
/// 退一个码元，中文与表情都不会被截成半个字符。
List<String> _splitLong(String content) {
  if (content.length <= textSectionLimit) return [content];
  final chunks = <String>[];
  final whitespace = RegExp(r'\s+');
  var start = 0;
  while (content.length - start > textSectionLimit) {
    var cut = start + textSectionLimit;
    final unit = content.codeUnitAt(cut - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) cut -= 1;
    // 只回查当前片段，不扫描已切过的内容，也不复制整段余文。
    final earliest = start + (cut - start) ~/ 3;
    for (var i = cut; i > earliest; i--) {
      if (content.codeUnitAt(i) == 10) {
        cut = i;
        break;
      }
    }
    final chunk = content.substring(start, cut).trim();
    if (chunk.isNotEmpty) chunks.add(chunk);
    start = whitespace.matchAsPrefix(content, cut)?.end ?? cut;
  }
  if (start < content.length) chunks.add(content.substring(start));
  return chunks;
}
