import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/pptx_import.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/direct_vector_store.dart';
import '../support/fixed_embedding_client.dart';
import '../support/memory_vector_index.dart';
import '../support/pptx_fixture.dart';
import '../support/test_db.dart';

/// 单一混合 collection 增量同步与重建测试。

const _spec = EmbeddingModelSpec(
  id: 'incremental-embed',
  dim: 4,
  provider: 'test',
);

const _pageEntropy = '熵是系统混乱程度的度量。';
const _pageDerivative = 'f(x)=x² 的导数是 2x。';
const _pageLinear = '矩阵 A 的第 b 列记作 a_b。';
const _messageEntropy = '熵增与时间箭头有关系吗';
const _messageLinear = '矩阵的列向量怎么写';
const _messageQuestion = '例 3-2 的解法';
const _answerProbability = '先求 P(A|B)=P(AB)/P(B)，答案是 0.4。';
const _revisedEntropy = '熵衡量系统的混乱程度。';
const _addedPage = '拉格朗日乘子法求极值。';
const _addedMessage = '时间箭头和熵增是一回事吗';
const _addedQuestion = '例 4-1 的条件是什么';
const _addedAnswer = '按全概率公式展开。';

Map<String, List<double>> _vectors() => {
  _pageEntropy: [1, 0, 0, 0],
  _pageDerivative: [0, 1, 0, 0],
  _pageLinear: [0.5, 0.5, 0, 0],
  _messageEntropy: [0, 0, 1, 0],
  _messageLinear: [0.4, 0.4, 0.2, 0],
  _messageQuestion: [0, 0.2, 0.8, 0],
  '例 3-2': [0, 0.2, 0.8, 0],
  _answerProbability: [0, 0, 0, 1],
  _revisedEntropy: [1, 0, 0, 0],
  _addedPage: [0.2, 0.2, 0.2, 0.8],
  _addedMessage: [0.1, 0.2, 0.9, 0],
  _addedQuestion: [0.3, 0.1, 0.5, 0],
  '例 4-1': [0.3, 0.1, 0.5, 0],
  _addedAnswer: [0, 0.1, 0, 0.9],
};

class _Corpus {
  const _Corpus({
    required this.materialA,
    required this.materialB,
    required this.pageA1,
    required this.pageA2,
    required this.pageB1,
    required this.conversationA,
    required this.conversationB,
  });

  final String materialA;
  final String materialB;
  final String pageA1;
  final String pageA2;
  final String pageB1;
  final String conversationA;
  final String conversationB;
}

Future<_Corpus> _seed(TestRig rig) async {
  final tasks = TaskRepository(rig.db);
  final materials = MaterialRepository(rig.db);
  final conversations = ConversationRepository(rig.db);
  final questions = QuestionRepository(rig.db);
  final attempts = AttemptRepository(rig.db);
  final goal = await tasks.createGoal(title: '概率论期末');
  final materialA = await materials.create(title: '概率论讲义', goalId: goal);
  final pageA1 = await materials.addPage(
    materialId: materialA,
    pageNo: 1,
    content: _pageEntropy,
  );
  final pageA2 = await materials.addPage(
    materialId: materialA,
    pageNo: 2,
    content: _pageDerivative,
  );
  final materialB = await materials.create(title: '线性代数讲义');
  final pageB1 = await materials.addPage(
    materialId: materialB,
    pageNo: 1,
    content: _pageLinear,
  );
  final conversationA = await conversations.create(
    title: '熵与时间',
    materialId: materialA,
  );
  await conversations.append(
    conversationA,
    role: MessageRole.user,
    content: _messageEntropy,
  );
  final conversationB = await conversations.create(
    title: '矩阵记号',
    materialId: materialB,
  );
  await conversations.append(
    conversationB,
    role: MessageRole.user,
    content: _messageLinear,
  );
  final qConv = await conversations.create(materialId: materialA);
  await conversations.append(
    qConv,
    role: MessageRole.user,
    content: _messageQuestion,
  );
  final questionId = await questions.create(
    goalId: goal,
    conversationId: qConv,
    materialId: materialA,
    pageNo: 2,
    stem: '例 3-2',
  );
  final attempt = await attempts.ensureOpen(questionId);
  await attempts.submit(
    attempt.id,
    answerText: _answerProbability,
    isCorrect: true,
  );
  return _Corpus(
    materialA: materialA,
    materialB: materialB,
    pageA1: pageA1,
    pageA2: pageA2,
    pageB1: pageB1,
    conversationA: conversationA,
    conversationB: conversationB,
  );
}

class _CountingRepository extends EvidenceRepository {
  _CountingRepository(super._db);

  int fullScans = 0;
  int stampScans = 0;
  int bodySources = 0;
  final List<int> bodyBatchSizes = [];
  Future<void> Function(List<SemanticLocator> locators)? onSourceVersions;

  @override
  Future<List<SemanticSource>> semanticSources({int? limit}) {
    fullScans++;
    return super.semanticSources(limit: limit);
  }

  @override
  Future<List<SemanticSourceStamp>> semanticSourceStamps() {
    stampScans++;
    return super.semanticSourceStamps();
  }

  @override
  Future<Map<String, SemanticSource>> semanticSourcesFor(
    List<SemanticLocator> locators,
  ) {
    bodyBatchSizes.add(locators.length);
    bodySources += locators.length;
    return super.semanticSourcesFor(locators);
  }

  @override
  Future<Map<String, String>> semanticSourceVersions(
    List<SemanticLocator> locators,
  ) async {
    await onSourceVersions?.call(locators);
    return super.semanticSourceVersions(locators);
  }
}

/// 记下刷新收尾时传给索引的写入与删除片段数。
class _RecordingFinishStore extends DirectVectorStore {
  _RecordingFinishStore(super.index);

  int? lastWrittenEntries;
  int? lastRemovedEntries;

  @override
  Future<RefreshMaintenance> finishRefresh({
    required String builtAt,
    required int sourceCount,
    required int writtenEntries,
    int removedEntries = 0,
  }) {
    lastWrittenEntries = writtenEntries;
    lastRemovedEntries = removedEntries;
    return super.finishRefresh(
      builtAt: builtAt,
      sourceCount: sourceCount,
      writtenEntries: writtenEntries,
      removedEntries: removedEntries,
    );
  }
}

class _Rig {
  _Rig({
    required this.rig,
    required this.repository,
    required this.materials,
    required this.conversations,
    required this.questions,
    required this.attempts,
    required this.index,
    required this.service,
    required this.corpus,
    required this.client,
  });

  final TestRig rig;
  final _CountingRepository repository;
  final MaterialRepository materials;
  final ConversationRepository conversations;
  final QuestionRepository questions;
  final AttemptRepository attempts;
  final MemoryVectorIndex index;
  final SearchIndexService service;
  final _Corpus corpus;
  final EmbeddingClient client;

  Future<void> close() async {
    await service.close();
    await rig.close();
  }
}

Future<_Rig> _buildRig({
  EmbeddingClient Function(EmbeddingModelSpec spec)? clientFor,
  bool Function(SemanticSource source)? canSend,
  String Function()? shareSignature,
  Future<String> Function()? epoch,
  VectorStore Function(MemoryVectorIndex index)? storeFor,
}) async {
  final rig = await openTestRig();
  final corpus = await _seed(rig);
  final repository = _CountingRepository(rig.db);
  final index = MemoryVectorIndex(_spec);
  final client =
      clientFor?.call(_spec) ??
      FixedEmbeddingClient(spec: _spec, vectors: _vectors());
  final service = SearchIndexService(
    repository: repository,
    initialClient: client,
    indexPath: '',
    epoch: epoch,
    shareSignature: shareSignature,
    initialShareFilter: canSend,
    storeOpener: (_) async => storeFor?.call(index) ?? DirectVectorStore(index),
  );
  return _Rig(
    rig: rig,
    repository: repository,
    materials: MaterialRepository(rig.db),
    conversations: ConversationRepository(rig.db),
    questions: QuestionRepository(rig.db),
    attempts: AttemptRepository(rig.db),
    index: index,
    service: service,
    corpus: corpus,
    client: client,
  );
}

String _pageKey(String materialId, int pageNo) =>
    EvidenceId.materialPage(materialId, pageNo).value;

/// 固定向量来源外加失败集合：出现在失败集合里的正文按不可用抛出。
class _FailableClient extends EmbeddingClient {
  _FailableClient(this.inner);

  final EmbeddingClient inner;
  final failing = <String>{};
  final embedded = <String>[];

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    if (failing.contains(text.trim())) {
      throw const EmbeddingUnavailable('测试里这一段没有算出来');
    }
    embedded.add(text.trim());
    return inner.embed(text, purpose: purpose);
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
  }) async {
    for (final text in texts) {
      if (failing.contains(text.trim())) {
        throw const EmbeddingUnavailable('测试里这一段没有算出来');
      }
    }
    embedded.addAll([for (final text in texts) text.trim()]);
    return [
      for (final text in texts) await inner.embed(text, purpose: purpose),
    ];
  }

  @override
  void dispose() {}
}

/// 任意正文都返回一个合法向量；用来在不依赖固定向量表的情况下验证窗口划分。
class _AnyTextClient extends EmbeddingClient {
  _AnyTextClient(this.spec);

  @override
  final EmbeddingModelSpec spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async => const [1, 0, 0, 0];

  @override
  void dispose() {}
}

/// 把文档嵌入停在第一次批量请求上，用来观察正文阶段是否已经独立确认。
class _GatedEmbeddingClient extends EmbeddingClient {
  _GatedEmbeddingClient(this.inner);

  final EmbeddingClient inner;
  final started = Completer<void>();
  final release = Completer<void>();
  bool _gated = false;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) => inner.embed(text, purpose: purpose);

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
  }) async {
    if (purpose == EmbeddingPurpose.document && !_gated) {
      _gated = true;
      if (!started.isCompleted) started.complete();
      await release.future;
    }
    return inner.embedBatch(texts, purpose: purpose);
  }

  @override
  void dispose() {}
}

/// 只让一个指定的备注片段与固定查询同向，其余来源走另一个方向。
class _NoteQueryClient extends EmbeddingClient {
  _NoteQueryClient(this.spec, {required this.query, required this.note});

  @override
  final EmbeddingModelSpec spec;
  final String query;
  final String note;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    final normalized = text.trim();
    return normalized == query || normalized == note
        ? const [1.0, 0.0, 0.0, 0.0]
        : const [0.0, 1.0, 0.0, 0.0];
  }

  @override
  void dispose() {}
}

/// 嵌入时顺带写入一份新数据：用来制造“刷新期间又有改动”的情形。
class _LateWriteClient extends EmbeddingClient {
  _LateWriteClient({required this.inner, required this.onEmbed});

  final EmbeddingClient inner;
  final Future<void> Function(String text) onEmbed;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    await onEmbed(text.trim());
    return inner.embed(text, purpose: purpose);
  }

  @override
  Future<List<List<double>>> embedBatch(
    List<String> texts, {
    required EmbeddingPurpose purpose,
  }) async {
    for (final text in texts) {
      await onEmbed(text.trim());
    }
    return [
      for (final text in texts) await inner.embed(text, purpose: purpose),
    ];
  }

  @override
  void dispose() {}
}

void main() {
  test('全文先于嵌入确认写入，嵌入完成后同一来源带向量', () async {
    final gate = _GatedEmbeddingClient(
      FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
    );
    final r = await _buildRig(clientFor: (_) => gate);
    addTearDown(r.close);
    addTearDown(() {
      if (!gate.release.isCompleted) gate.release.complete();
    });

    final running = r.service.refresh();
    await gate.started.future;
    final key = _pageKey(r.corpus.materialA, 1);
    final before = r.index.indexedSources([key])[key];
    expect(before, isNotNull);
    expect(before!.hasVector, isFalse, reason: '嵌入尚未返回，全文已经写入');
    expect(
      r.index
          .searchText('熵是系统混乱程度的度量', k: 5, includeContent: true)
          .any((hit) => hit.sourceKey == key),
      isTrue,
      reason: '全文阶段完成后关键词检索立即命中',
    );
    expect(r.index.entryCount, 8);

    gate.release.complete();
    final result = await running;
    expect(result.embedded, 4);
    final after = r.index.indexedSources([key])[key]!;
    expect(after.hasVector, isTrue);
    expect(after.sourceVersion, before.sourceVersion);
    expect(r.index.entryCount, 8, reason: '向量阶段更新同一主键，不另造条目');
  });

  test('空页不进入全文或向量索引，也不计入嵌入失败', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    final emptyMaterial = await r.materials.createWithPages(
      title: '只有图片的材料',
      pages: const [
        (
          pageNo: 1,
          content: '',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
    );
    final refresh = await r.service.refresh();
    expect(refresh.failed, 0);
    expect(refresh.embedded, 4);
    expect(refresh.textWritten, 8, reason: '空页不进入来源清单');
    expect(refresh.total, 8);
    expect(r.index.indexedSources([_pageKey(emptyMaterial, 1)]), isEmpty);
    expect(r.index.entryCount, 8);
  });

  test('新增来源在全文确认前已变化时不写入，也不抬高来源计数', () async {
    final r = await _buildRig(clientFor: (_) => _AnyTextClient(_spec));
    addTearDown(r.close);
    final pageId = await r.materials.addPage(
      materialId: r.corpus.materialB,
      pageNo: 2,
      content: '新增页面的最初正文',
    );
    final key = _pageKey(r.corpus.materialB, 2);
    var mutated = false;
    r.repository.onSourceVersions = (locators) async {
      if (mutated || !locators.any((locator) => locator.sourceKey == key)) {
        return;
      }
      mutated = true;
      await updateRow(
        r.rig.db,
        'material_page',
        {'content': '写入前已经再次更正的正文', 'updated_at': '2026-12-19T12:00:00.000Z'},
        where: 'id = ?',
        whereArgs: [pageId],
      );
    };

    final refresh = await r.service.refresh();
    expect(mutated, isTrue);
    expect(refresh.lateSkipped, greaterThanOrEqualTo(1));
    expect(r.index.indexedSources([key]), isEmpty);
    expect(r.index.sourceCount, 8, reason: '未写入的新来源不能计入来源数');
    expect(refresh.textWritten, 8);

    r.repository.onSourceVersions = null;
    final retry = await r.service.refresh();
    expect(retry.failed, 0);
    final indexed = r.index.indexedSources([key])[key]!;
    expect(
      indexed.sourceVersion,
      (await r.repository.semanticSourceOfRow(
        'material_page',
        pageId,
      ))!.sourceVersion,
    );
    expect(r.index.sourceCount, 9);
  });

  test('带语义块的备注语义命中按同一块边界定位摘要', () async {
    const query = '怎样理解理想气体的状态参数';
    const note = '两个热源之间工作的可逆循环具有相同效率。';
    final body = '正文只介绍热源的分类与条件。${'补充说明' * 30}';
    final blocks = [
      SemanticBlock(kind: SemanticBlockKind.body, text: body),
      const SemanticBlock(kind: SemanticBlockKind.notes, text: note),
    ];
    final content = renderSemanticBlocks(blocks);
    final chunks = semanticPageChunks(content, blocks: blocks);
    expect(chunks, hasLength(2));
    expect(chunks.last.text, note);
    final client = _NoteQueryClient(_spec, query: query, note: note);
    final r = await _buildRig(clientFor: (_) => client);
    addTearDown(r.close);
    final materialId = await r.materials.createWithPages(
      title: '热机讲义',
      kind: MaterialSourceKind.pptx,
      pages: [
        (
          pageNo: 1,
          content: content,
          label: null,
          imageHash: null,
          semanticBlocks: blocks,
        ),
      ],
    );
    expect((await r.service.refresh()).failed, 0);

    final result = await r.service.search(
      query,
      scope: const EvidenceScope.userAll(),
      limit: 20,
    );
    final hit = result.hits.singleWhere(
      (hit) => hit.location.materialId == materialId,
    );
    expect(hit.semantic, isTrue, reason: '查询与正文没有字面重合');
    expect(
      hit.snippet,
      contains('两个热源之间工作的可逆循环'),
      reason: '备注语义命中的摘要要落在备注块，而不是页首',
    );
    expect(hit.snippet, isNot(contains('正文只介绍热源')));
  });

  test('PPTX 正文与备注在同页分别切片、分别向量化，引用仍指向同一页', () async {
    final client = _FailableClient(_AnyTextClient(_spec));
    final r = await _buildRig(clientFor: (_) => client);
    addTearDown(r.close);
    final deck = await PptxImport.read(
      '条件概率.pptx',
      Stream.value(pptxFixture()),
    );
    final materialId = await r.materials.createWithPages(
      title: '条件概率',
      kind: MaterialSourceKind.pptx,
      pages: deck.pages,
    );
    final pages = await r.materials.pages(materialId);
    final first = pages.firstWhere((page) => page.pageNo == 1);
    final blocks = first.semanticBlocks!;
    expect(blocks.map((block) => block.kind).toList(), [
      SemanticBlockKind.body,
      SemanticBlockKind.notes,
    ], reason: 'schema 42 不再持久化语义块，读回时按“备注”标记还原正文组与备注组');
    expect(blocks.first.text, contains('条件概率'), reason: '标题并入正文组');
    expect(blocks.first.text, contains('条件概率的定义是 P(A|B)'));
    expect(blocks.first.text, contains('事件'), reason: '表格正文并入正文组');
    expect(blocks.last.text, contains('先复习条件概率的定义'));
    final chunks = semanticPageChunks(first.content, blocks: blocks);
    final bodyChunk = chunks.firstWhere(
      (chunk) => chunk.text.contains('条件概率的定义是'),
    );
    final noteChunk = chunks.firstWhere(
      (chunk) => chunk.text.contains('先复习条件概率的定义'),
    );
    expect(bodyChunk.text, isNot(contains('先复习条件概率的定义')));
    expect(noteChunk.text, isNot(contains('条件概率的定义是 P(A|B)')));
    expect(noteChunk.index, greaterThan(bodyChunk.index));

    final refresh = await r.service.refresh();
    expect(refresh.failed, 0);
    final key = _pageKey(materialId, 1);
    final indexed = r.index.indexedSources([key])[key]!;
    expect(indexed.hasVector, isTrue);
    expect(indexed.chunks, chunks.length);
    expect(client.embedded, contains(bodyChunk.text));
    expect(client.embedded, contains(noteChunk.text));
    expect(
      client.embedded.where(
        (text) =>
            text.contains('条件概率的定义是 P(A|B)') && text.contains('先复习条件概率的定义'),
      ),
      isEmpty,
      reason: '正文与备注不能合成同一段嵌入输入',
    );

    final noteHits = r.index
        .searchText('先复习', k: 20, includeContent: true)
        .where((hit) => hit.sourceKey == key)
        .toList();
    expect(noteHits, hasLength(1));
    expect(noteHits.single.content, contains('先复习条件概率的定义'));
    expect(noteHits.single.content, isNot(contains('条件概率的定义是 P(A|B)')));

    final emptyPage = pages.firstWhere((page) => page.content.trim().isEmpty);
    expect(
      r.index.indexedSources([_pageKey(materialId, emptyPage.pageNo)]),
      isEmpty,
    );

    await r.materials.correctPage(pageId: first.id, content: '手工更正的正文');
    expect(
      (await r.materials.page(materialId, 1))!.semanticBlocks,
      isEmpty,
      reason: '正文没有“备注”标记时不再还原语义块',
    );
    final notesOnly = pages.firstWhere((page) => page.pageNo == 4);
    expect(notesOnly.content, contains('只有备注也要保留'));
    await r.materials.replacePageContent(
      pageId: notesOnly.id,
      content: '精细解析返回的正文',
    );
    expect(
      (await r.materials.page(materialId, notesOnly.pageNo))!.semanticBlocks,
      isEmpty,
    );
  });

  test('第一次刷新写入全部来源，只为材料页与题目生成向量', () async {
    final r = await _buildRig();
    addTearDown(r.close);

    final first = await r.service.refresh();
    expect(first.failure, IndexFailure.none);
    expect(first.total, 8);
    expect(first.textWritten, 8);
    expect(first.embedded, 4, reason: '材料页 3 条与题目 1 条生成向量，消息与作答只写全文');
    expect(first.scanned, 8);
    expect(first.contentRead, 8);
    expect(first.chunked, 8, reason: '第一次没有已有版本，每条来源都要读正文并分块');
    expect(r.repository.fullScans, 0, reason: '刷新不再整批读取全部来源正文');
    expect(r.repository.stampScans, 1);
    expect(r.repository.bodySources, 8);
    expect(r.index.meta('source_stamps'), isNotNull);
    final indexed = r.index.indexedSources(r.index.sourceKeys.toList());
    for (final entry in indexed.entries) {
      expect(
        entry.key.startsWith('material_page/') ||
            entry.key.startsWith('question/'),
        entry.value.hasVector,
        reason: '只有材料页与题干、参考解法保存向量：${entry.key}',
      );
    }

    final second = await r.service.refresh();
    expect(second.textWritten, 0);
    expect(second.embedded, 0);
    expect(second.contentRead, 0, reason: '版本戳没变的来源不读取正文');
    expect(second.chunked, 0, reason: '版本没变的来源不再分块');
    expect(second.scanned, 8);
    expect(second.skipped, 8);
    expect(second.cleared, 0);
    expect(second.removed, 0);
    expect(r.repository.stampScans, 2);
    expect(r.repository.bodySources, 8, reason: '第二次刷新没有读取任何来源正文');
    expect(r.repository.fullScans, 0);
    expect(r.index.entryCount, 8);
  });

  test('改一页材料只重写与重算这一页', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();

    await r.materials.correctPage(
      pageId: r.corpus.pageA1,
      content: _revisedEntropy,
    );
    final refresh = await r.service.refresh();

    expect(refresh.textWritten, 1);
    expect(refresh.embedded, 1);
    expect(refresh.contentRead, 1, reason: '只读取被改动那一页的正文');
    expect(refresh.chunked, 1);
    expect(r.repository.bodySources, 9);
    final key = _pageKey(r.corpus.materialA, 1);
    final source = await r.repository.semanticSourceOfRow(
      'material_page',
      r.corpus.pageA1,
    );
    expect(source, isNotNull);
    final indexed = r.index.indexedSources([key])[key]!;
    expect(indexed.sourceVersion, source!.sourceVersion);
    expect(indexed.hasVector, isTrue);
  });

  test('删除一页时混合集合同步移除对应条目并计入 removed', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    final key = _pageKey(r.corpus.materialA, 1);

    await deleteRows(
      r.rig.db,
      'material_page',
      where: 'id = ?',
      whereArgs: [r.corpus.pageA1],
    );

    final refresh = await r.service.refresh();
    expect(refresh.removed, 1);
    expect(refresh.textWritten, 0);
    expect(refresh.embedded, 0);
    expect(refresh.contentRead, 0, reason: '删除不触发任何来源正文读取');
    expect(refresh.chunked, 0);
    expect(r.repository.bodySources, 8);
    expect(r.index.indexedSources([key]), isEmpty);
    expect(r.index.entryCount, 7);
    expect(r.index.meta('source_stamps'), isNot(contains(key)));
  });

  test('嵌入失败时先保留最新正文以便关键词检索，下一次刷新只补算向量', () async {
    final client = _FailableClient(
      FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
    );
    final r = await _buildRig(clientFor: (_) => client);
    addTearDown(r.close);
    await r.service.refresh();

    await r.materials.correctPage(
      pageId: r.corpus.pageA1,
      content: _revisedEntropy,
    );
    client.failing.add(_revisedEntropy);
    final refresh = await r.service.refresh();

    expect(refresh.failed, 1);
    expect(refresh.textWritten, 1, reason: '正文已过期时先写回正文保证关键词可用');
    expect(refresh.embedded, 0);
    expect(refresh.contentRead, 1);
    expect(r.repository.bodySources, 9);
    final key = _pageKey(r.corpus.materialA, 1);
    final source = await r.repository.semanticSourceOfRow(
      'material_page',
      r.corpus.pageA1,
    );
    final partial = r.index.indexedSources([key])[key]!;
    expect(partial.sourceVersion, source!.sourceVersion);
    expect(partial.hasVector, isFalse);
    expect(
      r.index
          .searchText('熵衡量系统的混乱程度', k: 5, includeContent: true)
          .any((hit) => hit.sourceKey == key),
      isTrue,
      reason: '嵌入失败后最新正文仍可按关键词命中',
    );

    client.failing.remove(_revisedEntropy);
    final retry = await r.service.refresh();
    expect(retry.embedded, 1);
    expect(retry.failed, 0);
    expect(retry.textWritten, 0, reason: '正文已是最新版本，只补向量');
    expect(retry.contentRead, 1, reason: '正文未变，只因为缺向量才再读一次');
    expect(r.repository.bodySources, 10);
    expect(r.index.indexedSources([key])[key]!.hasVector, isTrue);
  });

  test('刷新期间正在嵌入的条目又被修改时计入 lateSkipped，再次刷新写回最新版本', () async {
    var edited = false;
    late final _Rig r;
    final client = _LateWriteClient(
      inner: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      onEmbed: (text) async {
        if (edited || text != _revisedEntropy) return;
        edited = true;
        await r.materials.correctPage(
          pageId: r.corpus.pageA1,
          content: _addedPage,
        );
      },
    );
    r = await _buildRig(clientFor: (_) => client);
    addTearDown(r.close);
    await r.service.refresh();

    await r.materials.correctPage(
      pageId: r.corpus.pageA1,
      content: _revisedEntropy,
    );
    final refresh = await r.service.refresh();
    expect(edited, isTrue);
    expect(refresh.lateSkipped, 1);
    expect(refresh.contentRead, 1);
    expect(r.repository.bodySources, 9);

    final catchUp = await r.service.refresh();
    expect(catchUp.failed, 0);
    expect(catchUp.contentRead, 1);
    expect(r.repository.bodySources, 10);
    final key = _pageKey(r.corpus.materialA, 1);
    final latest = await r.repository.semanticSourceOfRow(
      'material_page',
      r.corpus.pageA1,
    );
    expect(
      r.index.indexedSources([key])[key]!.sourceVersion,
      latest!.sourceVersion,
    );
  });

  test('运行期间排队了补跑请求时结束后自动补齐新增条目', () async {
    final started = Completer<void>();
    final release = Completer<void>();
    var gateNext = false;
    late final _Rig r;
    final client = _LateWriteClient(
      inner: FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      onEmbed: (text) async {
        if (!gateNext || text != _revisedEntropy) return;
        gateNext = false;
        if (!started.isCompleted) started.complete();
        await release.future;
      },
    );
    r = await _buildRig(clientFor: (_) => client);
    addTearDown(r.close);
    await r.service.refresh();

    gateNext = true;
    await r.materials.correctPage(
      pageId: r.corpus.pageA1,
      content: _revisedEntropy,
    );
    final first = r.service.refresh();
    await started.future;
    await r.materials.addPage(
      materialId: r.corpus.materialA,
      pageNo: 3,
      content: _addedPage,
    );
    // 运行中再次请求刷新：登记补跑并在首轮结束后自动执行。
    final queued = r.service.refresh();
    release.complete();
    await Future.wait([first, queued]);
    await pumpEventQueue();

    final addedKey = _pageKey(r.corpus.materialA, 3);
    expect(r.index.indexedSources([addedKey]), isNotEmpty);
    expect(r.index.indexedSources([addedKey])[addedKey]!.hasVector, isTrue);
    expect(r.repository.bodySources, 10, reason: '只读取被改的页与补跑新增的页');
  });

  test('可发送范围签名变化时不整库清空：允许范围保留向量，受限范围只去掉向量', () async {
    var signature = 'all';
    late final _Rig r;
    r = await _buildRig(shareSignature: () => signature);
    addTearDown(r.close);
    final first = await r.service.refresh();
    expect(first.failed, 0);
    expect(r.index.sourceCount, 8);
    expect(r.index.entryCount, 8);

    // 可发送范围缩小到材料 A：材料 B 的那一页只去掉向量，其余条目不重写。
    signature = 'materials';
    r.service.configure(
      client: r.client,
      canSend: (source) => source.locator.materialId == r.corpus.materialA,
    );
    final second = await r.service.refresh();
    expect(second.textWritten, 1);
    expect(second.embedded, 0);
    expect(second.contentRead, 1, reason: '只有材料 B 的那一页需要去掉向量');
    expect(second.chunked, 1);
    expect(second.cleared, 0);
    expect(r.repository.bodySources, 9);
    expect(r.index.entryCount, 8);
    expect(r.index.meta('share_signature'), 'materials');
    final bPage = _pageKey(r.corpus.materialB, 1);
    final aPage = _pageKey(r.corpus.materialA, 1);
    expect(r.index.indexedSources([bPage])[bPage]!.hasVector, isFalse);
    expect(r.index.indexedSources([aPage])[aPage]!.hasVector, isTrue);

    // 可发送范围重新放开：只为刚才去掉向量的两条来源读正文、补回向量。
    signature = 'all';
    r.service.configure(client: r.client, canSend: (_) => true);
    final third = await r.service.refresh();
    expect(third.textWritten, 0, reason: '正文没有变化，只在向量阶段补回这一页');
    expect(third.embedded, 1);
    expect(third.contentRead, 1, reason: '只为补回向量的材料 B 那一页读取正文');
    expect(third.chunked, 1);
    expect(third.cleared, 0);
    expect(r.repository.bodySources, 10);
    expect(r.index.indexedSources([bPage])[bPage]!.hasVector, isTrue);
    expect(r.index.indexedSources([aPage])[aPage]!.hasVector, isTrue);
  });

  test('新增材料页、消息与作答三种来源在刷新后写入对应版本，消息与作答不带向量', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();

    final addedPage = await r.materials.addPage(
      materialId: r.corpus.materialB,
      pageNo: 2,
      content: _addedPage,
    );
    final message = await r.conversations.append(
      r.corpus.conversationA,
      role: MessageRole.user,
      content: _addedMessage,
    );
    final qConv = await r.conversations.create(materialId: r.corpus.materialA);
    await r.conversations.append(
      qConv,
      role: MessageRole.user,
      content: _addedQuestion,
    );
    final questionId = await r.questions.create(
      conversationId: qConv,
      materialId: r.corpus.materialA,
      pageNo: 2,
      stem: '例 4-1',
    );
    final attempt = await r.attempts.ensureOpen(questionId);
    await r.attempts.submit(
      attempt.id,
      answerText: _addedAnswer,
      isCorrect: true,
    );

    final refresh = await r.service.refresh();
    expect(refresh.failed, 0);
    expect(refresh.scanned, 13);
    expect(refresh.contentRead, 5);
    expect(refresh.chunked, 5);
    expect(refresh.textWritten, 5);
    expect(refresh.embedded, 2, reason: '新增来源里只有材料页与题目允许生成向量');
    expect(r.repository.bodySources, 13);
    final materialPage = await r.repository.semanticSourceOfRow(
      'material_page',
      addedPage,
    );
    final messageSource = await r.repository.semanticSourceOfRow(
      'message',
      message.id,
    );
    final attemptSource = await r.repository.semanticSourceOfRow(
      'attempt',
      attempt.id,
    );
    for (final source in [materialPage!, messageSource!, attemptSource!]) {
      final key = source.locator.sourceKey;
      final indexed = r.index.indexedSources([key])[key]!;
      expect(indexed.sourceVersion, source.sourceVersion);
      expect(indexed.hasVector, isA<bool>());
    }
    final pageKey = materialPage.locator.sourceKey;
    final messageKey = messageSource.locator.sourceKey;
    final answerKey = attemptSource.locator.sourceKey;
    expect(r.index.indexedSources([pageKey])[pageKey]!.hasVector, isTrue);
    expect(
      r.index.indexedSources([messageKey])[messageKey]!.hasVector,
      isFalse,
    );
    expect(r.index.indexedSources([answerKey])[answerKey]!.hasVector, isFalse);
  });

  test('数据代次变化或集合被清空时按当前库全量重建', () async {
    var epochValue = '0';
    final r = await _buildRig(epoch: () async => epochValue);
    addTearDown(r.close);
    await r.service.refresh();
    expect(r.index.entryCount, 8);

    epochValue = '1';
    final epochRebuild = await r.service.refresh();
    expect(epochRebuild.failed, 0);
    expect(epochRebuild.textWritten, 8);
    expect(epochRebuild.embedded, 4);
    expect(epochRebuild.contentRead, 8, reason: '代次变化清空戳表，全部重新读正文');
    expect(r.repository.bodySources, 16);
    expect(r.index.meta('epoch'), '1');

    // 模拟底层损坏重建成空集合：下一次刷新必须重新写满。
    r.index.clear();
    expect(r.index.entryCount, 0);

    final emptyRebuild = await r.service.refresh();
    expect(emptyRebuild.failed, 0);
    expect(emptyRebuild.textWritten, 8);
    expect(emptyRebuild.embedded, 4);
    expect(emptyRebuild.contentRead, 8, reason: '集合被清空后戳表也没了，全部重新读正文');
    expect(r.repository.bodySources, 24);
    expect(r.index.entryCount, 8);
    expect(r.index.sourceCount, 8);
  });

  test('轻量扫描只读时间与长度，按定位读回时正文与版本和全量来源一致', () async {
    final r = await _buildRig();
    addTearDown(r.close);

    final stamps = await r.repository.semanticSourceStamps();
    expect(stamps, hasLength(8));
    expect(r.repository.fullScans, 0);
    expect(r.repository.bodySources, 0);
    expect(r.repository.stampScans, 1);
    final again = await r.repository.semanticSourceStamps();
    expect(
      again.map((stamp) => '${stamp.locator.sourceKey}=${stamp.stamp}'),
      orderedEquals(
        stamps.map((stamp) => '${stamp.locator.sourceKey}=${stamp.stamp}'),
      ),
    );

    // 顺序与完整来源列表一致：刷新按它决定批次，清理也按它保留。
    final all = await r.repository.semanticSources();
    expect(
      stamps.map((stamp) => stamp.locator.sourceKey),
      orderedEquals(all.map((source) => source.locator.sourceKey)),
    );

    final pageKey = _pageKey(r.corpus.materialA, 1);
    final pageStamp = stamps.firstWhere(
      (stamp) => stamp.locator.sourceKey == pageKey,
    );
    final original = all.firstWhere(
      (source) => source.locator.sourceKey == pageKey,
    );
    final byLocator = await r.repository.semanticSourcesFor([
      pageStamp.locator,
    ]);
    expect(byLocator.keys, [pageKey]);
    expect(r.repository.bodySources, 1);
    expect(byLocator[pageKey]!.content, original.content);
    expect(byLocator[pageKey]!.sourceVersion, original.sourceVersion);

    // 只改时间字段：正文没变，戳也要变，下一次刷新会重新读正文并得到新版本。
    await updateRow(
      r.rig.db,
      'material_page',
      {'updated_at': '2026-12-01 00:00:00'},
      where: 'id = ?',
      whereArgs: [r.corpus.pageA1],
    );
    final changed = await r.repository.semanticSourceStamps();
    final before = {
      for (final stamp in stamps) stamp.locator.sourceKey: stamp.stamp,
    };
    final after = {
      for (final stamp in changed) stamp.locator.sourceKey: stamp.stamp,
    };
    expect(after[pageKey], isNot(before[pageKey]));
    expect(
      Map.of(after)..remove(pageKey),
      equals(Map.of(before)..remove(pageKey)),
      reason: '其他来源的戳不变',
    );
    final updated = await r.repository.semanticSourcesFor([pageStamp.locator]);
    expect(updated[pageKey]!.content, original.content);
    expect(updated[pageKey]!.sourceVersion, isNot(original.sourceVersion));
  });

  test('未提交的草稿不进入索引，提交之后作答只写入全文', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    expect(r.repository.bodySources, 8);

    final questionId = await r.questions.create(stem: _addedQuestion);
    final draft = await r.attempts.ensureOpen(questionId);
    await r.attempts.saveDraft(
      draft.id,
      draftText: '还没提交的草稿',
      approach: '草稿里的思路',
    );
    final open = await r.attempts.openFor(questionId);
    expect(open, isNotNull);
    expect(open!.answerText, '还没提交的草稿');
    expect(open.approach, '草稿里的思路');
    expect(open.submittedAt, isNull);

    final draftKey = EvidenceId.attempt(draft.id).value;
    final draftRefresh = await r.service.refresh();
    expect(draftRefresh.failed, 0);
    expect(draftRefresh.scanned, 9, reason: '新增题目一条，草稿作答不进入来源');
    expect(draftRefresh.contentRead, 1, reason: '只读取新增题目的正文');
    expect(r.index.indexedSources([draftKey]), isEmpty);
    expect(
      (await r.repository.semanticSourceStamps()).map(
        (stamp) => stamp.locator.sourceKey,
      ),
      isNot(contains(draftKey)),
    );

    await r.attempts.submit(
      draft.id,
      answerText: _addedAnswer,
      isCorrect: true,
    );
    final submittedRefresh = await r.service.refresh();
    expect(submittedRefresh.failed, 0);
    expect(submittedRefresh.scanned, 10);
    expect(submittedRefresh.contentRead, 1, reason: '只读取新提交的作答正文');
    expect(submittedRefresh.textWritten, 1);
    expect(submittedRefresh.embedded, 0, reason: '已提交作答只做全文检索，不生成向量');
    final source = await r.repository.semanticSourceOfRow('attempt', draft.id);
    final indexed = r.index.indexedSources([draftKey])[draftKey]!;
    expect(indexed.sourceVersion, source!.sourceVersion);
    expect(indexed.hasVector, isFalse);
  });

  test('允许发送全部记录时也只对讨论与作答建立全文索引', () async {
    final client = _FailableClient(
      FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
    );
    final r = await _buildRig(
      clientFor: (_) => client,
      canSend: (_) => true,
      shareSignature: () => 'all',
    );
    addTearDown(r.close);

    final first = await r.service.refresh();
    expect(first.failed, 0);
    expect(first.embedded, 4);
    expect(client.embedded, isNot(contains(_messageEntropy)));
    expect(client.embedded, isNot(contains(_messageLinear)));
    expect(client.embedded, isNot(contains(_answerProbability)));

    final stamps = await r.repository.semanticSourceStamps();
    final textOnlyKeys = [
      for (final stamp in stamps)
        if (stamp.locator.kind == 'message' || stamp.locator.kind == 'answer')
          stamp.locator.sourceKey,
    ];
    final indexed = r.index.indexedSources(textOnlyKeys);
    expect(indexed.keys, unorderedEquals(textOnlyKeys));
    expect(indexed.values.every((source) => !source.hasVector), isTrue);

    final hit = await r.service.search(
      _messageEntropy,
      scope: const EvidenceScope.userAll(),
    );
    expect(hit.usable, isTrue);
    expect(
      hit.hits.any((item) => textOnlyKeys.contains(item.identity)),
      isTrue,
      reason: '讨论按全文找回',
    );
  });

  test('来源较多时按来源窗口读取正文与分块，不一次读完整库', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    r.repository.bodyBatchSizes.clear();

    for (var page = 2; page <= 41; page++) {
      await r.materials.addPage(
        materialId: r.corpus.materialB,
        pageNo: page,
        content: _pageEntropy,
      );
    }
    final refresh = await r.service.refresh();
    expect(refresh.failed, 0);
    expect(refresh.contentRead, 40);
    expect(refresh.chunked, 40);
    expect(refresh.textWritten, 40);
    expect(refresh.embedded, 40);
    expect(
      r.repository.bodyBatchSizes.length,
      greaterThanOrEqualTo(2),
      reason: '新增 40 条来源超过单个来源窗口的 32 条上限',
    );
    expect(
      r.repository.bodyBatchSizes.every((size) => size <= 32),
      isTrue,
      reason: '每个窗口最多读取 32 条来源的正文',
    );
    expect(
      r.repository.bodyBatchSizes.fold<int>(0, (sum, size) => sum + size),
      40,
    );
  });

  test('长页按正文总字节数限制窗口，不让多篇长页同时进入同一批', () async {
    final r = await _buildRig(clientFor: (_) => _AnyTextClient(_spec));
    addTearDown(r.close);
    await r.service.refresh();
    r.repository.bodyBatchSizes.clear();

    // 每页约 53 万 UTF-8 字节，两页合计超过 1 MiB 的窗口预算。
    final longPage = '熵' * 176000;
    for (var page = 2; page <= 3; page++) {
      await r.materials.addPage(
        materialId: r.corpus.materialB,
        pageNo: page,
        content: '$longPage$page',
      );
    }
    final refresh = await r.service.refresh();
    expect(refresh.failed, 0);
    expect(refresh.contentRead, 2);
    expect(refresh.chunked, 2);
    expect(refresh.textWritten, 2);
    expect(refresh.embedded, 2);
    expect(r.repository.bodyBatchSizes, [
      1,
      1,
    ], reason: '每篇长页单独占一个来源窗口，下一批不会同时读入另一篇');
  });

  test('收尾统计按实际写入与删除的片段数结算，不用来源条数代替', () async {
    late _RecordingFinishStore store;
    final r = await _buildRig(
      clientFor: (_) => _AnyTextClient(_spec),
      storeFor: (index) => store = _RecordingFinishStore(index),
    );
    addTearDown(r.close);
    final longText = '熵' * 1200;
    final longChunks = semanticChunks(longText).length;
    expect(longChunks, greaterThan(1));
    final pageId = await r.materials.addPage(
      materialId: r.corpus.materialB,
      pageNo: 2,
      content: longText,
    );

    final first = await r.service.refresh();
    expect(first.failed, 0);
    expect(first.textWritten, 9, reason: '原来 8 条来源加 1 篇长页');
    expect(
      store.lastWrittenEntries,
      8 + longChunks + 4 + longChunks,
      reason: '全文阶段写入 8 条单片段来源与长页片段，向量阶段重新写入 4 条单片段来源与长页片段',
    );
    expect(store.lastRemovedEntries, 0);

    await r.materials.correctPage(pageId: pageId, content: '熵');
    final second = await r.service.refresh();
    expect(second.textWritten, 1);
    expect(store.lastWrittenEntries, 2, reason: '全文阶段与向量阶段各写一次这一页');
    expect(store.lastRemovedEntries, longChunks - 1);
    expect(second.removed, longChunks - 1);
  });

  test('refreshChanged 只读取并更新给定的一条材料页', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    r.repository.bodyBatchSizes.clear();
    final stampScansBefore = r.repository.stampScans;

    await r.materials.correctPage(
      pageId: r.corpus.pageA1,
      content: _revisedEntropy,
    );
    final source = await r.repository.semanticSourceOfRow(
      'material_page',
      r.corpus.pageA1,
    );
    final refresh = await r.service.refreshChanged([source!.locator]);

    expect(refresh.failed, 0);
    expect(refresh.total, 1);
    expect(refresh.scanned, 1);
    expect(refresh.contentRead, 1);
    expect(refresh.chunked, 1);
    expect(refresh.textWritten, 1);
    expect(refresh.embedded, 1);
    expect(r.repository.bodyBatchSizes, [1]);
    expect(r.repository.stampScans, stampScansBefore, reason: '增量刷新不读全量来源扫描');
    expect(r.repository.fullScans, 0);
    expect(r.index.entryCount, 8);
    final indexed = r.index.indexedSources([
      source.locator.sourceKey,
    ])[source.locator.sourceKey]!;
    expect(indexed.sourceVersion, source.sourceVersion);
    expect(indexed.hasVector, isTrue);
    final search = await r.service.search(
      _revisedEntropy,
      scope: const EvidenceScope.userAll(),
    );
    expect(
      search.hits.any((hit) => hit.identity == source.locator.sourceKey),
      isTrue,
    );
  });

  test('refreshChanged 能写入新增来源并删除已经消失的来源', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    r.repository.bodyBatchSizes.clear();

    final pageId = await r.materials.addPage(
      materialId: r.corpus.materialB,
      pageNo: 2,
      content: _addedPage,
    );
    final added = await r.repository.semanticSourceOfRow(
      'material_page',
      pageId,
    );
    final created = await r.service.refreshChanged([added!.locator]);
    expect(created.failed, 0);
    expect(created.textWritten, 1);
    expect(created.embedded, 1);
    expect(created.contentRead, 1);
    expect(created.total, 1);
    expect(r.index.sourceCount, 9);
    expect(r.index.entryCount, 9);

    await deleteRows(
      r.rig.db,
      'material_page',
      where: 'id = ?',
      whereArgs: [pageId],
    );
    final deleted = await r.service.refreshChanged([added.locator]);
    expect(deleted.failed, 0);
    expect(deleted.textWritten, 0);
    expect(deleted.embedded, 0);
    expect(deleted.removed, 1);
    expect(r.index.sourceCount, 8);
    expect(r.index.entryCount, 8);
    expect(r.index.indexedSources([added.locator.sourceKey]), isEmpty);
    expect(r.repository.bodyBatchSizes, [1, 1]);
    expect(r.repository.fullScans, 0);
  });

  test('refreshChanged 写讨论消息时只写全文，不请求嵌入', () async {
    final client = _FailableClient(
      FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
    );
    final r = await _buildRig(clientFor: (_) => client);
    addTearDown(r.close);
    await r.service.refresh();
    client.embedded.clear();

    final message = await r.conversations.append(
      r.corpus.conversationA,
      role: MessageRole.user,
      content: _addedMessage,
    );
    final source = await r.repository.semanticSourceOfRow(
      'message',
      message.id,
    );
    final refresh = await r.service.refreshChanged([source!.locator]);
    expect(refresh.failed, 0);
    expect(refresh.textWritten, 1);
    expect(refresh.embedded, 0);
    expect(refresh.contentRead, 1);
    expect(client.embedded, isEmpty);
    final indexed = r.index.indexedSources([
      source.locator.sourceKey,
    ])[source.locator.sourceKey]!;
    expect(indexed.hasVector, isFalse);
    expect(r.index.entryCount, 9);
  });

  test('索引还没建好时 refreshChanged 会转成全量刷新', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    final source = await r.repository.semanticSourceOfRow(
      'material_page',
      r.corpus.pageA1,
    );
    final refresh = await r.service.refreshChanged([source!.locator]);
    expect(refresh.failed, 0);
    expect(refresh.scanned, 8);
    expect(refresh.textWritten, 8);
    expect(refresh.embedded, 4);
    expect(r.repository.stampScans, 1);
    expect(r.index.entryCount, 8);
  });

  test('提交行标识能还原出跨表来源，父记录变化带上子来源', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    final questionId =
        (await r.rig.db.rawQuery('SELECT id FROM question LIMIT 1'))
                .single['id']
            as String;
    final resolved = await r.repository.semanticLocatorsForRows({
      'material': {r.corpus.materialA},
      'question': {questionId},
    });
    expect(resolved.unresolved, isFalse);
    final byKind = <String, Set<String>>{};
    for (final locator in resolved.locators) {
      byKind.putIfAbsent(locator.kind, () => <String>{}).add(locator.sourceKey);
    }
    expect(
      byKind['material_page'],
      containsAll([
        _pageKey(r.corpus.materialA, 1),
        _pageKey(r.corpus.materialA, 2),
      ]),
    );
    expect(byKind['question'], {EvidenceId.question(questionId).value});
    expect(byKind['answer'], hasLength(1), reason: '题目变化要带上其作答');

    final missing = await r.repository.semanticLocatorsForRows({
      'material_page': {'not-a-real-page'},
    });
    expect(missing.unresolved, isTrue);
    expect(missing.locators, isEmpty);
    final unknown = await r.repository.semanticLocatorsForRows({
      'tag': {'some-id'},
    });
    expect(unknown.unresolved, isTrue);
  });

  test('写事务提交回调带出改到的行，供索引队列合并', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    final batches = <({Set<String> tables, Map<String, Set<String>> rows})>[];
    r.rig.db.onCommittedWithRows = (tables, rows) {
      batches.add((tables: tables, rows: rows));
    };
    final pageId = await r.materials.addPage(
      materialId: r.corpus.materialB,
      pageNo: 2,
      content: _addedPage,
    );
    final batch = batches.last;
    expect(batch.tables, contains('material_page'));
    expect(batch.rows['material_page'], contains(pageId));
    expect(batch.rows['material'], contains(r.corpus.materialB));
  });

  test('快速连续切换模型时 _retiring 串联等待所有旧句柄关闭', () async {
    final rig = await openTestRig();
    addTearDown(rig.close);
    final events = <String>[];
    final closeA = Completer<void>();
    final closeB = Completer<void>();
    final service = SearchIndexService(
      repository: EvidenceRepository(rig.db),
      initialClient: FixedEmbeddingClient(
        spec: const EmbeddingModelSpec(id: 'mA', dim: 4, provider: 'test'),
        vectors: const {},
      ),
      indexPath: '',
      storeOpener: (spec) async {
        events.add('open:${spec.id}');
        final gate = switch (spec.id) {
          'mA' => closeA.future,
          'mB' => closeB.future,
          _ => Future<void>.value(),
        };
        return _DelayedCloseStore(MemoryVectorIndex(spec), () async {
          events.add('close-start:${spec.id}');
          await gate;
          events.add('close-end:${spec.id}');
        });
      },
    );
    addTearDown(service.close);

    // 先打开并释放 A，使 A 进入 _retiring。
    await service.refresh();
    service.configure(
      client: FixedEmbeddingClient(
        spec: const EmbeddingModelSpec(id: 'mB', dim: 4, provider: 'test'),
        vectors: const {},
      ),
    );
    // 在 A 尚未关闭完成前就切换到 C；C 打开之前必须等 A 完全关闭。
    final refreshC = service.refresh();
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(events, isNot(contains('open:mB')));
    closeA.complete();
    await refreshC;
    expect(events.indexOf('close-end:mA'), lessThan(events.indexOf('open:mB')));
    closeB.complete();

    // 验证 A -> B -> C 两条连续关闭都串联等待。
    final closeA2 = Completer<void>();
    final closeB2 = Completer<void>();
    final order = <String>[];
    final rapid = SearchIndexService(
      repository: EvidenceRepository(rig.db),
      initialClient: FixedEmbeddingClient(
        spec: const EmbeddingModelSpec(id: 'rA', dim: 4, provider: 'test'),
        vectors: const {},
      ),
      indexPath: '',
      storeOpener: (spec) async {
        final gate = switch (spec.id) {
          'rA' => closeA2.future,
          'rB' => closeB2.future,
          _ => Future<void>.value(),
        };
        return _DelayedCloseStore(MemoryVectorIndex(spec), () async {
          order.add('start:${spec.id}');
          await gate;
          order.add('end:${spec.id}');
        });
      },
    );
    addTearDown(rapid.close);
    await rapid.refresh();
    rapid.configure(
      client: FixedEmbeddingClient(
        spec: const EmbeddingModelSpec(id: 'rB', dim: 4, provider: 'test'),
        vectors: const {},
      ),
    );
    await Future<void>.delayed(Duration.zero);
    // 立即用新实例打开 rB（实际上等待 rA），再直接切到 rC；
    // 然后通过 closeA2 完成验证。
    final openR = rapid.refresh();
    closeA2.complete();
    await openR;
    rapid.configure(
      client: FixedEmbeddingClient(
        spec: const EmbeddingModelSpec(id: 'rC', dim: 4, provider: 'test'),
        vectors: const {},
      ),
    );
    final openRC = rapid.refresh();
    closeB2.complete();
    await openRC;
    expect(order, ['start:rA', 'end:rA', 'start:rB', 'end:rB']);
  });

  test('增量刷新对任意来源正文为空时都删除旧索引条目', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    final questionId =
        (await r.rig.db.rawQuery('SELECT id FROM question LIMIT 1'))
                .single['id']
            as String;
    final locator = (await r.repository.semanticSourceOfRow(
      'question',
      questionId,
    ))!.locator;
    expect(r.index.sourceKeys, contains(locator.sourceKey));

    await r.rig.db.execute('UPDATE question SET stem = ? WHERE id = ?', [
      '   ',
      questionId,
    ]);
    await r.service.refreshChanged([locator]);
    expect(r.index.sourceKeys, isNot(contains(locator.sourceKey)));
  });
}

class _DelayedCloseStore extends DirectVectorStore {
  _DelayedCloseStore(super.index, this._onClose);

  final Future<void> Function() _onClose;

  @override
  Future<void> close() async {
    await _onClose();
    await super.close();
  }
}
