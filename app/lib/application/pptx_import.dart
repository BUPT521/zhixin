/// 端侧 PPTX 轻量解析（ADR-0132 决定 4）。
///
/// 与 Word 导入相同，直接读取 OOXML 包；每张幻灯片一页，按演示文稿的顺序提取
/// 形状、表格与演讲者备注的纯文本。图片、图表等非文字内容不处理，不调用 OCR。
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:xml/xml.dart';

import '../domain/models/user_format_exception.dart';
import '../domain/models/material.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/embedding.dart';
import '../domain/rules/text.dart';
import 'ooxml.dart';

const pptxMimeType =
    'application/vnd.openxmlformats-officedocument.presentationml.presentation';
const maxPptxBytes = 16 * 1024 * 1024;

const _maxLabelLength = 40;
final RegExp _unsafeName = RegExp(r'[/\\\x00-\x1f]');
final RegExp _whitespace = RegExp(r'\s+');
const _oleSignature = [0xD0, 0xCF, 0x11, 0xE0, 0xA1, 0xB1, 0x1A, 0xE1];

const _presentationNamespaces = {
  'http://schemas.openxmlformats.org/presentationml/2006/main',
  'http://purl.oclc.org/ooxml/presentationml/main',
};
const _drawingNamespaces = {
  'http://schemas.openxmlformats.org/drawingml/2006/main',
  'http://purl.oclc.org/ooxml/drawingml/main',
};
const _markupCompatibilityNamespace =
    'http://schemas.openxmlformats.org/markup-compatibility/2006';

/// 文件名是否为可安全使用的 PPTX 文件名（扩展名不区分大小写）。
bool isPptxFile(String name) {
  final trimmed = name.trim();
  return trimmed.length > '.pptx'.length &&
      trimmed.toLowerCase().endsWith('.pptx') &&
      !_unsafeName.hasMatch(trimmed);
}

class PptxImport {
  const PptxImport._(this.fileName, this.bytes, this.hash, this.pages);

  final String fileName;
  final Uint8List bytes;
  final String hash;
  final List<MaterialPageDraft> pages;

  /// 读一份 PPTX 文件；格式、大小或包结构不合法时抛 [FormatException]，
  /// 说明可以直接给用户看。解析在后台 isolate 中执行。
  static Future<PptxImport> read(
    String fileName,
    Stream<Uint8List> source,
  ) async {
    final name = fileName.trim();
    if (!isPptxFile(name)) {
      throw const UserFormatException('请选择扩展名为 .pptx 的 PPTX 演示文稿');
    }
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in source) {
      if (buffer.length + chunk.length > maxPptxBytes) {
        throw const UserFormatException('PPTX 文件超过 16 MB 上限');
      }
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    if (bytes.isEmpty) {
      throw const UserFormatException('PPTX 文件是空的，无法读取幻灯片');
    }
    return Isolate.run(() => _parsePptx(name, bytes));
  }
}

PptxImport _parsePptx(String fileName, Uint8List bytes) {
  if (bytes.isEmpty) {
    throw const UserFormatException('PPTX 文件是空的，无法读取幻灯片');
  }
  if (_looksLikeOle(bytes)) {
    throw const UserFormatException('无法读取已加密的 PPTX 文件或旧版 PowerPoint 文件');
  }
  final archive = OoxmlPackage(bytes, OoxmlMessages.pptx);
  final mainPart = archive.mainPartFor('$pptxMimeType.main+xml');
  if (mainPart == null) {
    throw const UserFormatException('文件中没有可读取的 PPTX 演示文稿');
  }
  final presentation = archive.xml(mainPart);
  if (presentation == null ||
      presentation.localName != 'presentation' ||
      !_presentationNamespaces.contains(presentation.namespaceUri)) {
    throw const UserFormatException('文件中没有可读取的 PPTX 演示文稿');
  }
  final slideList = _pChild(presentation, 'sldIdLst');
  final slideIds = slideList == null
      ? const <XmlElement>[]
      : slideList.childElements.where((node) => _isP(node, 'sldId')).toList();
  if (slideIds.isEmpty) {
    throw const UserFormatException('PPTX 文件中没有幻灯片');
  }
  final pages = <MaterialPageDraft>[];
  for (var index = 0; index < slideIds.length; index++) {
    final relationshipId = _relationshipId(slideIds[index]);
    final slidePart = relationshipId == null
        ? null
        : archive.relatedPartById(mainPart, relationshipId, 'slide');
    final slide = slidePart == null ? null : archive.xml(slidePart);
    if (slide == null ||
        slidePart == null ||
        slide.localName != 'sld' ||
        !_presentationNamespaces.contains(slide.namespaceUri)) {
      throw UserFormatException('PPTX 文件的第 ${index + 1} 张幻灯片缺失或已损坏');
    }
    final body = _slideContent(slide);
    final notes = _notesBlocks(archive, slidePart);
    final blocks = [...body.blocks, ...notes];
    pages.add((
      pageNo: index + 1,
      content: renderSemanticBlocks(blocks),
      label: body.label,
      imageHash: null,
      semanticBlocks: blocks,
    ));
  }
  return PptxImport._(
    fileName,
    bytes,
    contentHash(bytes),
    List.unmodifiable(pages),
  );
}

bool _looksLikeOle(Uint8List bytes) {
  if (bytes.length < _oleSignature.length) return false;
  for (var index = 0; index < _oleSignature.length; index++) {
    if (bytes[index] != _oleSignature[index]) return false;
  }
  return true;
}

bool _isP(XmlElement element, String localName) =>
    _presentationNamespaces.contains(element.namespaceUri) &&
    element.localName == localName;

bool _isA(XmlElement element, String localName) =>
    _drawingNamespaces.contains(element.namespaceUri) &&
    element.localName == localName;

XmlElement? _pChild(XmlElement? parent, String localName) {
  if (parent == null) return null;
  for (final child in parent.childElements) {
    if (_isP(child, localName)) return child;
  }
  return null;
}

String? _relationshipId(XmlElement element) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == 'id' && attribute.name.namespaceUri != null) {
      return attribute.value;
    }
  }
  return null;
}

({List<SemanticBlock> blocks, String? label}) _slideContent(XmlElement slide) {
  final blocks = <SemanticBlock>[];
  String? label;
  void useTitle(String text) {
    if (label != null) return;
    final flat = text.replaceAll(_whitespace, ' ').trim();
    if (flat.isNotEmpty) label = truncateCodePoints(flat, _maxLabelLength);
  }

  final tree = _pChild(_pChild(slide, 'cSld'), 'spTree');
  if (tree != null) _visitSlideShapes(tree, blocks, useTitle);
  return (blocks: blocks, label: label);
}

void _visitSlideShapes(
  XmlElement container,
  List<SemanticBlock> blocks,
  void Function(String text) useTitle,
) {
  for (final child in container.childElements) {
    if (child.namespaceUri == _markupCompatibilityNamespace &&
        child.localName == 'AlternateContent') {
      final before = blocks.length;
      final choice = _mcChild(child, 'Choice');
      if (choice != null) {
        _visitSlideShapes(choice, blocks, useTitle);
        if (blocks.length > before) continue;
      }
      final fallback = _mcChild(child, 'Fallback');
      if (fallback != null) _visitSlideShapes(fallback, blocks, useTitle);
      continue;
    }
    if (_isP(child, 'sp')) {
      final text = _shapeText(child);
      if (text.isEmpty) continue;
      final type = _placeholderType(child);
      final isTitle = type == 'title' || type == 'ctrTitle';
      if (isTitle) useTitle(text);
      blocks.add(
        SemanticBlock(
          kind: isTitle ? SemanticBlockKind.title : SemanticBlockKind.body,
          text: text,
        ),
      );
    } else if (_isP(child, 'grpSp')) {
      _visitSlideShapes(child, blocks, useTitle);
    } else if (_isP(child, 'graphicFrame')) {
      for (final table in _tablesIn(child)) {
        final text = _tableRows(table).join('\n');
        if (text.isNotEmpty) {
          blocks.add(SemanticBlock(kind: SemanticBlockKind.table, text: text));
        }
      }
    }
  }
}

XmlElement? _mcChild(XmlElement parent, String localName) {
  for (final child in parent.childElements) {
    if (child.namespaceUri == _markupCompatibilityNamespace &&
        child.localName == localName) {
      return child;
    }
  }
  return null;
}

String _shapeText(XmlElement shape) {
  final body = _pChild(shape, 'txBody');
  if (body == null) return '';
  final paragraphs = <String>[];
  for (final child in body.childElements) {
    if (_isA(child, 'p')) paragraphs.add(_drawingParagraphText(child));
  }
  return paragraphs.join('\n').trim();
}

String? _placeholderType(XmlElement shape) {
  final properties = _pChild(shape, 'nvSpPr');
  final placeholders = _pChild(properties, 'nvPr');
  final placeholder = _pChild(placeholders, 'ph');
  return placeholder?.getAttribute('type');
}

String _drawingParagraphText(XmlElement paragraph) {
  final buffer = StringBuffer();
  _writeDrawingInline(paragraph, buffer);
  return buffer.toString();
}

void _writeDrawingInline(XmlElement parent, StringBuffer buffer) {
  for (final child in parent.childElements) {
    if (!_drawingNamespaces.contains(child.namespaceUri)) continue;
    final name = child.localName;
    if (const {
      'pPr',
      'rPr',
      'endParaRPr',
      'fldPr',
      'extLst',
      'tabLst',
    }.contains(name)) {
      continue;
    }
    if (name == 't') {
      buffer.write(child.innerText);
    } else if (name == 'br') {
      buffer.write('\n');
    } else if (name == 'tab') {
      buffer.write('\t');
    } else {
      // 文字运行 a:r 与字段 a:fld 都靠继续下探拿到其中的 a:t。
      _writeDrawingInline(child, buffer);
    }
  }
}

Iterable<XmlElement> _tablesIn(XmlElement root) sync* {
  final pending = root.childElements.toList().reversed.toList();
  while (pending.isNotEmpty) {
    final node = pending.removeLast();
    if (_isA(node, 'tbl')) {
      yield node;
      // 嵌套表格由单元格读取，不再单独当成一个形状。
      continue;
    }
    pending.addAll(node.childElements.toList().reversed);
  }
}

List<String> _tableRows(XmlElement table, {int depth = 0}) {
  if (depth >= 128) throw const UserFormatException('PPTX 文件的表格嵌套过深');
  final rows = <String>[];
  var containsText = false;
  for (final row in table.childElements) {
    if (!_isA(row, 'tr')) continue;
    final cells = <String>[];
    for (final cell in row.childElements) {
      if (!_isA(cell, 'tc')) continue;
      final pieces = <String>[];
      _collectCellPieces(cell, pieces, depth);
      final text = pieces.join(' / ');
      if (text.isNotEmpty) containsText = true;
      cells.add(text);
    }
    if (cells.isNotEmpty) rows.add('│ ${cells.join(' │ ')} │');
  }
  return containsText ? rows : const [];
}

void _collectCellPieces(XmlElement cell, List<String> pieces, int depth) {
  for (final child in cell.childElements) {
    if (_isA(child, 'txBody')) {
      for (final part in child.childElements) {
        if (_isA(part, 'p')) {
          final text = _drawingParagraphText(part)
              .trim()
              .replaceAll('\n', ' / ');
          if (text.isNotEmpty) pieces.add(text);
        } else if (_isA(part, 'tbl')) {
          _addNestedTable(part, pieces, depth);
        }
      }
    } else if (_isA(child, 'tbl')) {
      _addNestedTable(child, pieces, depth);
    } else {
      _collectCellPieces(child, pieces, depth);
    }
  }
}

void _addNestedTable(XmlElement table, List<String> pieces, int depth) {
  final rows = _tableRows(table, depth: depth + 1);
  if (rows.isNotEmpty) pieces.add('〔${rows.join(' / ')}〕');
}

List<SemanticBlock> _notesBlocks(OoxmlPackage archive, String slidePart) {
  final notesPart = archive.relatedPart(slidePart, 'notesSlide');
  if (notesPart == null) return const [];
  final notes = archive.xml(notesPart);
  if (notes == null ||
      notes.localName != 'notes' ||
      !_presentationNamespaces.contains(notes.namespaceUri)) {
    throw const UserFormatException('PPTX 文件的备注结构缺失或已损坏');
  }
  final tree = _pChild(_pChild(notes, 'cSld'), 'spTree');
  if (tree == null) return const [];
  final blocks = <SemanticBlock>[];
  _visitNotesShapes(tree, blocks);
  return blocks;
}

void _visitNotesShapes(XmlElement container, List<SemanticBlock> blocks) {
  for (final child in container.childElements) {
    if (child.namespaceUri == _markupCompatibilityNamespace &&
        child.localName == 'AlternateContent') {
      final before = blocks.length;
      final choice = _mcChild(child, 'Choice');
      if (choice != null) {
        _visitNotesShapes(choice, blocks);
        if (blocks.length > before) continue;
      }
      final fallback = _mcChild(child, 'Fallback');
      if (fallback != null) _visitNotesShapes(fallback, blocks);
      continue;
    }
    if (_isP(child, 'sp')) {
      if (_placeholderType(child) != 'body') continue;
      final text = _shapeText(child);
      if (text.isNotEmpty) {
        blocks.add(SemanticBlock(kind: SemanticBlockKind.notes, text: text));
      }
    } else if (_isP(child, 'grpSp')) {
      _visitNotesShapes(child, blocks);
    }
  }
}
