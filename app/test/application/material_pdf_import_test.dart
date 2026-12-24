import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/pdf_import.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/material.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await pdfrxInitialize();
  });

  test('取消的 PDF 不读取输入流，末页取消不写入材料且可重新导入', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = MaterialService(
      materials: MaterialRepository(rig.db),
      transactions: rig.transactions,
      runtime: testRuntime(),
    );
    final file = File('test/fixtures/light_parse_sample.pdf');
    var opened = false;
    Stream<List<int>> source() async* {
      opened = true;
      yield* file.openRead();
    }

    await expectLater(
      service.importPdf(
        fileName: 'sample.pdf',
        stream: source(),
        task: PdfImportTask()..cancel(),
      ),
      throwsA(isA<PdfImportCancelled>()),
    );
    expect(opened, isFalse);

    final task = PdfImportTask();
    await expectLater(
      service.importPdf(
        fileName: 'sample.pdf',
        stream: source(),
        task: task,
        onProgress: (loaded, total) {
          if (loaded == total) task.cancel();
        },
      ),
      throwsA(isA<PdfImportCancelled>()),
    );
    expect(opened, isTrue);
    expect(task.isCancelled, isTrue);
    expect(await service.list(), isEmpty);
    final retry = await service.importPdf(
      fileName: 'sample.pdf',
      stream: source(),
    );
    expect(retry.pageCount, 3);
    expect(await service.list(), hasLength(1));
  });

  test('未登录导入 PDF 在本机按页落库，扫描页保留空正文与原文件', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final repository = MaterialRepository(rig.db);
    final service = MaterialService(
      materials: repository,
      transactions: rig.transactions,
      runtime: testRuntime(),
    );
    final bytes = await File('test/fixtures/light_parse_sample.pdf')
        .readAsBytes();

    final imported = await service.importPdf(
      fileName: '概率讲义.PDF',
      stream: File('test/fixtures/light_parse_sample.pdf').openRead(),
      expectedEpoch: service.dataEpoch,
    );

    expect(imported.pageCount, 3);
    final material = await service.byId(imported.materialId);
    expect(material!.sourceKind, MaterialSourceKind.pdf);
    expect(material.title, '概率讲义');
    expect(material.totalPages, 3);
    expect(material.pageCount, 3);
    expect(material.sourceFileHash, AssetStore.hashBytes(bytes));
    expect(material.outlineJson, isNotEmpty);
    final outline = jsonDecode(material.outlineJson!) as List;
    expect(outline, hasLength(3));
    final pages = await service.pages(imported.materialId);
    expect(pages.map((page) => page.pageNo), [1, 2, 3]);
    expect(pages[0].content, contains('第一章 导数与变化率'));
    expect(pages[1].content, isEmpty);
    expect(pages[2].content, contains('P(A|B)'));
    expect(await repository.sourceFileBytes(imported.materialId), bytes);
  });
}
