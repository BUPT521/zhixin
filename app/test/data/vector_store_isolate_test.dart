import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/vector/embedding_codec.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/data/vector/vector_store_isolate.dart';
import 'package:zhixin/domain/rules/embedding.dart';

const _spec = EmbeddingModelSpec(id: 'isolate-embed', dim: 4, provider: 'test');

const _locator = SemanticLocator(
  kind: 'message',
  sourceKey: 'message/msg-1',
  conversationId: 'conv-1',
  messageId: 'msg-1',
);

const _builtAt = '2026-11-16 10:00:00';

/// 写入一个来源；向量集合取按正文算出的哈希与固定向量。
Future<void> _replace(
  VectorStore store, {
  SemanticLocator locator = _locator,
  required List<String> chunks,
  required List<List<double>> vectors,
  String version = 'v1',
}) => store.replaceSource(
  locator: locator,
  sourceVersion: version,
  chunks: chunks,
  hashes: [for (final chunk in chunks) embeddingTextHash(chunk)],
  vectors: vectors,
  createdAt: _builtAt,
);

/// 没有设置库路径时返回跳过原因；zvec 实现打开索引需要本机 C 库。
String? _zvecSkipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.trim().isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的后台 isolate 用例';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}

/// 向量库整体在后台 isolate 里：界面侧只拿到句柄，打开、写入与查询都不经过
/// 界面线程；打不开时把可捕获的异常交回调用方。
///
/// zvec 的引擎按进程初始化一次，后台 isolate 退出时不调用 `ZvecBridge.shutdown`：
/// 两个 isolate 先后打开、关闭之后，同一个进程里再开第三个仍然可用。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final skip = _zvecSkipReason();
  if (skip != null) stdout.writeln(skip);

  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-vec-iso-');
  });

  tearDown(() async {
    try {
      if (directory.existsSync()) directory.deleteSync(recursive: true);
    } on FileSystemException {
      // 临时目录删不掉不影响测试结论。
    }
  });

  /// 索引根目录：`filesDir/vector_index/` 这一层，不是 collection 本身。
  String indexPath() => '${directory.path}/vector_index';

  test('界面线程直接退出后新界面能重开索引并读回内容', () async {
    final path = indexPath();
    await Isolate.run(() async {
      final store = await IsolateVectorStore.open(path: path, spec: _spec);
      await _replace(
        store,
        chunks: ['原文'],
        vectors: [
          [1, 0, 0, 0],
        ],
      );
      // 模拟引擎直接退出，没有机会主动 close。
    });
    final reopened = await IsolateVectorStore.open(path: path, spec: _spec);
    try {
      expect(await reopened.entryCount(), 1);
    } finally {
      await reopened.close();
    }
  }, skip: skip);

  test('在途查询不返回时关闭有时限，线程退出前不可复用目录', () async {
    final store = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    final resume = store.pauseWorkerForTest(const Duration(milliseconds: 100));
    try {
      final query = expectLater(
        store.search([1, 0, 0, 0], k: 1),
        throwsA(isA<VectorStoreClosedException>()),
      );
      await expectLater(
        store.close().timeout(
          const Duration(seconds: 2),
          onTimeout: () => throw StateError('关闭未返回'),
        ),
        throwsA(isA<TimeoutException>()),
      );
      await query;
      await expectLater(
        IsolateVectorStore.open(path: indexPath(), spec: _spec),
        throwsA(isA<TimeoutException>()),
      );
    } finally {
      resume();
    }
    for (var i = 0; i < 100; i++) {
      try {
        await IsolateVectorStore.waitForRelease(indexPath());
        break;
      } on TimeoutException {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    }
    final reopened = await IsolateVectorStore.open(
      path: indexPath(),
      spec: _spec,
    );
    await reopened.close();
  }, skip: skip);

  test('后台 isolate 打开、写入与查询索引', () async {
    final store = await IsolateVectorStore.open(
      path: indexPath(),
      spec: _spec,
      logDirectory: '${directory.path}/zvec_logs',
    );
    addTearDown(store.close);

    expect(store.spec.indexKey, contains('isolate-embed'));
    await _replace(
      store,
      chunks: const ['熵是系统混乱程度的度量。'],
      vectors: const [
        [1, 0, 0, 0],
      ],
    );

    expect(await store.entryCount(), 1);
    final sources = await store.indexedSources(['missing', _locator.sourceKey]);
    expect(sources.keys, [_locator.sourceKey]);
    expect(sources[_locator.sourceKey]!.sourceVersion, 'v1');
    expect(sources[_locator.sourceKey]!.chunks, 1);

    final matches = await store.search([0.99, 0.05, 0, 0], k: 3);
    expect(matches, hasLength(1));
    expect(matches.single.sourceKey, _locator.sourceKey);
    // 单一混合集合在写入向量时同时写入原文与全文索引，向量与关键词均可召回。
    expect(matches.single.locator?.sourceKey, 'message/msg-1');
    expect(matches.single.distance, lessThan(0.1));
    expect((await store.searchText('熵', k: 3)).hits, hasLength(1));

    await store.close();
    expect(Directory(indexPath()).existsSync(), isTrue);
  }, skip: skip);

  test('混合检索在后台 isolate 里按 RRF 融合全文与向量两路', () async {
    final store = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    addTearDown(store.close);
    const pageA = SemanticLocator(
      kind: 'material_page',
      sourceKey: 'material_page/page-a-1',
      materialId: 'mat-a',
      pageNo: 1,
    );
    const pageB = SemanticLocator(
      kind: 'material_page',
      sourceKey: 'material_page/page-b-1',
      materialId: 'mat-b',
      pageNo: 1,
    );
    // 全文一路 message 在 pageA 前，向量一路 pageA、pageB 在 message 前。
    await _replace(
      store,
      chunks: const ['矩阵 矩阵 矩阵 的秩'],
      vectors: const [
        [0, 1, 0, 0],
      ],
    );
    await _replace(
      store,
      locator: pageA,
      chunks: const ['矩阵 的线性变换'],
      vectors: const [
        [1, 0, 0, 0],
      ],
    );
    await _replace(
      store,
      locator: pageB,
      chunks: const ['天气与出行安排'],
      vectors: const [
        [0.8, 0.2, 0, 0],
      ],
    );

    // pageA 全文第 2 + 向量第 1 排第一；message 全文第 1 + 向量第 3 排第二；
    // pageB 只有向量第 2。
    final hits = await store.searchHybrid('矩阵', const [1, 0, 0, 0], k: 3);
    expect(hits.map((hit) => '${hit.sourceKey}#${hit.chunk}').toList(), [
      'material_page/page-a-1#0',
      'message/msg-1#0',
      'material_page/page-b-1#0',
    ]);
    expect(hits[0].score, closeTo(1 / 62 + 1 / 61, 1e-6));
    expect(hits[1].score, closeTo(1 / 61 + 1 / 63, 1e-6));
    expect(hits[2].score, closeTo(1 / 62, 1e-6));
    expect(hits.every((hit) => hit.content.isEmpty), isTrue);
    expect(hits.every((hit) => hit.distance == 0), isTrue);
    expect(hits[0].locator?.sourceKey, 'material_page/page-a-1');

    // 空向量只走全文一路；空文本只走向量一路。
    final textOnly = await store.searchHybrid('矩阵', const [], k: 3);
    expect(textOnly.map((hit) => hit.sourceKey).toList(), [
      'message/msg-1',
      'material_page/page-a-1',
    ]);
    expect(textOnly.first.score, closeTo(1 / 61, 1e-6));
    final vectorOnly = await store.searchHybrid('', const [1, 0, 0, 0], k: 3);
    expect(vectorOnly.map((hit) => hit.sourceKey).toList(), [
      'material_page/page-a-1',
      'material_page/page-b-1',
      'message/msg-1',
    ]);
    expect(vectorOnly.first.score, closeTo(1 / 61, 1e-6));

    // 预过滤同时作用于两路：message 仍在全文一路，pageB 仍在向量一路。
    final filtered = await store.searchHybrid(
      '矩阵',
      const [1, 0, 0, 0],
      k: 3,
      prefilter: SourceKeysVectorPrefilter([
        'message/msg-1',
        'material_page/page-b-1',
      ]),
    );
    expect(filtered.map((hit) => hit.sourceKey).toList(), [
      'message/msg-1',
      'material_page/page-b-1',
    ]);
    expect(filtered.first.score, closeTo(1 / 61 + 1 / 62, 1e-6));
    expect(filtered.last.score, closeTo(1 / 61, 1e-6));

    // 两路都为空时返回空列表。
    expect(await store.searchHybrid('', const [], k: 3), isEmpty);
  }, skip: skip);

  test('刷新统计随索引持久化，重启后仍在，清理后归零', () async {
    final first = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    await _replace(
      first,
      chunks: const ['片段一', '片段二'],
      vectors: const [
        [1, 0, 0, 0],
        [0, 1, 0, 0],
      ],
    );
    await first.finishRefresh(
      builtAt: _builtAt,
      sourceCount: 1,
      writtenEntries: 2,
    );
    expect(await first.entryCount(), 2);
    expect(await first.sourceCount(), 1);
    expect(await first.meta('built_at'), _builtAt);
    await first.setMeta('source_stamps', '{"message/msg-1":"stamp-1"}');
    await first.close();

    final reopened = await IsolateVectorStore.open(
      path: indexPath(),
      spec: _spec,
    );
    addTearDown(reopened.close);
    expect(await reopened.entryCount(), 2);
    expect(await reopened.sourceCount(), 1);
    expect(await reopened.meta('built_at'), _builtAt);
    expect(await reopened.meta('source_stamps'), '{"message/msg-1":"stamp-1"}');
    expect(
      (await reopened.indexedSources([
        _locator.sourceKey,
      ]))[_locator.sourceKey]!.chunks,
      2,
    );

    expect(await reopened.pruneSources(const {}), 2);
    await reopened.clear();
    expect(await reopened.entryCount(), 0);
    expect(await reopened.sourceCount(), 0);
    expect(await reopened.meta('built_at'), isNull);
    expect(await reopened.meta('source_stamps'), isNull);
  }, skip: skip);

  test('两个 isolate 先后打开、关闭之后，引擎仍可再用', () async {
    final first = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    await _replace(
      first,
      chunks: const ['熵增'],
      vectors: const [
        [1, 0, 0, 0],
      ],
    );
    await first.close();

    final second = await IsolateVectorStore.open(
      path: indexPath(),
      spec: _spec,
    );
    expect(await second.entryCount(), 1);
    expect(await second.search([1, 0, 0, 0], k: 3), hasLength(1));
    await second.close();

    // 前两个 isolate 都已退出；引擎没有被关掉，第三次打开仍然读到原来的内容。
    final third = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    addTearDown(third.close);
    expect(await third.entryCount(), 1);
    expect(
      (await third.indexedSources([
        _locator.sourceKey,
      ]))[_locator.sourceKey]!.sourceVersion,
      'v1',
    );
  }, skip: skip);

  test('窗口批量写入在后台线程执行，缩减的旧片段按主键删除', () async {
    final store = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    addTearDown(store.close);
    await _replace(
      store,
      chunks: const ['甲-0', '甲-1', '甲-2'],
      vectors: const [
        [1, 0, 0, 0],
        [0, 1, 0, 0],
        [0, 0, 1, 0],
      ],
    );
    expect(await store.entryCount(), 3);

    final deleted = await store.writeSources([
      VectorSourceWrite(
        locator: _locator,
        sourceVersion: 'v2',
        previousChunks: 3,
        createdAt: _builtAt,
        chunks: const ['甲-新'],
        hashes: [embeddingTextHash('甲-新')],
        vectors: [
          normalizeVectorF32(const [1, 0, 0, 0]),
        ],
      ),
    ]);

    expect(deleted, 2);
    expect(await store.entryCount(), 1);
    final sources = await store.indexedSources([_locator.sourceKey]);
    expect(sources[_locator.sourceKey]!.sourceVersion, 'v2');
    expect(sources[_locator.sourceKey]!.chunks, 1);
    expect(await store.search(const [1, 0, 0, 0], k: 3), hasLength(1));
  }, skip: skip);

  test('文本集合在后台 isolate 里写入与关键词检索', () async {
    final store = await IsolateVectorStore.open(
      path: '${directory.path}/text',
      spec: textOnlyModelSpec,
    );
    addTearDown(store.close);
    await store.replaceSource(
      locator: _locator,
      sourceVersion: 'v1',
      chunks: const ['熵是系统混乱程度的度量。', '时间箭头与熵增有关。'],
      createdAt: _builtAt,
    );
    expect(await store.entryCount(), 2);
    expect(await store.search([1, 0, 0, 0], k: 3), isEmpty);

    final found = await store.searchText('熵', k: 3);
    expect(found.entries, 2);
    expect(found.hits, hasLength(2));
    expect(found.hits.every((hit) => hit.content.contains('熵')), isTrue);
    expect(found.hits.every((hit) => hit.score > 0), isTrue);

    // 两个参数都为空表示删除这个来源，按 source_key 删除两套集合的片段。
    await store.replaceSource(
      locator: _locator,
      sourceVersion: 'v2',
      createdAt: _builtAt,
    );
    expect(await store.entryCount(), 0);
    expect((await store.searchText('熵', k: 3)).hits, isEmpty);
  }, skip: skip);

  test('索引路径被文件占住时把异常交回调用方', () async {
    final occupied = File(indexPath())..createSync(recursive: true);
    occupied.writeAsStringSync('不是目录');

    await expectLater(
      IsolateVectorStore.open(path: indexPath(), spec: _spec),
      throwsA(isA<VectorStoreFailure>()),
    );
    expect(occupied.existsSync(), isTrue);
  }, skip: skip);

  test('关闭等待后台线程退出，随后可立即删除并重建同一路径', () async {
    final store = await IsolateVectorStore.open(path: indexPath(), spec: _spec);
    await _replace(
      store,
      chunks: const ['熵是系统混乱程度的度量。'],
      vectors: const [
        [1, 0, 0, 0],
      ],
    );
    expect(await store.entryCount(), 1);

    await store.close();
    await store.close();
    expect(Directory(indexPath()).existsSync(), isTrue);

    directory.deleteSync(recursive: true);
    final reopened = await IsolateVectorStore.open(
      path: indexPath(),
      spec: _spec,
    );
    addTearDown(reopened.close);
    expect(await reopened.entryCount(), 0);
  }, skip: skip);
}
