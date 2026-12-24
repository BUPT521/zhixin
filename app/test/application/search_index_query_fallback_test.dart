import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/application/search_index_service.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/evidence_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/vector/vector_index.dart';
import 'package:zhixin/data/vector/vector_store.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/rules/embedding.dart';

import '../support/direct_vector_store.dart';
import '../support/fixed_embedding_client.dart';
import '../support/memory_vector_index.dart';
import '../support/service_runtime.dart';
import '../support/test_db.dart';

/// 检索与原生混合查询的失败、取消与降级分支。
///
/// 数据同样只有一页材料与一条讨论消息，检索结果按来源键核对。

const _spec = EmbeddingModelSpec(id: 'query-embed', dim: 4, provider: 'test');
const _otherSpec = EmbeddingModelSpec(
  id: 'other-embed',
  dim: 4,
  provider: 'test',
);
const _pageText = '熵是系统混乱程度的度量。';
const _messageText = '熵增与时间箭头有关系吗';

Map<String, List<double>> _vectors() => {
  _pageText: [1, 0, 0, 0],
  _messageText: [0, 1, 0, 0],
};

class _Repo extends EvidenceRepository {
  _Repo(super._db);

  Object? verifyError;
  void Function()? onVerify;

  @override
  Future<({List<EvidenceHit> hits, int rejected})> verify(
    List<EvidenceHit> candidates, {
    required EvidenceScope scope,
    required int limit,
  }) {
    onVerify?.call();
    final error = verifyError;
    if (error != null) return Future.error(error);
    return super.verify(candidates, scope: scope, limit: limit);
  }
}

/// 按需在检索或关闭上失败的存储替身。
class _BrokenStore extends DirectVectorStore {
  _BrokenStore(super.index);

  Object? textError;
  Object? hybridError;
  Object? vectorError;
  Object? closeError;
  Duration textDelay = Duration.zero;
  Duration hybridDelay = Duration.zero;
  Duration vectorDelay = Duration.zero;
  void Function()? onTextSearch;
  void Function()? onHybridSearch;

  @override
  Future<TextSearchResult> searchText(
    String text, {
    int k = 20,
    VectorPrefilter? prefilter,
    bool includeContent = true,
  }) async {
    if (textDelay > Duration.zero) await Future<void>.delayed(textDelay);
    onTextSearch?.call();
    final error = textError;
    if (error != null) throw error;
    return super.searchText(
      text,
      k: k,
      prefilter: prefilter,
      includeContent: includeContent,
    );
  }

  @override
  Future<List<StoredVector>> searchHybrid(
    String text,
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) async {
    if (hybridDelay > Duration.zero) await Future<void>.delayed(hybridDelay);
    onHybridSearch?.call();
    final error = hybridError;
    if (error != null) throw error;
    return super.searchHybrid(text, query, k: k, prefilter: prefilter);
  }

  @override
  Future<List<StoredVector>> search(
    List<double> query, {
    int k = 20,
    VectorPrefilter? prefilter,
  }) async {
    if (vectorDelay > Duration.zero) await Future<void>.delayed(vectorDelay);
    final error = vectorError;
    if (error != null) throw error;
    return super.search(query, k: k, prefilter: prefilter);
  }

  @override
  Future<void> close() async {
    final error = closeError;
    if (error != null) throw error;
    return super.close();
  }
}

/// 查询嵌入发出之后就取消这次检索，用来验证取消分支先于失败分支。
///
/// 只是查询用途才取消：刷新写索引时也用同一个客户端，若在文档用途里取消，
/// 检索会在进入两路查询之前就按取消返回，测不到嵌入过程中的取消。
class _CancelDuringEmbedClient extends EmbeddingClient {
  _CancelDuringEmbedClient(this.inner, this.token, {this.fail = false});

  final EmbeddingClient inner;
  final IndexCancelToken Function() token;
  final bool fail;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    if (purpose == EmbeddingPurpose.query) token().cancel();
    if (fail) throw const EmbeddingUnavailable('测试里查询向量没有取到');
    return inner.embed(text, purpose: purpose);
  }

  @override
  void dispose() {}
}

/// 查询嵌入直接报错、不取消检索的替身。
class _FailingEmbedClient extends EmbeddingClient {
  _FailingEmbedClient(this.inner);

  final EmbeddingClient inner;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async => throw const EmbeddingUnavailable('测试里查询向量没有取到');

  @override
  void dispose() {}
}

/// 查询嵌入超时的替身：等过检索预算再返回。
class _SlowEmbedClient extends EmbeddingClient {
  _SlowEmbedClient(this.inner);

  final EmbeddingClient inner;

  @override
  EmbeddingModelSpec get spec => inner.spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    if (purpose == EmbeddingPurpose.query) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    return inner.embed(text, purpose: purpose);
  }

  @override
  void dispose() {}
}

class _Rig {
  _Rig({
    required this.rig,
    required this.repository,
    required this.index,
    required this.service,
    required this.materialId,
    required this.store,
  });

  final TestRig rig;
  final _Repo repository;
  final MemoryVectorIndex index;
  final SearchIndexService service;
  final String materialId;
  final _BrokenStore store;

  Future<void> close() async {
    try {
      await service.close();
    } catch (_) {
      // 关闭失败的用例已经断言过诊断记录，收尾不再重复抛出。
    }
    await rig.close();
  }
}

Future<_Rig> _buildRig({
  EmbeddingClient? client,
  bool nativeHybrid = false,
  bool networkAllowed = true,
  String? indexPath,
  Duration queryTimeout = const Duration(seconds: 2),
  ModelFailureRecorder? recordFailure,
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
  final index = MemoryVectorIndex(_spec);
  final store = _BrokenStore(index);
  final service = SearchIndexService(
    repository: repository,
    initialClient:
        client ?? FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
    indexPath: indexPath ?? '',
    epoch: () async => '0',
    networkAllowed: () => networkAllowed,
    queryTimeout: queryTimeout,
    nativeHybrid: nativeHybrid,
    recordFailure: recordFailure,
    storeOpener: (_) async => store,
  );
  return _Rig(
    rig: rig,
    repository: repository,
    index: index,
    service: service,
    materialId: materialId,
    store: store,
  );
}

void main() {
  test('取消标记与结果分类的只读判断', () {
    final token = IndexCancelToken();
    expect(token.cancelled, isFalse);
    token.cancel();
    expect(token.cancelled, isTrue);

    const semanticOnly = IndexResult(textFailure: IndexFailure.timeout);
    expect(semanticOnly.usable, isTrue);
    expect(semanticOnly.semanticOnly, isTrue);
    expect(semanticOnly.keywordOnly, isFalse);

    const keywordOnly = IndexResult(embedFailure: IndexFailure.notConfigured);
    expect(keywordOnly.keywordOnly, isTrue);
    expect(keywordOnly.semanticOnly, isFalse);
    expect(keywordOnly.usable, isTrue);

    const empty = IndexResult();
    expect(empty.usable, isTrue);
    expect(empty.keywordOnly, isFalse);
    expect(empty.semanticOnly, isFalse);
  });

  test('回答上下文没有范围时不打开索引，直接给出空结果', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.answer(),
    );
    expect(result.hits, isEmpty);
    expect(result.failure, IndexFailure.none);
    expect(result.entries, 0);
  });

  test('查询嵌入报错之前已经取消时按取消返回，不再退回关键词', () async {
    final token = IndexCancelToken();
    final r = await _buildRig(
      client: _CancelDuringEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        () => token,
        fail: true,
      ),
    );
    addTearDown(r.close);
    await r.service.refresh();
    r.store.textError = null;

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
      cancelToken: token,
    );
    expect(result.failure, IndexFailure.cancelled);
    expect(result.hits, isEmpty);
  });

  test('查询嵌入返回之前已经取消时按取消返回，不等待两路结果', () async {
    final token = IndexCancelToken();
    final r = await _buildRig(
      client: _CancelDuringEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        () => token,
      ),
    );
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
      cancelToken: token,
    );
    expect(result.failure, IndexFailure.cancelled);
  });

  test('原生混合路径在查询嵌入取消时同样按取消返回', () async {
    final token = IndexCancelToken();
    final r = await _buildRig(
      nativeHybrid: true,
      client: _CancelDuringEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        () => token,
      ),
    );
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
      cancelToken: token,
    );
    expect(result.failure, IndexFailure.cancelled);
  });

  test('查询嵌入超时或报错时只按关键词返回', () async {
    final slow = await _buildRig(
      client: _SlowEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      ),
      queryTimeout: const Duration(milliseconds: 50),
    );
    addTearDown(slow.close);
    await slow.service.refresh();
    final timedOut = await slow.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(timedOut.usable, isTrue);
    expect(timedOut.embedFailure, IndexFailure.timeout);
    expect(timedOut.keywordOnly, isTrue);

    final down = await _buildRig(
      client: _CancelDuringEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        () => IndexCancelToken(),
        fail: true,
      ),
    );
    addTearDown(down.close);
    await down.service.refresh();
    final failed = await down.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(failed.usable, isTrue);
    expect(failed.embedFailure, IndexFailure.error);
    expect(failed.keywordOnly, isTrue);
    expect(failed.hits, isNotEmpty);
  });

  for (final native in [false, true]) {
    test('回库核对期间取消，不返回旧命中或误报失败（原生混合 $native）', () async {
      final r = await _buildRig(nativeHybrid: native);
      addTearDown(r.close);
      await r.service.refresh();
      const scope = EvidenceScope.userAll();
      for (final error in [
        null,
        StateError('核对失败'),
        TimeoutException('核对超时'),
      ]) {
        final token = IndexCancelToken();
        r.repository.onVerify = token.cancel;
        r.repository.verifyError = error;
        final result = await r.service.search(
          _pageText,
          scope: scope,
          cancelToken: token,
        );
        expect(token.cancelled, isTrue);
        expect(result.failure, IndexFailure.cancelled);
        expect(result.hits, isEmpty);
      }
      r.repository.onVerify = null;
      r.repository.verifyError = null;
      expect(
        (await r.service.search(_pageText, scope: scope)).hits,
        isNotEmpty,
      );
    });
  }

  test('原生混合查询期间取消，失败后不再发起关键词查询', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();
    final token = IndexCancelToken();
    var textQueries = 0;
    r.store.onHybridSearch = token.cancel;
    r.store.hybridError = StateError('混合查询失败');
    r.store.onTextSearch = () => textQueries++;
    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
      cancelToken: token,
    );
    expect(result.failure, IndexFailure.cancelled);
    expect(textQueries, 0);
  });

  test('回库核对超时或报错时整次检索按失败返回，交给字面匹配兜底', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();

    r.repository.verifyError = TimeoutException('测试里核对超时');
    final timedOut = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(timedOut.failure, IndexFailure.timeout);
    expect(timedOut.hits, isEmpty);

    r.repository.verifyError = StateError('测试里核对报错');
    final failed = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(failed.failure, IndexFailure.error);
    expect(failed.hits, isEmpty);
  });

  test('存储句柄标记为已关闭时丢弃句柄，向量一路照常返回', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    r.store.textError = const VectorStoreClosedException();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.textFailure, IndexFailure.error);
    expect(result.vectorFailure, IndexFailure.none);
    expect(result.hits, isNotEmpty);
  });

  test('原生混合查询失败时退回全文，两路都失败时整次检索判为失败', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();

    r.store.hybridError = StateError('测试里混合查询失败');
    final fallback = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(fallback.usable, isTrue);
    expect(fallback.vectorFailure, IndexFailure.error);
    expect(fallback.hits, isNotEmpty, reason: '混合查询失败后仍按全文一路返回');

    r.store.hybridError = TimeoutException('测试里混合查询超时');
    final timedOutHybrid = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(timedOutHybrid.usable, isTrue);
    expect(timedOutHybrid.vectorFailure, IndexFailure.timeout);

    r.store.hybridError = StateError('测试里混合查询失败');
    r.store.textError = StateError('测试里全文一路失败');
    final bothDown = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(bothDown.failure, IndexFailure.error);
    expect(bothDown.textFailure, IndexFailure.error);
    expect(bothDown.vectorFailure, IndexFailure.error);
    expect(bothDown.hits, isEmpty);
  });

  test('原生混合查询用尽检索预算时两条路都判超时', () async {
    final r = await _buildRig(
      nativeHybrid: true,
      queryTimeout: const Duration(milliseconds: 80),
    );
    addTearDown(r.close);
    await r.service.refresh();
    r.store.hybridDelay = const Duration(milliseconds: 300);

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    // 混合查询把预算用完之后，退回全文的那一路只剩零预算，同样按超时收尾。
    expect(result.usable, isFalse);
    expect(result.failure, IndexFailure.timeout);
    expect(result.vectorFailure, IndexFailure.timeout);
    expect(result.textFailure, IndexFailure.timeout);
    expect(result.hits, isEmpty);
  });

  test('换模型时关闭旧句柄失败只记一次诊断，不再抛出', () async {
    final recorded = <String>[];
    final r = await _buildRig(
      recordFailure: (error, stack, {required String kind}) {
        recorded.add('$kind|$error');
      },
    );
    addTearDown(r.close);
    await r.service.refresh();
    r.store.closeError = StateError('测试里关闭旧句柄失败');

    r.service.configure(
      client: FixedEmbeddingClient(spec: _otherSpec, vectors: _vectors()),
    );
    for (var i = 0; i < 50 && recorded.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(recorded, hasLength(1));
    expect(recorded.single, contains('semantic_index'));
    expect(recorded.single, contains('关闭旧索引失败'));
  });

  test('刷新之后再读规模直接复用已打开的句柄', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    final refreshed = await r.service.refresh();
    expect(refreshed.textWritten, 2);

    final stats = await r.service.stats();
    expect(stats.configured, isTrue);
    expect(stats.entries, r.index.entryCount);
    expect(stats.sources, r.index.sourceCount);
    expect(stats.modelKey, _spec.indexKey);
    expect(stats.lastRefresh, same(refreshed));
  });

  test('原生混合路径取不到查询向量时只走全文', () async {
    final r = await _buildRig(
      nativeHybrid: true,
      client: _FailingEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
      ),
    );
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.embedFailure, IndexFailure.error);
    expect(result.hits, isNotEmpty);
  });

  test('两路查询期间配置变化时放弃已经拿到的候选', () async {
    final r = await _buildRig();
    addTearDown(r.close);
    await r.service.refresh();
    // 全文这一路往回读的时候配置被改掉：已经拿到的候选不再交付。
    r.store.onTextSearch = r.service.invalidatePending;

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.failure, IndexFailure.cancelled);
    expect(result.hits, isEmpty);
  });

  test('原生混合查询期间配置变化时放弃这次检索', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();
    r.store.onHybridSearch = r.service.invalidatePending;
    r.store.hybridError = StateError('测试里混合查询失败');

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.failure, IndexFailure.cancelled);
  });

  test('原生混合路径回库核对失败时整次检索按失败返回', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();

    r.repository.verifyError = TimeoutException('测试里核对超时');
    final timedOut = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(timedOut.failure, IndexFailure.timeout);

    r.repository.verifyError = StateError('测试里核对报错');
    final failed = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(failed.failure, IndexFailure.error);
  });

  test('原生混合路径查询嵌入报错之前已经取消时按取消返回', () async {
    final token = IndexCancelToken();
    final r = await _buildRig(
      nativeHybrid: true,
      client: _CancelDuringEmbedClient(
        FixedEmbeddingClient(spec: _spec, vectors: _vectors()),
        () => token,
        fail: true,
      ),
    );
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
      cancelToken: token,
    );
    expect(result.failure, IndexFailure.cancelled);
  });

  test('原生混合路径退回全文时配置变化同样放弃这次检索', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();
    r.store.hybridError = StateError('测试里混合查询失败');
    r.store.textError = StateError('测试里全文一路失败');
    r.store.onTextSearch = r.service.invalidatePending;

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.failure, IndexFailure.cancelled);
  });

  test('向量子查询超出检索预算时只返回关键词候选', () async {
    final r = await _buildRig(queryTimeout: const Duration(milliseconds: 80));
    addTearDown(r.close);
    await r.service.refresh();
    r.store.vectorDelay = const Duration(milliseconds: 300);

    final result = await r.service.search(
      _pageText,
      scope: const EvidenceScope.userAll(),
    );
    expect(result.usable, isTrue);
    expect(result.vectorFailure, IndexFailure.timeout);
    expect(result.textFailure, IndexFailure.none);
    expect(result.hits, isNotEmpty);
  });

  test('材料范围内的检索按预过滤走混合查询', () async {
    final r = await _buildRig(nativeHybrid: true);
    addTearDown(r.close);
    await r.service.refresh();

    final result = await r.service.search(
      _pageText,
      scope: EvidenceScope.userMaterial(r.materialId),
    );
    expect(result.usable, isTrue);
    expect(result.hits, isNotEmpty);
    expect(
      result.hits.every((hit) => hit.location.materialId == r.materialId),
      isTrue,
    );
  });
}
