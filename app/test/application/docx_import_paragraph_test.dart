import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/docx_import.dart';

import '../support/docx_fixture.dart';

void main() {
  test('行内制表符、换行与不换行连字符按原字符保留', () async {
    final bytes = docxFixture(
      body: '''
      <w:p><w:r><w:t>甲</w:t><w:tab/><w:t>乙</w:t><w:noBreakHyphen/><w:t>丙</w:t><w:br/><w:t>丁</w:t></w:r></w:p>
    ''',
    );

    final document = await DocxImport.read('符号.docx', Stream.value(bytes));

    expect(document.sections.single.content, '甲\t乙\u2011丙\n丁');
  });

  test('分数、根式、上下标与函数按线性写法转写', () async {
    final bytes = docxFixture(
      body: '''
      <w:p><w:r><w:t>组合数 </w:t></w:r><m:oMath><m:f>
        <m:fPr><m:type m:val="noBar"/></m:fPr>
        <m:num><m:r><m:t>n</m:t></m:r></m:num>
        <m:den><m:r><m:t>k</m:t></m:r></m:den>
      </m:f></m:oMath></w:p>
      <w:p><m:oMath><m:rad><m:deg><m:r><m:t>3</m:t></m:r></m:deg><m:e><m:r><m:t>x</m:t></m:r></m:e></m:rad></m:oMath></w:p>
      <w:p><m:oMath><m:sSub><m:e><m:r><m:t>a</m:t></m:r></m:e><m:sub><m:r><m:t>i</m:t></m:r></m:sub></m:sSub></m:oMath></w:p>
      <w:p><m:oMath><m:sSubSup><m:e><m:r><m:t>a</m:t></m:r></m:e><m:sub><m:r><m:t>i</m:t></m:r></m:sub><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSubSup></m:oMath></w:p>
      <w:p><m:oMath><m:func><m:fName><m:r><m:t>sin</m:t></m:r></m:fName><m:e><m:r><m:t>θ</m:t></m:r></m:e></m:func></m:oMath></w:p>
    ''',
    );

    final document = await DocxImport.read('公式.docx', Stream.value(bytes));

    expect(
      document.sections.single.content,
      '组合数 binom(n, k)\n\n'
      'root(3, x)\n\n'
      '(a)_(i)\n\n'
      '(a)_(i)^(2)\n\n'
      'sin(θ)',
    );
  });

  test('公式缺必需参数时整段留位置标记，不写出半截式子', () async {
    final bytes = docxFixture(
      body: '''
      <w:p><w:r><w:t>前文</w:t></w:r><m:oMath><m:f>
        <m:num><m:r><m:t>1</m:t></m:r></m:num>
      </m:f></m:oMath><w:r><w:t>后文</w:t></w:r></w:p>
    ''',
    );

    final document = await DocxImport.read('残缺公式.docx', Stream.value(bytes));

    expect(document.sections.single.content, '前文［公式见原文件］后文');
  });

  test('表格单元格里的块级公式按公式转写，不当成普通文字', () async {
    final bytes = docxFixture(
      body: '''
      <w:tbl><w:tr>
        <w:tc>
          <m:oMathPara><m:oMath><m:r><m:t>x</m:t></m:r><m:r><m:t>+1</m:t></m:r></m:oMath></m:oMathPara>
        </w:tc>
        <w:tc><w:p><w:r><w:t>说明</w:t></w:r></w:p></w:tc>
      </w:tr></w:tbl>
    ''',
    );

    final document = await DocxImport.read('单元格公式.docx', Stream.value(bytes));

    expect(document.sections.single.content, '│ x+1 │ 说明 │');
  });
}
