import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/domain/rules/uuid_v5.dart';

import '../support/direct_vector_store.dart';
import '../support/fixed_embedding_client.dart';
import '../support/memory_vector_index.dart';
import '../support/test_db.dart';

/// 索引刷新的失败回退、降级与增量补写的用例。
///
/// 语料只放一页材料与一条讨论消息：材料页走“全文 + 向量”，讨论消息只走全文，
/// 这样可以用第几次 `writeSources` 失败来区分正文写入与向量写入两个阶段。

const _spec = EmbeddingModelSpec(
  id: 'fallback-embed',
  dim: 4,
  provider: 'test',
);
const _pageText = '熵是系统混乱程度的度量。';
const _addedPageText = '拉格朗日乘子法求极值。';
const _messageText = '熵增与时间箭头有关系吗';

Map<String, List<double>> _vectors() => {
  _pageText: [1, 0, 0, 0],
  _addedPageText: [0.2, 0.2, 0.2, 0.8],
  _messageText: [0, 1, 0, 0],
};

class _Repo extends EvidenceRepository {
  _Repo(super._db);

  int stampScans = 0;
  final dropKeys = <String>{};
  Completer<void>? bodyGate;

  @override
  Future<List<SemanticSourceStamp>> semanticSourceStamps() {
    stampScans++;
    return super.semanticSourceStamps();
  }

  @override
  Future<Map<String, SemanticSource>> semanticSourcesFor(
    List<SemanticLocator> locators,
  ) async {
    final gate = bodyGate;
    if (gate != null) await gate.future;
    final bodies = await super.semanticSourcesFor(locators);
    for (final key in dropKeys) {
      bodies.remove(key);
    }
    return bodies;
  }
}

/// 按第几次写入失败来注入异常：1 是全文阶段的讨论消息，2、3 是材料页的正文与向量。
class _FlakyStore extends DirectVectorStore {
  _FlakyStore(super.index);

  final failAtCall = <int>{};
  int writeCalls = 0;

  @override
  Future<int> writeSources(List<VectorSourceWrite> writes) async {
    writeCalls++;
    if (failAtCall.remove(writeCalls)) {
      throw StateError('测试里这次写入失败');
    }
    return super.writeSources(writes);
  }
}

/// 全文子查询返回一条没有定位的候选，用来验证回库核对前的来源过滤。
class _OrphanStore extends DirectVectorStore {
  _OrphanStore(super.index);

  @override
  Future<TextSearchResult> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  }) async => const TextSearchResult(
    hits: [
      StoredVector(
        sourceKey: 'material_page/orphan',
        chunk: 0,
        content: '',
        sourceVersion: 'v1',
        locator: null,
        distance: 0,
      ),
    ],
    entries: 1,
  );
}

class _DisposableClient extends FixedEmbeddingClient {
  _DisposableClient({required super.spec, required super.vectors});

  bool disposed = false;

  @override
  void dispose() => disposed = true;
}

class _Rig {
  _Rig({
    required this.rig,
    required this.repository,
    required this.index,
    required this.service,
    required this.materials,
    required this.conversations,
    required this.materialId,
    required this.client,
    required this.store,
  });

  final TestRig rig;
  final _Repo repository;
  final MemoryVectorIndex index;
  final SearchIndexService service;
  final MaterialRepository materials;
  final ConversationRepository conversations;
  final String materialId;
  final EmbeddingClient client;
  final _FlakyStore store;

  String get pageKey => EvidenceId.materialPage(materialId, 1).value;

  String get pageId => materialPageId(materialId, 1);

  Future<void> close() async {
    await service.close();
    await rig.close();
  }
}

Future<_Rig> _buildRig({
  EmbeddingClient Function(EmbeddingModelSpec spec)? clientFor,
  bool noClient = false,
  bool withFlakyStore = false,
  bool withOrphanStore = false,
  bool Function()? networkAllowed,
  bool Function(SemanticSource source)? canSend,
}) async {
  final rig = await openTestRig();
  final materials = MaterialRepository(rig.db);
  final conversations = ConversationRepository(rig.db);
  final materialId = await materials.create(title: '概率论讲义');
  await materials.addPage(
    materialId: materialId,
    pageNo: 1,
    content: _pageText,
  );
  final conversationId = await conversations.create(title: '熵与时间');
  await conversations.append(
    conversationId,
    role: MessageRole.user,
    content: _messageText,
  );
  final repository = _Repo(rig.db);
  // 没有嵌入模型时服务按纯文本 spec 打开集合，替身索引也要用同一份 spec。
  final index = MemoryVectorIndex(noClient ? textOnlyModelSpec : _spec);
  final client =
      clientFor?.call(_spec) ??
      FixedEmbeddingClient(spec: _spec, vectors: _vectors());
  final store = _FlakyStore(index);
  final service = SearchIndexService(
    repository: repository,
    initialClient: noClient ? null : client,
    indexPath: '',
    epoch: () async => '0',
    initialShareFilter: canSend,
    networkAllowed: networkAllowed,
    storeOpener: (_) async => withOrphanStore
        ? _OrphanStore(index)
        : withFlakyStore
        ? store
        : DirectVectorStore(index),
  );
  return _Rig(
    rig: rig,
    repository: repository,
    index: index,
    service: service,
    materials: materials,
    conversations: conversations,
    materialId: materialId,
    client: client,
    store: store,
  );
}

void main() {
  test('正文写入失败时把新来源记成失败，下一次刷新补写并抬高来源计数', () async {
    final r = await _buildRig(withFlakyStore: true);
    addTearDown(r.close);
    r.store.failAtCall.add(1);

    final first = await r.service.refresh();
    expect(first.failed, 1);
    expect(first.failure, IndexFailure.error);
    expect(first.textWritten, 1, reason: '讨论消息失败，材料页的正文照常写入');
    expect(first.embedded, 1);
    expect(r.index.sourceCount, 1, reason: '失败的新来源不抬高来源计数');
    expect(r.index.indexedSources([r.pageKey]), isNotEmpty);

    final retried = await r.service.refresh();
    expect(retried.failed, 0);
    expect(retried.failure, IndexFailure.none);
    expect(retried.textWritten, 1, reason: '只补写上一轮失败的讨论消息');
    expect(retried.skipped, 1, reason: '已经确认的材料页不再读正文');
    expect(r.index.sourceCount, 2);
    expect(r.service.lastRefresh, same(retried));
  });

  test('向量写入失败时正文仍可检索，下一次刷新只补算向量', () async {
    final r = await _buildRig(withFlakyStore: true);
    addTearDown(r.close);
    // 第 1 次写讨论消息的正文，第 2 次写材料页正文，第 3 次写材料页向量。
    r.store.failAtCall.add(3);

    final first = await r.service.refresh();
    expect(first.failed, 1);
    expect(first.textWritten, 2);
    expect(first.embedded, 0);
    var indexed = r.index.indexedSources([r.pageKey])[r.pageKey]!;
    expect(indexed.hasVector, isFalse);
    final keyword = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(
      keyword.hits.any((hit) => hit.identity == r.pageKey),
      isTrue,
      reason: '向量没有写进去时，正文已经立即可查',
    );

    final retried = await r.service.refresh();
    expect(retried.failed, 0);
    expect(retried.textWritten, 0);
    expect(retried.embedded, 1);
    indexed = r.index.indexedSources([r.pageKey])[r.pageKey]!;
    expect(indexed.hasVector, isTrue);
    expect(r.index.entryCount, 2);
  });

  test('来源在扫描之后被删除或读成空白时从保留集合去掉，索引条目一起清掉', () async {
    final scanned = await _buildRig();
    addTearDown(scanned.close);
    await scanned.service.refresh();
    expect(scanned.index.sourceCount, 2);

    // 强制重读正文，同时让两条来源都读不回来，模拟扫描之后被删除。
    scanned.repository.dropKeys.addAll([scanned.pageKey, 'message/missing']);
    final messageKeys = await _allMessageKeys(scanned.rig);
    scanned.repository.dropKeys
      ..clear()
      ..addAll([scanned.pageKey, ...messageKeys]);
    final pruned = await scanned.service.refresh(force: true);
    expect(pruned.failed, 0);
    expect(pruned.textWritten, 0);
    expect(pruned.removed, 2);
    expect(scanned.index.sourceCount, 0);

    // 正文只剩 ASCII 空白之外的字符（这里是不换行空格）时，Dart 的 trim 判空
    // 与扫描阶段的 SQL 口径不同，读回后按“不再是来源”处理。
    final blank = await _buildRig();
    addTearDown(blank.close);
    await blank.service.refresh();
    await updateRow(
      blank.rig.db,
      'material_page',
      {'content': '\u00a0', 'updated_at': '2026-12-22T01:00:00.000Z'},
      where: 'id = ?',
      whereArgs: [blank.pageId],
    );
    final messageId = (await _allMessageKeys(blank.rig)).single.split('/').last;
    await updateRow(
      blank.rig.db,
      'message',
      {'content': '\u00a0', 'updated_at': '2026-12-22T01:00:00.000Z'},
      where: 'id = ?',
      whereArgs: [messageId],
    );
    final emptied = await blank.service.refresh();
    expect(emptied.failed, 0);
    expect(emptied.textWritten, 0);
    expect(emptied.embedded, 0);
    expect(emptied.removed, 2);
    expect(blank.index.sourceCount, 0);
  });

  test('来源戳表损坏时按没有戳处理，重读正文后用有效戳表覆盖', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    r.index.setMeta('source_stamps', '这不是 JSON');

    final refreshed = await r.service.refresh();
    expect(refreshed.failed, 0);
    expect(refreshed.contentRead, 2, reason: '戳表损坏时重新读一遍正文');
    expect(refreshed.skipped, 2, reason: '正文版本没变，不重复写入');
    expect(refreshed.textWritten, 0);

    final stamps = jsonDecode(r.index.meta('source_stamps')!) as Map;
    expect(stamps.keys, containsAll([r.pageKey]));
    expect(stamps.keys, containsAll(await _allMessageKeys(r.rig)));
  });

  test('不允许联网时先按正文建好索引，允许之后只补算向量', () async {
    var allowed = false;
    final r = await _buildRig(networkAllowed: () => allowed);
    addTearDown(r.close);

    final degraded = await r.service.refresh(maxSources: 2);
    expect(degraded.failed, 1);
    expect(degraded.embedded, 0);
    expect(degraded.textWritten, 2);
    expect(degraded.sourceProblem, '请先阅读并同意用户须知与隐私政策');
    var indexed = r.index.indexedSources([r.pageKey])[r.pageKey]!;
    expect(indexed.hasVector, isFalse);
    final keywordOnly = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(keywordOnly.keywordOnly, isTrue);
    expect(keywordOnly.hits, isNotEmpty);

    allowed = true;
    final restored = await r.service.refresh();
    expect(restored.failed, 0);
    expect(restored.sourceProblem, isNull);
    expect(restored.embedded, 1);
    indexed = r.index.indexedSources([r.pageKey])[r.pageKey]!;
    expect(indexed.hasVector, isTrue);
  });

  test('增量刷新空列表直接返回，进行中的刷新合并后续请求并在结束后补跑全量', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    final scansBefore = r.repository.stampScans;

    final empty = await r.service.refreshChanged(const []);
    expect(empty.total, 0);
    expect(empty.failed, 0);
    expect(r.repository.stampScans, scansBefore, reason: '空列表不打开索引也不扫描');

    final pageSource = await r.repository.semanticSourceOfRow(
      'material_page',
      r.pageId,
    );
    r.repository.bodyGate = Completer<void>();
    final first = r.service.refreshChanged([pageSource!.locator]);
    final second = r.service.refreshChanged([pageSource.locator]);
    expect(identical(first, second), isTrue, reason: '并发的增量刷新共用同一次');
    r.repository.bodyGate!.complete();
    r.repository.bodyGate = null;
    final result = await first;
    expect(result.total, 1);

    // 第一次刷新结束时排队的补跑会再执行一次全量扫描，让漏掉的来源跟上。
    for (var i = 0; i < 50 && r.repository.stampScans == scansBefore; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(r.repository.stampScans, greaterThan(scansBefore));
  });

  test('增量刷新写正文失败时计入失败，重试同一来源后写入成功', () async {
    final r = await _buildRig(withFlakyStore: true);
    addTearDown(r.close);
    await r.service.refresh();

    final added = await r.materials.addPage(
      materialId: r.materialId,
      pageNo: 2,
      content: _addedPageText,
    );
    final source = await r.repository.semanticSourceOfRow(
      'material_page',
      added,
    );
    r.store.failAtCall.add(r.store.writeCalls + 1);
    final failed = await r.service.refreshChanged([source!.locator]);
    expect(failed.failed, 1);
    expect(failed.failure, IndexFailure.error);
    expect(r.index.indexedSources([source.locator.sourceKey]), isEmpty);

    final retried = await r.service.refreshChanged([source.locator]);
    expect(retried.failed, 0);
    expect(retried.textWritten, 1);
    expect(retried.embedded, 1);
    expect(r.index.indexedSources([source.locator.sourceKey]), isNotEmpty);
  });

  test('发送范围收紧时只去掉向量保留全文，放开后按需补回', () async {
    var sendable = true;
    final r = await _buildRig(canSend: (source) => sendable);
    addTearDown(r.close);
    await r.service.refresh();
    expect(r.index.indexedSources([r.pageKey])[r.pageKey]!.hasVector, isTrue);

    final client = r.client;
    sendable = false;
    r.service.configure(client: client, canSend: (source) => sendable);
    final pageSource = await r.repository.semanticSourceOfRow(
      'material_page',
      r.pageId,
    );
    final dropped = await r.service.refreshChanged([pageSource!.locator]);
    expect(dropped.failed, 0);
    expect(dropped.textWritten, 1);
    expect(dropped.embedded, 0);
    var indexed = r.index.indexedSources([r.pageKey])[r.pageKey]!;
    expect(indexed.hasVector, isFalse);
    final keyword = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(keyword.hits, isNotEmpty, reason: '去掉向量之后正文仍能按关键词命中');

    sendable = true;
    r.service.configure(client: client, canSend: (source) => sendable);
    final restored = await r.service.refreshChanged([pageSource.locator]);
    expect(restored.failed, 0);
    expect(restored.embedded, 1);
    indexed = r.index.indexedSources([r.pageKey])[r.pageKey]!;
    expect(indexed.hasVector, isTrue);
  });

  test('没有定位的候选在回库核对前被剔除，不会进入结果', () async {
    final r = await _buildRig(withOrphanStore: true);
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(
      result.hits.map((hit) => hit.identity),
      isNot(contains('material_page/orphan')),
    );
    expect(result.timings.verifiedOut, 1);
  });

  test('未配置嵌入模型时只写全文，规模信息按未配置返回', () async {
    final r = await _buildRig(noClient: true);
    addTearDown(r.close);
    expect(r.service.configured, isFalse);

    final stats = await r.service.stats();
    expect(stats.configured, isFalse);
    expect(stats.entries, 0);
    expect(stats.modelKey, '');

    final refreshed = await r.service.refresh();
    expect(refreshed.failed, 0);
    expect(refreshed.textWritten, 2);
    expect(refreshed.embedded, 2, reason: '没有嵌入时文本写入数按已处理来源计');
    final result = await r.service.search(
      _messageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.hits, isNotEmpty);
    expect(result.keywordOnly, isFalse);
  });

  test('关闭之后配置新客户端只释放它，不再打开索引', () async {
    final r = await _buildRig();
    addTearDown(r.rig.close);
    final replacement = _DisposableClient(spec: _spec, vectors: _vectors());
    await r.service.close();

    r.service.configure(client: replacement);
    expect(replacement.disposed, isTrue);
    expect(r.service.configured, isFalse);
  });
}

/// 讨论消息的来源键：`message/<id>`，只用来在测试里锁定来源。
Future<List<String>> _allMessageKeys(TestRig rig) async {
  final rows = await selectRows(rig.db, 'message', where: 'deleted_at IS NULL');
  return [for (final row in rows) 'message/${row['id']}'];
}
