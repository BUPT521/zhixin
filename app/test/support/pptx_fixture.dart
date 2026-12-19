import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:zhixin/application/pptx_import.dart';

const _p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';
const _r =
    'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
const _packageRelationships =
    'http://schemas.openxmlformats.org/package/2006/relationships';
const _packageContentTypes =
    'http://schemas.openxmlformats.org/package/2006/content-types';

/// 合成一份最小 PPTX，默认包含四张幻灯片。`ppt/presentation.xml` 的
/// `sldIdLst` 顺序是 slide3、slide1、slide2、slide4，既不按文件编号，也不按
/// 关系文件的书写顺序。
///
/// 可替换、删除或追加任意部件来构造非法包；部件名相对包根，不带前导斜杠。
Uint8List pptxFixture({
  Map<String, String>? replaceParts,
  Set<String>? removeParts,
  Map<String, String>? addParts,
}) {
  final parts = defaultPptxParts();
  if (removeParts != null) {
    for (final name in removeParts) {
      parts.remove(name);
    }
  }
  if (replaceParts != null) parts.addAll(replaceParts);
  if (addParts != null) parts.addAll(addParts);
  return encodePptxParts(parts);
}

/// 把部件名到文本的映射压成 ZIP；测试用它直接构造缺部件或带 DOCTYPE 的包。
Uint8List encodePptxParts(Map<String, String> parts) {
  final archive = Archive();
  for (final part in parts.entries) {
    archive.addFile(ArchiveFile.bytes(part.key, utf8.encode(part.value)));
  }
  return ZipEncoder().encodeBytes(archive);
}

/// 默认 fixture 的 OOXML 部件（每次返回新的可变映射）。
Map<String, String> defaultPptxParts() {
  return {
    '[Content_Types].xml': _contentTypes(),
    '_rels/.rels': _rootRels(),
    'ppt/presentation.xml': _presentation(),
    'ppt/_rels/presentation.xml.rels': _presentationRels(),
    'ppt/slides/slide1.xml': _slide(
      '${_shape(2, '标题', 'ctrTitle', '<a:p>${_run('独立事件')}</a:p>')}'
      '${_shape(3, '正文', null, '<a:p>${_run('乘法公式：')}${_run('P(AB)=P(A)P(B)')}${_run('。')}</a:p>'
          '<a:p>${_run('第一行')}<a:br><a:rPr lang="zh-CN"/></a:br>'
          '${_run('第二行')}<a:tab/>${_run('制表符：')}'
          '<a:fld id="{B6F15528-21DE-4FAA-801E-634DDDAF4B2B}" type="slidenum">'
          '<a:rPr lang="zh-CN"/><a:t>字段文字</a:t></a:fld></a:p>')}',
    ),
    'ppt/slides/slide2.xml': _slide(
      '${_picture()}'
      '${_shape(4, '空文本框', null, '<a:p><a:endParaRPr lang="zh-CN"/></a:p>')}'
      '${_tableFrame(5, _emptyTable())}',
    ),
    'ppt/slides/slide3.xml': _slide(
      '${_shape(2, '标题 1', 'title', '<a:p>${_run('条件概率')}</a:p>')}'
      '${_shape(3, '正文', null, '<a:p>${_run('条件概率的定义是 P(A|B)=P(AB)/P(B)。')}</a:p>'
          '<a:p>${_run('例：互斥事件不能同时发生。')}</a:p>')}'
      '${_tableFrame(4, _probabilityTable())}'
      '<p:grpSp>'
      '<p:nvGrpSpPr><p:cNvPr id="6" name="分组 1"/>'
      '<p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr/>'
      '${_shape(7, '组内第一段', null, '<a:p>${_run('组内第一段')}</a:p>')}'
      '${_shape(8, '组内第二段', null, '<a:p>${_run('组内第二段')}</a:p>')}'
      '</p:grpSp>',
    ),
    'ppt/slides/slide4.xml': _slide(
      _shape(2, '空文本框', null, '<a:p><a:endParaRPr lang="zh-CN"/></a:p>'),
    ),
    'ppt/slides/_rels/slide1.xml.rels': _slideRels('notesSlide2.xml'),
    'ppt/slides/_rels/slide3.xml.rels': _slideRels('notesSlide1.xml'),
    'ppt/slides/_rels/slide4.xml.rels': _slideRels('notesSlide3.xml'),
    'ppt/notesSlides/notesSlide1.xml': _notes(
      '${_shape(2, '幻灯片图像', 'sldImg', '<a:p>${_run('不应读取的幻灯片图像')}</a:p>')}'
      '${_shape(3, '页码', 'sldNum', '<a:p>${_run('不应读取的页码')}</a:p>')}'
      '${_shape(4, '页眉', 'hdr', '<a:p>${_run('不应读取的页眉')}</a:p>')}'
      '${_shape(5, '备注正文', 'body', '<a:p>${_run('先复习条件概率的定义。')}</a:p>'
          '<a:p>${_run('备注第二段。')}</a:p>')}'
      '${_shape(6, '页脚', 'ftr', '<a:p>${_run('不应读取的页脚')}</a:p>')}'
      '${_shape(7, '日期', 'dt', '<a:p>${_run('不应读取的日期')}</a:p>')}'
      '${_shape(8, '普通文本', null, '<a:p>${_run('不应读取的普通备注形状')}</a:p>')}',
    ),
    'ppt/notesSlides/notesSlide2.xml': _notes(
      '${_shape(2, '页码', 'sldNum', '<a:p>${_run('不应读取的页码')}</a:p>')}'
      '${_shape(3, '页眉', 'hdr', '<a:p>${_run('不应读取的页眉')}</a:p>')}'
      '${_shape(4, '页脚', 'ftr', '<a:p>${_run('不应读取的页脚')}</a:p>')}'
      '${_shape(5, '日期', 'dt', '<a:p>${_run('不应读取的日期')}</a:p>')}',
    ),
    'ppt/notesSlides/notesSlide3.xml': _notes(
      _shape(
        2,
        '备注正文',
        'body',
        '<a:p>${_run('只有备注也要保留。')}</a:p>'
            '<a:p>${_run('第二段备注。')}</a:p>',
      ),
    ),
  };
}

String _contentTypes() =>
    '''
<Types xmlns="$_packageContentTypes">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/ppt/presentation.xml" ContentType="$pptxMimeType.main+xml"/>
  <Override PartName="/ppt/slides/slide1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
  <Override PartName="/ppt/slides/slide2.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
  <Override PartName="/ppt/slides/slide3.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
  <Override PartName="/ppt/slides/slide4.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml"/>
  <Override PartName="/ppt/notesSlides/notesSlide1.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>
  <Override PartName="/ppt/notesSlides/notesSlide2.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>
  <Override PartName="/ppt/notesSlides/notesSlide3.xml" ContentType="application/vnd.openxmlformats-officedocument.presentationml.notesSlide+xml"/>
</Types>''';

String _rootRels() =>
    '''
<Relationships xmlns="$_packageRelationships">
  <Relationship Id="rId1" Type="$_r/officeDocument" Target="ppt/presentation.xml"/>
</Relationships>''';

String _presentation() =>
    '''
<p:presentation xmlns:p="$_p" xmlns:a="$_a" xmlns:r="$_r">
  <p:sldIdLst>
    <p:sldId id="256" r:id="rId5"/>
    <p:sldId id="257" r:id="rId2"/>
    <p:sldId id="258" r:id="rId9"/>
    <p:sldId id="259" r:id="rId1"/>
  </p:sldIdLst>
  <p:sldSz cx="12192000" cy="6858000"/>
  <p:notesSz cx="6858000" cy="9144000"/>
</p:presentation>''';

String _presentationRels() =>
    '''
<Relationships xmlns="$_packageRelationships">
  <Relationship Id="rId1" Type="$_r/slide" Target="slides/slide4.xml"/>
  <Relationship Id="rId2" Type="$_r/slide" Target="slides/slide1.xml"/>
  <Relationship Id="rId5" Type="$_r/slide" Target="slides/slide3.xml"/>
  <Relationship Id="rId9" Type="$_r/slide" Target="slides/slide2.xml"/>
</Relationships>''';

String _slideRels(String notesSlide) =>
    '''
<Relationships xmlns="$_packageRelationships">
  <Relationship Id="rId1" Type="$_r/notesSlide" Target="../notesSlides/$notesSlide"/>
</Relationships>''';

String _slide(String shapes) =>
    '''
<p:sld xmlns:p="$_p" xmlns:a="$_a" xmlns:r="$_r">
  <p:cSld>
    <p:spTree>
      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
      <p:grpSpPr/>
      $shapes
    </p:spTree>
  </p:cSld>
  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:sld>''';

String _notes(String shapes) =>
    '''
<p:notes xmlns:p="$_p" xmlns:a="$_a" xmlns:r="$_r">
  <p:cSld>
    <p:spTree>
      <p:nvGrpSpPr><p:cNvPr id="1" name=""/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr>
      <p:grpSpPr/>
      $shapes
    </p:spTree>
  </p:cSld>
  <p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr>
</p:notes>''';

String _run(String text) =>
    '<a:r><a:rPr lang="zh-CN" dirty="0"/><a:t>$text</a:t></a:r>';

String _shape(int id, String name, String? placeholderType, String paragraphs) {
  final placeholder = placeholderType == null
      ? '<p:nvPr/>'
      : '<p:nvPr><p:ph type="$placeholderType"/></p:nvPr>';
  return '''
<p:sp>
  <p:nvSpPr>
    <p:cNvPr id="$id" name="$name"/>
    <p:cNvSpPr txBox="1"/>
    $placeholder
  </p:nvSpPr>
  <p:spPr/>
  <p:txBody>
    <a:bodyPr/>
    <a:lstStyle/>
    $paragraphs
  </p:txBody>
</p:sp>''';
}

String _picture() => '''
<p:pic>
  <p:nvPicPr>
    <p:cNvPr id="3" name="示意图" descr="图片说明不是幻灯片文字"/>
    <p:cNvPicPr/>
    <p:nvPr/>
  </p:nvPicPr>
  <p:blipFill><a:blip/><a:stretch><a:fillRect/></a:stretch></p:blipFill>
  <p:spPr>
    <a:xfrm><a:off x="0" y="0"/><a:ext cx="100" cy="100"/></a:xfrm>
    <a:prstGeom prst="rect"><a:avLst/></a:prstGeom>
  </p:spPr>
</p:pic>''';

String _cell(String paragraphs) =>
    '''
<a:tc>
  <a:txBody><a:bodyPr/><a:lstStyle/>$paragraphs</a:txBody>
  <a:tcPr/>
</a:tc>''';

String _row(List<String> cells) => '<a:tr h="370840">${cells.join()}</a:tr>';

String _probabilityTable() =>
    '''
<a:tbl>
  <a:tblPr firstRow="1" bandRow="1"/>
  <a:tblGrid><a:gridCol w="200"/><a:gridCol w="200"/><a:gridCol w="200"/></a:tblGrid>
  ${_row([_cell('<a:p>${_run('事件')}</a:p>'), _cell('<a:p>${_run('概率')}</a:p>'), _cell('<a:p>${_run('说明')}</a:p>')])}
  ${_row([_cell('<a:p>${_run('A')}</a:p>'), _cell('<a:p>${_run('1/2')}</a:p><a:p>${_run('已验算')}</a:p>'), _cell('<a:p><a:endParaRPr lang="zh-CN"/></a:p>')])}
  ${_row([_cell('<a:p>${_run('B')}</a:p>'), _cell('<a:p>${_run('1/3')}</a:p>'), _cell('<a:p>${_run('独立')}</a:p>')])}
</a:tbl>''';

String _emptyTable() =>
    '''
<a:tbl>
  <a:tblPr firstRow="1" bandRow="1"/>
  <a:tblGrid><a:gridCol w="200"/><a:gridCol w="200"/></a:tblGrid>
  ${_row([_cell('<a:p><a:endParaRPr lang="zh-CN"/></a:p>'), _cell('<a:p/>')])}
</a:tbl>''';

String _tableFrame(int id, String table) =>
    '''
<p:graphicFrame>
  <p:nvGraphicFramePr>
    <p:cNvPr id="$id" name="表格 $id"/>
    <p:cNvGraphicFramePr/>
    <p:nvPr/>
  </p:nvGraphicFramePr>
  <p:xfrm><a:off x="0" y="0"/><a:ext cx="600" cy="300"/></p:xfrm>
  <a:graphic>
    <a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/table">
      $table
    </a:graphicData>
  </a:graphic>
</p:graphicFrame>''';
