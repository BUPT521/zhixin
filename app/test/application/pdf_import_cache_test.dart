import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/pdf_import.dart';
import 'package:zhixin/application/pdf_parse_cache.dart';
import 'package:zhixin/domain/models/server_models.dart';

ServerPdfParseResult _receipt(String content) => ServerPdfParseResult(
  pages: [ServerPdfParsePage(pageNo: 1, label: '第一节', content: content)],
  costPoints: 3,
);

void main() {
  test('重叠回执优先返回最窄区间，缓存同时限制总字节数', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_pdf_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PdfParseCache(filesDir: () => dir.path);
    await cache.write('user', 'hash', 1, 64, _receipt('A'));
    await cache.write('user', 'hash', 2, 4, _receipt('B'));
    expect((await cache.readBatchCovering('user', 'hash', 3))!.pageFrom, 2);
    final size = utf8.encode(jsonEncode(_receipt('A').toJson())).length;
    final bounded = PdfParseCache(filesDir: () => dir.path, maxBytes: size);
    await bounded.write('user', 'hash', 7, 8, _receipt('C'));
    await bounded.write('user', 'hash', 9, 10, _receipt('D' * size));
    final files = await dir
        .list(recursive: true)
        .where((f) => f is File)
        .toList();
    expect(files, hasLength(1));
    expect(await bounded.read('user', 'hash', 9, 10), isNull);
  });

  test('取消的 PDF 导入带一句可以直接显示的取消说明', () {
    expect(const PdfImportCancelled().toString(), '已取消 PDF 导入');
  });

  test('同一账号同一页范围的回执写入后能读回，换账号、换文件或换页范围都读不到', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_pdf_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PdfParseCache(filesDir: () => dir.path);

    await cache.write('user-1', 'hash-a', 2, 4, _receipt('精细正文'));

    final read = await cache.read('user-1', 'hash-a', 2, 4);
    expect(read!.pages.single.content, '精细正文');
    expect(read.pages.single.label, '第一节');
    expect(read.costPoints, 3);
    expect(await cache.read('user-2', 'hash-a', 2, 4), isNull);
    expect(await cache.read('user-1', 'hash-b', 2, 4), isNull);
    expect(await cache.read('user-1', 'hash-a', 2, 5), isNull);
    expect(await cache.read('user-1', 'hash-a', 1, 4), isNull);

    await cache.remove('user-1', 'hash-a', 2, 4);
    expect(await cache.read('user-1', 'hash-a', 2, 4), isNull);
    // 回执已经删掉时再删一次不抛错，导入收尾不会因此失败。
    await cache.remove('user-1', 'hash-a', 2, 4);
  });

  test('回执文件内容坏掉时按没有缓存处理，下次重新解析', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_pdf_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PdfParseCache(filesDir: () => dir.path);
    final directory = Directory(p.join(dir.path, 'pdf_parse_cache'));
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, 'user-1_hash-a_2-4.json'));

    await file.writeAsString('{"pages": [');
    expect(await cache.read('user-1', 'hash-a', 2, 4), isNull);

    await file.writeAsString('[1, 2, 3]');
    expect(await cache.read('user-1', 'hash-a', 2, 4), isNull);

    await file.writeAsString(jsonEncode(_receipt('修复后的回执').toJson()));
    expect((await cache.read('user-1', 'hash-a', 2, 4))!.costPoints, 3);
  });

  test('一批 64 页只写一份整批回执，读取命中后整批删除且不残留文件', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_pdf_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PdfParseCache(filesDir: () => dir.path);
    final batch = ServerPdfParseResult(
      pages: [
        for (var pageNo = 1; pageNo <= 64; pageNo++)
          ServerPdfParsePage(pageNo: pageNo, content: '第 $pageNo 页'),
      ],
      costPoints: 0,
    );

    await cache.write('user', 'hash', 1, 64, batch);

    final directory = Directory(p.join(dir.path, 'pdf_parse_cache'));
    final files = await directory
        .list()
        .where((entry) => entry is File && entry.path.endsWith('.json'))
        .toList();
    expect(files, hasLength(1));
    final hit = await cache.readBatchCovering('user', 'hash', 42);
    expect(hit, isNotNull);
    expect(hit!.pageFrom, 1);
    expect(hit.pageTo, 64);
    expect(
      hit.result.pages.firstWhere((item) => item.pageNo == 42).content,
      '第 42 页',
    );
    expect(await cache.readBatchCovering('user', 'hash', 65), isNull);
    expect(await cache.readBatchCovering('other', 'hash', 42), isNull);

    await cache.remove('user', 'hash', 1, 64);
    expect(await cache.readBatchCovering('user', 'hash', 42), isNull);
  });

  test('损坏的整批回执会被跳过，不影响其他有效回执读取', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_pdf_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PdfParseCache(filesDir: () => dir.path);
    final directory = Directory(p.join(dir.path, 'pdf_parse_cache'));
    await directory.create(recursive: true);
    await File(p.join(directory.path, 'user_hash_1-10.json'))
        .writeAsString('{broken');
    await cache.write('user', 'hash', 11, 12, _receipt('有效'));

    expect(await cache.readBatchCovering('user', 'hash', 5), isNull);
    final valid = await cache.readBatchCovering('user', 'hash', 11);
    expect(valid?.pageFrom, 11);
    expect(valid?.pageTo, 12);
  });

  test('回执超过保留份数时删掉最久没写的，最近几份仍然命中', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_pdf_cache_');
    addTearDown(() => dir.delete(recursive: true));
    final cache = PdfParseCache(filesDir: () => dir.path, maxEntries: 2);
    await cache.write('user', 'hash', 1, 1, _receipt('第 1 页'));
    await cache.write('user', 'hash', 2, 2, _receipt('第 2 页'));

    // 淘汰顺序按修改时间排，这里把两份回执的时间拉开，不依赖文件系统的写入时钟。
    final directory = Directory(p.join(dir.path, 'pdf_parse_cache'));
    final oldest = File(p.join(directory.path, 'user_hash_1-1.json'));
    final newer = File(p.join(directory.path, 'user_hash_2-2.json'));
    await oldest.setLastModified(DateTime.utc(2026, 1, 1));
    await newer.setLastModified(DateTime.utc(2026, 6, 1));

    await cache.write('user', 'hash', 3, 3, _receipt('第 3 页'));

    expect(await oldest.exists(), isFalse);
    expect(await newer.exists(), isTrue);
    expect(await cache.read('user', 'hash', 2, 2), isNotNull);
    expect(await cache.read('user', 'hash', 3, 3), isNotNull);

    final receipts = await directory
        .list()
        .where((entry) => entry is File && entry.path.endsWith('.json'))
        .toList();
    expect(receipts, hasLength(2));
  });
}
