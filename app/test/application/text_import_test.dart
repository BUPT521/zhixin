import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/text_import.dart';

/// 一个扩展名正确、内容确定的文本文件。
Future<TextImport> readText(String name, String content) => TextImport.read(
  name,
  Stream.value(Uint8List.fromList(utf8.encode(content))),
);

Future<TextImport> readBytes(String name, List<int> bytes) =>
    TextImport.read(name, Stream.value(Uint8List.fromList(bytes)));

Matcher formatError(String text) => throwsA(
  isA<FormatException>().having(
    (error) => error.message,
    'message',
    contains(text),
  ),
);

void main() {
  test('Markdown 按标题分片段，标题做片段标签', () async {
    final document = await readText('notes.md', '# 第一章\n正文一\n\n## 第二节\n正文二\n');

    expect(document.fileName, 'notes.md');
    expect(document.pages.length, 2);
    expect(document.pages.first.pageNo, 1);
    expect(document.pages.first.label, '第一章');
    expect(document.pages.first.content, '正文一');
    expect(document.pages.last.pageNo, 2);
    expect(document.pages.last.label, '第二节');
    expect(document.pages.last.content, '正文二');
  });

  test('Markdown 代码围栏中的注释和示例标题保留为原文', () async {
    const example = '````python\n# 读入数据\n```\n## 示例\n````';
    const unclosed = '~~~shell\n# 仍是注释\n```\n# 直到末尾';
    final document = await readText(
      '代码.md',
      '# 第一节\n$example\n## 第二节\n$unclosed',
    );
    expect(document.pages.map((p) => p.label), ['第一节', '第二节']);
    expect(document.pages.map((p) => p.content), [example, unclosed]);
  });

  test('第一个标题之前的内容单独成片段，标签为空', () async {
    final document = await readText('notes.md', '开头一段\n\n# 标题\n正文\n');

    expect(document.pages.length, 2);
    expect(document.pages.first.label, isNull);
    expect(document.pages.first.content, '开头一段');
    expect(document.pages.last.label, '标题');
  });

  test('纯文本按空行分段，放得下就装进同一个片段', () async {
    final document = await readText('note.txt', '第一段\n\n第二段\r\n\r\n第三段');

    expect(document.pages.length, 1);
    expect(document.pages.single.content, '第一段\n\n第二段\n\n第三段');
    expect(document.pages.single.label, isNull);
  });

  test('带 BOM 的文件开头不留下零宽字符', () async {
    final bytes = <int>[0xEF, 0xBB, 0xBF, ...utf8.encode('第一行\r\n\r\n第二行')];
    final document = await readBytes('bom.txt', bytes);

    expect(document.pages.single.content, '第一行\n\n第二行');
    expect(document.pages.single.content.startsWith('\uFEFF'), isFalse);
  });

  test('超过一个片段的长文本切开，每片不超过上限', () async {
    final paragraph = List.filled(200, '这一行写满一些字，用来凑够长度。').join('\n');
    final document = await readText('long.txt', paragraph);

    expect(document.pages.length, greaterThan(1));
    for (final page in document.pages) {
      expect(page.content.runes.length, lessThanOrEqualTo(textSectionLimit));
      expect(page.content, isNotEmpty);
    }
    expect(
      document.pages.map((page) => page.content).join().replaceAll('\n', ''),
      paragraph.replaceAll('\n', ''),
    );
  });

  test('超长单行正文换页不丢字，分片后仍优先使用当前片段的换行', () async {
    final line = 'abc📖' * 40000;
    final document = await readText('长段落.txt', line);
    expect(document.pages.map((p) => p.content).join() == line, isTrue);
    final first = '甲' * textSectionLimit;
    final second = '乙' * 1200;
    final last = '丙' * 900;
    final sections = await readText('段落.md', '$first  $second\n$last');
    expect(sections.pages.map((p) => p.content), [first, second, last]);
  });

  test('切点落在表情中间时退一个码元，不留下半个字符', () async {
    final document = await readText('emoji.txt', 'a${'😀' * 1200}');

    expect(document.pages.length, greaterThan(1));
    for (final page in document.pages) {
      // 代理对被切开时 utf8 编码会抛错，这里顺带核对每个片段都能编码回字节。
      expect(() => utf8.encode(page.content), returnsNormally);
      expect(page.content.runes.length, lessThanOrEqualTo(textSectionLimit));
    }
  });

  test('扩展名不对、空文件与二进制文件都给出可以说给用户的说明', () async {
    await expectLater(readText('note.pdf', '内容'), formatError('.txt'));
    await expectLater(readText('empty.txt', ''), formatError('这个文件是空的'));
    await expectLater(
      readBytes('binary.txt', [0x41, 0x00, 0x42]),
      formatError('不是纯文本'),
    );
  });

  test('超过 4 MB 的文件在读完之前拒绝', () async {
    final big = Uint8List(maxTextBytes + 1);
    await expectLater(
      TextImport.read('big.txt', Stream.value(big)),
      formatError('4 MB'),
    );
  });

  test('TextImport 保留规范化后的纯文本正文，并支持 .markdown 扩展名', () async {
    final document = await readText('guide.markdown', '# 概念\r\n第一行\r\n\r\n第二行');
    expect(document.plainText, '# 概念\n第一行\n\n第二行');
    expect(document.pages.single.label, '概念');
    expect(document.pages.single.content, '第一行\n\n第二行');
  });
}
