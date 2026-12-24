import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/pptx_import.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/pptx_fixture.dart';

const _p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const _mc = 'http://schemas.openxmlformats.org/markup-compatibility/2006';

/// 一个只带一行文字的形状；给出 `placeholder` 时写成对应类型的占位符。
String _shape(int id, String text, {String? placeholder}) =>
    '''
<p:sp>
  <p:nvSpPr><p:cNvPr id="$id" name="形状 $id"/><p:cNvSpPr txBox="1"/>
    ${placeholder == null ? '<p:nvPr/>' : '<p:nvPr><p:ph type="$placeholder"/></p:nvPr>'}
  </p:nvSpPr>
  <p:spPr/>
  <p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:r><a:t>$text</a:t></a:r></a:p></p:txBody>
</p:sp>''';

/// 有文本框但只有空段落的形状，读出来的文字是空串。
String _emptyShape(int id) =>
    '''
<p:sp>
  <p:nvSpPr><p:cNvPr id="$id" name="空形状"/><p:cNvSpPr/><p:nvPr/></p:nvSpPr>
  <p:spPr/>
  <p:txBody><a:bodyPr/><a:lstStyle/><a:p><a:endParaRPr lang="zh-CN"/></a:p></p:txBody>
</p:sp>''';

/// 兼容性包块；`choice` 为空即只有 Fallback 分支。
String _alternate({String? choice, String? fallback}) =>
    '''
<mc:AlternateContent>
  ${choice == null ? '' : '<mc:Choice Requires="p14">$choice</mc:Choice>'}
  ${fallback == null ? '' : '<mc:Fallback>$fallback</mc:Fallback>'}
</mc:AlternateContent>''';

String _slide(String shapes) =>
    '''
<p:sld xmlns:p="$_p" xmlns:a="$_a" xmlns:mc="$_mc">
  <p:cSld><p:spTree>
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
    <p:grpSpPr/>$shapes
  </p:spTree></p:cSld>
</p:sld>''';

String _notes(String shapes) =>
    '''
<p:notes xmlns:p="$_p" xmlns:a="$_a" xmlns:mc="$_mc">
  <p:cSld><p:spTree>
    <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
    <p:grpSpPr/>$shapes
  </p:spTree></p:cSld>
</p:notes>''';

String _group(String shapes) =>
    '''
<p:grpSp>
  <p:nvGrpSpPr><p:cNvPr id="90" name="组"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
  <p:grpSpPr/>$shapes
</p:grpSp>''';

String _cell(String paragraphs) =>
    '<a:tc><a:txBody><a:bodyPr/><a:lstStyle/>$paragraphs</a:txBody><a:tcPr/></a:tc>';

String _paragraph(String text) => '<a:p><a:r><a:t>$text</a:t></a:r></a:p>';

void main() {
  test('兼容性包块先取 Choice，Choice 没有文字时退回 Fallback，备注同样处理', () async {
    final deck = await PptxImport.read(
      '备用内容.pptx',
      Stream.value(
        pptxFixture(
          replaceParts: {
            'ppt/slides/slide3.xml': _slide(
              '${_alternate(choice: _shape(2, '首选正文'), fallback: _shape(3, '不应出现的备用正文'))}'
              '${_alternate(choice: _emptyShape(4), fallback: _shape(5, '没有首选文字时用备用'))}'
              '${_alternate(fallback: _shape(6, '只有备用分支也要读'))}',
            ),
            'ppt/notesSlides/notesSlide1.xml': _notes(
              '${_alternate(
                choice: _shape(2, '备注首选', placeholder: 'body'),
                fallback: _shape(3, '不应出现的备注备用', placeholder: 'body'),
              )}'
              '${_alternate(
                choice: _shape(4, '不应读取的页码', placeholder: 'sldNum'),
                fallback: _shape(5, '备注没有首选文字时用备用', placeholder: 'body'),
              )}'
              '${_group(_shape(6, '备注组内正文', placeholder: 'body'))}',
            ),
          },
        ),
      ),
    );

    // Choice 里的页码占位符不算备注正文，因此退回 Fallback 的备注正文。
    expect(
      deck.pages.first.content,
      '首选正文\n\n没有首选文字时用备用\n\n只有备用分支也要读\n\n'
      '备注\n备注首选\n\n备注没有首选文字时用备用\n\n备注组内正文',
    );
    expect(deck.pages.first.content, isNot(contains('不应出现的备用正文')));
    expect(deck.pages.first.content, isNot(contains('不应出现的备注备用')));
    expect(deck.pages.first.content, isNot(contains('不应读取的页码')));
  });

  test('首个 Choice 不含可读文字时按顺序查找其余分支，保留标题和备注', () async {
    final deck = await PptxImport.read(
      '多个兼容分支.pptx',
      Stream.value(
        pptxFixture(
          replaceParts: {
            'ppt/slides/slide3.xml': _slide('''
${_shape(2, '前文')}
<mc:AlternateContent xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main">
  <mc:Choice Requires="p14">${_emptyShape(3)}</mc:Choice>
  <mc:Choice Requires="a">${_shape(4, '第二分支标题', placeholder: 'title')}</mc:Choice>
  <mc:Fallback>${_shape(5, '备用正文')}</mc:Fallback>
</mc:AlternateContent>
${_shape(6, '后文')}'''),
            'ppt/notesSlides/notesSlide1.xml': _notes('''
<mc:AlternateContent xmlns:p14="http://schemas.microsoft.com/office/powerpoint/2010/main">
  <mc:Choice Requires="p14">${_shape(2, '页码', placeholder: 'sldNum')}</mc:Choice>
  <mc:Choice Requires="a">${_shape(3, '第二分支备注', placeholder: 'body')}</mc:Choice>
</mc:AlternateContent>'''),
          },
        ),
      ),
    );

    expect(deck.pages.first.label, '第二分支标题');
    expect(deck.pages.first.content, '前文\n\n第二分支标题\n\n后文\n\n备注\n第二分支备注');
  });

  test('单元格 txBody 里的嵌套表格同样保留，空单元格不改行序', () async {
    final table =
        '''
<p:graphicFrame>
  <p:nvGraphicFramePr><p:cNvPr id="2" name="表格"/><p:cNvGraphicFramePr/><p:nvPr/></p:nvGraphicFramePr>
  <p:xfrm><a:off x="0" y="0"/><a:ext cx="600" cy="300"/></p:xfrm>
  <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
    <a:tbl>
      <a:tblPr/><a:tblGrid><a:gridCol w="300"/><a:gridCol w="300"/></a:tblGrid>
      <a:tr h="100">
        <a:tc>
          <a:txBody><a:bodyPr/><a:lstStyle/>
            ${_paragraph('外层')}
            <a:tbl>
              <a:tblPr/><a:tblGrid><a:gridCol w="100"/><a:gridCol w="100"/></a:tblGrid>
              <a:tr h="50">${_cell(_paragraph('内一'))}${_cell('<a:p/>')}</a:tr>
            </a:tbl>
          </a:txBody>
          <a:tcPr/>
        </a:tc>
        ${_cell(_paragraph('右格'))}
      </a:tr>
    </a:tbl>
  </a:graphicData></a:graphic>
</p:graphicFrame>''';
    final deck = await PptxImport.read(
      '嵌套表格.pptx',
      Stream.value(
        pptxFixture(
          replaceParts: {'ppt/slides/slide3.xml': _slide(table)},
          removeParts: {'ppt/slides/_rels/slide3.xml.rels'},
        ),
      ),
    );

    expect(deck.pages.first.content, '│ 外层 / 〔│ 内一 │  │〕 │ 右格 │');
    expect(
      deck.pages.first.semanticBlocks!.single.kind,
      SemanticBlockKind.table,
    );
  });
}
