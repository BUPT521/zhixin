import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zhixin/application/pdf_import.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await pdfrxInitialize();
  });

  test('PDFium 逐页读取中文字体层、保留空页并沿用书签目录', () async {
    final bytes = await File('test/fixtures/light_parse_sample.pdf')
        .readAsBytes();
    final progress = <(int, int)>[];
    final parsed = await PdfImport.read(
      'sample.PDF',
      bytes,
      onProgress: (loaded, total) => progress.add((loaded, total)),
    );

    expect(parsed.hash, hasLength(64));
    expect(parsed.pages.map((page) => page.pageNo), [1, 2, 3]);
    expect(parsed.pages[0].content, contains('第一章 导数与变化率'));
    expect(parsed.pages[0].content, contains('f(x)=x^2+1'));
    expect(parsed.pages[1].content, isEmpty);
    expect(parsed.pages[2].content, contains('P(A|B)'));
    expect(parsed.pages.every((page) => page.imageHash == null), isTrue);
    expect(progress, [(1, 3), (2, 3), (3, 3)]);
    final outline = jsonDecode(parsed.outlineJson) as List;
    expect(outline.map((item) => (item as Map)['title']), [
      '第一章 导数',
      '第二章 扫描页',
      '第三章 条件概率',
    ]);
    expect((outline.first as Map)['page'], 1);
  });

  test('取消的轻量解析不写材料，坏 PDF 给可读说明', () async {
    final bytes = await File('test/fixtures/light_parse_sample.pdf')
        .readAsBytes();
    final task = PdfImportTask()..cancel();
    await expectLater(
      PdfImport.read('sample.pdf', bytes, task: task),
      throwsA(isA<PdfImportCancelled>()),
    );
    await expectLater(
      PdfImport.read('broken.pdf', Uint8List.fromList(utf8.encode('not pdf'))),
      throwsFormatException,
    );
    await expectLater(
      PdfImport.read('readme.txt', bytes),
      throwsFormatException,
    );
    expect(isPdfFile('A.PDF'), isTrue);
    expect(isPdfFile('x.pdf.exe'), isFalse);
  });
}
