import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../data/db/drift/queries/evidence_scope.dart';
import '../data/repository/evidence_repository.dart';
import '../data/vector/embedding_codec.dart';
import '../data/vector/vector_index.dart';
import '../data/vector/vector_store.dart';
import '../data/vector/vector_store_isolate.dart';
import '../domain/models/evidence.dart';
import '../domain/rules/embedding.dart';
import '../domain/rules/query_shape.dart';
import '../domain/rules/search_terms.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';
import 'embedding_batch.dart';
import 'embedding_client.dart';
import 'search_index_fusion.dart';
import 'service_runtime.dart';

part 'search_index_refresh.dart';

/// 索引检索不可用的原因；失败时调用方继续使用字面命中。
enum IndexFailure { none, notConfigured, timeout, cancelled, error }

/// 一次索引检索的结果；[hits] 已经按业务记录核对过版本与范围。
class IndexResult {
  const IndexResult({
    this.hits = const [],
    this.failure = IndexFailure.none,
    this.embedFailure = IndexFailure.none,
    this.embeddingProblem,
    this.vectorFailure = IndexFailure.none,
    this.textFailure = IndexFailure.none,
    this.timings = const EvidenceTimings(),
    this.entries = 0,
  });

  final List<EvidenceHit> hits;
  final IndexFailure failure;

  /// 查询向量没有取到时的原因；此时仍由同一集合的全文检索给出关键词结果。
  final IndexFailure embedFailure;
  final EmbeddingSourceUnavailable? embeddingProblem;

  /// 向量子查询失败时的原因；此时仍由全文子查询给出关键词结果。
  final IndexFailure vectorFailure;

  /// 全文子查询失败时的原因；此时若向量子查询完成，仍返回语义候选。
  final IndexFailure textFailure;

  final EvidenceTimings timings;
  final int entries;

  bool get usable => failure == IndexFailure.none;

  /// 本次只按关键词：没有配置嵌入、查询向量未取到或向量子查询失败。
  bool get keywordOnly =>
      embedFailure != IndexFailure.none || vectorFailure != IndexFailure.none;

  /// 本次只按语义：全文子查询失败，向量这一路仍给出了结果。
  bool get semanticOnly => usable && textFailure != IndexFailure.none;
}

/// 索引更新一次的结果，后台更新与界面提示共用。
class IndexRefreshResult {
  const IndexRefreshResult({
    this.embedded = 0,
    this.textWritten = 0,
    this.skipped = 0,
    this.lateSkipped = 0,
    this.failed = 0,
    this.removed = 0,
    this.total = 0,
    this.failure = IndexFailure.none,
    this.embedMs = 0,
    this.writeMs = 0,
    this.cleanupMs = 0,
    this.flushMs = 0,
    this.optimizeMs = 0,
    this.optimized = false,
    this.scanned = 0,
    this.contentRead = 0,
    this.chunked = 0,
    this.cleared = 0,
    this.sourceProblem,
    this.canPurchasePoints = false,
  });

  final int embedded;
  final int textWritten;
  final int skipped;
  final int lateSkipped;
  final int failed;
  final int removed;
  final int total;
  final IndexFailure failure;
  final int embedMs;
  final int writeMs;

  /// 收尾总耗时里刷盘与合并段各自占用的时间；[optimized] 表示这一轮执行了整理。
  final int cleanupMs;
  final int flushMs;
  final int optimizeMs;
  final bool optimized;

  /// 本轮读到的来源数、实际做过分块的来源数与整库清空次数。
  final int scanned;

  /// 本轮实际读取了正文的来源数；轻量版本戳没有变化的来源不计入。
  final int contentRead;
  final int chunked;
  final int cleared;
  final String? sourceProblem;
  final bool canPurchasePoints;
}

/// 取消标记：查询开始后界面关闭或用户离开，不再等待嵌入结果。
class IndexCancelToken {
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// 统一检索索引服务：单个 zvec 文档混合 collection（ADR-0124 决定第 1 条）。
///
/// 未配置嵌入模型时使用纯文本 schema 仅写入全文与标量预过滤字段；启用嵌入模型后，
/// 在同一个 collection 与后台 isolate 内同时写入全文与向量，查询时并行触发
/// 全文与向量两路召回并在应用层融合，再经 [EvidenceRepository.verify] 回库核对
/// 范围与版本。只有材料页、题干与参考解法写入向量，讨论消息与已提交作答始终
/// 只保留全文与标量字段。
class SearchIndexService {
  /// [initialShareFilter] 只按来源定位判断是否外发；内容未变的来源刷新时不再
  /// 读取正文，回调收到的 [SemanticSource.content] 为空串，不能依赖正文判断。
  SearchIndexService({
    required this.repository,
    EmbeddingClient? initialClient,
    required this.indexPath,
    this.indexLogPath,
    this.epoch,
    this.clock = systemClock,
    bool Function(SemanticSource source)? initialShareFilter,
    this.queryTimeout = const Duration(seconds: 4),
    Future<VectorStore> Function(EmbeddingModelSpec spec)? storeOpener,
    this.recordFailure,
    this.shareSignature,
    bool Function()? networkAllowed,
    this.nativeHybrid = false,
  }) : _client = initialClient,
       _canSend = initialShareFilter,
       _openStoreOverride = storeOpener,
       _allowNetwork = networkAllowed;

  static const int _refreshWindowChunks = 96;
  static const int _refreshWindowSources = 32;
  static const int _refreshWindowBytes = 1024 * 1024;
  static const int _refreshWindowVectorBytes = 4 * 1024 * 1024;

  final EvidenceRepository repository;

  EmbeddingClient? _client;

  /// 可发送范围过滤：只应依据来源定位判断；刷新跳过正文读取时传入的来源正文
  /// 为空串，版本可能取自索引里的已有记录。来源类型白名单在刷新服务里统一
  /// 判断，不依赖这个回调是否覆盖。
  bool Function(SemanticSource source)? _canSend;
  final String indexPath;
  final String? indexLogPath;
  final ModelFailureRecorder? recordFailure;

  EmbeddingClient? get client => _client;
  bool Function(SemanticSource source)? get canSend => _canSend;

  final Future<String> Function()? epoch;
  final Clock clock;
  final Duration queryTimeout;
  final Future<VectorStore> Function(EmbeddingModelSpec spec)?
  _openStoreOverride;
  final String Function()? shareSignature;
  final bool Function()? _allowNetwork;

  /// 是否启用原生 MultiQuery 融合路径做检索对照；默认仍走向量/全文两路并行
  /// 加应用层 RRF，只有测量后再决定是否切换。
  ///
  /// 原生一路不返回命中来自哪条子查询，因此这个对照路径暂不标 `semantic`；
  /// 候选顺序、分数与回库核对结果仍与默认路径同一口径。
  final bool nativeHybrid;

  bool get _canUseNetwork => _allowNetwork?.call() ?? true;

  final _StoreHandle _storeHandle = _StoreHandle();
  Future<void>? _closing;
  Future<void>? _releasing;
  Future<void>? _retiring;
  int _generation = 0;
  bool _closed = false;
  IndexRefreshResult? _lastRefresh;
  Future<IndexRefreshResult>? _refreshing;
  bool _catchUpPending = false;
  String? _lastQueryFailure;

  IndexRefreshResult? get lastRefresh => _lastRefresh;
  bool get configured => client != null;
  bool get closed => _closed;

  /// 单一混合 collection 的根目录。
  String get documentIndexDirectory =>
      p.join(indexPath, documentCollectionDirectoryName);

  EmbeddingModelSpec get _activeSpec => client?.spec ?? textOnlyModelSpec;

  /// 换用嵌入模型或切换开关时，关闭旧 collection；下次使用按新 spec 打开并重建。
  void configure({
    EmbeddingClient? client,
    bool Function(SemanticSource source)? canSend,
  }) {
    if (_closed) {
      client?.dispose();
      return;
    }
    final current = _client;
    final previousModel = current?.spec.indexKey ?? textOnlyModelSpec.indexKey;
    final nextModel = client?.spec.indexKey ?? textOnlyModelSpec.indexKey;
    if (!identical(current, client) || !identical(_canSend, canSend)) {
      _invalidateOperations();
    }
    if (current != null && !identical(current, client)) current.dispose();
    _client = client;
    _canSend = canSend;
    final existing = _storeHandle.store;
    final pendingOpen = _storeHandle.opening;
    if (existing != null && existing.spec.indexKey != nextModel) {
      _storeHandle.store = null;
      // 旧查询可能永不返回，关闭不能再排到查询后面。新模型仍需等旧句柄释放。
      final previousRetiring = _retiring;
      _retiring = Future<void>(() async {
        await previousRetiring;
        await _storeHandle.waitForWrites();
        try {
          await existing.close();
        } catch (error, stack) {
          _recordQueryFailure('关闭旧索引失败', error, stack);
        }
      });
    } else if (pendingOpen != null && pendingOpen.specKey != nextModel) {
      _storeHandle.opening = null;
      final previousRetiring = _retiring;
      _retiring = Future<void>(() async {
        await previousRetiring;
        await _storeHandle.waitForWrites();
        try {
          final opened = await pendingOpen.future;
          if (opened.spec.indexKey != nextModel) await opened.close();
        } catch (_) {
          // 过期打开失败时没有需要关闭的句柄。
        }
      });
    }
    if (previousModel != nextModel) _lastRefresh = null;
  }

  void _invalidateOperations() {
    _generation++;
    _refreshing = null;
  }

  /// 使在途刷新与检索结果失效，同时不破坏已打开或正在关闭的向量存储句柄。
  void invalidatePending() {
    _generation++;
    _refreshing = null;
    _catchUpPending = false;
  }

  void _requireCurrent(int generation) {
    if (_closed) throw const VectorStoreClosedException();
    if (generation != _generation) {
      throw const EmbeddingUnavailable('检索索引的配置或内容已经变更');
    }
  }

  Future<T> _useStore<T>(
    int generation,
    Future<T> Function() use, {
    bool write = false,
  }) => _storeHandle.run(() {
    _requireCurrent(generation);
    return use();
  }, write: write);

  Future<VectorStore> _requireStore(
    int generation,
    EmbeddingModelSpec spec,
  ) async {
    _requireCurrent(generation);
    // 换库期间，设置页统计等不经过数据库读锁的请求也不能重开同一路径。
    if (_releasing != null) throw const VectorStoreClosedException();
    final current = _storeHandle.store;
    if (current != null &&
        !current.closed &&
        current.spec.indexKey == spec.indexKey) {
      return current;
    }
    final retiring = _retiring;
    if (retiring != null) {
      await retiring;
      _requireCurrent(generation);
    }
    final pending = _storeHandle.opening;
    if (pending != null &&
        pending.generation == generation &&
        pending.specKey == spec.indexKey) {
      final store = await pending.future;
      _requireCurrent(generation);
      if (store.spec.indexKey == spec.indexKey && !store.closed) {
        return store;
      }
    }
    final future = _storeHandle.run(() async {
      _requireCurrent(generation);
      final existing = _storeHandle.store;
      if (existing != null &&
          !existing.closed &&
          existing.spec.indexKey == spec.indexKey) {
        return existing;
      }
      if (existing != null) {
        _storeHandle.store = null;
        await existing.close();
      }
      final opener = _openStoreOverride;
      final store = opener != null
          ? await opener(spec)
          : await IsolateVectorStore.open(
              path: documentIndexDirectory,
              spec: spec,
              logDirectory: indexLogPath,
              onRebuild: _recordRebuild,
            );
      if (generation != _generation) {
        await store.close();
        _requireCurrent(generation);
      }
      _storeHandle.store = store;
      return store;
    });
    final opening = _PendingOpen(generation, spec.indexKey, future);
    _storeHandle.opening = opening;
    try {
      final store = await future;
      _requireCurrent(generation);
      return store;
    } finally {
      if (identical(_storeHandle.opening, opening)) {
        _storeHandle.opening = null;
      }
    }
  }

  void _recordRebuild(String reason) {
    final record = recordFailure;
    if (record == null) return;
    record(_IndexRebuilt(reason), null, kind: 'semantic_index');
  }

  void _recordQueryFailure(String reason, Object error, StackTrace stack) {
    final record = recordFailure;
    if (record == null) return;
    final text = '$reason：$error';
    if (_lastQueryFailure == text) return;
    _lastQueryFailure = text;
    record(_QueryFailed(reason, error), stack, kind: 'semantic_index');
  }

  Future<IndexRefreshResult> refresh({int? maxSources, bool force = false}) {
    final running = _refreshing;
    if (running != null) {
      _catchUpPending = true;
      return running;
    }
    final future = _refresh(_generation, maxSources: maxSources, force: force);
    _refreshing = future;
    return future;
  }

  /// 只处理提交回调带来的这些来源，供业务写入后的增量更新使用。
  ///
  /// 调用方负责把行标识解析成定位；真正写库前仍按当前记录复核版本，源已不存在
  /// 就删除对应条目。索引还未建立、数据代次变化、可发送范围变化或定位解析有
  /// 缺口时，[refreshChanged] 退回一次全量刷新。来源戳表只在全量刷新里维护，
  /// 增量写成功后下一次全量核对会顺手补上对应戳。
  Future<IndexRefreshResult> refreshChanged(
    Iterable<SemanticLocator> locators,
  ) {
    final changed = <String, SemanticLocator>{
      for (final locator in locators) locator.sourceKey: locator,
    }.values.toList(growable: false);
    if (changed.isEmpty) {
      return Future<IndexRefreshResult>.value(const IndexRefreshResult());
    }
    final running = _refreshing;
    if (running != null) {
      _catchUpPending = true;
      return running;
    }
    final future = _refreshChanged(_generation, changed);
    _refreshing = future;
    return future;
  }

  bool _queryCurrent(int generation, IndexCancelToken? token) =>
      !_closed && generation == _generation && token?.cancelled != true;

  /// 在同一索引内查全文和可用向量，再回库核对范围与版本。
  /// 普通查找只使用本机计算。限制本次查询不更换索引，也不改变其他请求的设置。
  Future<IndexResult> search(
    String query, {
    required EvidenceScope scope,
    int limit = 6,
    Duration? timeout,
    IndexCancelToken? cancelToken,
    bool localOnly = false,
  }) async {
    final activeClient = client;
    final embedding = localOnly && activeClient?.usesNetwork == true
        ? null
        : activeClient;
    if (nativeHybrid && embedding != null) {
      return _searchNativeHybrid(
        query,
        scope: scope,
        limit: limit,
        timeout: timeout,
        cancelToken: cancelToken,
      );
    }
    final spec = _activeSpec;
    final generation = _generation;
    final effectiveTimeout = timeout ?? queryTimeout;
    final total = Stopwatch()..start();
    if (cancelToken?.cancelled == true) {
      return const IndexResult(failure: IndexFailure.cancelled);
    }
    if (scope.isAnswerContext &&
        scope.goalId == null &&
        scope.questionId == null &&
        scope.conversationId == null &&
        scope.attachedMaterialIds.isEmpty &&
        scope.broughtIdentities.isEmpty) {
      return const IndexResult();
    }
    final prefilter = vectorPrefilterFor(scope);
    final candidateLimit = prefilter == null
        ? (scope.limitsToAll ? limit * 4 : limit * 20)
        : limit * 8;
    final k = math.min(400, math.max(limit, candidateLimit));
    final indexStarted = Stopwatch()..start();

    // 用户主动按意思找时仍用原问句生成向量，全文和摘要沿用本机查找的实词。
    final keywords = scope.isUserSearch
        ? shapeQuery(query).libraryKeywords
        : query;
    final textFuture = _textCandidates(
      generation: generation,
      spec: spec,
      query: ftsQuery(keywords),
      k: k,
      prefilter: prefilter,
    );

    final embedStarted = Stopwatch()..start();
    List<double>? vector;
    var embedFailure = IndexFailure.none;
    EmbeddingSourceUnavailable? embeddingProblem;
    Future<({List<StoredVector> hits, Object? error, StackTrace? stack})>?
    vectorResult;
    if (embedding != null && embedding.usesNetwork && !_canUseNetwork) {
      embedFailure = IndexFailure.error;
    } else if (embedding != null) {
      try {
        vector = await embedding
            .embed(query, purpose: EmbeddingPurpose.query)
            .timeout(effectiveTimeout);
      } catch (error) {
        if (generation != _generation || cancelToken?.cancelled == true) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedStarted.elapsedMilliseconds,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        }
        if (error is EmbeddingSourceUnavailable) embeddingProblem = error;
        embedFailure = error is TimeoutException
            ? IndexFailure.timeout
            : IndexFailure.error;
      }
      if (cancelToken?.cancelled == true || generation != _generation) {
        return IndexResult(
          failure: IndexFailure.cancelled,
          timings: EvidenceTimings(
            embedMs: embedStarted.elapsedMilliseconds,
            totalMs: total.elapsedMilliseconds,
          ),
        );
      }
      final queryVector = vector;
      if (queryVector != null) {
        vectorResult = _vectorCandidates(
          generation: generation,
          spec: spec,
          vector: queryVector,
          k: k,
          prefilter: prefilter,
        );
      }
    }
    final embedMs = embedStarted.elapsedMilliseconds;

    // 两条子查询共用剩余预算；全文查询从嵌入发出前就已经开始，这里只把两路
    // 结果都收回来，任何一路失败都不丢弃另一路已经拿到的候选。
    final remaining = _remainingBudget(total, effectiveTimeout);
    Future<
      ({
        int entries,
        List<StoredVector> candidates,
        Object? error,
        StackTrace? stack,
        bool timedOut,
      })
    >
    readText() async {
      try {
        final text = await textFuture.timeout(remaining);
        return (
          entries: text.entries,
          candidates: text.candidates,
          error: text.error,
          stack: text.stack,
          timedOut: false,
        );
      } on TimeoutException catch (error, stack) {
        return (
          entries: 0,
          candidates: const <StoredVector>[],
          error: error,
          stack: stack,
          timedOut: true,
        );
      } catch (error, stack) {
        return (
          entries: 0,
          candidates: const <StoredVector>[],
          error: error,
          stack: stack,
          timedOut: false,
        );
      }
    }

    final pendingVector = vectorResult;
    Future<
      ({
        List<StoredVector> hits,
        Object? error,
        StackTrace? stack,
        bool timedOut,
      })
    >
    readVector() async {
      try {
        final found = await pendingVector!.timeout(remaining);
        return (
          hits: found.hits,
          error: found.error,
          stack: found.stack,
          timedOut: false,
        );
      } on TimeoutException catch (error, stack) {
        return (
          hits: const <StoredVector>[],
          error: error,
          stack: stack,
          timedOut: true,
        );
      } catch (error, stack) {
        return (
          hits: const <StoredVector>[],
          error: error,
          stack: stack,
          timedOut: false,
        );
      }
    }

    IndexResult cancelledAt(Duration elapsed) => IndexResult(
      failure: IndexFailure.cancelled,
      timings: EvidenceTimings(
        embedMs: embedMs,
        totalMs: elapsed.inMilliseconds,
      ),
    );

    try {
      final textAttemptFuture = readText();
      final vectorAttemptFuture = pendingVector == null ? null : readVector();
      final textAttempt = await textAttemptFuture;
      final vectorAttempt = vectorAttemptFuture == null
          ? null
          : await vectorAttemptFuture;
      if (!_queryCurrent(generation, cancelToken)) {
        return cancelledAt(total.elapsed);
      }

      var textFailure = IndexFailure.none;
      if (textAttempt.timedOut) {
        textFailure = IndexFailure.timeout;
      } else if (textAttempt.error != null) {
        final error = textAttempt.error!;
        _forgetClosedStore(error);
        textFailure = IndexFailure.error;
        _recordQueryFailure(
          '检索的关键词一路失败',
          error,
          textAttempt.stack ?? StackTrace.empty,
        );
      }

      var vectorFailure = IndexFailure.none;
      var vectorCandidates = const <StoredVector>[];
      if (vectorAttempt != null) {
        if (vectorAttempt.timedOut) {
          vectorFailure = IndexFailure.timeout;
        } else if (vectorAttempt.error != null) {
          final error = vectorAttempt.error!;
          _forgetClosedStore(error);
          vectorFailure = IndexFailure.error;
          _recordQueryFailure(
            '语义检索的向量一路失败',
            error,
            vectorAttempt.stack ?? StackTrace.empty,
          );
        } else {
          vectorCandidates = vectorAttempt.hits;
        }
      }

      // 全文失败且没有可用的向量结果时，两路都没有交付候选；此时才把整次检索
      // 标为失败，让调用方回到 SQLite 字面匹配。全文失败但向量成功时继续使用
      // 语义结果，不做对称地连坐。
      if (textFailure != IndexFailure.none &&
          (vectorAttempt == null || vectorFailure != IndexFailure.none)) {
        final timedOut =
            textFailure == IndexFailure.timeout ||
            vectorFailure == IndexFailure.timeout ||
            embedFailure == IndexFailure.timeout;
        return IndexResult(
          failure: timedOut ? IndexFailure.timeout : IndexFailure.error,
          embedFailure: embedFailure,
          embeddingProblem: embeddingProblem,
          vectorFailure: vectorFailure,
          textFailure: textFailure,
          timings: EvidenceTimings(
            embedMs: embedMs,
            totalMs: total.elapsedMilliseconds,
          ),
        );
      }

      final entries = textFailure == IndexFailure.none
          ? textAttempt.entries
          : 0;
      final textCandidates = textFailure == IndexFailure.none
          ? textAttempt.candidates
          : const <StoredVector>[];
      if (textFailure == IndexFailure.none &&
          vectorFailure == IndexFailure.none &&
          vectorAttempt != null) {
        _lastQueryFailure = null;
      }
      final candidates = fuseCandidates([textCandidates, vectorCandidates]);
      final textKeys = {for (final match in textCandidates) match.sourceKey};
      final vectorKeys = {
        for (final match in vectorCandidates) match.sourceKey,
      };
      return await _finishSearch(
        query: keywords,
        cancelToken: cancelToken,
        scope: scope,
        limit: limit,
        candidates: candidates,
        textKeys: textKeys,
        vectorKeys: vectorKeys,
        entries: entries,
        embedMs: embedMs,
        indexMs: indexStarted.elapsedMilliseconds,
        total: total,
        generation: generation,
        embedFailure: embedFailure,
        embeddingProblem: embeddingProblem,
        vectorFailure: vectorFailure,
        textFailure: textFailure,
      );
    } on TimeoutException {
      return IndexResult(
        failure: _queryCurrent(generation, cancelToken)
            ? IndexFailure.timeout
            : IndexFailure.cancelled,
        embedFailure: embedFailure,
        embeddingProblem: embeddingProblem,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    } catch (_) {
      return IndexResult(
        failure: _queryCurrent(generation, cancelToken)
            ? IndexFailure.error
            : IndexFailure.cancelled,
        embedFailure: embedFailure,
        embeddingProblem: embeddingProblem,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    }
  }

  /// 把已经融合好的候选回业务库核对，并构造带摘要的检索结果。
  Future<IndexResult> _finishSearch({
    required String query,
    required IndexCancelToken? cancelToken,
    required EvidenceScope scope,
    required int limit,
    required List<StoredVector> candidates,
    required Set<String> textKeys,
    required Set<String> vectorKeys,
    required int entries,
    required int embedMs,
    required int indexMs,
    required Stopwatch total,
    required int generation,
    required IndexFailure embedFailure,
    required EmbeddingSourceUnavailable? embeddingProblem,
    required IndexFailure vectorFailure,
    required IndexFailure textFailure,
  }) async {
    final terms = searchTerms(query, maxTerms: scope.isUserSearch ? 16 : null);
    final stubs = <EvidenceHit>[];
    var verifiedOut = 0;
    final seenSources = <String>{};
    for (final candidate in candidates) {
      if (!seenSources.add(candidate.sourceKey)) continue;
      final locator = candidate.locator;
      if (locator == null) {
        verifiedOut++;
        continue;
      }
      final semanticOnly =
          vectorKeys.contains(candidate.sourceKey) &&
          !textKeys.contains(candidate.sourceKey);
      stubs.add(hitForCandidate(locator, candidate, semantic: semanticOnly));
    }
    final verified = await repository.verify(stubs, scope: scope, limit: limit);
    // 回库期间用户可能已换词或离开，不再为过期命中构造摘要。
    if (!_queryCurrent(generation, cancelToken)) {
      return const IndexResult(failure: IndexFailure.cancelled);
    }
    verifiedOut += verified.rejected;
    final chunkOf = <String, int>{};
    for (final candidate in candidates) {
      chunkOf.putIfAbsent(candidate.sourceKey, () => candidate.chunk);
    }
    EvidenceHit withSnippet(EvidenceHit fresh) {
      final chunk = chunkOf[fresh.identity];
      return fresh.copyWith(
        literal: false,
        snippet: searchSnippet(
          fresh.text,
          terms,
          limit: 100,
          preferShared: scope.isUserSearch && !fresh.semantic,
          // 只有长正文缺少字面命中时才需要重新切片定位。
          fallbackAt: chunk == null
              ? null
              : () => semanticChunkStartOf(
                  fresh.text,
                  chunk,
                  semanticBlocks: fresh.semanticBlocks,
                ),
        ),
      );
    }

    final hits = [for (final fresh in verified.hits) withSnippet(fresh)];
    return IndexResult(
      hits: hits,
      entries: entries,
      embedFailure: embedFailure,
      embeddingProblem: embeddingProblem,
      vectorFailure: vectorFailure,
      textFailure: textFailure,
      timings: EvidenceTimings(
        embedMs: embedMs,
        indexMs: indexMs,
        totalMs: total.elapsedMilliseconds,
        verifiedOut: verifiedOut,
        candidates: candidates.length,
      ),
    );
  }

  /// 对照用的原生 MultiQuery 路径：先取查询向量，再一次混合查询并回库核对。
  ///
  /// 默认的 [search] 仍让全文查询与查询向量并行；这条路径在嵌入慢时会更晚
  /// 返回，只有对照测量后再决定是否切换。混合查询失败或查询向量不可用时退回
  /// 同一集合的全文一路，二者都不可用才判失败。
  Future<IndexResult> _searchNativeHybrid(
    String query, {
    required EvidenceScope scope,
    int limit = 6,
    Duration? timeout,
    IndexCancelToken? cancelToken,
  }) async {
    final embedding = client;
    final spec = _activeSpec;
    final generation = _generation;
    final effectiveTimeout = timeout ?? queryTimeout;
    final total = Stopwatch()..start();
    if (cancelToken?.cancelled == true) {
      return const IndexResult(failure: IndexFailure.cancelled);
    }
    if (scope.isAnswerContext &&
        scope.goalId == null &&
        scope.questionId == null &&
        scope.conversationId == null &&
        scope.attachedMaterialIds.isEmpty &&
        scope.broughtIdentities.isEmpty) {
      return const IndexResult();
    }
    final prefilter = vectorPrefilterFor(scope);
    final candidateLimit = prefilter == null
        ? (scope.limitsToAll ? limit * 4 : limit * 20)
        : limit * 8;
    final k = math.min(400, math.max(limit, candidateLimit));
    final indexStarted = Stopwatch()..start();
    final embedStarted = Stopwatch()..start();
    List<double>? vector;
    var embedFailure = IndexFailure.none;
    EmbeddingSourceUnavailable? embeddingProblem;
    if (embedding == null) {
      embedFailure = IndexFailure.notConfigured;
    } else if (embedding.usesNetwork && !_canUseNetwork) {
      embedFailure = IndexFailure.error;
    } else {
      try {
        vector = await embedding
            .embed(query, purpose: EmbeddingPurpose.query)
            .timeout(effectiveTimeout);
      } catch (error) {
        if (generation != _generation || cancelToken?.cancelled == true) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedStarted.elapsedMilliseconds,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        }
        if (error is EmbeddingSourceUnavailable) embeddingProblem = error;
        embedFailure = error is TimeoutException
            ? IndexFailure.timeout
            : IndexFailure.error;
      }
      if (cancelToken?.cancelled == true || generation != _generation) {
        return IndexResult(
          failure: IndexFailure.cancelled,
          timings: EvidenceTimings(
            embedMs: embedStarted.elapsedMilliseconds,
            totalMs: total.elapsedMilliseconds,
          ),
        );
      }
    }
    final embedMs = embedStarted.elapsedMilliseconds;

    var candidates = const <StoredVector>[];
    var entries = 0;
    var vectorFailure = IndexFailure.none;
    var textFailure = IndexFailure.none;
    var routed = false;
    final keywords = scope.isUserSearch
        ? shapeQuery(query).libraryKeywords
        : query;
    final queryVector = vector;
    if (queryVector != null && embedding != null) {
      try {
        final found = await _hybridCandidates(
          generation: generation,
          spec: spec,
          text: ftsQuery(keywords),
          vector: queryVector,
          k: k,
          prefilter: prefilter,
        ).timeout(_remainingBudget(total, effectiveTimeout));
        final error = found.error;
        if (error == null) {
          candidates = found.hits;
          entries = found.entries;
          routed = true;
          _lastQueryFailure = null;
        } else if (!_queryCurrent(generation, cancelToken)) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedMs,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        } else {
          _forgetClosedStore(error);
          vectorFailure = error is TimeoutException
              ? IndexFailure.timeout
              : IndexFailure.error;
          _recordQueryFailure(
            '原生混合查询失败',
            error,
            found.stack ?? StackTrace.empty,
          );
        }
      } on TimeoutException {
        vectorFailure = IndexFailure.timeout;
      } catch (error, stack) {
        if (_closed || generation != _generation) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedMs,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        }
        _forgetClosedStore(error);
        vectorFailure = IndexFailure.error;
        _recordQueryFailure('原生混合查询失败', error, stack);
      }
    }

    if (!routed && _queryCurrent(generation, cancelToken)) {
      try {
        final text = await _textCandidates(
          generation: generation,
          spec: spec,
          query: ftsQuery(keywords),
          k: k,
          prefilter: prefilter,
        ).timeout(_remainingBudget(total, effectiveTimeout));
        if (text.error == null) {
          candidates = text.candidates;
          entries = text.entries;
          routed = true;
        } else if (!_queryCurrent(generation, cancelToken)) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedMs,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        } else {
          _forgetClosedStore(text.error!);
          textFailure = text.error is TimeoutException
              ? IndexFailure.timeout
              : IndexFailure.error;
          _recordQueryFailure(
            '检索的关键词一路失败',
            text.error!,
            text.stack ?? StackTrace.empty,
          );
        }
      } on TimeoutException {
        textFailure = IndexFailure.timeout;
      } catch (error, stack) {
        if (_closed || generation != _generation) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedMs,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        }
        _forgetClosedStore(error);
        textFailure = IndexFailure.error;
        _recordQueryFailure('检索的关键词一路失败', error, stack);
      }
    }
    if (!_queryCurrent(generation, cancelToken)) {
      return IndexResult(
        failure: IndexFailure.cancelled,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    }
    if (!routed) {
      final timedOut =
          embedFailure == IndexFailure.timeout ||
          vectorFailure == IndexFailure.timeout ||
          textFailure == IndexFailure.timeout;
      return IndexResult(
        failure: timedOut ? IndexFailure.timeout : IndexFailure.error,
        embedFailure: embedFailure,
        embeddingProblem: embeddingProblem,
        vectorFailure: vectorFailure,
        textFailure: textFailure,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    }

    try {
      return await _finishSearch(
        query: keywords,
        cancelToken: cancelToken,
        scope: scope,
        limit: limit,
        candidates: candidates,
        // 原生 MultiQuery 不返回每路候选来源，对照路径不标按意思，避免给
        // 关键词命中贴错标签；回库核对与摘要口径与默认路径一致。
        textKeys: const {},
        vectorKeys: const {},
        entries: entries,
        embedMs: embedMs,
        indexMs: indexStarted.elapsedMilliseconds,
        total: total,
        generation: generation,
        embedFailure: embedFailure,
        embeddingProblem: embeddingProblem,
        vectorFailure: vectorFailure,
        textFailure: textFailure,
      );
    } on TimeoutException {
      return IndexResult(
        failure: _queryCurrent(generation, cancelToken)
            ? IndexFailure.timeout
            : IndexFailure.cancelled,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    } catch (_) {
      return IndexResult(
        failure: _queryCurrent(generation, cancelToken)
            ? IndexFailure.error
            : IndexFailure.cancelled,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    }
  }

  Future<
    ({List<StoredVector> hits, int entries, Object? error, StackTrace? stack})
  >
  _hybridCandidates({
    required int generation,
    required EmbeddingModelSpec spec,
    required String text,
    required List<double> vector,
    required int k,
    required VectorPrefilter? prefilter,
  }) async {
    try {
      final store = await _requireStore(generation, spec);
      final result = await _useStore(generation, () async {
        final hits = await store.searchHybrid(
          text,
          vector,
          k: k,
          prefilter: prefilter,
        );
        final entries = await store.entryCount();
        return (hits: hits, entries: entries);
      });
      _requireCurrent(generation);
      return (
        hits: result.hits,
        entries: result.entries,
        error: null,
        stack: null,
      );
    } catch (error, stack) {
      return (
        hits: const <StoredVector>[],
        entries: 0,
        error: error,
        stack: stack,
      );
    }
  }

  Duration _remainingBudget(Stopwatch total, Duration limit) {
    final left = limit - total.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  void _forgetClosedStore(Object error) {
    if (error is! VectorStoreClosedException) return;
    final old = _storeHandle.store;
    _storeHandle.store = null;
    if (old != null) {
      unawaited(old.close().catchError((Object _) {}));
    }
  }

  Future<
    ({
      int entries,
      List<StoredVector> candidates,
      Object? error,
      StackTrace? stack,
    })
  >
  _textCandidates({
    required int generation,
    required EmbeddingModelSpec spec,
    required String query,
    required int k,
    required VectorPrefilter? prefilter,
  }) async {
    try {
      final store = await _requireStore(generation, spec);
      final result = await _useStore(
        generation,
        () => store.searchText(
          query,
          k: k,
          prefilter: prefilter,
          includeContent: false,
        ),
      );
      _requireCurrent(generation);
      return (
        entries: result.entries,
        candidates: result.hits,
        error: null,
        stack: null,
      );
    } catch (error, stack) {
      _forgetClosedStore(error);
      return (
        entries: 0,
        candidates: const <StoredVector>[],
        error: error,
        stack: stack,
      );
    }
  }

  Future<({List<StoredVector> hits, Object? error, StackTrace? stack})>
  _vectorCandidates({
    required int generation,
    required EmbeddingModelSpec spec,
    required List<double> vector,
    required int k,
    required VectorPrefilter? prefilter,
  }) async {
    try {
      final store = await _requireStore(generation, spec);
      final hits = await _useStore(
        generation,
        () => store.search(vector, k: k, prefilter: prefilter),
      );
      _requireCurrent(generation);
      return (hits: hits, error: null, stack: null);
    } catch (error, stack) {
      return (hits: const <StoredVector>[], error: error, stack: stack);
    }
  }

  /// 索引规模与最近一次更新的结果，给设置页显示。
  Future<IndexStats> stats() async {
    final spec = client?.spec;
    if (spec == null) {
      return const IndexStats(
        configured: false,
        entries: 0,
        sources: 0,
        modelKey: '',
      );
    }
    final generation = _generation;
    final store = await _requireStore(generation, spec);
    final info = await _useStore(generation, () async {
      final values = await Future.wait<Object?>([
        store.entryCount(),
        store.sourceCount(),
        store.meta('built_at'),
      ]);
      return (
        entries: values[0]! as int,
        sources: values[1]! as int,
        builtAt: values[2] as String?,
      );
    });
    _requireCurrent(generation);
    return IndexStats(
      configured: true,
      entries: info.entries,
      sources: info.sources,
      modelKey: spec.indexKey,
      builtAt: info.builtAt,
      lastRefresh: _lastRefresh,
      vectorEntries: info.entries,
    );
  }

  Future<void> release() {
    final pending = _closing ?? _releasing;
    if (pending != null) return pending;
    _invalidateOperations();
    _catchUpPending = false;
    final store = _storeHandle.store;
    _lastRefresh = null;
    return _releasing = _closeHandle(_storeHandle, store).whenComplete(() {
      _releasing = null;
    });
  }

  Future<void> _closeHandle(_StoreHandle handle, VectorStore? store) async {
    final opening = handle.opening;
    handle.store = null;
    handle.opening = null;
    // 先等已经开始的写入结束，避免写入还没落盘就关掉句柄；已经排队的旧代
    // 操作会在 _requireCurrent 处失败，不再碰存储。读取不必阻塞关闭：检索
    // 超时后底层查询可能还挂着，关闭要能继续完成，由存储自己收尾。
    await handle.waitForWrites();
    await _retiring;
    var closing = store;
    if (opening != null) {
      VectorStore? opened;
      try {
        opened = await opening.future;
      } on TimeoutException {
        rethrow;
      } catch (_) {
        opened = null;
      }
      if (opened != null) {
        if (closing == null) {
          closing = opened;
        } else if (!identical(opened, closing)) {
          await opened.close();
        }
      }
    }
    // 等待打开期间可能刚好有写入进入队列；再确认一次写入已经落盘。
    await handle.waitForWrites();
    if (closing != null) await closing.close();
    await IsolateVectorStore.waitForRelease(documentIndexDirectory);
  }

  Future<void> clear() async {
    if (_closed) return;
    _invalidateOperations();
    final generation = _generation;
    final store = await _requireStore(generation, _activeSpec);
    await _useStore(generation, store.clear, write: true);
    if (generation == _generation) _lastRefresh = null;
  }

  Future<void> close() {
    final closing = _closing;
    if (closing != null) return closing;
    _closed = true;
    _invalidateOperations();
    final store = _storeHandle.store;
    final next = _closing = _releasing ?? _closeHandle(_storeHandle, store);
    _client?.dispose();
    _client = null;
    return next;
  }
}

class _StoreHandle {
  VectorStore? store;
  _PendingOpen? opening;

  Future<void> _operations = Zone.root.run(Future<void>.value);
  int _activeWrites = 0;
  final List<Completer<void>> _writeWaiters = [];

  Future<T> run<T>(Future<T> Function() operation, {bool write = false}) {
    final next = _operations.then((_) async {
      if (!write) return operation();
      _activeWrites++;
      try {
        return await operation();
      } finally {
        _activeWrites--;
        _completeWriteWaiters();
      }
    });
    _operations = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// 已经开始的写入没有结束时继续等待；已经排队的旧代写入会在入口处失败，
  /// 不进入写入统计。
  Future<void> waitForWrites() {
    if (_activeWrites == 0) return Future<void>.value();
    final waiter = Completer<void>();
    _writeWaiters.add(waiter);
    return waiter.future;
  }

  void _completeWriteWaiters() {
    if (_activeWrites != 0 || _writeWaiters.isEmpty) return;
    final waiters = List<Completer<void>>.of(_writeWaiters);
    _writeWaiters.clear();
    for (final waiter in waiters) {
      waiter.complete();
    }
  }
}

/// 一次正在进行的打开；记录发起时的代次与模型，迟到的打开仍由打开流程
/// 自己判断是否过期并关闭，关闭入口只需等待最新的打开任务完成。
class _PendingOpen {
  const _PendingOpen(this.generation, this.specKey, this.future);

  final int generation;
  final String specKey;
  final Future<VectorStore> future;
}

/// 索引规模与状态；界面只显示这些信息，不读取向量内容。
class IndexStats {
  const IndexStats({
    required this.configured,
    required this.entries,
    required this.sources,
    required this.modelKey,
    this.builtAt,
    this.lastRefresh,
    this.vectorEntries,
    this.vectorProblem,
  });

  final bool configured;
  final int entries;
  final int sources;
  final String modelKey;
  final String? builtAt;
  final IndexRefreshResult? lastRefresh;
  final int? vectorEntries;
  final String? vectorProblem;
}

class _IndexRebuilt implements Exception {
  const _IndexRebuilt(this.reason);

  final String reason;

  @override
  String toString() => '检索索引结构损坏，已重建空索引：$reason';
}

class _QueryFailed implements Exception {
  const _QueryFailed(this.reason, this.cause);

  final String reason;
  final Object cause;

  @override
  String toString() => '$reason：$cause';
}
