import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/docx_import.dart';

import '../support/docx_fixture.dart';

const _w = 'http://schemas.openxmlformats.org/wordprocessingml/2006/main';
const _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _pkg = 'http://schemas.openxmlformats.org/package/2006';

/// 现有 fixture 的样式表固定，这里另拼一份只为验证样式继承链的判断。
Uint8List _docxWithStyles(String body, String styles) {
  final parts = {
    '[Content_Types].xml':
        '<Types xmlns="$_pkg/content-types">'
        '<Override PartName="/content/main.xml" '
        'ContentType="$docxMimeType.main+xml"/></Types>',
    '_rels/.rels':
        '<Relationships xmlns="$_pkg/relationships">'
        '<Relationship Id="rId1" Type="$_r/officeDocument" '
        'Target="content/main.xml"/></Relationships>',
    'content/_rels/main.xml.rels':
        '<Relationships xmlns="$_pkg/relationships">'
        '<Relationship Id="rId1" Type="$_r/styles" Target="styles.xml"/>'
        '</Relationships>',
    'content/main.xml':
        '<w:document xmlns:w="$_w"><w:body>$body</w:body></w:document>',
    'content/styles.xml': '<w:styles xmlns:w="$_w">$styles</w:styles>',
  };
  final archive = Archive();
  for (final part in parts.entries) {
    archive.addFile(ArchiveFile.bytes(part.key, utf8.encode(part.value)));
  }
  return ZipEncoder().encodeBytes(archive);
}

void main() {
  test('样式沿 basedOn 多级继承时仍算标题，分节按继承来的级别切', () async {
    // TopTitle 经 MidTitle 才继承到 Heading1 的大纲级别，样式表里 MidTitle
    // 又排在后边，判断要能沿两级 basedOn 找到标题。
    final bytes = _docxWithStyles(
      '''
      <w:p><w:pPr><w:pStyle w:val="TopTitle"/></w:pPr><w:r><w:t>间接继承的标题</w:t></w:r></w:p>
      <w:p><w:r><w:t>正文一</w:t></w:r></w:p>
      <w:p><w:pPr><w:pStyle w:val="MidTitle"/></w:pPr><w:r><w:t>直接继承的标题</w:t></w:r></w:p>
      <w:p><w:r><w:t>正文二</w:t></w:r></w:p>
      ''',
      '''
      <w:style w:type="paragraph" w:styleId="TopTitle"><w:basedOn w:val="MidTitle"/></w:style>
      <w:style w:type="paragraph" w:styleId="Heading1"><w:pPr><w:outlineLvl w:val="0"/></w:pPr></w:style>
      <w:style w:type="paragraph" w:styleId="MidTitle"><w:basedOn w:val="Heading1"/></w:style>
      ''',
    );

    final document = await DocxImport.read('讲义.docx', Stream.value(bytes));

    expect(document.sections.map((section) => section.label), [
      '间接继承的标题',
      '直接继承的标题',
    ]);
    expect(document.sections.map((section) => section.content), [
      '间接继承的标题\n\n正文一',
      '直接继承的标题\n\n正文二',
    ]);
  });

  test('内置 Heading1 到 Heading9 的样式名不写在样式表里也算标题', () async {
    final bytes = docxFixture(
      body: '''
      <w:p><w:pPr><w:pStyle w:val="Heading2"/></w:pPr><w:r><w:t>内置二级标题</w:t></w:r></w:p>
      <w:p><w:r><w:t>正文</w:t></w:r></w:p>
      <w:p><w:pPr><w:pStyle w:val="Heading10"/></w:pPr><w:r><w:t>不算标题的样式名</w:t></w:r></w:p>
      <w:p><w:pPr><w:pStyle w:val="heading3"/></w:pPr><w:r><w:t>小写的内置标题</w:t></w:r></w:p>
      <w:p><w:r><w:t>下一段正文</w:t></w:r></w:p>
    ''',
    );

    final document = await DocxImport.read('讲义.docx', Stream.value(bytes));

    expect(document.sections.map((section) => section.label), [
      '内置二级标题',
      '小写的内置标题',
    ]);
    // Heading10 不在 1 到 9 之内，跟着上一节正文一起走。
    expect(document.sections.first.content, '内置二级标题\n\n正文\n\n不算标题的样式名');
    expect(document.sections.last.content, '小写的内置标题\n\n下一段正文');
  });
}
