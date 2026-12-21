import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/pptx_import.dart';
import 'package:zhixin/domain/rules/content_identity.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/pptx_fixture.dart';

const _p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';

void main() {
  test('公开常量、扩展名不区分大小写，并拒绝不安全的文件名', () {
    expect(
      pptxMimeType,
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    );
    expect(maxPptxBytes, 16 * 1024 * 1024);
    expect(isPptxFile('讲义.pptx'), isTrue);
    expect(isPptxFile('  讲义.PPTX  '), isTrue);
    expect(isPptxFile('Prezentacja.Pptx'), isTrue);
    expect(isPptxFile('讲义.ppt'), isFalse);
    expect(isPptxFile('讲义.pptx.exe'), isFalse);
    expect(isPptxFile('讲义'), isFalse);
    expect(isPptxFile('.pptx'), isFalse);
    expect(isPptxFile('../讲义.pptx'), isFalse);
    expect(isPptxFile(r'..\讲义.pptx'), isFalse);
    expect(isPptxFile('讲\u0000义.pptx'), isFalse);
    expect(isPptxFile('讲\n义.pptx'), isFalse);
  });

  test('按 sldIdLst 的顺序和 r:id 出页，页码连续，标签取标题占位符', () async {
    final bytes = pptxFixture();
    final deck = await PptxImport.read(' 条件概率.PPTX ', Stream.value(bytes));
    expect(deck.fileName, '条件概率.PPTX');
    expect(deck.bytes, bytes);
    expect(deck.hash, contentHash(bytes));
    expect(deck.pages.map((page) => page.pageNo), [1, 2, 3, 4]);
    expect(deck.pages.map((page) => page.label), ['条件概率', '独立事件', null, null]);
    // 文件编号顺序是 slide1、slide2、slide3、slide4，sldIdLst 故意不是这个顺序。
    expect(deck.pages.first.content, startsWith('条件概率\n\n条件概率的定义是'));
    expect(deck.pages[1].content, startsWith('独立事件\n\n乘法公式：'));
    expect(deck.pages[2].content, isEmpty);
    expect(deck.pages.every((page) => page.imageHash == null), isTrue);
  });

  test('形状、段落、换行、制表符、字段与表格按文档顺序提取并用空行分隔', () async {
    final deck = await PptxImport.read(
      '条件概率.pptx',
      Stream.value(pptxFixture()),
    );
    final first = deck.pages.first.content;
    expect(
      first,
      '条件概率\n\n'
      '条件概率的定义是 P(A|B)=P(AB)/P(B)。\n'
      '例：互斥事件不能同时发生。\n\n'
      '│ 事件 │ 概率 │ 说明 │\n'
      '│ A │ 1/2 / 已验算 │  │\n'
      '│ B │ 1/3 │ 独立 │\n\n'
      '组内第一段\n\n'
      '组内第二段\n\n'
      '备注\n'
      '先复习条件概率的定义。\n'
      '备注第二段。',
    );
    expect(
      deck.pages[1].content,
      '独立事件\n\n'
      '乘法公式：P(AB)=P(A)P(B)。\n'
      '第一行\n'
      '第二行\t制表符：字段文字',
    );
    final blocks = deck.pages.first.semanticBlocks!;
    expect(blocks.map((block) => block.kind), [
      SemanticBlockKind.title,
      SemanticBlockKind.body,
      SemanticBlockKind.table,
      SemanticBlockKind.body,
      SemanticBlockKind.body,
      SemanticBlockKind.notes,
    ]);
    expect(blocks.last.text, '先复习条件概率的定义。\n备注第二段。');
    expect(
      blocks
          .where((block) => block.kind != SemanticBlockKind.notes)
          .every((block) => !block.text.contains('先复习条件概率的定义')),
      isTrue,
    );
  });

  test('备注只取 body 占位符，空备注不加标记，纯备注页不留前导空行', () async {
    final deck = await PptxImport.read(
      '条件概率.pptx',
      Stream.value(pptxFixture()),
    );
    final first = deck.pages.first.content;
    expect(first, endsWith('\n\n备注\n先复习条件概率的定义。\n备注第二段。'));
    expect(RegExp(r'\n\n备注\n').allMatches(first).length, 1);
    for (final decoy in [
      '不应读取的幻灯片图像',
      '不应读取的页码',
      '不应读取的页眉',
      '不应读取的页脚',
      '不应读取的日期',
      '不应读取的普通备注形状',
    ]) {
      expect(first, isNot(contains(decoy)));
    }
    final second = deck.pages[1].content;
    expect(second, isNot(contains('备注')));
    expect(second, isNot(contains('不应读取')));
    final emptyPage = deck.pages[2];
    expect(emptyPage.content, isEmpty);
    expect(emptyPage.label, isNull);
    expect(emptyPage.content, isNot(contains('图片说明')));
    final notesOnly = deck.pages[3];
    expect(notesOnly.label, isNull);
    expect(notesOnly.content, '备注\n只有备注也要保留。\n第二段备注。');
    expect(notesOnly.content, isNot(startsWith('\n')));
    expect(notesOnly.semanticBlocks!.single.kind, SemanticBlockKind.notes);
    final roundTrip = semanticBlocksOfContent(notesOnly.content);
    expect(roundTrip.single.kind, SemanticBlockKind.notes);
    expect(roundTrip.single.text, notesOnly.semanticBlocks!.single.text);
    expect(emptyPage.semanticBlocks, isEmpty);
  });

  test('嵌套表格与多段落单元格保留文字，空表格和空行不产生形状块', () async {
    final slide =
        '''
<p:sld xmlns:p="$_p" xmlns:a="$_a" xmlns:r="$_r">
  <p:cSld><p:spTree>
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
    <p:grpSpPr/>
    <p:graphicFrame>
      <p:nvGraphicFramePr><p:cNvPr id="2" name="表格"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
      <p:xfrm><a:off x="0" y="0"/><a:ext cx="600" cy="300"/></p:xfrm>
      <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
        <a:tbl>
          <a:tblPr/><a:tblGrid><a:gridCol w="300"/><a:gridCol w="300"/></a:tblGrid>
          <a:tr h="100">
            <a:tc>
              <a:txBody><a:bodyPr/><a:lstStyle/>
                <a:p><a:r><a:t>外层</a:t></a:r></a:p>
                <a:p><a:r><a:t>第二段</a:t></a:r></a:p>
              </a:txBody>
              <a:tcPr/>
              <a:tbl>
                <a:tblPr/><a:tblGrid><a:gridCol w="100"/><a:gridCol w="100"/></a:tblGrid>
                <a:tr h="50">
                  <a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>内一</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>
                  <a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>内二</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>
                </a:tr>
              </a:tbl>
            </a:tc>
            <a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>右格</a:t></a:r></a:p></a:txBody><a:tcPr/></a:tc>
          </a:tr>
        </a:tbl>
      </a:graphicData></a:graphic>
    </p:graphicFrame>
    <p:graphicFrame>
      <p:nvGraphicFramePr><p:cNvPr id="3" name="空表"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
      <p:xfrm><a:off x="0" y="0"/><a:ext cx="600" cy="300"/></p:xfrm>
      <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
        <a:tbl>
          <a:tblPr/><a:tblGrid><a:gridCol w="300"/></a:tblGrid>
          <a:tr h="50"><a:tc><a:txBody><a:bodyPr/><a:lstStyle/><a:p/></a:txBody><a:tcPr/></a:tc></a:tr>
        </a:tbl>
      </a:graphicData></a:graphic>
    </p:graphicFrame>
  </p:spTree></p:cSld>
</p:sld>''';
    final deck = await PptxImport.read(
      '嵌套表格.pptx',
      Stream.value(
        pptxFixture(
          replaceParts: {'ppt/slides/slide3.xml': slide},
          removeParts: {'ppt/slides/_rels/slide3.xml.rels'},
        ),
      ),
    );
    expect(deck.pages.first.content, '│ 外层 / 第二段 / 〔│ 内一 │ 内二 │〕 │ 右格 │');
  });

  test('标题标签压成单行并截断，字号大的普通形状不会被当成标题', () async {
    final longTitle = '端侧解析' * 12;
    final slide =
        '''
<p:sld xmlns:p="$_p" xmlns:a="$_a" xmlns:r="$_r">
  <p:cSld><p:spTree>
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
    <p:grpSpPr/>
    <p:sp>
      <p:nvSpPr><p:cNvPr id="2" name="标题"/><p:cNvSpPr/><p:nvPr><p:ph type="title"/></p:nvPr></p:nvSpPr>
      <p:spPr/>
      <p:txBody><a:bodyPr/><a:lstStyle/>
        <a:p><a:r><a:t>$longTitle</a:t></a:r></a:p>
        <a:p><a:r><a:t>第二行标题</a:t></a:r></a:p>
      </p:txBody>
    </p:sp>
    <p:sp>
      <p:nvSpPr><p:cNvPr id="3" name="大字号正文"/><p:cNvSpPr txBox="1"/><p:nvPr/></p:nvSpPr>
      <p:spPr/>
      <p:txBody><a:bodyPr/><a:lstStyle/>
        <a:p><a:r><a:rPr sz="6000"/><a:t>字号大但不是标题</a:t></a:r></a:p>
      </p:txBody>
    </p:sp>
  </p:spTree></p:cSld>
</p:sld>''';
    final deck = await PptxImport.read(
      '长标题.pptx',
      Stream.value(
        pptxFixture(
          replaceParts: {'ppt/slides/slide3.xml': slide},
          removeParts: {'ppt/slides/_rels/slide3.xml.rels'},
        ),
      ),
    );
    final first = deck.pages.first;
    final expectedLabel = '${String.fromCharCodes(longTitle.runes.take(40))}…';
    expect(first.label, expectedLabel);
    expect(first.label, isNot(contains('\n')));
    expect(first.label, isNot(contains('字号大但不是标题')));
    expect(first.content, '$longTitle\n第二行标题\n\n字号大但不是标题');
  });

  test('错误扩展名、空文件、坏 ZIP、截断包和 OLE 加密容器都被拒绝', () async {
    final valid = pptxFixture();
    expect((await _reject('讲义.ppt', valid)).message, contains('PPTX'));
    expect((await _reject('../讲义.pptx', valid)).message, contains('PPTX'));
    expect((await _reject('空.pptx', Uint8List(0))).message, contains('空'));
    expect(
      (await _reject('坏包.pptx', Uint8List.fromList([1, 2, 3, 4]))).message,
      contains('PPTX'),
    );
    expect(
      (await _reject('截断.pptx', valid.sublist(0, valid.length ~/ 2))).message,
      contains('PPTX'),
    );
    final ole = Uint8List.fromList([
      0xD0,
      0xCF,
      0x11,
      0xE0,
      0xA1,
      0xB1,
      0x1A,
      0xE1,
      ...List.filled(64, 0),
    ]);
    expect((await _reject('加密.pptx', ole)).message, contains('加密'));
  });

  test('超过单份 16 MiB 上限的文件被拒绝', () async {
    final error = await _reject('过大.pptx', Uint8List(maxPptxBytes + 1));
    expect(error.message, contains('PPTX'));
    expect(error.message, contains('16 MB'));
    expect(error.message, contains('上限'));
    expect(maxPptxBytes, 16 * 1024 * 1024);
  });

  test('主部件类型、officeDocument 关系、幻灯片列表与 XML DOCTYPE 都要校验', () async {
    final parts = defaultPptxParts();
    final wrongType = parts['[Content_Types].xml']!.replaceFirst(
      '$pptxMimeType.main+xml',
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml',
    );
    expect(
      (await _reject(
        '错类型.pptx',
        pptxFixture(replaceParts: {'[Content_Types].xml': wrongType}),
      )).message,
      contains('PPTX'),
    );
    final missingMain = parts['_rels/.rels']!.replaceFirst(
      'ppt/presentation.xml',
      'ppt/missing.xml',
    );
    expect(
      (await _reject(
        '错关系.pptx',
        pptxFixture(replaceParts: {'_rels/.rels': missingMain}),
      )).message,
      contains('PPTX'),
    );
    final noSlides = parts['ppt/presentation.xml']!.replaceFirst(
      RegExp(r'<p:sldIdLst>.*?</p:sldIdLst>', dotAll: true),
      '<p:sldIdLst/>',
    );
    expect(
      (await _reject(
        '无幻灯片.pptx',
        pptxFixture(replaceParts: {'ppt/presentation.xml': noSlides}),
      )).message,
      contains('没有幻灯片'),
    );
    expect(
      (await _reject(
        '缺页.pptx',
        pptxFixture(removeParts: {'ppt/slides/slide1.xml'}),
      )).message,
      contains('幻灯片'),
    );
    expect(
      (await _reject(
        '错命名空间.pptx',
        pptxFixture(
          replaceParts: {
            'ppt/presentation.xml': parts['ppt/presentation.xml']!.replaceFirst(
              'xmlns:p="$_p"',
              'xmlns:p="urn:wrong"',
            ),
          },
        ),
      )).message,
      contains('PPTX'),
    );
    final doctype = '<!DOCTYPE p:presentation>${parts['ppt/presentation.xml']}';
    final error = await _reject(
      'DOCTYPE.pptx',
      pptxFixture(replaceParts: {'ppt/presentation.xml': doctype}),
    );
    expect(error.message, contains('文档类型'));
    expect(error.message, contains('PPTX'));
    final slideDoctype = '<!DOCTYPE p:sld>${parts['ppt/slides/slide3.xml']}';
    expect(
      (await _reject(
        'DOCTYPE幻灯片.pptx',
        pptxFixture(replaceParts: {'ppt/slides/slide3.xml': slideDoctype}),
      )).message,
      contains('文档类型'),
    );
  });
}

Future<FormatException> _reject(String name, List<int> bytes) async {
  try {
    await PptxImport.read(
      name,
      Stream.value(bytes is Uint8List ? bytes : Uint8List.fromList(bytes)),
    );
  } on FormatException catch (error) {
    final message = error.message;
    expect(message, isA<String>());
    expect(message, isNotEmpty);
    return error;
  }
  fail('$name 应该被拒绝');
}
