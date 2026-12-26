import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/application/text_import.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../support/service_runtime.dart';
import '../support/test_db.dart';

MaterialService _service(TestRig rig, {AssetStore? store, int epoch = 0}) =>
    MaterialService(
      materials: MaterialRepository(rig.db, assets: store ?? rig.assets),
      transactions: rig.transactions,
      runtime: testRuntime(
        filesDir: () => rig.filesDir,
        dataEpoch: () => epoch,
      ),
    );

Future<TextImport> _read(String name, String text) =>
    TextImport.read(name, Stream.value(utf8.encode(text)));

class _UnavailableStore extends AssetStore {
  @override
  Future<bool> putBytes(
    RawExecutor executor,
    String hash,
    Uint8List bytes, {
    String mimeType = 'application/octet-stream',
  }) async => throw const FileSystemException('写入失败');
}

void main() {
  test('查找能回到连续标题、长标题末尾、短标签和正文所在页，更正只更新阅读正文', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    final document = await _read(
      '期末讲义.MD',
      '# 集合与关系\r\n## 第一节\r\n等价关系的定义\r\n'
          '# ${'离散数学' * 18}尾部命题\r\n这里有证明。\r\n'
          '## 第二节\r\n递推公式。\r\n# 只列出标题的附录',
    );
    final id = await service.importTextFile(
      document: document,
      title: '教材',
      expectedEpoch: 0,
    );
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(rig.db)),
    );
    Future<int?> findPage(String query) async {
      final page = await search.searchGroupPage(
        query,
        kind: RecordSearchKind.material,
        scope: EvidenceScope.userMaterial(id),
      );
      return page.items.firstOrNull?.hits.single.location.pageNo;
    }

    expect(await findPage('集合与关系'), 1);
    expect(await findPage('第一节'), 1);
    expect(await findPage('等价关系的定义'), 1);
    expect(await findPage('尾部命题'), 2);
    expect(await findPage('第二节'), 3);
    expect(await findPage('递推公式'), 3);
    expect(await findPage('只列出标题的附录'), 4);
    final page = (await service.page(id, 3))!;
    await service.correctPage(page: page, corrected: '校对后的定义。');
    expect(await findPage('递推公式'), isNull);
    expect(await findPage('校对后的定义'), 3);
    expect(await findPage('第二节'), 3);
    await service.correctPage(
      page: (await service.page(id, 4))!,
      corrected: '# 更新后的附录标题',
    );
    expect(await findPage('只列出标题的附录'), isNull);
    expect(await findPage('更新后的附录标题'), 4);
    expect(
      await service.materials.sourceFileBytes(id),
      orderedEquals(document.bytes),
    );
    expect((await service.byId(id))!.sourceFileHash, document.hash);
  });

  test('跨页的连续标题只命中原句所在片段', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final document = await _read(
      '目录.markdown',
      '${'## 普通小节\n' * 1200}## 末页独有的标题',
    );
    expect(document.pages.length, greaterThan(1));
    final id = await _service(rig)
        .importTextFile(document: document, title: '讲义目录', expectedEpoch: 0);
    final search = SearchService(
      evidence: EvidenceService(repository: EvidenceRepository(rig.db)),
    );
    final result = await search.searchGroupPage(
      '末页独有的标题',
      kind: RecordSearchKind.material,
      scope: EvidenceScope.userMaterial(id),
    );
    final hits = result.items.expand((entry) => entry.hits);
    expect(hits.map((hit) => hit.location.pageNo), [
      document.pages.last.pageNo,
    ]);
    expect(hits.single.text, contains('## 末页独有的标题'));
  });

  test('同名不同字节各存原件，相同字节共用附件，手工文字和旧记录没有原件', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final service = _service(rig);
    const name = '课堂笔记.txt';
    final first = await _read(name, '\uFEFF第一段\r\n第二段\r\n');
    final second = await _read(name, '第一段\n第二段');
    expect(first.plainText, second.plainText);
    expect(first.hash, isNot(second.hash));
    Future<String> save(TextImport doc) =>
        service.importTextFile(document: doc, title: '课堂笔记', expectedEpoch: 0);
    final a = await save(first);
    final b = await save(second);
    final copied = await save(first);
    final legacy = await service.importMaterial(
      title: '以前的记录',
      pages: first.pages,
      sourceRef: name,
    );
    final shared = await service.importMaterial(
      title: '分享文字',
      pages: first.pages,
      sourceRef: '系统分享',
    );
    expect(await rig.assets.objectHashes(rig.db), {first.hash, second.hash});
    expect(
      await service.materials.sourceFileBytes(a),
      orderedEquals(first.bytes),
    );
    expect(
      await service.materials.sourceFileBytes(b),
      orderedEquals(second.bytes),
    );
    expect(
      await service.materials.sourceFileBytes(copied),
      orderedEquals(first.bytes),
    );
    for (final id in [legacy, shared]) {
      expect((await service.byId(id))!.sourceFileHash, isNull);
      expect(await service.materials.sourceFileBytes(id), isNull);
    }
    await service.materials.delete(a);
    expect(await service.materials.sourceFileBytes(a), isNull);
    expect(
      await service.materials.sourceFileBytes(copied),
      orderedEquals(first.bytes),
    );
    await service.materials.restore(a);
    expect(
      await service.materials.sourceFileBytes(a),
      orderedEquals(first.bytes),
    );
  });

  test('换库、附件写入失败和错误标签不产生可见记录或待同步引用，重试不影响已有原件', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final document = await _read('课程.txt', '已经选好的正文。');
    final service = _service(rig);
    final sync = SyncRepository(rig.db);
    Future<String> save(MaterialService target, {String? goalId}) =>
        target.importTextFile(
          document: document,
          title: '课程',
          expectedEpoch: 0,
          goalId: goalId,
        );
    await expectLater(
      save(_service(rig, epoch: 1)),
      throwsA(isA<UserFailure>()),
    );
    await expectLater(
      save(_service(rig, store: _UnavailableStore())),
      throwsA(isA<FileSystemException>()),
    );
    expect(await rig.assets.objectHashes(rig.db), isEmpty);
    await expectLater(
      save(service, goalId: 'removed'),
      throwsA(isA<ArgumentError>()),
    );
    expect(await service.list(), isEmpty);
    expect(await sync.pushPlan(), isEmpty);
    expect(await AssetStore.currentHashes(rig.db), isEmpty);
    final id = await save(service);
    await expectLater(
      save(service, goalId: 'removed'),
      throwsA(isA<ArgumentError>()),
    );
    expect(await service.list(), hasLength(1));
    expect(
      await service.materials.sourceFileBytes(id),
      orderedEquals(document.bytes),
    );
  });

  test('同步只把原件哈希加入附件计划，另一端先收到页面，再按原哈希补齐字节', () async {
    final source = await openTestRig();
    final target = await openTestRig();
    addTearDown(source.close);
    addTearDown(target.close);
    final document = await _read('极限.md', '\uFEFF# 定义\r\n  极限存在。\r\n');
    final id = await _service(source)
        .importTextFile(document: document, title: '极限', expectedEpoch: 0);
    final local = SyncRepository(source.db);
    final plan = await local.pushPlan();
    final ref = plan.singleWhere((r) => r.tableName == 'material');
    expect(ref.payload!['source_file_hash'], document.hash);
    final rows = await local.readPlanned(plan);
    final payload = rows.singleWhere((r) => r.tableName == 'material').payload!;
    expect(payload['source_file_name'], document.fileName);
    expect(payload['source_file_hash'], document.hash);
    expect(payload.values.whereType<List<int>>(), isEmpty);
    final remote = SyncRepository(target.db);
    await remote.applyPage(
      ServerSyncPullResult(
        head: rows.length,
        generation: 1,
        hasMore: false,
        resetRequired: false,
        rows: [
          for (final (index, row) in rows.indexed)
            SyncRowData(
              tableName: row.tableName,
              rowId: row.rowId,
              updatedAt: row.updatedAt,
              serverSeq: index + 1,
              payload: row.payload,
            ),
        ],
      ),
      after: 0,
      generation: 1,
      checkIdentity: () {},
    );
    expect(await remote.pendingAssets(), {document.hash});
    final other = _service(target);
    expect((await other.page(id, 1))!.content, '极限存在。');
    expect(await other.materials.sourceFileBytes(id), isNull);
    final bytes = (await _service(source).materials.sourceFileBytes(id))!;
    await target.assets.putBytes(target.db, document.hash, bytes);
    await remote.finishAsset(document.hash, () {});
    expect(await remote.pendingAssets(), isEmpty);
    expect(
      await other.materials.sourceFileBytes(id),
      orderedEquals(document.bytes),
    );
  });

  test('备份恢复后可以凭原文件名与哈希取回 BOM、换行、空白及无效编码的原字节', () async {
    final dir = await Directory.systemTemp.createTemp('zhixin_text_package_');
    final src = await Directory(p.join(dir.path, 'source')).create();
    final dst = await Directory(p.join(dir.path, 'target')).create();
    String dbPath(Directory folder) => p.join(folder.path, zhixinDbFileName);
    final source = await openZhixinDatabase(path: dbPath(src));
    var target = await openZhixinDatabase(path: dbPath(dst));
    addTearDown(() async {
      await source.close();
      await target.close();
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    final service = MaterialService(
      materials: MaterialRepository(
        source,
        assets: AssetStore(filesDir: src.path),
      ),
      transactions: WriteTransactions(source),
      runtime: testRuntime(filesDir: () => src.path),
    );
    final originals = {
      '讲义.txt': Uint8List.fromList([
        0xef,
        0xbb,
        0xbf,
        0xff,
        ...utf8.encode('  正文 \r\n'),
      ]),
      '讲义.markdown': utf8.encode('# 章节\r\n## 小节\r\n\t内容\r\n'),
    };
    final ids = <String, String>{};
    for (final file in originals.entries) {
      final doc = await TextImport.read(file.key, Stream.value(file.value));
      ids[file.key] = await service.importTextFile(
        document: doc,
        title: '讲义',
        expectedEpoch: 0,
      );
    }
    // 保存失败时可能有未引用的临时附件。导出只按数据库里的有效引用选取原件。
    final ignored = await _read('未保存的原件.txt', '这段文字不应出现在备份中。');
    await expectLater(
      service.importTextFile(
        document: ignored,
        title: '未保存的原件',
        expectedEpoch: 0,
        goalId: 'deleted',
      ),
      throwsA(isA<ArgumentError>()),
    );
    DataPackageService packages(Directory folder) => DataPackageService(
      filesDir: folder.path,
      dbPath: dbPath(folder),
      appVersion: 'test',
      schemaVersion: zhixinSchemaVersion,
    );
    await source.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
    final package = await packages(src).exportPackage();
    final destination = packages(dst);
    final inspected = await destination.inspectPackage(package);
    expect(inspected.assets, hasLength(originals.length));
    expect(
      inspected.assets.keys.any((name) => name.contains(ignored.hash)),
      isFalse,
    );
    expect(inspected.assets.keys.any(p.isAbsolute), isFalse);
    target = await destination.restorePackage(
      inspected,
      currentDb: target,
      openDb: () => openZhixinDatabase(path: dbPath(dst)),
    );
    final restored = MaterialRepository(
      target,
      assets: AssetStore(filesDir: dst.path),
    );
    for (final file in originals.entries) {
      final id = ids[file.key]!;
      final material = (await restored.byId(id))!;
      expect(material.sourceFileName, file.key);
      expect(material.sourceFileHash, AssetStore.hashBytes(file.value));
      expect((await restored.page(id, 1))!.content, isNot(contains(src.path)));
      expect(await restored.sourceFileBytes(id), orderedEquals(file.value));
    }
  });
}
