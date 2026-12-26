import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/text_import.dart';
import 'package:zhixin/domain/rules/content_identity.dart';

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
    expect(document.bytes, orderedEquals(bytes));
    expect(document.hash, contentHash(bytes));
    expect(document.hash, isNot(contentHash(utf8.encode(document.plainText))));
  });

  test('原件在容错解码和裁剪空白之前保留，拆开的 BOM 和跨块换行仍能识别', () async {
    final chunks = [
      Uint8List.fromList([0xef]),
      Uint8List.fromList([0xbb, 0xbf, ...utf8.encode('  题目\r')]),
      Uint8List.fromList([10, 0xff, ...utf8.encode('讲义\t\n')]),
    ];
    final original = [for (final chunk in chunks) ...chunk];
    final document = await TextImport.read(
      '复习.TXT',
      Stream.fromIterable(chunks),
    );
    expect(document.fileName, '复习.TXT');
    expect(document.bytes, orderedEquals(original));
    expect(document.hash, contentHash(original));
    expect(document.plainText, '题目\n\uFFFD讲义');
    expect(() => document.bytes[0] = 0, throwsUnsupportedError);
    expect((await readText(' 复习.TXT', '正文')).fileName, ' 复习.TXT');
  });

  test('连续标题、只有标题的末页和长标题都保留完整原文', () async {
    final longTitle = '${'📘' * 48}原文末尾';
    final document = await readText(
      '讲义.md',
      '# 前言\r\n\r\n## 定义\r\n正文一\r\n# $longTitle\r\n正文二\r\n# 附录',
    );
    expect(document.pages, hasLength(3));
    expect(document.pages.map((page) => page.label), everyElement(isNull));
    expect(document.pages.first.content, '# 前言\n\n## 定义\n正文一');
    expect(document.pages[1].content, '# $longTitle\n正文二');
    expect(document.pages.last.content, '# 附录');
    final titles = await readText('目录.markdown', '# 目录\n## 引言\n### 代数');
    expect(titles.pages.single.content, titles.plainText);
    final noText = await readText('标题.md', '# 只有一行');
    expect(noText.pages.single.content, '# 只有一行');
    expect(noText.pages.single.label, isNull);
  });

  test('成串标题按片段上限分页，不为每个空标题创建一页', () async {
    final titles = List.generate(1200, (i) => '## 第 $i 节').join('\n');
    final document = await readText('目录.md', titles);
    expect(document.pages.length, inInclusiveRange(2, 12));
    expect(document.pages.map((p) => p.content).join('\n'), titles);
    expect(document.pages.map((p) => p.label), everyElement(isNull));
    expect(
      document.pages.every((p) => p.content.runes.length <= textSectionLimit),
      isTrue,
    );
  });

  test('标题上限按 Unicode 码位判断，原文中的省略号仍算一个字', () async {
    final title = '📘' * 40;
    final document = await readText('标题.md', '# $title\n第一段\n# $title…\n第二段');
    expect(document.pages.first.label, title);
    expect(document.pages.first.content, '第一段');
    expect(document.pages.last.label, isNull);
    expect(document.pages.last.content, '# $title…\n第二段');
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
    await expectLater(readText('../note.md', '内容'), formatError('.txt'));
    await expectLater(readText('\nnote.md', '内容'), formatError('.txt'));
    await expectLater(readText('子目录\\note.txt', '内容'), formatError('.txt'));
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
