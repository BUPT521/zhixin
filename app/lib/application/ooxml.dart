/// OOXML 包（ZIP + XML）的共用读取。
///
/// Word 与 PowerPoint 导入都直接读取 OOXML 容器：校验 ZIP 目录，按部件名读取
/// 有大小上限的 XML，解析包内关系。这里不调用原生库、网络或 OCR。
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

import '../domain/models/user_format_exception.dart';

const _maxXmlBytes = 4 * 1024 * 1024;

/// 给用户看的 OOXML 容器错误文案；Word 与 PPTX 使用各自的称呼。
class OoxmlMessages {
  const OoxmlMessages({required this.name, required this.content});

  static const word = OoxmlMessages(name: 'Word', content: '正文');
  static const pptx = OoxmlMessages(name: 'PPTX', content: '幻灯片');

  /// 文件称呼，例如 Word、PPTX。
  final String name;

  /// 正文部件的称呼，例如 正文、幻灯片。
  final String content;

  String get duplicatePart => '$name 文件包含重复的内部文件';
  String get unreadable => '无法读取 $name 文件，请确认文件完整且未加密';
  String get xmlTooLarge => '$name 文件的$content结构超过 4 MB';
  String get doctype => '$name 文件含有不支持的 XML 文档类型声明';
  String get encoding => '$name 文件的文字编码已损坏';
  String get damagedXml => '$name 文件中的$content结构已损坏';
  String get noMainPart => '文件中没有可读取的 $name $content';
}

/// 已通过 ZIP 目录校验的 OOXML 包；XML 部件在读取时再校验大小、CRC 与文档类型。
class OoxmlPackage {
  OoxmlPackage(Uint8List bytes, this.messages) {
    final List<ZipFileHeader> headers;
    try {
      final directory = ZipDirectory();
      headers = directory
          .headers(InputMemoryStream(bytes), verify: true)
          .toList(growable: false);
      if (directory.filePosition < 0) {
        throw const UserFormatException('不是 ZIP 容器');
      }
    } catch (_) {
      throw UserFormatException(messages.unreadable);
    }
    for (final header in headers) {
      if (_parts.containsKey(header.filename)) {
        throw UserFormatException(messages.duplicatePart);
      }
      _parts[header.filename] = header;
    }
  }

  final OoxmlMessages messages;
  final _parts = <String, ZipFileHeader>{};

  /// 读取并解析一个 XML 部件；部件不存在时返回 null。
  XmlElement? xml(String name) {
    final entry = _parts[name]?.file;
    if (entry == null) return null;
    if (entry.uncompressedSize < 0 || entry.uncompressedSize > _maxXmlBytes) {
      throw UserFormatException(messages.xmlTooLarge);
    }
    Uint8List? bytes;
    try {
      entry.verify = true;
      entry.throwOnError = true;
      final output = _BoundedOutputStream(_maxXmlBytes);
      entry.decompress(output);
      bytes = output.getBytes();
    } on _XmlTooLarge {
      throw UserFormatException(messages.xmlTooLarge);
    } catch (_) {
      throw UserFormatException(messages.unreadable);
    }
    if (bytes.length > _maxXmlBytes) {
      throw UserFormatException(messages.xmlTooLarge);
    }
    final String text;
    try {
      text = _decodeXml(bytes, messages);
    } on FormatException {
      throw UserFormatException(messages.encoding);
    }
    final XmlDocument document;
    try {
      document = XmlDocument.parse(text);
    } on XmlException {
      throw UserFormatException(messages.damagedXml);
    } on FormatException {
      throw UserFormatException(messages.damagedXml);
    }
    if (document.children.whereType<XmlDoctype>().isNotEmpty) {
      throw UserFormatException(messages.doctype);
    }
    return document.rootElement;
  }

  /// 按关系类型找一个内部目标部件，返回相对包根的部件名。
  String? relatedPart(String source, String kind) {
    final relationship = _relationships(source)
        .where(
          (element) =>
              element.localName == 'Relationship' &&
              (element.getAttribute('Type')?.endsWith('/$kind') ?? false) &&
              element.getAttribute('TargetMode') != 'External',
        )
        .firstOrNull;
    return resolvePartTarget(source, relationship?.getAttribute('Target'));
  }

  /// 按关系 Id 与类型找内部目标部件，幻灯片顺序即靠它解析。
  String? relatedPartById(String source, String id, String kind) {
    final relationship = _relationships(source)
        .where(
          (element) =>
              element.localName == 'Relationship' &&
              element.getAttribute('Id') == id &&
              (element.getAttribute('Type')?.endsWith('/$kind') ?? false) &&
              element.getAttribute('TargetMode') != 'External',
        )
        .firstOrNull;
    return resolvePartTarget(source, relationship?.getAttribute('Target'));
  }

  /// 校验 `_rels/.rels` 的 officeDocument 关系与 `[Content_Types].xml` 的
  /// main+xml 声明，返回主部件名；校验不通过返回 null。
  String? mainPartFor(String contentType) {
    final mainPart = relatedPart('', 'officeDocument');
    if (mainPart == null) return null;
    final types = xml('[Content_Types].xml');
    if (types == null) return null;
    final declared = types.childElements.any(
      (element) =>
          element.localName == 'Override' &&
          element.getAttribute('PartName') == '/$mainPart' &&
          element.getAttribute('ContentType') == contentType,
    );
    return declared ? mainPart : null;
  }

  /// 把关系里的相对 Target 解析成包内部件名；外部目标或带片段的目标返回 null。
  static String? resolvePartTarget(String source, String? target) {
    final uri = Uri.tryParse(target ?? '');
    if (uri == null ||
        uri.path.isEmpty ||
        uri.hasScheme ||
        uri.hasAuthority ||
        uri.hasQuery ||
        uri.hasFragment) {
      return null;
    }
    return Uri(path: '/$source').resolveUri(uri).pathSegments.join('/');
  }

  Iterable<XmlElement> _relationships(String source) {
    final lastSlash = source.lastIndexOf('/');
    final directory = source.substring(0, lastSlash + 1);
    final baseName = source.substring(lastSlash + 1);
    return xml('${directory}_rels/$baseName.rels')?.childElements ??
        const <XmlElement>[];
  }
}

class _XmlTooLarge implements Exception {
  const _XmlTooLarge();
}

/// 边解压边计数的输出流：一旦实际写入超过 [maxBytes] 立即中止，不先把整条
/// 伪造了头大小的压缩炸弹解压进内存。
class _BoundedOutputStream extends OutputStream {
  _BoundedOutputStream(this.maxBytes)
    : _inner = OutputMemoryStream(),
      super(byteOrder: ByteOrder.littleEndian);

  final int maxBytes;
  final OutputMemoryStream _inner;

  void _checkAdd(int count) {
    if (count < 0 || _inner.length + count > maxBytes) {
      throw const _XmlTooLarge();
    }
  }

  @override
  int get length => _inner.length;

  @override
  void clear() => _inner.clear();

  @override
  void flush() => _inner.flush();

  @override
  void reserve(int total) {
    if (total < 0 || total > maxBytes) throw const _XmlTooLarge();
    _inner.reserve(total);
  }

  @override
  void writeByte(int value) {
    _checkAdd(1);
    _inner.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _checkAdd(length ?? bytes.length);
    _inner.writeBytes(bytes, length: length);
  }

  @override
  void writeRange(Uint8List bytes, int start, int end) {
    _checkAdd(end - start);
    _inner.writeRange(bytes, start, end);
  }

  @override
  void writeStream(InputStream stream) {
    _checkAdd(stream.length);
    _inner.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _checkAdd(count);
    _inner.writeBackReference(distance, count);
  }

  @override
  Uint8List subset(int start, [int? end]) => _inner.subset(start, end);

  @override
  Uint8List getBytes() => _inner.getBytes();
}

String _decodeXml(Uint8List bytes, OoxmlMessages messages) {
  if (bytes.length >= 2) {
    final signature = (bytes[0], bytes[1]);
    final endian = switch (signature) {
      (0xff, 0xfe) || (0x3c, 0) => Endian.little,
      (0xfe, 0xff) || (0, 0x3c) => Endian.big,
      _ => null,
    };
    if (endian != null) {
      if (bytes.length.isOdd) throw UserFormatException(messages.encoding);
      final view = ByteData.sublistView(bytes);
      final start = bytes[0] >= 0xfe ? 2 : 0;
      return String.fromCharCodes([
        for (var i = start; i < bytes.length; i += 2) view.getUint16(i, endian),
      ]);
    }
  }
  try {
    return utf8.decode(bytes);
  } on FormatException {
    throw UserFormatException(messages.encoding);
  }
}
