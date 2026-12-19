import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/embedding_client.dart';

import '../support/fixed_embedding_client.dart';

import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/application/evidence_service.dart';
import 'package:zhixin/application/embedding_settings.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/data/vector/embedding_codec.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/embedding_config.dart';

import '../support/memory_vector_index.dart';

import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';

import '../support/direct_vector_store.dart';

import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/test_db.dart';

import 'package:zhixin/data/db/sql.dart';

const _spec = EmbeddingModelSpec(id: 'test-embed', dim: 4, provider: 'test');

const _pageEntropy = '熵是系统混乱程度的度量。';
const _pageDerivative = 'f(x)=x² 的导数是 2x。';
const _pageLinear = '矩阵 A 的第 b 列记作 a_b。';
const _messageEntropy = '熵增与时间箭头有关系吗';
const _messageLinear = '矩阵的列向量怎么写';
const _answerProbability = '先求 P(A|B)=P(AB)/P(B)，答案是 0.4。';

Map<String, List<double>> _vectors() => {
  _pageEntropy: [1, 0, 0, 0],
  _pageDerivative: [0, 1, 0, 0],
  _pageLinear: [0.5, 0.5, 0, 0],
  _messageEntropy: [0, 0, 1, 0],
  _messageLinear: [0.4, 0.4, 0.2, 0],
  _answerProbability: [0, 0, 0, 1],
  '例 3-2 的解法': [0, 0.2, 0.8, 0],
  '例 3-2': [0, 0.2, 0.8, 0],
  // 同义改写：与“熵是系统混乱程度的度量”意思相同，措辞不同。
  '系统混乱程度怎么衡量': [0.98, 0.1, 0, 0],
};

class _Corpus {
  _Corpus({
    required this.goalProbability,
    required this.goalLinear,
    required this.materialProbability,
    required this.materialLinear,
    required this.entropyPage,
  });

  final String goalProbability;
  final String goalLinear;
  final String materialProbability;
  final String materialLinear;

  /// 熵那一页的行标识，用于直接改写内容模拟更正。
  final String entropyPage;
}

Future<_Corpus> _seed(RawDatabase db) async {
  final tasks = TaskRepository(db);
  final materials = MaterialRepository(db);
  final conversations = ConversationRepository(db);
  final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
  final attempts = AttemptRepository(db);
  final probability = await tasks.createGoal(title: '概率论期末');
  final linear = await tasks.createGoal(title: '线性代数作业');
  final materialProbability = await materials.create(
    title: '概率论讲义',
    goalId: probability,
  );
  final entropyPage = await materials.addPage(
    materialId: materialProbability,
    pageNo: 1,
    content: _pageEntropy,
  );
  await materials.addPage(
    materialId: materialProbability,
    pageNo: 2,
    content: _pageDerivative,
  );
  final materialLinear = await materials.create(
    title: '线性代数讲义',
    goalId: linear,
  );
  await materials.addPage(
    materialId: materialLinear,
    pageNo: 1,
    content: _pageLinear,
  );

  final discussion = await conversations.create(
    title: '熵与时间',
    goalId: probability,
    materialId: materialProbability,
  );
  await conversations.append(
    discussion,
    role: MessageRole.user,
    content: _messageEntropy,
  );

  final qConv = await conversations.create(
    goalId: probability,
    materialId: materialProbability,
  );
  await conversations.append(
    qConv,
    role: MessageRole.user,
    content: '例 3-2 的解法',
  );
  final qId = await questions.create(
    goalId: probability,
    conversationId: qConv,
    materialId: materialProbability,
    pageNo: 2,
    stem: '例 3-2',
  );
  final attempt = await attempts.ensureOpen(qId);
  await attempts.submit(
    attempt.id,
    answerText: _answerProbability,
    isCorrect: true,
  );

  final linearDiscussion = await conversations.create(
    title: '矩阵记号',
    goalId: linear,
    materialId: materialLinear,
  );
  await conversations.append(
    linearDiscussion,
    role: MessageRole.user,
    content: _messageLinear,
  );

  return _Corpus(
    goalProbability: probability,
    goalLinear: linear,
    materialProbability: materialProbability,
    materialLinear: materialLinear,
    entropyPage: entropyPage,
  );
}

Future<
  ({
    RawDatabase db,
    EvidenceRepository repository,
    MemoryVectorIndex index,
    SearchIndexService service,
    _Corpus corpus,
  })
>
_rig({
  EmbeddingClient Function(EmbeddingModelSpec)? clientFor,
  bool Function(SemanticSource source)? canSend,
  String Function()? epoch,
  Future<bool> Function()? cacheWrites,
  bool nativeHybrid = false,
}) async {
  final db = await openTestDb();
  final corpus = await _seed(db);
  final repository = EvidenceRepository(db);
  final index = MemoryVectorIndex(_spec);
  final client =
      clientFor?.call(_spec) ??
      FixedEmbeddingClient(spec: _spec, vectors: _vectors());
  final service = SearchIndexService(
    repository: repository,
    initialClient: client,
    indexPath: '',
    epoch: () async => epoch?.call() ?? '0',
    storeOpener: (_) async => DirectVectorStore(index),
    initialShareFilter: canSend,
    queryTimeout: const Duration(seconds: 2),
    cacheWrites: cacheWrites,
    nativeHybrid: nativeHybrid,
  );
  return (
    db: db,
    repository: repository,
    index: index,
    service: service,
    corpus: corpus,
  );
}

class _SlowClient extends EmbeddingClient {
  _SlowClient(this.inner);

  final EmbeddingClient inner;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    return inner.embed(text, purpose: purpose);
  }

  @override
  void dispose() {}
}

/// 查询与写入的嵌入都报错，用来确认搜索只用文本集合仍然可用。
class _QueryDownClient extends EmbeddingClient {
  _QueryDownClient(this.spec);

  @override
  final EmbeddingModelSpec spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    throw const EmbeddingUnavailable('测试里取不到查询向量');
  }

  @override
  void dispose() {}
}

class _MutatingClient extends EmbeddingClient {
  _MutatingClient({required this.inner, required this.onEmbed});
  final EmbeddingClient inner;
  final Future<void> Function(String text) onEmbed;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    await onEmbed(text);
    return inner.embed(text, purpose: purpose);
  }

  @override
  void dispose() {}
}

void main() {
  test('固定测试向量验证内存索引写入与查询', () {
    final spec = _spec;
    final index = MemoryVectorIndex(spec);
    addTearDown(index.close);
    final locator = const SemanticLocator(
      kind: 'material_page',
      sourceKey: 'material_page:mat-1:1',
      materialId: 'mat-1',
      pageNo: 1,
    );
    index.replaceSource(
      locator: locator,
      sourceVersion: 'v1',
      chunks: const [_pageEntropy],
      hashes: [embeddingTextHash(_pageEntropy)],
      vectors: const [
        [1, 0, 0, 0],
      ],
      createdAt: '2026-11-12 10:00:00',
    );
    final matches = index.search([0.99, 0.05, 0, 0], k: 3);
    expect(matches, hasLength(1));
    expect(matches.single.sourceKey, 'material_page:mat-1:1');
    expect(matches.single.distance, lessThan(0.1));
    expect(index.entryCount, 1);
    expect(index.spec.indexKey, contains('test-embed'));
  });

  test('语义查询能找回同义改写的原文，并按需求合并后带回来源', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final refresh = await rig.service.refresh();
    expect(refresh.failure, IndexFailure.none);
    expect(refresh.embedded, 4);

    final result = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalProbability),
      limit: 3,
    );
    expect(result.usable, isTrue);
    expect(result.timings.embedMs, greaterThanOrEqualTo(0));
    expect(result.timings.candidates, greaterThan(0));
    expect(result.entries, 8);
    expect(result.hits, isNotEmpty);
    expect(
      result.hits.first.identity,
      'material_page:${rig.corpus.materialProbability}:1',
    );
    expect(result.hits.first.snippet, contains('熵'));

    final scoped = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalLinear),
      limit: 5,
    );
    expect(
      scoped.hits.any(
        (hit) =>
            hit.identity == 'material_page:${rig.corpus.materialProbability}:1',
      ),
      isFalse,
      reason: '其他目标的材料页不进入本次回答范围',
    );
    expect(
      scoped.hits.any(
        (hit) => hit.identity == 'material_page:${rig.corpus.materialLinear}:1',
      ),
      isTrue,
    );
  });

  test('索引按来源版本增量更新，重复执行不重复写入', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final first = await rig.service.refresh();
    expect(first.embedded, 4);

    final second = await rig.service.refresh();
    expect(second.embedded, 0);
    expect(second.skipped, 8);

    await updateRow(
      rig.db,
      'material_page',
      {'content': '熵衡量系统的混乱程度。', 'updated_at': '2026-11-12 11:00:00'},
      where: 'id = ?',
      whereArgs: [rig.corpus.entropyPage],
    );
    // 固定向量按整段文本匹配，改写后需要新的向量，这里替换客户端的向量表。
    rig.service.configure(
      client: FixedEmbeddingClient(
        spec: _spec,
        vectors: {
          ..._vectors(),
          '熵衡量系统的混乱程度。': [1, 0, 0, 0],
        },
      ),
    );
    final third = await rig.service.refresh();
    expect(third.embedded, 1);
    expect(third.skipped, 7);

    final stats = await rig.service.stats();
    expect(stats.entries, 8);
    expect(stats.sources, 8);
  });

  test('强制重写部分失败时保留旧来源的计数，清空时重置统计', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.service.close);
    expect((await rig.service.refresh()).embedded, 4);

    rig.service.configure(
      client: _MutatingClient(
        inner: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        onEmbed: (text) async {
          if (text == _pageEntropy) {
            throw const EmbeddingUnavailable('测试里的嵌入失败');
          }
        },
      ),
    );
    final refresh = await rig.service.refresh(force: true);
    expect(refresh.failed, 1);
    expect(refresh.embedded, 3, reason: '只有材料页与题目参与向量，失败一页后还剩 3 条来源');
    final retained = await rig.service.stats();
    expect(retained.sources, 8);
    expect(retained.entries, 8);
    expect(retained.builtAt, isNotNull);

    await rig.service.clear();
    final cleared = await rig.service.stats();
    expect(cleared.sources, 0);
    expect(cleared.entries, 0);
    expect(cleared.builtAt, isNull);
  });

  test('清空全部记录前释放混合索引句柄，之后按同一路径重新打开', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    var opens = 0;
    var closes = 0;
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (spec) async {
        opens++;
        return _TrackedStore(MemoryVectorIndex(spec), () async => closes++);
      },
    );
    addTearDown(service.close);

    expect((await service.refresh()).embedded, 4);
    expect(opens, 1);
    await service.release();
    expect(closes, 1);
    expect(service.lastRefresh, isNull);

    expect((await service.refresh()).embedded, 4);
    expect(opens, 2);
  });

  test('释放等待正在进行的打开，旧任务自行关闭后不再重复关闭', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final opening = Completer<void>();
    final releaseOpen = Completer<void>();
    var opens = 0;
    var closes = 0;
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (spec) async {
        opens++;
        if (!opening.isCompleted) opening.complete();
        await releaseOpen.future;
        return _TrackedStore(MemoryVectorIndex(spec), () async => closes++);
      },
    );
    addTearDown(() async {
      if (!releaseOpen.isCompleted) releaseOpen.complete();
      await service.close();
    });

    final pendingRefresh = service.refresh();
    await opening.future;
    var released = false;
    final releasing = service.release().then((_) => released = true);
    await pumpEventQueue();
    expect(released, isFalse, reason: '打开还没结束时释放不能先返回');

    releaseOpen.complete();
    await releasing;
    expect(released, isTrue);
    expect(closes, 1);
    expect((await pendingRefresh).failure, IndexFailure.cancelled);

    expect((await service.refresh()).failure, IndexFailure.none);
    expect(opens, 2);
  });

  test('释放排在已经开始的存储写入之后，关闭不与写入并发', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final writeEntered = Completer<void>();
    final releaseWrite = Completer<void>();
    final order = <String>[];
    var closes = 0;
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      indexPath: '',
      storeOpener: (spec) async => _WriteGatedStore(
        MemoryVectorIndex(spec),
        onWriteStart: () {
          order.add('write-start');
          if (!writeEntered.isCompleted) writeEntered.complete();
        },
        onWriteEnd: () => order.add('write-end'),
        releaseWrite: releaseWrite,
        onClose: () {
          closes++;
          order.add('close');
        },
      ),
    );
    addTearDown(() async {
      if (!releaseWrite.isCompleted) releaseWrite.complete();
      await service.close();
    });

    final pendingRefresh = service.refresh();
    await writeEntered.future;

    var released = false;
    final releasing = service.release().then((_) => released = true);
    await pumpEventQueue();
    expect(released, isFalse, reason: '写入还没结束时释放不能先关闭句柄');
    expect(closes, 0);

    releaseWrite.complete();
    await releasing;
    expect(released, isTrue);
    expect(closes, 1);
    expect(order, ['write-start', 'write-end', 'close']);
    expect((await pendingRefresh).failure, IndexFailure.cancelled);
  });

  test('清空索引复用已经打开的句柄，不另开一份', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    var opens = 0;
    final index = MemoryVectorIndex(_spec);
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async {
        opens++;
        return DirectVectorStore(index);
      },
    );
    addTearDown(service.close);
    await service.refresh();
    expect(opens, 1);

    await service.clear();
    expect(opens, 1);
    expect(index.entryCount, 0);
  });

  test('限制更新来源数时保留批次以外已有的有效索引', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.service.close);
    expect((await rig.service.refresh()).embedded, 4);

    final refresh = await rig.service.refresh(force: true, maxSources: 1);
    expect(refresh.embedded, 1);
    expect(refresh.removed, 0);
    final stats = await rig.service.stats();
    expect(stats.sources, 8);
    expect(stats.entries, 8);
  });

  test('清空时取消等待嵌入的刷新，之后可重新建索引', () async {
    final embedding = Completer<void>();
    final release = Completer<void>();
    final rig = await _rig(
      clientFor: (spec) => _MutatingClient(
        inner: FixedEmbeddingClient(spec: spec, vectors: _vectors()),
        onEmbed: (_) async {
          if (!embedding.isCompleted) embedding.complete();
          await release.future;
        },
      ),
    );
    addTearDown(rig.db.close);
    addTearDown(() async {
      if (!release.isCompleted) release.complete();
      await rig.service.close();
    });

    final pending = rig.service.refresh();
    await embedding.future;
    final clearing = rig.service.clear();
    release.complete();
    await clearing;
    expect((await pending).failure, IndexFailure.cancelled);
    expect((await rig.service.stats()).entries, 0);
    expect((await rig.service.refresh()).embedded, 4);
    expect((await rig.service.stats()).sources, 8);
  });

  test('模型 A→B→A 等候旧句柄关闭和过期的打开完成', () async {
    const specB = EmbeddingModelSpec(id: 'another-embed', dim: 8);
    final db = await openTestDb();
    addTearDown(db.close);
    final closingA = Completer<void>();
    final releaseA = Completer<void>();
    final openingB = Completer<void>();
    final releaseB = Completer<void>();
    final transitions = <String>[];
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: {}),
      indexPath: '',
      storeOpener: (spec) async {
        transitions.add('open ${spec.id}');
        if (spec == specB) {
          openingB.complete();
          await releaseB.future;
        }
        return _TrackedStore(MemoryVectorIndex(spec), () async {
          transitions.add('close ${spec.id}');
          if (spec == _spec && !closingA.isCompleted) {
            closingA.complete();
            await releaseA.future;
          }
        });
      },
    );
    addTearDown(() async {
      if (!releaseA.isCompleted) releaseA.complete();
      if (!releaseB.isCompleted) releaseB.complete();
      await service.close();
    });

    // 打开用一次刷新驱动：没有来源时不调用嵌入，只打开单一句柄。
    expect((await service.refresh()).failure, IndexFailure.none);
    expect(transitions, ['open ${_spec.id}']);

    service.configure(
      client: FixedEmbeddingClient(spec: specB, vectors: {}),
    );
    final refreshB = service.refresh();
    await closingA.future;
    expect(openingB.isCompleted, isFalse);
    releaseA.complete();
    await openingB.future;

    service.configure(
      client: FixedEmbeddingClient(spec: _spec, vectors: {}),
    );
    final refreshA = service.refresh();
    // 上一次的打开还在等 B 释放，A 的第二次打开要排在它后面。
    expect(
      transitions.where((event) => event == 'open ${_spec.id}'),
      hasLength(1),
    );
    releaseB.complete();

    expect((await refreshB).failure, IndexFailure.cancelled);
    expect((await refreshA).failure, IndexFailure.none);
    expect((await service.stats()).modelKey, _spec.indexKey);
    expect(transitions, [
      'open ${_spec.id}',
      'close ${_spec.id}',
      'open ${specB.id}',
      'close ${specB.id}',
      'open ${_spec.id}',
    ]);
  });

  test('查询嵌入期间切换模型时放弃旧查询', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final embedding = Completer<void>();
    final release = Completer<void>();
    const specB = EmbeddingModelSpec(id: 'another-embed', dim: 8);
    var opened = 0;
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: _MutatingClient(
        inner: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        onEmbed: (_) async {
          embedding.complete();
          await release.future;
        },
      ),
      indexPath: '',
      storeOpener: (spec) async {
        opened++;
        return DirectVectorStore(MemoryVectorIndex(spec));
      },
    );
    addTearDown(service.close);

    final search = service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    await embedding.future;
    service.configure(
      client: FixedEmbeddingClient(spec: specB, vectors: {}),
    );
    release.complete();
    expect((await search).failure, IndexFailure.cancelled);
    expect(opened, 1);
    expect((await service.stats()).modelKey, specB.indexKey);
  });

  test('等待嵌入期间来源被更正，迟到结果不写入索引', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final index = MemoryVectorIndex(_spec);
    addTearDown(index.close);
    final client = _MutatingClient(
      inner: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      onEmbed: (text) async {
        if (text != _pageDerivative) return;
        await updateRow(
          db,
          'material_page',
          {'content': '导数的定义改写了。', 'updated_at': '2026-11-12 12:00:00'},
          where: 'material_id = ? AND page_no = ?',
          whereArgs: [corpus.materialProbability, 2],
        );
      },
    );
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: client,
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(index),
    );
    addTearDown(service.close);

    final result = await service.refresh();
    expect(result.lateSkipped, greaterThanOrEqualTo(1));
    final lateKey = 'material_page:${corpus.materialProbability}:2';
    expect(index.entryCount, 8, reason: '旧版本在全文阶段已经写入，不能在嵌入期间回滚');
    final stale = index.indexedSources([lateKey])[lateKey];
    expect(stale, isNotNull);
    expect(stale!.hasVector, isFalse, reason: '旧版本迟到的向量结果不能写入');
    service.configure(
      client: FixedEmbeddingClient(
        spec: _spec,
        vectors: {
          ..._vectors(),
          '导数的定义改写了。': [0, 1, 0, 0],
        },
      ),
    );
    final refreshed = await service.refresh();
    expect(refreshed.failed, 0);
    final latest = index.indexedSources([lateKey])[lateKey]!;
    expect(latest.hasVector, isTrue);
    expect(latest.sourceVersion, isNot(stale.sourceVersion));
  });

  test('更正后的来源版本与索引不一致时，语义候选不再进入回答', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await rig.service.refresh();

    await updateRow(
      rig.db,
      'material_page',
      {'content': '熵的另一种表述。', 'updated_at': '2026-11-12 13:00:00'},
      where: 'id = ?',
      whereArgs: [rig.corpus.entropyPage],
    );
    final result = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalProbability),
      limit: 5,
    );
    expect(
      result.hits.any(
        (hit) =>
            hit.identity == 'material_page:${rig.corpus.materialProbability}:1',
      ),
      isFalse,
    );
    expect(result.timings.verifiedOut, greaterThanOrEqualTo(1));
  });

  test('查询向量超时或报错时只按关键词返回，取消仍中止', () async {
    final rig = await _rig(
      clientFor: (spec) =>
          _SlowClient(FixedEmbeddingClient(spec: spec, vectors: _vectors())),
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await rig.service.refresh();

    final timedOut = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalProbability),
      timeout: const Duration(milliseconds: 30),
    );
    // 查询向量没有取到，文本集合不联网：关键词候选照常返回，并标出本次只按
    // 关键词，整次检索不再判为失败。
    expect(timedOut.usable, isTrue);
    expect(timedOut.failure, IndexFailure.none);
    expect(timedOut.embedFailure, IndexFailure.timeout);
    expect(timedOut.keywordOnly, isTrue);
    expect(timedOut.hits, isNotEmpty);
    expect(timedOut.hits.every((hit) => !hit.semantic), isTrue);
    expect(timedOut.entries, 8);

    final token = IndexCancelToken()..cancel();
    final cancelled = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalProbability),
      cancelToken: token,
    );
    expect(cancelled.failure, IndexFailure.cancelled);

    // 原文与关键词检索不经过嵌入，仍然可用。
    final evidence = await rig.repository.literal(
      '熵',
      scope: const EvidenceScope.userAll(),
    );
    expect(evidence, isNotEmpty);
  });

  test('嵌入来源报错时搜索仍返回关键词候选，不判为失败', () async {
    final rig = await _rig(clientFor: (spec) => _QueryDownClient(spec));
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    // 嵌入用不了，文本集合照常写入；刷新会带着失败返回，不影响这次查找。
    await rig.service.refresh();

    final result = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalProbability),
    );
    expect(result.usable, isTrue);
    expect(result.failure, IndexFailure.none);
    expect(result.embedFailure, IndexFailure.error);
    expect(result.keywordOnly, isTrue);
    expect(result.hits, isNotEmpty);
    expect(result.hits.every((hit) => !hit.semantic), isTrue);
    expect(result.entries, 8);
  });

  test('没有配置嵌入来源时仅全文模式照常写入与检索，不标按意思', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final repository = EvidenceRepository(db);
    final textIndex = MemoryVectorIndex(textOnlyModelSpec);
    final service = SearchIndexService(
      repository: repository,
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(textIndex),
    );
    addTearDown(service.close);
    final refresh = await service.refresh();
    expect(refresh.failure, IndexFailure.none);
    expect(refresh.embedded, greaterThan(0));
    expect(refresh.textWritten, refresh.embedded);
    expect(textIndex.entryCount, 8);
    final result = await service.search(
      '熵',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.hits, isNotEmpty);
    expect(result.hits.every((hit) => !hit.semantic), isTrue);
    expect(result.entries, 8);
    expect((await service.stats()).configured, isFalse);
  });

  test('混合集合打不开时语义检索退回原文，刷新把异常交给调用方', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => throw const VectorStoreFailure('测试里混合索引打不开'),
    );
    addTearDown(service.close);

    final result = await service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isFalse);
    expect(result.failure, IndexFailure.error);
    expect(result.hits, isEmpty);
    await expectLater(service.refresh(), throwsA(isA<VectorStoreFailure>()));
  });

  test('数据代次变化后按当前数据重建索引', () async {
    var epoch = '1';
    final rig = await _rig(epoch: () => epoch);
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await rig.service.refresh();
    expect(rig.index.entryCount, 8);

    epoch = '2';
    final rebuilt = await rig.service.refresh();
    expect(rebuilt.embedded, 4);
    expect(rig.index.meta('epoch'), '2');
  });

  test('回答前检索把语义候选与原文命中按来源标识合并', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await rig.service.refresh();
    final evidence = EvidenceService(
      repository: rig.repository,
      index: rig.service,
    );

    final bundle = await evidence.forAnswer(
      query: '系统混乱程度怎么衡量',
      scope: EvidenceScope.answer(goalId: rig.corpus.goalProbability),
      limit: 5,
      now: DateTime(2026, 11, 8),
    );
    expect(bundle.hits, isNotEmpty);
    expect(bundle.indexFailed, isFalse);
    expect(bundle.timings, isNotNull);
    expect(
      bundle.hits.any(
        (hit) =>
            hit.identity == 'material_page:${rig.corpus.materialProbability}:1',
      ),
      isTrue,
    );
    final identities = bundle.hits.map((hit) => hit.identity).toList();
    expect(identities.toSet().length, identities.length);
  });

  test('知新服务只发送用户选定范围内的原文', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final corpus = await _seed(db);
    final index = MemoryVectorIndex(_spec);
    addTearDown(index.close);
    final sent = <String>[];
    final selected = EmbeddingConfig(
      enabled: true,
      provider: 'server',
      model: 'test-embed',
      dim: 4,
      shareScope: EmbeddingShareScope.selectedMaterials,
      materialIds: [corpus.materialProbability],
    );
    final runtime = embeddingRuntime(
      selected,
      serverEndpoint: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
    );
    expect(runtime.client, isNotNull);
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: _RecordingClient(
        inner: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        sent: sent,
      ),
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(index),
      initialShareFilter: runtime.canSend,
    );
    addTearDown(service.close);

    final refresh = await service.refresh();
    expect(refresh.failed, 0);
    expect(sent, isNotEmpty);
    expect(sent.any((text) => text.contains('矩阵的列向量')), isFalse);
    expect(refresh.textWritten, 8);
    expect(refresh.embedded, lessThan(8));
    expect(index.sourceCount, 8);
  });

  test('知新服务按 OpenAI 兼容格式发送，并拒绝维度不符的响应', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'data': [
            {
              'embedding': [0.1, 0.2, 0.3, 0.4],
            },
          ],
        }),
        200,
      );
    });
    final embedding = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 'test-token'),
      httpClient: client,
    );
    final vector = await embedding.embed('熵', purpose: EmbeddingPurpose.query);
    expect(vector, hasLength(4));
    expect(captured.url.toString(), 'https://server.test/v1/llm/embeddings');
    expect(captured.headers['Authorization'], 'Bearer test-token');
    final body = jsonDecode(captured.body) as Map<String, Object?>;
    expect(body['model'], _spec.id);
    expect(body['input'], ['熵']);
    expect(body['purpose'], 'query');

    final wrongDim = RemoteEmbeddingClient(
      spec: const EmbeddingModelSpec(id: 'test-embed', dim: 8),
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 'test-token'),
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': [
              {
                'embedding': [0.1, 0.2, 0.3, 0.4],
              },
            ],
          }),
          200,
        ),
      ),
    );
    await expectLater(
      wrongDim.embed('熵', purpose: EmbeddingPurpose.query),
      throwsA(isA<EmbeddingUnavailable>()),
    );
  });

  test('知新服务批量嵌入按返回序号还原顺序，输入保持原顺序', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'data': [
            {
              'index': 1,
              'embedding': [0, 1, 0, 0],
            },
            {
              'index': 0,
              'embedding': [1, 0, 0, 0],
            },
          ],
        }),
        200,
      );
    });
    final embedding = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: client,
    );

    final vectors = await embedding.embedBatch([
      '甲',
      '乙',
    ], purpose: EmbeddingPurpose.document);
    expect(vectors[0], orderedEquals([1, 0, 0, 0]));
    expect(vectors[1], orderedEquals([0, 1, 0, 0]));
    final body = jsonDecode(captured.body) as Map<String, Object?>;
    expect(body['input'], orderedEquals(['甲', '乙']));
    expect(body['purpose'], 'document');
  });

  test('知新服务批量嵌入返回的条数不足时报不可用', () async {
    final embedding = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': [
              {
                'embedding': [1, 0, 0, 0],
              },
            ],
          }),
          200,
        ),
      ),
    );

    await expectLater(
      embedding.embedBatch(['甲', '乙'], purpose: EmbeddingPurpose.document),
      throwsA(isA<EmbeddingUnavailable>()),
    );
  });

  test('知新服务每次请求前取地址与凭据，额度用完与令牌被拒按来源不可用报出', () async {
    final seen = <String>[];
    var status = 200;
    var body = <String, Object?>{
      'data': [
        {
          'embedding': [1, 0, 0, 0],
        },
      ],
    };
    final client = MockClient((request) async {
      seen.add('${request.url} ${request.headers['Authorization']}');
      return http.Response(jsonEncode(body), status);
    });
    var token = 0;
    final embedding = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 'access-${++token}'),
      httpClient: client,
    );

    await embedding.embed('甲', purpose: EmbeddingPurpose.query);
    await embedding.embed('乙', purpose: EmbeddingPurpose.query);
    expect(seen, [
      'https://server.test/v1/llm/embeddings Bearer access-1',
      'https://server.test/v1/llm/embeddings Bearer access-2',
    ]);

    status = 429;
    body = {'code': 'quota_exceeded', 'title': 'quota exceeded'};
    await expectLater(
      embedding.embed('丙', purpose: EmbeddingPurpose.query),
      throwsA(
        isA<EmbeddingSourceUnavailable>().having(
          (error) => error.message,
          'message',
          contains('额度'),
        ),
      ),
    );

    status = 401;
    body = {
      'error': {'message': 'Incorrect API key provided: sk-ab****cd'},
    };
    await expectLater(
      embedding.embed('丁', purpose: EmbeddingPurpose.query),
      throwsA(
        isA<EmbeddingSourceUnavailable>().having(
          (error) => error.message,
          'message',
          isNot(contains('sk-')),
        ),
      ),
    );

    status = 500;
    await expectLater(
      embedding.embed('戊', purpose: EmbeddingPurpose.query),
      throwsA(
        allOf(
          isA<EmbeddingUnavailable>(),
          isNot(isA<EmbeddingSourceUnavailable>()),
        ),
      ),
    );
  });

  test('查找接口只对知新服务的来源发出，命中按 FP16 解码并归一化', () async {
    late http.Request captured;
    final client = MockClient((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'model': _spec.id,
          'dimensions': 4,
          'vectors': [
            {'hash': 'aa', 'embedding': 'ADwAOADAAAA='},
          ],
        }),
        200,
      );
    });
    final embedding = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 'access-1'),
      httpClient: client,
    );

    final hits = await embedding.lookupVectors(['aa', 'bb']);
    expect(
      captured.url.toString(),
      'https://server.test/v1/llm/embeddings/lookup',
    );
    expect(captured.headers['Authorization'], 'Bearer access-1');
    final body = jsonDecode(captured.body) as Map<String, Object?>;
    expect(body['model'], _spec.id);
    expect(body['hashes'], ['aa', 'bb']);
    expect(hits.keys, ['aa']);
    // [1, 0.5, -2, 0] 归一化之后长度为一，与重新嵌入的向量按同一口径参与检索。
    final vector = hits['aa']!;
    expect(vector, hasLength(4));
    expect(vector[0], closeTo(0.4364357804719848, 1e-9));
    expect(vector[1], closeTo(0.2182178902359924, 1e-9));
    expect(vector[2], closeTo(-0.8728715609439696, 1e-9));
    expect(vector[3], 0);
  });

  test('旧服务端、网络失败与服务器错误都退回整批嵌入，认证与限流按来源不可用', () async {
    var calls = 0;
    final oldServer = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient((_) async {
        calls++;
        return http.Response('{}', 404);
      }),
    );
    expect(await oldServer.lookupVectors(['aa']), isEmpty);
    expect(await oldServer.lookupVectors(['bb']), isEmpty);
    // 旧版服务端返回 404 之后，本次会话不再尝试查找。
    expect(calls, 1);

    final offline = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient((_) async => throw http.ClientException('网络断了')),
    );
    expect(await offline.lookupVectors(['aa']), isEmpty);

    final broken = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient((_) async => http.Response('{}', 503)),
    );
    expect(await broken.lookupVectors(['aa']), isEmpty);

    final denied = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient(
        (_) async => http.Response('{"code":"contact_unverified"}', 403),
      ),
    );
    await expectLater(
      denied.lookupVectors(['aa']),
      throwsA(
        isA<EmbeddingSourceUnavailable>().having(
          (error) => error.message,
          'message',
          contains('确认一种登录方式'),
        ),
      ),
    );

    final throttled = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient((_) async => http.Response('{}', 429)),
    );
    await expectLater(
      throttled.lookupVectors(['aa']),
      throwsA(isA<EmbeddingSourceUnavailable>()),
    );
  });

  test('查找超过单次上限时分批请求，维度不符的条目按未命中处理', () async {
    final requests = <http.Request>[];
    final server = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient((request) async {
        requests.add(request);
        final hashes = (jsonDecode(request.body) as Map)['hashes'] as List;
        // 每次只回这一批的第一个哈希：第一次给足维度，第二次少一个分量，
        // 后者按未命中处理，由调用方补算。
        final first = hashes.first as String;
        return http.Response(
          jsonEncode({
            'vectors': [
              {
                'hash': first,
                'embedding': requests.length == 1
                    ? base64Encode(const [0, 0x3c, 0, 0x38, 0, 0xc0, 0, 0])
                    : base64Encode(const [0, 0x3c, 0, 0x38, 0, 0x00]),
              },
            ],
          }),
          200,
        );
      }),
    );

    final hashes = [for (var index = 0; index < 300; index++) 'h$index'];
    final hits = await server.lookupVectors(hashes);
    expect(requests, hasLength(2));
    expect(
      ((jsonDecode(requests.first.body) as Map)['hashes'] as List),
      hasLength(256),
    );
    expect(
      ((jsonDecode(requests.last.body) as Map)['hashes'] as List),
      hasLength(44),
    );
    // 只有维度正确的那一条算命中。
    expect(hits.keys, ['h0']);
  });

  test('写缓存标记只在要求写入时加上', () async {
    final seen = <http.Request>[];
    final server = RemoteEmbeddingClient(
      spec: _spec,
      credentials: () async =>
          (endpoint: 'https://server.test/v1/llm', apiKey: 't'),
      httpClient: MockClient((request) async {
        seen.add(request);
        return http.Response(
          jsonEncode({
            'data': [
              {
                'embedding': [1, 0, 0, 0],
              },
            ],
          }),
          200,
        );
      }),
    );
    await server.embed(
      '甲',
      purpose: EmbeddingPurpose.document,
      writeCache: true,
    );
    await server.embed('乙', purpose: EmbeddingPurpose.query);
    await server.embed('丙', purpose: EmbeddingPurpose.document);
    expect(seen[0].headers['X-Zhixin-Embedding-Cache'], '1');
    expect(seen[1].headers.containsKey('X-Zhixin-Embedding-Cache'), isFalse);
    expect(seen[2].headers.containsKey('X-Zhixin-Embedding-Cache'), isFalse);
    // 索引刷新标成后台批次，检索查询按前台处理。
    expect(seen[0].headers['X-Zhixin-Workload'], 'batch');
    expect(seen[1].headers['X-Zhixin-Workload'], 'query');
    expect(seen[2].headers['X-Zhixin-Workload'], 'batch');
  });

  test('嵌入来源整个用不了时停下本次更新，不再逐条重试', () async {
    late _SourceDownClient down;
    final rig = await _rig(clientFor: (spec) => down = _SourceDownClient(spec));
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final refresh = await rig.service.refresh();
    expect(refresh.failure, IndexFailure.error);
    expect(refresh.embedded, 0);
    expect(refresh.failed, 4, reason: '只有需要生成向量的 4 条来源被记为失败');
    expect(refresh.sourceProblem, '还没有登录');
    // 每个并发最多发一次请求就停下，不会对每一块再逐条重发。
    expect(down.calls, lessThanOrEqualTo(4));
  });

  test('材料范围只保留这份材料的页，不带出其他材料', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await rig.service.refresh();

    final result = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: EvidenceScope.userMaterial(rig.corpus.materialLinear),
      limit: 5,
    );
    expect(result.usable, isTrue);
    expect(
      result.hits.any(
        (hit) =>
            hit.identity == 'material_page:${rig.corpus.materialProbability}:1',
      ),
      isFalse,
      reason: '概率材料的页不属于线性材料范围',
    );
    expect(
      result.hits.any(
        (hit) => hit.identity == 'material_page:${rig.corpus.materialLinear}:1',
      ),
      isTrue,
    );
  });

  test('范围外向量占满候选时，目标范围仍找得到', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    final tasks = TaskRepository(db);
    final materials = MaterialRepository(db);
    final goal = await tasks.createGoal(title: '目标');
    final other = await tasks.createGoal(title: '其他目标');
    for (var index = 0; index < 10; index++) {
      final material = await materials.create(
        title: '噪声 $index',
        goalId: other,
      );
      await materials.addPage(
        materialId: material,
        pageNo: 1,
        content: '噪声 $index',
      );
    }
    final target = await materials.create(title: '目标记录', goalId: goal);
    await materials.addPage(materialId: target, pageNo: 1, content: '目标记录');

    final vectors = <String, List<double>>{
      '熵': [1, 0, 0, 0],
      for (var index = 0; index < 10; index++)
        '噪声 $index': [1, 0.001 * (index + 1), 0, 0],
      '目标记录': [0.5, 0.5, 0, 0],
    };
    final index = MemoryVectorIndex(_spec);
    addTearDown(index.close);
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: vectors),
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(index),
    );
    addTearDown(service.close);

    final refresh = await service.refresh();
    expect(refresh.embedded, 11);
    final result = await service.search(
      '熵',
      scope: EvidenceScope.userGoal(goal),
      limit: 1,
    );
    expect(result.usable, isTrue);
    expect(result.hits, hasLength(1));
    expect(result.hits.single.location.materialId, target);
    expect(result.timings.verifiedOut, greaterThanOrEqualTo(10));
  });

  test('索引还没有内容时返回可用的空结果', () async {
    final rig = await _rig();
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final result = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.hits, isEmpty);
    expect(result.entries, 0);
  });

  test('并发刷新共用一次扫描', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final index = MemoryVectorIndex(_spec);
    addTearDown(index.close);
    final client = _CountingClient(
      FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
    );
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: client,
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(index),
    );
    addTearDown(service.close);

    final first = service.refresh();
    final second = service.refresh();
    final results = await Future.wait([first, second]);
    expect(identical(results.first, results.last), isTrue);
    expect(client.calls, 4);
  });

  test('一次刷新把多段正文合并成批量嵌入请求', () async {
    final rig = await _rig(
      clientFor: (spec) => _BatchCountingClient(
        FixedEmbeddingClient(spec: spec, vectors: _vectors()),
      ),
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final refresh = await rig.service.refresh();
    expect(refresh.embedded, 4);
    final client = rig.service.client! as _BatchCountingClient;
    expect(client.batchCalls, 1);
    expect(client.chunkCalls, 4);
  });

  test('查找命中的片段不再嵌入，未命中的照常补算', () async {
    final rig = await _rig(
      clientFor: (spec) => _LookupClient(
        spec: spec,
        vectors: _vectors(),
        cached: {_pageEntropy, _messageEntropy},
      ),
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final refresh = await rig.service.refresh();
    final client = rig.service.client! as _LookupClient;
    expect(refresh.cached, 1);
    expect(refresh.failed, 0);
    expect(client.lookedUp, hasLength(4));
    // 查找用的是片段正文的 SHA-256，与服务端的缓存键同一口径。
    expect(client.lookedUp, contains(embeddingTextHash(_pageEntropy)));
    expect(client.embedded, isNot(contains(_pageEntropy)));
    expect(client.embedded, isNot(contains(_messageEntropy)));
    expect(client.embedded, hasLength(3));
    expect(
      client.lookedUp,
      isNot(contains(embeddingTextHash(_messageEntropy))),
    );
    // 命中的向量与重新嵌入的向量一样进索引。
    final result = await rig.service.search(
      '熵是系统混乱程度的度量。',
      scope: const EvidenceScope.userAll(),
      limit: 3,
    );
    expect(result.usable, isTrue);
  });

  test('同一段正文在一次刷新里只嵌入一次', () async {
    final rig = await _rig(
      clientFor: (spec) => _LookupClient(spec: spec, vectors: _vectors()),
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await MaterialRepository(rig.db).addPage(
      materialId: rig.corpus.materialProbability,
      pageNo: 3,
      content: _pageEntropy,
    );

    final refresh = await rig.service.refresh();
    final client = rig.service.client! as _LookupClient;
    expect(refresh.failed, 0);
    expect(client.embedded.where((text) => text == _pageEntropy), hasLength(1));
  });

  test('只有自动同步开启时的索引刷新带写缓存标记', () async {
    var synced = true;
    final rig = await _rig(
      clientFor: (spec) => _LookupClient(spec: spec, vectors: _vectors()),
      cacheWrites: () async => synced,
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    await rig.service.refresh();
    final client = rig.service.client! as _LookupClient;
    expect(client.writeCacheFlags, isNotEmpty);
    expect(client.writeCacheFlags, everyElement(isTrue));
    expect(client.purposes, isNotEmpty);
    expect(client.purposes.toSet(), {EmbeddingPurpose.document});

    // 同步关闭之后重新写入的部分不再带标记。
    synced = false;
    await rig.service.refresh(force: true);
    expect(client.writeCacheFlags, isNotEmpty);
    expect(client.writeCacheFlags.last, isFalse);
  });

  test('查找报来源不可用时停下本次更新，索引不写入', () async {
    final rig = await _rig(
      clientFor: (spec) => _LookupClient(
        spec: spec,
        vectors: _vectors(),
        lookupFailure: const EmbeddingSourceUnavailable('还没有登录'),
      ),
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final refresh = await rig.service.refresh();
    final client = rig.service.client! as _LookupClient;
    expect(refresh.sourceProblem, '还没有登录');
    expect(refresh.failed, 4);
    expect(client.embedded, isEmpty);
    expect(rig.index.entryCount, 8);
  });

  test('查找报其他错误时按全部未命中处理，刷新照常完成', () async {
    final rig = await _rig(
      clientFor: (spec) => _LookupClient(
        spec: spec,
        vectors: _vectors(),
        lookupFailure: const EmbeddingUnavailable('查找接口返回了意外的结果'),
      ),
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);

    final refresh = await rig.service.refresh();
    final client = rig.service.client! as _LookupClient;
    expect(refresh.failed, 0);
    expect(refresh.sourceProblem, isNull);
    expect(client.embedded, hasLength(4));
    expect(rig.index.sourceCount, 8);
  });

  test('换模型重建混合集合，重新打开对应维度的索引', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final indexes = <MemoryVectorIndex>[];
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (spec) async {
        final index = MemoryVectorIndex(spec);
        indexes.add(index);
        return DirectVectorStore(index);
      },
    );
    addTearDown(service.close);

    final first = await service.refresh();
    expect(first.embedded, 4);
    expect(first.textWritten, 8);
    expect(indexes.single.entryCount, 8);

    const specB = EmbeddingModelSpec(id: 'another-embed', dim: 8);
    service.configure(
      client: FixedEmbeddingClient(
        spec: specB,
        vectors: {
          for (final entry in _vectors().entries)
            entry.key: [...entry.value, 0, 0, 0, 0],
        },
      ),
    );
    final second = await service.refresh();
    expect(second.embedded, 4);
    expect(second.textWritten, 8);
    expect(indexes, hasLength(2));
    expect(indexes.last.entryCount, 8);
  });

  test('换模型后补齐索引前不命中旧向量，新索引从空集合整份重建', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final indexes = <MemoryVectorIndex>[];
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (spec) async {
        final index = MemoryVectorIndex(spec);
        indexes.add(index);
        return DirectVectorStore(index);
      },
    );
    addTearDown(service.close);
    expect((await service.refresh()).embedded, 4);

    const specB = EmbeddingModelSpec(id: 'another-embed', dim: 8);
    final vectorsB = <String, List<double>>{
      for (final entry in _vectors().entries)
        entry.key: [...entry.value, 0, 0, 0, 0],
      '新模型才认识的问法': [1, 0, 0, 0, 0, 0, 0, 0],
    };
    service.configure(
      client: FixedEmbeddingClient(spec: specB, vectors: vectorsB),
    );
    final beforeRebuild = await service.search(
      '新模型才认识的问法',
      scope: const EvidenceScope.userAll(),
    );
    expect(beforeRebuild.hits, isEmpty, reason: '新模型的空集合不能读到旧模型的向量');
    expect((await service.stats()).entries, 0);

    final rebuilt = await service.refresh();
    expect(rebuilt.embedded, 4);
    expect((await service.stats()).modelKey, specB.indexKey);
    expect((await service.stats()).entries, 8);
    expect(indexes, hasLength(2));
  });

  test('只有向量一路命中的记录标按意思，两路都命中的不标', () async {
    final rig = await _twoRouteRig();
    final result = await rig.service.search(
      '矩阵',
      scope: const EvidenceScope.userAll(),
      limit: 5,
    );
    expect(result.usable, isTrue);
    final byIdentity = {for (final hit in result.hits) hit.identity: hit};
    expect(byIdentity[rig.textHit]!.semantic, isFalse, reason: '两路都命中');
    expect(byIdentity[rig.vectorHit]!.semantic, isTrue, reason: '只有向量一路命中');
    // 向量集合不存正文，摘要按当前记录重新计算，命中片段仍然显示得出来。
    expect(byIdentity[rig.vectorHit]!.snippet, contains('线性无关'));
  });

  test('两路融合按名次倒数相加，与拆分前的评测语义一致', () async {
    final rig = await _twoRouteRig();
    final result = await rig.service.search(
      '矩阵',
      scope: const EvidenceScope.userAll(),
      limit: 5,
    );
    // 关键词第一 + 向量第二的分数是 1/61+1/62，大于向量第一的 1/61：同一组
    // 候选在拆分前的引擎内融合（同样的名次倒数与常数 60）也是这个先后。
    expect(result.hits.map((hit) => hit.identity).toList(), [
      rig.textHit,
      rig.vectorHit,
    ]);
    expect(
      result.hits.first.score.value,
      greaterThan(result.hits.last.score.value),
    );
  });

  test('单一混合集合上按顺序完成全文与向量召回并融合结果', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final events = <String>[];
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => _GatedStore(
        MemoryVectorIndex(_spec),
        onSearch: () => events.add('vector'),
      ),
      queryTimeout: const Duration(seconds: 5),
    );
    addTearDown(service.close);
    await service.refresh();

    final result = await service.search(
      _pageEntropy,
      scope: const EvidenceScope.userAll(),
      limit: 3,
    );
    expect(result.usable, isTrue);
    expect(events, contains('vector'));
  });

  test('后台线程退出后丢弃死句柄重开，检索不必重启应用', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    var opens = 0;
    final closed = _GatedStore(MemoryVectorIndex(textOnlyModelSpec));
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      indexPath: '',
      storeOpener: (_) async {
        opens++;
        return opens == 1
            ? closed
            : _GatedStore(MemoryVectorIndex(textOnlyModelSpec));
      },
      queryTimeout: const Duration(seconds: 5),
    );
    addTearDown(service.close);
    await service.refresh();
    expect(opens, 1);

    closed.markClosed();
    final again = await service.search(
      _pageEntropy,
      scope: const EvidenceScope.userAll(),
    );
    expect(opens, 2);
    expect(again.usable, isTrue);
  });

  test('向量这一路失败时关键词照常返回，并把原因记进诊断', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final recorded = <String>[];
    final store = _GatedStore(MemoryVectorIndex(_spec));
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => store,
      recordFailure: (error, stack, {required String kind}) =>
          recorded.add('$kind:$error'),
      queryTimeout: const Duration(seconds: 5),
    );
    addTearDown(service.close);
    await service.refresh();

    store.failSearch = true;
    final result = await service.search(
      _pageEntropy,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.vectorFailure, IndexFailure.error);
    expect(result.keywordOnly, isTrue);
    expect(recorded, hasLength(1));
    expect(recorded.single, contains('semantic_index'));
    expect(recorded.single, contains('向量集合查询失败'));
  });

  test('全文这一路失败时仍返回已完成的语义结果', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final recorded = <String>[];
    final store = _GatedStore(MemoryVectorIndex(_spec));
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => store,
      recordFailure: (error, stack, {required String kind}) =>
          recorded.add('$kind:$error'),
      queryTimeout: const Duration(seconds: 5),
    );
    addTearDown(service.close);
    await service.refresh();

    store.failSearchText = true;
    final result = await service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.failure, IndexFailure.none);
    expect(result.textFailure, IndexFailure.error);
    expect(result.vectorFailure, IndexFailure.none);
    expect(result.semanticOnly, isTrue);
    expect(result.keywordOnly, isFalse);
    expect(result.entries, 0);
    expect(result.hits, isNotEmpty);
    expect(result.hits.every((hit) => hit.semantic), isTrue);
    expect(recorded, hasLength(1));
    expect(recorded.single, contains('检索的关键词一路失败'));
    expect(recorded.single, contains('关键词集合查询失败'));
  });

  test('全文与向量两路都失败时整次检索判为失败，交由字面匹配兜底', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final store = _GatedStore(MemoryVectorIndex(_spec));
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => store,
      queryTimeout: const Duration(seconds: 5),
    );
    addTearDown(service.close);
    await service.refresh();

    store
      ..failSearchText = true
      ..failSearch = true;
    final result = await service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isFalse);
    expect(result.failure, IndexFailure.error);
    expect(result.textFailure, IndexFailure.error);
    expect(result.vectorFailure, IndexFailure.error);
    expect(result.hits, isEmpty);
  });

  test('索引这一段有超时上界：集合不回包时检索按时返回', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final never = Completer<TextSearchResult>();
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      indexPath: '',
      storeOpener: (_) async => _GatedStore(
        MemoryVectorIndex(textOnlyModelSpec),
        onSearchText: () => never.future,
      ),
      queryTimeout: const Duration(milliseconds: 200),
    );
    addTearDown(service.close);
    await service.refresh();

    final started = Stopwatch()..start();
    final result = await service.search(
      _pageEntropy,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.failure, IndexFailure.timeout);
    expect(started.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('全量刷新把正文与向量写入各合并成批量提交', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final store = _GatedStore(MemoryVectorIndex(_spec));
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => store,
    );
    addTearDown(service.close);

    final refresh = await service.refresh();
    expect(refresh.failed, 0);
    expect(refresh.textWritten, greaterThan(0));
    expect(store.replaceSourceCalls, 0);
    expect(
      store.writeSourcesCalls,
      3,
      reason: '只写全文的来源先提交一批，需要向量的来源先提交全文一批、再提交向量一批',
    );
  });

  test('原生 MultiQuery 路径与默认双路返回同一组候选与融合分', () async {
    final dual = await _rig();
    addTearDown(dual.db.close);
    addTearDown(dual.index.close);
    addTearDown(dual.service.close);
    final native = SearchIndexService(
      repository: EvidenceRepository(dual.db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => DirectVectorStore(MemoryVectorIndex(_spec)),
      nativeHybrid: true,
    );
    addTearDown(native.close);
    await dual.service.refresh();
    await native.refresh();

    const query = '系统混乱程度怎么衡量';
    final expected = await dual.service.search(
      query,
      scope: const EvidenceScope.userAll(),
      limit: 5,
    );
    final actual = await native.search(
      query,
      scope: const EvidenceScope.userAll(),
      limit: 5,
    );
    expect(actual.usable, isTrue);
    expect(actual.keywordOnly, isFalse);
    expect(
      actual.hits.map((hit) => hit.identity).toList(),
      expected.hits.map((hit) => hit.identity).toList(),
    );
    expect(actual.entries, expected.entries);
    for (var index = 0; index < actual.hits.length; index++) {
      expect(
        actual.hits[index].score.value,
        closeTo(expected.hits[index].score.value, 1e-9),
      );
      expect(actual.hits[index].snippet, expected.hits[index].snippet);
    }
    // 原生一路不返回每路候选来源，对照路径不冒充“按意思”标记。
    expect(actual.hits.every((hit) => !hit.semantic), isTrue);
  });

  test('原生混合路径查询向量失败时退回全文结果', () async {
    final rig = await _rig(
      clientFor: (spec) => _QueryDownClient(spec),
      nativeHybrid: true,
    );
    addTearDown(rig.db.close);
    addTearDown(rig.index.close);
    addTearDown(rig.service.close);
    await rig.service.refresh();

    final result = await rig.service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.embedFailure, IndexFailure.error);
    expect(result.vectorFailure, IndexFailure.none);
    expect(result.keywordOnly, isTrue);
    expect(result.hits, isNotEmpty);
    expect(result.hits.every((hit) => !hit.semantic), isTrue);
  });

  test('原生混合查询失败时退回全文并说明向量一路未完成', () async {
    final db = await openTestDb();
    addTearDown(db.close);
    await _seed(db);
    final store = _GatedStore(MemoryVectorIndex(_spec));
    final service = SearchIndexService(
      repository: EvidenceRepository(db),
      initialClient: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      indexPath: '',
      storeOpener: (_) async => store,
      nativeHybrid: true,
    );
    addTearDown(service.close);
    await service.refresh();

    store.failSearchHybrid = true;
    final result = await service.search(
      '系统混乱程度怎么衡量',
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.vectorFailure, IndexFailure.error);
    expect(result.keywordOnly, isTrue);
    expect(result.hits, isNotEmpty);
    expect(result.hits.every((hit) => !hit.semantic), isTrue);
  });
}

/// 两路各命中一条的固定装配：`矩阵的秩怎么求` 由关键词与向量两路命中，
/// `线性无关的行向量个数` 只由向量一路命中；查询向量更接近后者，关键词只命中前者。
Future<({SearchIndexService service, String textHit, String vectorHit})>
_twoRouteRig() async {
  final db = await openTestDb();
  addTearDown(db.close);
  final materials = MaterialRepository(db);
  final textMaterial = await materials.create(title: '矩阵讨论');
  await materials.addPage(
    materialId: textMaterial,
    pageNo: 1,
    content: '矩阵的秩怎么求',
  );
  final vectorMaterial = await materials.create(title: '线性无关');
  await materials.addPage(
    materialId: vectorMaterial,
    pageNo: 1,
    content: '线性无关的行向量个数',
  );
  final service = SearchIndexService(
    repository: EvidenceRepository(db),
    initialClient: FixedEmbeddingClient(
      spec: _spec,
      vectors: {
        '矩阵': [1, 0, 0, 0],
        '矩阵的秩怎么求': [0.2, 0.9, 0, 0],
        '线性无关的行向量个数': [0.98, 0.1, 0, 0],
      },
    ),
    indexPath: '',
    storeOpener: (_) async => DirectVectorStore(MemoryVectorIndex(_spec)),
  );
  addTearDown(service.close);
  final refresh = await service.refresh();
  expect(refresh.failed, 0);
  expect(refresh.embedded, 2);
  return (
    service: service,
    textHit: 'material_page:$textMaterial:1',
    vectorHit: 'material_page:$vectorMaterial:1',
  );
}

class _TrackedStore extends DirectVectorStore {
  _TrackedStore(super.index, this.onClose);

  final Future<void> Function() onClose;

  @override
  Future<void> close() async {
    await onClose();
    await super.close();
  }
}

/// 写入可以暂停的存储替身，用来核对释放不会越过已经开始的写入。
class _WriteGatedStore extends DirectVectorStore {
  _WriteGatedStore(
    super.index, {
    required this.onWriteStart,
    required this.onWriteEnd,
    required this.releaseWrite,
    required this.onClose,
  });

  final void Function() onWriteStart;
  final void Function() onWriteEnd;
  final Completer<void> releaseWrite;
  final void Function() onClose;

  @override
  Future<int> writeSources(List<VectorSourceWrite> writes) async {
    onWriteStart();
    await releaseWrite.future;
    final deleted = await super.writeSources(writes);
    onWriteEnd();
    return deleted;
  }

  @override
  Future<void> close() async {
    onClose();
    await super.close();
  }
}

class _CountingClient extends EmbeddingClient {
  _CountingClient(this.inner);

  final EmbeddingClient inner;
  int calls = 0;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) {
    calls++;
    return inner.embed(text, purpose: purpose);
  }

  @override
  void dispose() {}
}

class _BatchCountingClient extends EmbeddingClient {
  _BatchCountingClient(this.inner);

  final EmbeddingClient inner;
  int batchCalls = 0;
  int chunkCalls = 0;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) {
    chunkCalls++;
    return inner.embed(text, purpose: purpose);
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    batchCalls++;
    chunkCalls += texts.length;
    return [
      for (final text in texts) await inner.embed(text, purpose: purpose),
    ];
  }

  @override
  void dispose() {}
}

class _RecordingClient extends EmbeddingClient {
  _RecordingClient({required this.inner, required this.sent});

  final EmbeddingClient inner;
  final List<String> sent;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    sent.add(text);
    return inner.embed(text, purpose: purpose);
  }

  @override
  void dispose() {}
}

/// 每次请求都报来源不可用，记录被调用的次数。
class _SourceDownClient extends EmbeddingClient {
  _SourceDownClient(this.spec);

  @override
  final EmbeddingModelSpec spec;
  int calls = 0;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    calls++;
    throw const EmbeddingSourceUnavailable('还没有登录');
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    calls++;
    throw const EmbeddingSourceUnavailable('还没有登录');
  }

  @override
  void dispose() {}
}

/// 查找与嵌入都记录下来：命中的片段由查找直接给出，未命中的才嵌入。
class _LookupClient extends EmbeddingClient {
  _LookupClient({
    required this.spec,
    required this.vectors,
    this.cached = const {},
    this.lookupFailure,
  });

  @override
  final EmbeddingModelSpec spec;

  /// 正文到固定向量；测试里的正文都很短，一段正文只有一个片段。
  final Map<String, List<double>> vectors;

  /// 由服务端缓存直接命中的正文。
  final Set<String> cached;

  /// 查找直接报出的错误；给出时不再嵌入。
  final EmbeddingUnavailable? lookupFailure;

  final List<String> lookedUp = [];
  final List<String> embedded = [];
  final List<bool> writeCacheFlags = [];
  final List<EmbeddingPurpose> purposes = [];

  @override
  Future<EmbeddingLookup> lookupVectors(List<String> hashes) async {
    final failure = lookupFailure;
    if (failure != null) throw failure;
    lookedUp.addAll(hashes);
    return {
      for (final text in cached)
        if (vectors[text] != null)
          embeddingTextHash(text): normalizeVector(vectors[text]!),
    };
  }

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    embedded.add(text);
    purposes.add(purpose);
    writeCacheFlags.add(writeCache);
    final vector = vectors[text];
    if (vector == null) throw const EmbeddingUnavailable('没有为这段文本准备固定向量');
    return normalizeVector(vector);
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
    bool writeCache = false,
  }) async {
    embedded.addAll(texts);
    purposes.add(purpose);
    writeCacheFlags.add(writeCache);
    return [for (final text in texts) normalizeVector(vectors[text]!)];
  }

  @override
  void dispose() {}
}

/// 检索路径的替身：可以卡住关键词查询、记下向量查询的开始、按需报出“句柄
/// 已经关闭”与查询失败，其余操作照常转给 [DirectVectorStore]。
class _GatedStore extends DirectVectorStore {
  _GatedStore(super.index, {this.onSearchText, this.onSearch});

  final Future<TextSearchResult> Function()? onSearchText;
  final void Function()? onSearch;

  int writeSourcesCalls = 0;
  int replaceSourceCalls = 0;
  bool failSearch = false;
  bool failSearchText = false;
  bool failSearchHybrid = false;

  /// 句柄所在的后台线程已经退出。
  bool closedFlag = false;

  void markClosed() => closedFlag = true;

  @override
  bool get closed => closedFlag || super.closed;

  @override
  Future<TextSearchResult> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  }) {
    if (closedFlag) {
      return Future<TextSearchResult>.error(const VectorStoreClosedException());
    }
    if (failSearchText) {
      return Future<TextSearchResult>.error(
        const VectorStoreFailure('关键词集合查询失败'),
      );
    }
    final hook = onSearchText;
    if (hook != null) return hook();
    return super.searchText(
      text,
      k: k,
      prefilter: prefilter,
      includeContent: includeContent,
    );
  }

  @override
  Future<List<StoredVector>> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) {
    onSearch?.call();
    if (failSearch) {
      return Future<List<StoredVector>>.error(
        const VectorStoreFailure('向量集合查询失败'),
      );
    }
    return super.search(query, k: k, prefilter: prefilter);
  }

  @override
  Future<List<StoredVector>> searchHybrid(
    String text,
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) {
    if (failSearchHybrid) {
      return Future<List<StoredVector>>.error(
        const VectorStoreFailure('原生混合查询失败'),
      );
    }
    return super.searchHybrid(text, query, k: k, prefilter: prefilter);
  }

  @override
  Future<int> writeSources(List<VectorSourceWrite> writes) {
    writeSourcesCalls++;
    return super.writeSources(writes);
  }

  @override
  Future<void> replaceSource({
    required SemanticLocator locator,
    required String sourceVersion,
    List<String> chunks = const [],
    List<String> hashes = const [],
    List<List<double>> vectors = const [],
    int? previousChunks,
    required String createdAt,
  }) {
    replaceSourceCalls++;
    return super.replaceSource(
      locator: locator,
      sourceVersion: sourceVersion,
      chunks: chunks,
      hashes: hashes,
      vectors: vectors,
      previousChunks: previousChunks,
      createdAt: createdAt,
    );
  }
}
