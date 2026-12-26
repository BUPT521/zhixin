import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/application/search_service.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/data/vector/vector_store_isolate.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/fixed_embedding_client.dart';
import '../support/test_db.dart';

/// 服务层接真实 zvec 的集成用例。
///
/// 其余服务层用例都用 `MemoryVectorIndex` 替身：替身的行为由本仓库定义，改坏了
/// 引擎层的调用顺序、字段名或过滤表达式也发现不了。这里让 `SearchIndexService`
/// 直接开两份真实的 collection（文本与向量），核对补建、关键词一路、语义一路
/// 与重开之后的持久化。
///
/// 需要本机 C 库：设置 `ZVEC_LIBRARY_PATH` 指向 `zvec_c_api.dll`（Linux 为
/// `libzvec_c_api.so`）；没有设置时整组跳过，原因写进跳过信息。
const _spec = EmbeddingModelSpec(
  id: 'integration-embed',
  dim: 4,
  provider: 'test',
);

const _pageEntropy = '熵是系统混乱程度的度量。';
const _pageDerivative = 'f(x)=x² 的导数是 2x。';
const _messageEntropy = '熵增与时间箭头有关系吗';
const _querySynonym = '系统混乱程度怎么衡量';

/// 固定向量：页面与消息各自一维，同义改写与熵那一页接近。
const _vectors = {
  _pageEntropy: [1.0, 0.0, 0.0, 0.0],
  _pageDerivative: [0.0, 1.0, 0.0, 0.0],
  _messageEntropy: [0.0, 0.0, 1.0, 0.0],
  _querySynonym: [0.98, 0.1, 0.0, 0.0],
};

String? _skipReason() {
  final path = Platform.environment['ZVEC_LIBRARY_PATH'];
  if (path == null || path.trim().isEmpty) {
    return '没有设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的服务层集成用例；'
        '本机用 tool/fetch_zvec.dart 下载后指向它打印的 zvec_c_api.dll 路径';
  }
  if (!File(path).existsSync()) {
    return 'ZVEC_LIBRARY_PATH 指向的文件不存在：$path';
  }
  return null;
}

Future<({String entropyPage, String derivativePage})> _seed(
  RawDatabase db,
) async {
  final tasks = TaskRepository(db);
  final materials = MaterialRepository(db);
  final conversations = ConversationRepository(db);
  final goal = await tasks.createGoal(title: '概率论期末');
  final material = await materials.create(title: '概率论讲义', goalId: goal);
  await materials.addPage(
    materialId: material,
    pageNo: 1,
    content: _pageEntropy,
  );
  await materials.addPage(
    materialId: material,
    pageNo: 2,
    content: _pageDerivative,
  );
  final discussion = await conversations.create(title: '熵与时间');
  await conversations.setGoal(discussion, goal);
  await conversations.setMaterial(discussion, materialId: material);
  await conversations.append(
    discussion,
    role: MessageRole.user,
    content: _messageEntropy,
  );
  return (
    entropyPage: EvidenceId.materialPage(material, 1).value,
    derivativePage: EvidenceId.materialPage(material, 2).value,
  );
}

/// 一份指向临时目录的真实单一混合索引。
Future<VectorStore> Function(EmbeddingModelSpec spec) _opener(String root) =>
    (spec) => IsolateVectorStore.open(
      path: p.join(root, documentCollectionDirectoryName),
      spec: spec,
    );

void main() {
  final reason = _skipReason();

  test('完整问句优先找到同时讨论两项内容的原话，保留不同作者各自的出处', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = await Directory.systemTemp.createTemp('zhixin-lookup-');
    addTearDown(() async {
      await root.delete(recursive: true);
    });
    final db = await openTestDb();
    addTearDown(db.close);
    final repo = ConversationRepository(db);
    final relevant = await repo.create();
    final mine = await repo.append(
      relevant,
      role: MessageRole.user,
      content: '独立是条件变化后概率不变，互斥是两个事件不能同时发生。',
    );
    final theirs = await repo.append(
      relevant,
      role: MessageRole.assistant,
      content: '两个正概率事件若互斥，就不可能相互独立。',
    );
    for (final other in ['这两件事有什么区别？', '主键和外键到底有什么区别？', '独立变量和因变量有什么区别？']) {
      final id = await repo.create();
      await repo.append(id, role: MessageRole.user, content: other);
    }
    final repository = EvidenceRepository(db);
    final index = SearchIndexService(
      repository: repository,
      indexPath: root.path,
      storeOpener: _opener(root.path),
      queryTimeout: const Duration(seconds: 20),
    );
    addTearDown(index.close);
    expect((await index.refresh()).failure, IndexFailure.none);
    final search = SearchService(
      evidence: EvidenceService(repository: repository, index: index),
    );
    for (final query in ['互斥和独立到底有什么区别', '独立 互斥']) {
      final result = await search.searchGroupPage(
        query,
        kind: RecordSearchKind.discussion,
        pageSize: 1,
      );
      final first = result.items.single;
      expect(first.hits.first.location.messageId, mine.id);
      expect(first.otherSpeaker?.location.messageId, theirs.id);
      expect(first.hits.every((hit) => !hit.semantic && !hit.literal), isTrue);
    }
    final literal = await search.searchGroupPage(
      '“互斥和独立到底有什么区别”',
      kind: RecordSearchKind.discussion,
    );
    expect(literal.items, isEmpty);
  });

  test('服务层在真实 zvec 上补建索引，关键词与语义两路都能命中', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = await Directory.systemTemp.createTemp('zhixin-index-');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);
    final service = SearchIndexService(
      repository: repository,
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors),
      indexPath: root.path,
      storeOpener: _opener(root.path),
      queryTimeout: const Duration(seconds: 20),
    );
    addTearDown(service.close);

    final refreshed = await service.refresh();
    expect(refreshed.failure, IndexFailure.none);
    expect(refreshed.failed, 0, reason: '嵌入来源为每段正文都准备了向量');
    expect(refreshed.textWritten, 3);
    expect(refreshed.embedded, 2, reason: '两页材料参与向量；讨论消息只写全文，不参与嵌入');

    // 关键词一路：中文词元由引擎的 jieba 分词给出。
    final keyword = await service.search(
      '熵',
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(keyword.usable, isTrue);
    expect(
      keyword.hits.map((hit) => hit.identity),
      contains(corpus.entropyPage),
    );
    expect(
      keyword.hits
          .map((hit) => hit.identity)
          .where((identity) => identity.startsWith('message/')),
      isNotEmpty,
      reason: '消息正文也进单一混合集合',
    );

    // 语义一路：同义改写命中熵那一页，且同一来源只占一个名额。
    final semantic = await service.search(
      _querySynonym,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(semantic.usable, isTrue);
    expect(semantic.keywordOnly, isFalse);
    final identities = semantic.hits.map((hit) => hit.identity).toList();
    expect(identities, contains(corpus.entropyPage));
    expect(
      identities.where((identity) => identity == corpus.entropyPage),
      hasLength(1),
    );
  });

  test('服务层原生 MultiQuery 与默认双路在真实 zvec 上给出一致结果', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final dualRoot = await Directory.systemTemp.createTemp('zhixin-dual-');
    final nativeRoot = await Directory.systemTemp.createTemp('zhixin-native-');
    final db = await openTestDb();
    addTearDown(() async {
      await db.close();
      for (final root in [dualRoot, nativeRoot]) {
        try {
          await root.delete(recursive: true);
        } on FileSystemException {
          // 清不掉时留给系统临时目录。
        }
      }
    });
    await _seed(db);
    final repository = EvidenceRepository(db);
    final dual = SearchIndexService(
      repository: repository,
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors),
      indexPath: dualRoot.path,
      storeOpener: _opener(dualRoot.path),
      queryTimeout: const Duration(seconds: 20),
    );
    final native = SearchIndexService(
      repository: repository,
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors),
      indexPath: nativeRoot.path,
      storeOpener: _opener(nativeRoot.path),
      queryTimeout: const Duration(seconds: 20),
      nativeHybrid: true,
    );
    addTearDown(() async {
      await dual.close();
      await native.close();
    });
    expect((await dual.refresh()).failed, 0);
    expect((await native.refresh()).failed, 0);

    final expected = await dual.search(
      _querySynonym,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    final actual = await native.search(
      _querySynonym,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(actual.usable, isTrue);
    expect(actual.keywordOnly, isFalse);
    expect(actual.entries, expected.entries);
    expect(
      actual.hits.map((hit) => hit.identity).toList(),
      expected.hits.map((hit) => hit.identity).toList(),
    );
    for (var index = 0; index < actual.hits.length; index++) {
      expect(
        actual.hits[index].score.value,
        closeTo(expected.hits[index].score.value, 1e-5),
      );
      expect(actual.hits[index].snippet, expected.hits[index].snippet);
    }
    expect(actual.hits.every((hit) => !hit.semantic), isTrue);
  });

  test('索引写到磁盘之后重开一份服务仍能检索', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = await Directory.systemTemp.createTemp('zhixin-index-reopen-');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);
    final opener = _opener(root.path);
    final client = FixedEmbeddingClient(spec: _spec, vectors: _vectors);

    final first = SearchIndexService(
      repository: repository,
      initialClient: client,
      indexPath: root.path,
      storeOpener: opener,
      queryTimeout: const Duration(seconds: 20),
    );
    await first.refresh();
    await first.close();

    final second = SearchIndexService(
      repository: repository,
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors),
      indexPath: root.path,
      storeOpener: opener,
      queryTimeout: const Duration(seconds: 20),
    );
    addTearDown(second.close);
    final keyword = await second.search(
      '导数',
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(keyword.usable, isTrue);
    expect(
      keyword.hits.map((hit) => hit.identity),
      contains(corpus.derivativePage),
    );
    expect(keyword.entries, 3, reason: '重开之后片段条数仍在');
  });

  test('部分来源不外发嵌入时，同一集合内只写正文仍可全文检索', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = await Directory.systemTemp.createTemp('zhixin-index-partial-');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors),
      initialShareFilter: (source) => source.locator.kind == 'material_page',
      indexPath: root.path,
      storeOpener: _opener(root.path),
      queryTimeout: const Duration(seconds: 20),
    );
    addTearDown(service.close);

    final refreshed = await service.refresh();
    expect(refreshed.failure, IndexFailure.none);
    expect(refreshed.textWritten, 3);
    expect(refreshed.embedded, 2, reason: '仅两页材料外发嵌入，消息只写全文');

    final msgHits = await service.search(
      '时间箭头',
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(msgHits.usable, isTrue);
    expect(
      msgHits.hits
          .map((hit) => hit.identity)
          .where((id) => id.startsWith('message/')),
      isNotEmpty,
    );

    final semHits = await service.search(
      _querySynonym,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(semHits.usable, isTrue);
    expect(
      semHits.hits.map((hit) => hit.identity),
      contains(corpus.entropyPage),
    );
  });

  test('换模型后清掉旧 collection，旧向量空间不再命中并按新索键重建', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = await Directory.systemTemp.createTemp('zhixin-index-model-');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final repository = EvidenceRepository(db);
    final service = SearchIndexService(
      repository: repository,
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors),
      indexPath: root.path,
      storeOpener: _opener(root.path),
      queryTimeout: const Duration(seconds: 20),
    );
    addTearDown(service.close);

    expect((await service.refresh()).failed, 0);
    final firstSearch = await service.search(
      _querySynonym,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(
      firstSearch.hits.map((hit) => hit.identity),
      contains(corpus.entropyPage),
    );
    expect((await service.stats()).entries, 3);

    const specB = EmbeddingModelSpec(
      id: 'integration-embed-v2',
      dim: 4,
      provider: 'test',
    );
    service.configure(
      client: FixedEmbeddingClient(spec: specB, vectors: _vectors),
    );
    expect(
      (await service.stats()).entries,
      0,
      reason: '新模型键打开的是空 collection，旧向量不参与检索',
    );
    final rebuilt = await service.refresh();
    expect(rebuilt.failed, 0);
    expect(rebuilt.embedded, 2);
    expect((await service.stats()).modelKey, specB.indexKey);
    expect((await service.stats()).entries, 3);
    final secondSearch = await service.search(
      _querySynonym,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(secondSearch.usable, isTrue);
    expect(
      secondSearch.hits.map((hit) => hit.identity),
      contains(corpus.entropyPage),
    );
    final modelDirectories = Directory(
      p.join(root.path, documentCollectionDirectoryName),
    ).listSync().whereType<Directory>().toList();
    expect(modelDirectories, hasLength(1), reason: '旧模型的 collection 已清掉');
  });

  test('长页切成多段之后只占一个命中名额，摘要落在命中段附近', () async {
    if (reason != null) {
      markTestSkipped(reason);
      return;
    }
    final root = await Directory.systemTemp.createTemp('zhixin-index-long-');
    addTearDown(() async {
      try {
        await root.delete(recursive: true);
      } on FileSystemException {
        // 清不掉时留给系统临时目录。
      }
    });
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final materials = MaterialRepository(db);
    final goal = await tasks.createGoal(title: '线性代数期末');
    final material = await materials.create(title: '线性代数讲义', goalId: goal);
    // 三段各三百来字、以句号收尾，切块会落在句末；末段带一个只在这里出现的词。
    const tail = '末尾专有词';
    final content = '${'甲' * 300}。\n${'乙' * 300}。\n${'丙' * 280}$tail。';
    await materials.addPage(materialId: material, pageNo: 1, content: content);
    final pageKey = EvidenceId.materialPage(material, 1).value;

    // 长页切成多段之后只占一个命中名额，摘要落在命中段附近。
    //
    // 嵌入用本用例自己的替身：含末段专有词的片段给一个方向，其余片段给另一个
    // 方向；查询取与末段相同的方向。这样不依赖切块细节，也不受 DB 往返之后
    // 正文是否逐字相同的影响。
    final chunks = semanticChunks(content);
    expect(chunks.length, greaterThan(2), reason: '长页应当切成多段');
    const query = '最后一段讲的是什么';

    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: _TailAwareClient(_spec, tail: tail, query: query),
      indexPath: root.path,
      storeOpener: _opener(root.path),
      queryTimeout: const Duration(seconds: 20),
    );
    addTearDown(service.close);

    final refreshed = await service.refresh();
    expect(refreshed.failed, 0);
    expect(refreshed.textWritten, 1, reason: '一个来源');

    final found = await service.search(
      query,
      scope: const EvidenceScope.userAll(),
      limit: 6,
    );
    expect(found.usable, isTrue);
    // 同一个长页的多个片段在核对之前按来源去重，只占一个名额。
    expect(found.hits, hasLength(1));
    final hit = found.hits.single;
    expect(hit.identity, pageKey);
    expect(hit.text.length, content.length);
    // 摘要不是从页首截的：窗口落在命中那一段附近。
    final snippetBody = hit.snippet.replaceAll('…', '').trim();
    expect(snippetBody, isNotEmpty);
    expect(hit.text.indexOf(snippetBody), greaterThan(300));
  });
}

/// 按正文里是否含专有词给向量：末段一个方向，其余片段另一个方向，查询与末段
/// 同向。用例不依赖切块细节，也不受正文经数据库往返之后是否逐字相同的影响。
class _TailAwareClient extends EmbeddingClient {
  _TailAwareClient(this.spec, {required this.tail, required this.query});

  @override
  final EmbeddingModelSpec spec;
  final String tail;
  final String query;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async => text == query || text.contains(tail)
      ? const [0.0, 0.0, 0.0, 1.0]
      : const [0.0, 1.0, 0.0, 0.0];

  @override
  void dispose() {}
}
