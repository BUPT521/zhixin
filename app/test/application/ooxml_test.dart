import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xml/xml.dart';
import 'package:zhixin/application/ooxml.dart';

/// 直接拼 OOXML 容器：这里测的是容器读取本身，不经过 Word 或 PPTX 的入口。
Uint8List _zip(Map<String, List<int>> parts) {
  final archive = Archive();
  for (final part in parts.entries) {
    archive.addFile(ArchiveFile.bytes(part.key, part.value));
  }
  return ZipEncoder().encodeBytes(archive);
}

/// 不压缩地放一个部件，好让用例在字节里改坏正文数据来制造 CRC 不符。
Uint8List _storedZip(String name, List<int> data) {
  final archive = Archive();
  archive.addFile(ArchiveFile.noCompress(name, data.length, data));
  return ZipEncoder().encodeBytes(archive);
}

Uint8List _replaceAll(Uint8List source, List<int> from, List<int> to) {
  expect(from.length, to.length, reason: '等长替换才不会挪动 ZIP 里的偏移');
  final result = Uint8List.fromList(source);
  for (var index = 0; index + from.length <= result.length; index++) {
    var matched = true;
    for (var offset = 0; offset < from.length; offset++) {
      if (result[index + offset] != from[offset]) {
        matched = false;
        break;
      }
    }
    if (matched) {
      for (var offset = 0; offset < from.length; offset++) {
        result[index + offset] = to[offset];
      }
      index += from.length - 1;
    }
  }
  return result;
}

/// 把一段 XML 文本按给定字节序编码；`bom` 为假时靠首字符 `<` 的字节判断字节序。
Uint8List _utf16(String text, Endian endian, {bool bom = true}) {
  final builder = BytesBuilder(copy: false);
  final little = endian == Endian.little;
  if (bom) {
    builder.add(little ? const [0xFF, 0xFE] : const [0xFE, 0xFF]);
  }
  for (final unit in text.codeUnits) {
    builder.add(little ? [unit & 0xFF, unit >> 8] : [unit >> 8, unit & 0xFF]);
  }
  return builder.takeBytes();
}

/// 读出部件应给出的容器错误；读取成功则让用例失败。
FormatException _rejectRead(OoxmlPackage package, String part) {
  try {
    package.xml(part);
  } on FormatException catch (error) {
    return error;
  }
  fail('$part 应该被拒绝');
}

const _word = OoxmlMessages.word;
const _pptx = OoxmlMessages.pptx;
const _document = '<root><t>中文</t></root>';

void main() {
  test('UTF-16 的两种字节序、有 BOM 与无 BOM 都按声明的编码解码', () {
    final package = OoxmlPackage(
      _zip({
        'le-bom.xml': _utf16(_document, Endian.little),
        'be-bom.xml': _utf16(_document, Endian.big),
        'le.xml': _utf16(_document, Endian.little, bom: false),
        'be.xml': _utf16(_document, Endian.big, bom: false),
        'utf8.xml': utf8.encode(_document),
      }),
      _word,
    );

    for (final part in [
      'le-bom.xml',
      'be-bom.xml',
      'le.xml',
      'be.xml',
      'utf8.xml',
    ]) {
      expect(
        package.xml(part)!.findElements('t').single.innerText,
        '中文',
        reason: part,
      );
    }
  });

  test('编码损坏的 XML 部件给出文字编码说明，奇数字节的 UTF-16 也算损坏', () {
    final package = OoxmlPackage(
      _zip({
        // 0xC3 后接 0x28 不是合法的 UTF-8 续字节。
        'utf8.xml': [0x3C, 0x41, 0x3E, 0xC3, 0x28],
        // UTF-16 小端带 BOM，正文只有 1 个字节，凑不成一个码元。
        'utf16.xml': [0xFF, 0xFE, 0x41],
      }),
      _word,
    );

    expect(_rejectRead(package, 'utf8.xml').message, _word.encoding);
    expect(_rejectRead(package, 'utf16.xml').message, _word.encoding);
    expect(_word.encoding, 'Word 文件的文字编码已损坏');
    expect(_pptx.encoding, 'PPTX 文件的文字编码已损坏');
  });

  test('XML 部件超过 4 MB 上限时按体积说明拒绝', () {
    // 上限判断读的是 ZIP 目录里登记的解压后大小，不解压整份部件。
    final oversized = utf8.encode('A' * (4 * 1024 * 1024 + 1));
    final package = OoxmlPackage(_zip({'big.xml': oversized}), _word);

    expect(_rejectRead(package, 'big.xml').message, _word.xmlTooLarge);
    expect(_word.xmlTooLarge, 'Word 文件的正文结构超过 4 MB');
    expect(_pptx.xmlTooLarge, 'PPTX 文件的幻灯片结构超过 4 MB');
  });

  test('同名部件在包里出现两次时直接拒绝，不挑其中一份继续读', () {
    final single = _zip({
      'dup1.xml': utf8.encode('<a/>'),
      'dup2.xml': utf8.encode('<b/>'),
    });
    // ZIP 写入端会按名字去重，这里把第二个部件的名字改成和第一个相同，
    // 得到只可能来自外部工具的同名部件包。
    final duplicated = _replaceAll(
      single,
      ascii.encode('dup2.xml'),
      ascii.encode('dup1.xml'),
    );

    expect(
      () => OoxmlPackage(duplicated, _word),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          _word.duplicatePart,
        ),
      ),
    );
    expect(_word.duplicatePart, 'Word 文件包含重复的内部文件');
    expect(_pptx.duplicatePart, 'PPTX 文件包含重复的内部文件');
  });

  test('压缩数据与 CRC 不符的部件按无法读取说明拒绝', () {
    final content = utf8.encode('<root>内容</root>');
    final zip = _storedZip('part.xml', content);
    // 不压缩存放时部件正文在 ZIP 里是原样字节，改一个字符的 CRC 就对不上。
    final broken = Uint8List.fromList(zip);
    final marker = utf8.encode('<root>');
    final start = _indexOf(broken, marker);
    expect(start, greaterThanOrEqualTo(0));
    broken[start + marker.length] ^= 0xFF;

    final package = OoxmlPackage(broken, _word);
    expect(_rejectRead(package, 'part.xml').message, _word.unreadable);
    expect(_word.unreadable, '无法读取 Word 文件，请确认文件完整且未加密');
  });

  test('XML 结构不完整或带文档类型声明时按损坏说明拒绝', () {
    final package = OoxmlPackage(
      _zip({
        'broken.xml': utf8.encode('<root><t>缺少收尾标签'),
        'doctype.xml': utf8.encode('<!DOCTYPE root><root/>'),
      }),
      _word,
    );

    expect(_rejectRead(package, 'broken.xml').message, _word.damagedXml);
    expect(_word.damagedXml, 'Word 文件中的正文结构已损坏');
    expect(_pptx.damagedXml, 'PPTX 文件中的幻灯片结构已损坏');
    expect(_rejectRead(package, 'doctype.xml').message, _word.doctype);
  });

  test('部件不存在时返回空，取关系目标时外部链接与带片段的目标都解析不到', () {
    final package = OoxmlPackage(
      _zip({
        'part/main.xml': utf8.encode(
          '<main xmlns:r="urn:rel"><child r:id="rId1"/></main>',
        ),
        'part/_rels/main.xml.rels': utf8.encode(
          '<Relationships xmlns="urn:rels">'
          '<Relationship Id="rId1" Type="urn:kind/sheet" Target="sheet.xml"/>'
          '<Relationship Id="rId2" Type="urn:kind/sheet" '
          'Target="http://example.com/sheet.xml"/>'
          '<Relationship Id="rId3" Type="urn:kind/sheet" Target="sheet.xml#page"/>'
          '</Relationships>',
        ),
      }),
      _word,
    );

    expect(package.xml('missing.xml'), isNull);
    expect(package.xml('part/main.xml'), isNotNull);
    expect(package.relatedPart('part/main.xml', 'sheet'), 'part/sheet.xml');
    expect(
      package.relatedPartById('part/main.xml', 'rId1', 'sheet'),
      'part/sheet.xml',
    );
    expect(package.relatedPartById('part/main.xml', 'rId2', 'sheet'), isNull);
    expect(package.relatedPartById('part/main.xml', 'rId3', 'sheet'), isNull);
    expect(package.relatedPartById('part/main.xml', 'rId9', 'sheet'), isNull);
  });

  test('ZIP 头谎报较小解压尺寸的 XML 部件会被限流拒绝', () {
    final raw = utf8.encode('<root>${'A' * 4096}</root>');
    final zip = Uint8List.fromList(_zip({'lied.xml': raw}));
    final localSig = _indexOf(zip, const [0x50, 0x4B, 0x03, 0x04]);
    final centralSig = _indexOf(zip, const [0x50, 0x4B, 0x01, 0x02]);
    expect(localSig, greaterThanOrEqualTo(0));
    expect(centralSig, greaterThanOrEqualTo(0));
    final view = ByteData.sublistView(zip);
    // 将本地头与中央目录的 uncompressedSize 同时改为远小于真实解压结果的 16 字节。
    view.setUint32(localSig + 22, 16, Endian.little);
    view.setUint32(centralSig + 24, 16, Endian.little);

    final package = OoxmlPackage(zip, _word);
    expect(_rejectRead(package, 'lied.xml').message, _word.unreadable);
  });
}

int _indexOf(Uint8List bytes, List<int> pattern) {
  for (var index = 0; index + pattern.length <= bytes.length; index++) {
    var matched = true;
    for (var offset = 0; offset < pattern.length; offset++) {
      if (bytes[index + offset] != pattern[offset]) {
        matched = false;
        break;
      }
    }
    if (matched) return index;
  }
  return -1;
}
