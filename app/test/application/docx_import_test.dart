import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart';
import 'package:zhixin/application/docx_import.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/search.dart';

import '../support/docx_fixture.dart';
import '../support/service_runtime.dart';

void main() {
  test('读取自定义正文路径、继承的标题、中文和表格内文字', () async {
    final bytes = docxFixture();
    final document = await DocxImport.read('讲义.DOCX', Stream.value(bytes));
    expect(document.sections.map((section) => section.label), ['条件概率', '独立事件']);
    expect(document.sections.first.content, contains('定义是 P(A|B)=P(AB)/P(B)'));
    expect(document.sections.last.content, contains('用乘法公式检验独立性。'));
    expect(document.bytes, bytes);
  });

  test('保留表格行序、空单元格和嵌套内容，单元格标题不切断表格', () async {
    final bytes = docxFixture(
      body: '''
      <w:p><w:r><w:t>表前说明</w:t></w:r></w:p>
      <w:tbl>
        <w:tr>
          <w:tc><w:p><w:pPr><w:pStyle w:val="Heading1"/></w:pPr><w:r><w:t>变量</w:t></w:r></w:p></w:tc>
          <w:tc><w:p><w:r><w:t>取值</w:t></w:r></w:p></w:tc>
          <w:tc><w:p><w:r><w:t>备注</w:t></w:r></w:p></w:tc>
        </w:tr>
        <w:tr>
          <w:tc><w:p><w:r><w:t>X</w:t></w:r></w:p></w:tc>
          <w:tc><w:p/></w:tc>
          <w:tc>
            <w:p><w:r><w:t>见子表</w:t></w:r></w:p>
            <w:tbl><w:tr><w:tc><w:p><w:r><w:t>离散</w:t></w:r></w:p></w:tc></w:tr></w:tbl>
            <w:p/>
          </w:tc>
        </w:tr>
      </w:tbl>
      <w:p><w:r><w:t>表后说明</w:t></w:r></w:p>
    ''',
    );
    final document = await DocxImport.read('表格.docx', Stream.value(bytes));
    expect(document.sections.single.label, isNull);
    expect(
      document.sections.single.content,
      '表前说明\n\n│ 变量 │ 取值 │ 备注 │\n'
      '│ X │  │ 见子表 / 〔│ 离散 │〕 │\n\n表后说明',
    );
  });

  test('转写行内与独立公式，保留运算分组并标注不支持的结构', () async {
    final bytes = docxFixture(
      body: '''
      <w:p>
        <w:r><w:t>计算 </w:t></w:r>
        <m:oMath>
          <m:f>
            <m:num><m:sSup><m:e><m:r><w:t>x</w:t></m:r></m:e><m:sup><m:r><m:t>2</m:t></m:r></m:sup></m:sSup></m:num>
            <m:den><m:rad><m:radPr><m:degHide/></m:radPr><m:deg/><m:e><m:r><m:t>y+1</m:t></m:r></m:e></m:rad></m:den>
          </m:f>
        </m:oMath>
        <w:del w:id="1"><m:oMath><m:r><m:t>已删除</m:t></m:r></m:oMath></w:del>
        <w:r><w:t>。</w:t></w:r>
      </w:p>
      <m:oMathPara>
        <m:oMath>
          <m:d>
            <m:dPr><m:begChr m:val="["/><m:endChr m:val="]"/><m:sepChr m:val=","/></m:dPr>
            <m:e><m:r><m:t>a</m:t></m:r></m:e><m:e><m:r><m:t>b</m:t></m:r></m:e>
          </m:d>
        </m:oMath>
        <m:oMath>
          <m:m>
            <m:mr><m:e><m:r><m:t>1</m:t></m:r></m:e><m:e><m:r><m:t>2</m:t></m:r></m:e></m:mr>
            <m:mr><m:e><m:r><m:t>3</m:t></m:r></m:e><m:e><m:r><m:t>4</m:t></m:r></m:e></m:mr>
          </m:m>
        </m:oMath>
      </m:oMathPara>
      <w:p><w:r><w:t>下式</w:t></w:r><m:oMath><m:acc><m:e><m:r><m:t>x</m:t></m:r></m:e></m:acc></m:oMath></w:p>
    ''',
    );
    final document = await DocxImport.read('公式.docx', Stream.value(bytes));
    expect(
      document.sections.single.content,
      '计算 ((x)^(2))/(√(y+1))。\n\n[a,b]\n[[1, 2], [3, 4]]\n\n下式［公式见原文件］',
    );
  });

  test('长正文按片段长度切分且保留跨边界的补充平面字符', () async {
    final text = '字' * 1799 + '𝑥' * 900;
    final bytes = docxFixture(body: '<w:p><w:r><w:t>$text</w:t></w:r></w:p>');
    final document = await DocxImport.read('长正文.docx', Stream.value(bytes));
    final fragments = document.sections.map((section) => section.content);
    expect(fragments.map((fragment) => fragment.length), [1799, 1800]);
    expect(fragments.join(), text);
  });

  test('旧 Word 格式、坏包、空正文和超限文件都无法进入预览', () async {
    await expectLater(
      DocxImport.read('讲义.doc', Stream.value(docxFixture())),
      throwsFormatException,
    );
    await expectLater(
      DocxImport.read('讲义.docx', Stream.value(Uint8List(4))),
      throwsFormatException,
    );
    await expectLater(
      DocxImport.read('讲义.docx', Stream.value(docxFixture(body: '<w:p/>'))),
      throwsFormatException,
    );
    await expectLater(
      DocxImport.read('讲义.docx', Stream.value(Uint8List(maxDocxBytes + 1))),
      throwsFormatException,
    );
  });

  test('导入后可按片段检索，更正可撤销，恢复数据包后保留原文件', () async {
    final sourceDir = await Directory.systemTemp.createTemp('zhixin_docx_src_');
    final targetDir = await Directory.systemTemp.createTemp('zhixin_docx_dst_');
    final sourceDbPath = p.join(sourceDir.path, zhixinDbFileName);
    final targetDbPath = p.join(targetDir.path, zhixinDbFileName);
    var sourceDb = await openZhixinDatabase(path: sourceDbPath);
    var targetDb = await openZhixinDatabase(path: targetDbPath);
    addTearDown(() async {
      await sourceDb.close();
      await targetDb.close();
      if (await sourceDir.exists()) await sourceDir.delete(recursive: true);
      if (await targetDir.exists()) await targetDir.delete(recursive: true);
    });
    var epoch = 0;
    final assets = AssetStore(filesDir: sourceDir.path);
    final repository = MaterialRepository(sourceDb, assets: assets);
    final receipts = ActionReceiptRepository(sourceDb);
    final transactions = WriteTransactions(sourceDb);
    final service = MaterialService(
      materials: repository,
      transactions: transactions,
      runtime: testRuntime(
        filesDir: () => sourceDir.path,
        dataEpoch: () => epoch,
      ),
      receipts: receipts,
      assets: assets,
    );
    final bytes = docxFixture();
    final document = await DocxImport.read('概率讲义.docx', Stream.value(bytes));
    epoch++;
    await expectLater(
      service.importDocx(document: document, title: '已过期', expectedEpoch: 0),
      throwsA(isA<UserFailure>()),
    );
    expect(await AssetStore.currentHashes(sourceDb), isEmpty);
    await expectLater(
      service.importDocx(
        document: document,
        title: '目标已删除',
        goalId: 'goal-1',
        expectedEpoch: epoch,
      ),
      throwsA(isA<SqliteException>()),
    );
    expect(await AssetStore.currentHashes(sourceDb), isEmpty);

    final id = await service.importDocx(
      document: document,
      title: '概率讲义',
      expectedEpoch: epoch,
    );
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(sourceDb)),
    );
    final hits = await _searchAll(
      search,
      '用乘法公式检验独立性',
      scope: EvidenceScope.userMaterial(id),
    );
    expect(hits.items.single.hits.first.title, '《概率讲义》第 2 页');
    expect(hits.items.single.hits.first.location.pageNo, 2);
    final formulaHits = await _searchAll(
      search,
      '独立性判据',
      scope: EvidenceScope.userMaterial(id),
    );
    expect(formulaHits.items.single.hits.first.location.pageNo, 2);
    final second = (await service.page(id, 2))!;
    expect(second.content, contains('独立性判据 P(AB)=P(A)P(B)'));
    final correction = await service.correctPage(
      page: second,
      corrected: '已校对的正文',
    );
    expect((await service.page(id, 2))!.content, '已校对的正文');
    await UndoService(
      receipts: receipts,
      transactions: transactions,
    ).undoReceipt(correction.receiptId!);
    expect((await service.page(id, 2))!.content, second.content);

    final sourcePackages = DataPackageService(
      filesDir: sourceDir.path,
      dbPath: sourceDbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    await sourceDb.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final zipBytes = await sourcePackages.exportPackage();
    final targetPackages = DataPackageService(
      filesDir: targetDir.path,
      dbPath: targetDbPath,
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    final inspection = await targetPackages.inspectPackage(zipBytes);
    targetDb = await targetPackages.restorePackage(
      inspection,
      currentDb: targetDb,
      openDb: () => openZhixinDatabase(path: targetDbPath),
    );
    final restored = MaterialRepository(
      targetDb,
      assets: AssetStore(filesDir: targetDir.path),
    );
    expect((await restored.byId(id))!.sourceFileName, '概率讲义.docx');
    expect((await restored.page(id, 2))!.content, second.content);
    expect(await restored.sourceFileBytes(id), bytes);
  });
}

/// 用例要全部命中时把页大小放大，行为与原先不分页的 search 一致。
Future<PagedResult<SearchEntry>> _searchAll(
  SearchService service,
  String query, {
  EvidenceScope scope = const EvidenceScope.userAll(),
}) => service.searchPage(query, scope: scope, pageSize: 1000);
