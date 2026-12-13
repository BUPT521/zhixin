import 'dart:async';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import '../data/db/drift/queries/evidence_scope.dart';
import '../data/revisions/revision_cursor.dart';
import '../data/revisions/semantic_change.dart';
import '../data/repository/evidence_repository.dart';
import '../data/vector/embedding_codec.dart';
import '../data/vector/vector_index.dart';
import '../data/vector/vector_store.dart';
import '../data/vector/vector_store_isolate.dart';
import '../domain/models/evidence.dart';
import '../domain/models/memory.dart';
import '../domain/rules/embedding.dart';
import '../domain/rules/search_terms.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart';
import 'embedding_client.dart';
import 'memory_recall.dart';
import 'search_index_fusion.dart';

import 'service_runtime.dart';

part 'search_index_memory.dart';
part 'search_index_refresh.dart';

/// 索引检索不可用的原因；失败时调用方继续使用字面命中。
enum IndexFailure { none, notConfigured, timeout, cancelled, error }

/// 一次索引检索的结果；[hits] 已经按业务记录核对过版本与范围。
class IndexResult {
  const IndexResult({
    this.hits = const [],
    this.failure = IndexFailure.none,
    this.embedFailure = IndexFailure.none,
    this.vectorFailure = IndexFailure.none,
    this.timings = const EvidenceTimings(),
    this.entries = 0,
  });

  final List<EvidenceHit> hits;
  final IndexFailure failure;

  /// 查询向量没有取到时的原因；这时 [hits] 只来自文本集合的关键词一路，
  /// 整次检索仍然可用（[failure] 保持 [IndexFailure.none]），调用方据此在
  /// 界面上说明本次只按关键词。
  final IndexFailure embedFailure;

  /// 查询向量取到了、向量集合这一路却失败的次数；这时 [hits] 同样只来自关键词
  /// 一路，整次检索仍然可用。它与 [embedFailure] 分开记：前者是查询向量没有
  /// 算出来，后者是索引这一份打不开或查询失败，排查方向不同。
  final IndexFailure vectorFailure;

  final EvidenceTimings timings;

  /// 索引里现有的片段条数（取文本集合）；界面据此区分“没有找到”和“索引还
  /// 没有内容”。文本集合打不开、取消或整个检索失败时不知道索引规模，保持为零。
  final int entries;

  bool get usable => failure == IndexFailure.none;

  /// 本次只按关键词：查询向量没有取到，或者向量集合这一路失败，语义一路没有
  /// 参与融合。
  bool get keywordOnly =>
      embedFailure != IndexFailure.none || vectorFailure != IndexFailure.none;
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
    this.cached = 0,
    this.failure = IndexFailure.none,
    this.embedMs = 0,
    this.writeMs = 0,
    this.cleanupMs = 0,
    this.sourceProblem,
  });

  /// 这一次重新计算并向向量集合写入的来源数；没有配置嵌入来源时，是写入
  /// 文本集合的来源数。
  final int embedded;

  /// 写入文本集合的来源数；换模型之后正文没有变化的来源也计入，但它们不重新
  /// 嵌入，因此不计入 [embedded]。
  final int textWritten;
  final int skipped;

  /// 等待嵌入期间来源被更正、删除或撤销，写回前放弃的条数。
  final int lateSkipped;
  final int failed;

  /// 向量集合清理时删除的向量条数。
  final int removed;
  final int total;

  /// 直接取回服务端缓存、没有重新嵌入的片段数；命中时省掉的是嵌入与计费。
  final int cached;
  final IndexFailure failure;
  final int embedMs;
  final int writeMs;

  /// 清理与收尾耗时：全量重建时删除不再属于来源的旧条目、写入刷新统计并让引擎
  /// 合并段。换机重建与历史裁剪后的全量扫描都要走这一段，与逐条写入分开记录，
  /// 便于判断时间是花在跨线程写入还是收尾上。
  final int cleanupMs;

  /// 嵌入来源整个用不了时的说明（没有登录、凭据被拒、额度用完）；这时本次
  /// 剩余的来源不再请求，全部记为失败，下一次更新再补。
  final String? sourceProblem;
}

/// 取消标记：查询开始后界面关闭或用户离开，不再等待嵌入结果。
class IndexCancelToken {
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// 检索索引服务：后台按来源版本补建索引，查询时先取候选再核对业务记录。
///
/// 索引拆成两个 collection（ADR-0030 决定第 4 条）：文本 collection 的 schema
/// 固定，只存正文与全文索引，不随嵌入配置变化；向量 collection 按嵌入模型键
/// 与文本处理版本分目录，只存向量、来源键与文本哈希。文本 collection 总是
/// 使用，向量 collection 只在配置了嵌入来源时打开。关键词与向量两路各取候选，
/// 由应用层按名次倒数相加融合，再逐条回读业务记录核对版本与范围；向量集合
/// 打不开时关键词一路仍然可用。
///
/// 数据代次变化（恢复、导入、清空）时两份集合都按当前数据重建。写入前重新
/// 读取来源版本，等待嵌入期间被更正或删除的内容不会进入索引。查询有独立的
/// 超时与取消；查询向量取不到时只用文本集合并标成只按关键词，文本集合失败时
/// 返回空结果，调用方继续使用字面命中。
///
/// “已处理到的提交编号”记在库里的 `revision_cursor` 非阻塞位置（[IndexCursorNames]），
/// 两份状态文件只留模型键、维度、数据代次与可发送范围签名；位置落后只会退回
/// 全量重建，不阻止历史裁剪与清理（方案 3.12）。
///
/// 同一个后台 isolate 里还有一套记忆索引（[rankMemories]）：材料页、消息与作答
/// 的 collection 要按证据记录逐条核对范围与版本，记忆按记忆表的有效性判断，
/// 两者核对规则不同，所以分成两个 collection，记忆的候选不会占掉记录的候选位。
class SearchIndexService implements MemoryRelevanceRanker {
  SearchIndexService({
    required this.repository,
    EmbeddingClient? initialClient,
    required this.indexPath,
    this.indexLogPath,
    this.memoryIndexPath,
    this.epoch,
    this.clock = systemClock,
    bool Function(SemanticSource source)? initialShareFilter,
    this.queryTimeout = const Duration(seconds: 4),
    Future<VectorStore> Function()? vectorStoreOpener,
    Future<VectorStore> Function()? textStoreOpener,
    Future<VectorStore> Function()? memoryStoreOpener,
    this.recordFailure,
    this.cacheWrites,
    this.headCommit,
    this.semanticChanges,
    this.shareSignature,
    this.indexCursors,
  }) : _client = initialClient,
       _canSend = initialShareFilter,
       _openVectorStore = vectorStoreOpener,
       _openTextStore = textStoreOpener,
       _openMemoryStore = memoryStoreOpener;

  /// 一次刷新在内存里保留的片段上限；一个窗口写完再取下一批，内存不随来源
  /// 总数增长。
  static const int _refreshWindowChunks = 96;

  /// 一次嵌入请求的条数与字符上限；向量维度不变，批次按正文长度切分。
  /// 条数按常见 OpenAI 兼容接口的下限取 10，整批被拒时还有逐条重发兜底。
  static const int _embedBatchMaxItems = 10;
  static const int _embedBatchMaxChars = 4000;

  /// 同时在途的嵌入请求数；手机网络下再高容易触发服务商限流。
  static const int _embedConcurrency = 4;

  /// 整批失败后的重试次数，仍失败时逐条重发以定位坏文本。
  static const int _embedBatchAttempts = 2;

  final EvidenceRepository repository;

  EmbeddingClient? _client;
  bool Function(SemanticSource source)? _canSend;
  final String indexPath;

  /// zvec 引擎的警告日志目录；为空时不写文件日志。
  final String? indexLogPath;

  /// 索引结构损坏被重建时写本机诊断记录；界面不弹窗。
  final ModelFailureRecorder? recordFailure;

  /// 当前嵌入来源；为空表示没有配置，关键词仍按文本集合检索。
  EmbeddingClient? get client => _client;

  /// 是否允许把这条来源的原文发送给知新服务；本地来源不需要判断。
  bool Function(SemanticSource source)? get canSend => _canSend;

  /// 当前数据代次：`HEAD` 所在提交的 `generation`，整版恢复、导入与清理历史
  /// 时变化；变化时索引按当前数据重建，普通写入不会改变它。
  final Future<String> Function()? epoch;
  final Clock clock;
  final Duration queryTimeout;
  final Future<VectorStore> Function()? _openVectorStore;

  /// 文本集合的注入入口；测试用它换成内存实现。没有注入时用后台 isolate。
  final Future<VectorStore> Function()? _openTextStore;

  /// 这一次刷新该不该把嵌入写进服务端缓存：登录且自动同步开启时返回真。
  ///
  /// 由应用根提供，每次刷新读一次；没有提供时按不写处理。缓存属于派生数据，
  /// 未登录与同步关闭的用户不留下它（ADR-0030 决定第 3 条）。
  final Future<bool> Function()? cacheWrites;

  /// 当前 `HEAD` 的提交编号；没有提供时每次刷新都做全量扫描，也不推进已处理
  /// 提交。读取失败按不知道处理，本次退回全量。
  final Future<int> Function()? headCommit;

  /// 读出某个提交之后的来源行变化；没有提供时不做增量刷新。
  ///
  /// 应用根用版本引擎读取 `revision_change` 并按材料页、消息与作答三张表筛选，
  /// 起点提交已经被历史裁剪时返回 `usable: false`，刷新据此退回全量扫描。
  final Future<SemanticChangeWindow> Function(int after)? semanticChanges;

  /// 可发送范围签名：分享范围与选定的材料列表拼成，变化时向量集合整份重建。
  ///
  /// 缩小的范围内旧向量必须消失，签名与状态文件里记的不一致时清空向量集合；
  /// 没有提供时不做这项判断。
  final String Function()? shareSignature;

  /// 索引读取位置的读写入口；没有提供时每次按全量扫描，也不登记位置。
  ///
  /// 检索索引与记忆索引“已处理到的提交编号”记在 `revision_cursor` 的非阻塞
  /// 位置（[IndexCursorNames]），不再写在各自的状态文件里；状态文件只保留模型
  /// 键、维度、数据代次与可发送范围签名（方案 3.12）。位置落后只会多扫一次，
  /// 所以它不阻止裁剪与清理历史。
  final RevisionCursors Function()? indexCursors;

  /// 记忆索引目录；为空时放在语义索引目录的同级，随本机数据一起删除。
  final String? memoryIndexPath;
  final Future<VectorStore> Function()? _openMemoryStore;

  /// 换一套嵌入来源；模型或维度改变时只关闭向量集合，文本集合保持打开。
  ///
  /// 下一次刷新按新模型重建向量 collection；已经写好的正文不必重新写，缓存
  /// 查找逻辑照旧跳过没有变化的片段。
  void configure({
    EmbeddingClient? client,
    bool Function(SemanticSource source)? canSend,
  }) {
    if (_closed) {
      client?.dispose();
      return;
    }
    final current = _client;
    final previousModel = current?.spec.indexKey;
    final nextModel = client?.spec.indexKey;
    if (!identical(current, client) || !identical(_canSend, canSend)) {
      _invalidateOperations();
    }
    if (current != null && !identical(current, client)) current.dispose();
    _client = client;
    _canSend = canSend;
    final vector = _vectorHandle.store;
    if (vector != null && vector.spec.indexKey != nextModel) {
      _vectorHandle.store = null;
      _vectorHandle.opening = null;
      unawaited(_vectorHandle.run(vector.close));
    }
    if (previousModel != nextModel) _lastRefresh = null;
  }

  /// 一份 collection 的句柄与正在进行的打开；文本、向量与记忆各一份。
  final _StoreHandle _textHandle = _StoreHandle();
  final _StoreHandle _vectorHandle = _StoreHandle();
  final _StoreHandle _memoryHandle = _StoreHandle();
  Future<void>? _closing;
  int _generation = 0;
  bool _closed = false;
  IndexRefreshResult? _lastRefresh;
  Future<IndexRefreshResult>? _refreshing;

  /// 本次刷新处理完之后又出现了更大的 `HEAD`：在单飞清理之后补排一次刷新。
  ///
  /// 不能在刷新内部直接调用 [refresh]，那时 `_refreshing` 还指着本次的 Future，
  /// 调用只会拿回同一个 Future；所以这里只记一个标记，由 [_refresh] 的清尾在
  /// 清空 `_refreshing` 之后再排一次。
  bool _catchUpPending = false;

  /// 上一次记下的向量一路失败说明；同样的失败在诊断记录里只留一条。
  String? _lastQueryFailure;

  IndexRefreshResult? get lastRefresh => _lastRefresh;

  /// 是否配置了嵌入来源；只决定向量一路与“按意思找”是否可用，文本集合与
  /// 关键词检索不依赖它。
  bool get configured => client != null;

  /// 服务是否已经释放；释放之后不再接受新的刷新与检索。
  bool get closed => _closed;

  void _invalidateOperations() {
    _generation++;
    // 进行中的打开会因为代次变化自行关闭，这里的句柄留空，等下一次重新打开。
    _textHandle.opening = null;
    _vectorHandle.opening = null;
    _memoryHandle.opening = null;
    _memorySynced = null;
    _refreshing = null;
  }

  void _requireCurrent(int generation) {
    if (_closed) throw const VectorStoreClosedException();
    if (generation != _generation) {
      throw const EmbeddingUnavailable('检索索引的配置或内容已经变更');
    }
  }

  /// 在指定 collection 的串行队列上执行一次读写。
  ///
  /// 三个 collection 各有独立目录与 handles，这里也各有独立队列：一份集合的
  /// 全量写入与收尾（刷盘、合并段）不会挡住另一份集合的打开与查询，对话前的
  /// 记忆召回因此不必等检索索引的刷新收尾。
  Future<T> _useStore<T>(
    _StoreHandle handle,
    int generation,
    Future<T> Function() use,
  ) => handle.run(() {
    _requireCurrent(generation);
    return use();
  });

  /// 文本 collection 的根目录；固定 schema，不随嵌入配置变化。
  String get textIndexDirectory =>
      p.join(indexPath, textCollectionDirectoryName);

  /// 向量 collection 的根目录；按当前嵌入来源的 spec 分 collection 目录。
  String get vectorIndexDirectory =>
      p.join(indexPath, vectorCollectionDirectoryName);

  /// 取一份 collection 的句柄；第一次用时才打开，打开与建表都在后台 isolate
  /// 里完成。两份 collection 各自按代次检查，代次变化时旧句柄关闭、不写回。
  ///
  /// 句柄自己报“已经关闭”时不放进 [handle]：那是后台线程退出了，拿它再发请求
  /// 只会继续失败。索引是派生数据，这里按同一路径重开一份，这一进程内的检索
  /// 因此不必重启应用才恢复。
  Future<VectorStore> _requireStoreHandle(
    _StoreHandle handle,
    int generation,
    Future<VectorStore> Function() open,
  ) async {
    _requireCurrent(generation);
    final opening = handle.opening;
    if (opening != null) {
      final store = await opening;
      _requireCurrent(generation);
      return store;
    }
    final future = handle.run(() async {
      _requireCurrent(generation);
      final existing = handle.store;
      if (existing != null && !existing.closed) return existing;
      if (existing != null && existing.closed) {
        // 旧句柄所在的线程已经退出，关一次是空操作；留着它只会让之后每次
        // 检索都撞同一堵墙。关闭排在当前操作之后，失败也吞掉：句柄已经失效，
        // 关闭报错不改变“重开一份”这个判断。
        handle.store = null;
        unawaited(
          handle
              .run(existing.close)
              .then<void>((_) {}, onError: (Object _, StackTrace _) {}),
        );
      }
      final store = await open();
      if (generation != _generation) {
        await store.close();
        _requireCurrent(generation);
      }
      handle.store = store;
      return store;
    });
    handle.opening = future;
    try {
      final store = await future;
      _requireCurrent(generation);
      return store;
    } finally {
      if (identical(handle.opening, future)) handle.opening = null;
    }
  }

  Future<VectorStore> _requireTextStore(int generation) =>
      _requireStoreHandle(_textHandle, generation, () => _openText(generation));

  Future<VectorStore> _requireVectorStore(int generation) {
    final spec = client?.spec;
    if (spec == null) {
      throw const EmbeddingUnavailable('没有配置嵌入来源，不打开向量集合');
    }
    return _requireStoreHandle(
      _vectorHandle,
      generation,
      () => _openVector(spec, generation),
    );
  }

  Future<VectorStore> _openCollection({
    required String path,
    required EmbeddingModelSpec spec,
    required Future<VectorStore> Function()? opener,
    required int generation,
  }) async {
    _requireCurrent(generation);
    final store = opener != null
        ? await opener()
        : await IsolateVectorStore.open(
            path: path,
            spec: spec,
            logDirectory: indexLogPath,
            onRebuild: _recordRebuild,
          );
    if (generation != _generation) {
      await store.close();
      _requireCurrent(generation);
    }
    return store;
  }

  Future<VectorStore> _openText(int generation) => _openCollection(
    path: textIndexDirectory,
    spec: textOnlyModelSpec,
    opener: _openTextStore,
    generation: generation,
  );

  Future<VectorStore> _openVector(EmbeddingModelSpec spec, int generation) =>
      _openCollection(
        path: vectorIndexDirectory,
        spec: spec,
        opener: _openVectorStore,
        generation: generation,
      );

  /// 结构损坏时重建空索引只记本机诊断，不弹窗、不打断检索。
  void _recordRebuild(String reason) {
    final record = recordFailure;
    if (record == null) return;
    record(_IndexRebuilt(reason), null, kind: 'semantic_index');
  }

  /// 向量一路查询失败时记一条本机诊断。
  ///
  /// 这一路失败不打断整次检索（关键词照常给结果），但设置页只读文本集合的统计，
  /// 不记下来就看不出“向量集合坏了”与“语义检索正常”的区别。错误原文与调用栈
  /// 留在诊断记录里，界面只据此说明哪一部分没参与。
  ///
  /// 诊断记录整份读写、只留最近二十条，向量集合坏掉时每次检索都写一遍会把别的
  /// 诊断挤掉，所以同一段失败只记第一次；向量一路重新正常之后再失败时才再记一次。
  void _recordQueryFailure(String reason, Object error, StackTrace stack) {
    final record = recordFailure;
    if (record == null) return;
    final text = '$reason：$error';
    if (_lastQueryFailure == text) return;
    _lastQueryFailure = text;
    record(_QueryFailed(reason, error), stack, kind: 'semantic_index');
  }

  /// 记忆索引上一次同步完成时的状态；为空时下一次召回逐条核对（见
  /// search_index_memory.dart）。
  _MemorySyncState? _memorySynced;

  /// 记忆同步排队用：同一时刻只有一份同步在写记忆索引。
  Future<void> _memorySyncQueue = Future<void>.value();

  /// 记忆索引目录：与语义索引同级，清空本机数据时一起删除。
  String get memoryIndexDirectory =>
      memoryIndexPath ?? p.join(p.dirname(indexPath), memoryIndexDirectoryName);

  /// 记忆召回排序：实现与同步逻辑在 search_index_memory.dart。
  @override
  Future<List<String>?> rankMemories({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
  }) => memoryRelevanceOrder(
    query: query,
    memories: memories,
    candidateIds: candidateIds,
  );

  /// 按查询读记忆：返回索引命中的最相关条目，供 `search_memory` 使用。
  @override
  Future<List<String>?> searchMemories({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
    required int limit,
  }) => memorySearchOrder(
    query: query,
    memories: memories,
    candidateIds: candidateIds,
    limit: limit,
  );

  /// 按当前数据补建索引；可以重复执行，已经是最新版本的来源会跳过。
  ///
  /// 刷新单飞：界面触发与数据代次变化撞在一起时共用同一个进行中的 Future，
  /// 后到的一次不再重复读库与嵌入。扫描是幂等的，下一次触发会补齐期间新增的
  /// 来源。
  Future<IndexRefreshResult> refresh({int? maxSources, bool force = false}) {
    final running = _refreshing;
    if (running != null) return running;
    final future = _refresh(_generation, maxSources: maxSources, force: force);
    _refreshing = future;
    return future;
  }

  /// 分别取关键词与向量两路候选，按名次融合后逐条读取当前记录核对范围与版本。
  ///
  /// 查询向量只在配置了嵌入来源时计算；查询向量取不到时不作废整次查找，文本
  /// 集合不依赖网络，照常按关键词取候选，结果由 [IndexResult.keywordOnly] 标出
  /// 本次只按关键词。文本集合不可用时只用字面命中，检索仍然可用。文本摘要按
  /// 核对之后的当前记录重新计算，因此向量集合不存正文也能显示命中片段。
  Future<IndexResult> search(
    String query, {
    required EvidenceScope scope,
    int limit = 6,
    Duration? timeout,
    IndexCancelToken? cancelToken,
  }) async {
    final embedding = client;
    final generation = _generation;
    final effectiveTimeout = timeout ?? queryTimeout;
    final total = Stopwatch()..start();
    if (cancelToken?.cancelled == true) {
      return const IndexResult(failure: IndexFailure.cancelled);
    }
    // 回答前检索没有目标归属、也没有当前讨论与带入来源时，业务规则一条也
    // 不放行，这里直接返回空结果，不再嵌入与检索。
    if (scope.isAnswerContext &&
        scope.goalId == null &&
        scope.conversationId == null &&
        scope.broughtIdentities.isEmpty) {
      return const IndexResult();
    }
    // 范围能下推时引擎在索引内部先过滤，候选保留八倍；不能下推的目标范围
    // 仍取二十倍并封顶 400，避免收窄范围后漏召回。两路用同一个 k。
    //
    // 乘数比“按片段取够 limit 条”的口径大一档：同一来源的长页会在多条片段上
    // 连续命中，按来源标识去重之后条数会明显少于 k，乘数留出这部分余量。
    final prefilter = vectorPrefilterFor(scope);
    final candidateLimit = prefilter == null
        ? (scope.limitsToAll ? limit * 4 : limit * 20)
        : limit * 8;
    final k = math.min(400, math.max(limit, candidateLimit));
    final indexStarted = Stopwatch()..start();
    // 文本集合不依赖查询向量：先把这一路投递出去，嵌入请求的同一段时间里由
    // 文本集合的 isolate 执行全文查询，两条路各自失败的降级口径不变。查询串先
    // 按本地切词规则去掉虚词与标点，整句问句交给 FTS 会一条也匹配不上。
    final textFuture = _textCandidates(
      generation: generation,
      query: ftsQuery(query),
      k: k,
      prefilter: prefilter,
    );
    final embedStarted = Stopwatch()..start();
    List<double>? vector;
    var embedFailure = IndexFailure.none;
    // 向量一路的 Future 在这里就投出去，与嵌入请求、文本一路同时在飞：向量集合
    // 的句柄可能还没打开，那一次打开也因此不必等到文本回包之后才开始。
    Future<({List<StoredVector> hits, Object? error, StackTrace? stack})>?
    vectorResult;
    if (embedding != null) {
      try {
        vector = await embedding.embed(query).timeout(effectiveTimeout);
      } catch (error) {
        // 取消与数据代次变化让整次查找作废；只是取不到查询向量时继续走文本
        // 这一路：它不联网，本来就能给出关键词候选，不该跟着一起失败。
        if (generation != _generation || cancelToken?.cancelled == true) {
          return IndexResult(
            failure: IndexFailure.cancelled,
            timings: EvidenceTimings(
              embedMs: embedStarted.elapsedMilliseconds,
              totalMs: total.elapsedMilliseconds,
            ),
          );
        }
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
          vector: queryVector,
          k: k,
          prefilter: prefilter,
        );
      }
    }
    final embedMs = embedStarted.elapsedMilliseconds;
    try {
      // 索引这一段有自己的上界：刷新收尾（清理旧条目、刷盘、合并段）与检索在
      // 同一份 collection 的串行队列上，收尾落在前面的检索只能等它做完，桌面
      // 基准这一段就要 1.9–5.2 秒，真机按 2–4 倍放大，页面上的“正在检索…”
      // 因此会一直没有尽头。两路共用一个从检索开始算起的预算。
      final text = await textFuture.timeout(
        _remainingBudget(total, effectiveTimeout),
      );
      if (text.error != null) {
        Error.throwWithStackTrace(text.error!, text.stack!);
      }
      // 文本集合总是参与；它的条数就是索引里现有的片段数。
      final entries = text.entries;
      final textCandidates = text.candidates;
      _requireCurrent(generation);
      // 向量集合打不开或查询失败时只用关键词一路：索引坏了不该让关键词检索
      // 一起不可用，这种情况不置 failure；失败原因记进本机诊断，设置页能看出
      // 向量这一份与“语义检索正常”的区别。
      var vectorFailure = IndexFailure.none;
      var vectorCandidates = const <StoredVector>[];
      final pendingVector = vectorResult;
      if (pendingVector != null) {
        try {
          final found = await pendingVector.timeout(
            _remainingBudget(total, effectiveTimeout),
          );
          final error = found.error;
          if (error == null) {
            vectorCandidates = found.hits;
            _lastQueryFailure = null;
            _requireCurrent(generation);
          } else {
            if (_closed || generation != _generation) {
              Error.throwWithStackTrace(error, found.stack!);
            }
            _forgetClosedStore(_vectorHandle, error);
            vectorFailure = IndexFailure.error;
            _recordQueryFailure(
              '语义检索的向量一路失败',
              error,
              found.stack ?? StackTrace.empty,
            );
          }
        } on TimeoutException {
          vectorCandidates = const [];
          vectorFailure = IndexFailure.timeout;
        }
      }
      // 应用层按名次倒数相加融合两路候选（ADR-0030 决定第 4 条）；同一片段
      // 在两路都出现时分数据说它更相关，只在一路出现时保留那一路的名次。
      final candidates = fuseCandidates([textCandidates, vectorCandidates]);
      final textKeys = {for (final match in textCandidates) match.sourceKey};
      final vectorKeys = {
        for (final match in vectorCandidates) match.sourceKey,
      };
      final indexMs = indexStarted.elapsedMilliseconds;
      final terms = searchTerms(query);
      // 候选先换成这一轮的结果条目，再交给仓库成批核对：按来源种类一次读回
      // 当前行，返回按候选顺序核对通过的命中。核对条数由 limit 截住，凑够
      // 之后不再为后面的候选计算版本摘要。
      //
      // 同一来源的多个片段只留排在最前的一段：融合按片段计分，长页会连着
      // 命中好几段，按片段交给核对会把 limit 个名额花在同一份来源上，随后按
      // 来源标识合并时结果只剩很少几条。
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
        // 只由向量一路命中的来源才标“按意思”；两路都命中的按下关键词处理。
        final semanticOnly =
            vectorKeys.contains(candidate.sourceKey) &&
            !textKeys.contains(candidate.sourceKey);
        stubs.add(hitForCandidate(locator, candidate, semantic: semanticOnly));
      }
      final verified = await repository.verify(
        stubs,
        scope: scope,
        limit: limit,
      );
      verifiedOut += verified.rejected;
      // 来源命中在第几段：语义一路命中的长页没有字面词时，摘要按这一段的位置
      // 取窗口，不再退回页首。
      final chunkOf = <String, int>{};
      for (final candidate in candidates) {
        chunkOf.putIfAbsent(candidate.sourceKey, () => candidate.chunk);
      }
      EvidenceHit withSnippet(EvidenceHit fresh) {
        final chunk = chunkOf[fresh.identity];
        return fresh.copyWith(
          literal: false,
          // 摘要按当前记录重新计算：向量集合不存正文，候选里也可能只有片段。
          snippet: searchSnippet(
            fresh.text,
            terms,
            limit: 100,
            fallbackAt: chunk == null
                ? null
                : semanticChunkStartOf(fresh.text, chunk),
          ),
        );
      }

      final hits = [for (final fresh in verified.hits) withSnippet(fresh)];
      _requireCurrent(generation);
      return IndexResult(
        hits: hits,
        entries: entries,
        embedFailure: embedFailure,
        vectorFailure: vectorFailure,
        timings: EvidenceTimings(
          embedMs: embedMs,
          indexMs: indexMs,
          totalMs: total.elapsedMilliseconds,
          verifiedOut: verifiedOut,
          candidates: candidates.length,
        ),
      );
    } on TimeoutException {
      // 索引这一段等过了预算：本地索引没有按时回包，按超时退回原文，页面上
      // 的“正在检索…”到此为止。
      return IndexResult(
        failure: generation == _generation && !_closed
            ? IndexFailure.timeout
            : IndexFailure.cancelled,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    } catch (_) {
      // 文本集合打不开或读取失败时退回原文；调用方只看 usable。
      return IndexResult(
        failure: generation == _generation && !_closed
            ? IndexFailure.error
            : IndexFailure.cancelled,
        timings: EvidenceTimings(
          embedMs: embedMs,
          totalMs: total.elapsedMilliseconds,
        ),
      );
    }
  }

  /// 索引这一段还剩多少预算；用完时不等索引回包，整次检索按超时返回。
  ///
  /// 预算从整次检索开始时算起，两路共用一个：文本集合的全文查询与向量集合的
  /// 查询本来并行，但两者都要排在各自后台线程的串行队列上，谁落在刷新收尾之后
  /// 谁就得等。这里只给等待设上界，不取消已经在跑的那一条请求。
  Duration _remainingBudget(Stopwatch total, Duration limit) {
    final left = limit - total.elapsed;
    return left.isNegative ? Duration.zero : left;
  }

  /// 句柄报“已经关闭”时把它从服务里丢掉，下一次按同一路径重开。
  ///
  /// 后台线程可能在句柄检查之后、请求发出之前退出，那一次请求因此拿到
  /// [VectorStoreClosedException]；索引是派生数据，丢掉死句柄重开即可，不必让
  /// 这一进程内的检索一直失败到重启应用。
  void _forgetClosedStore(_StoreHandle handle, Object error) {
    if (error is! VectorStoreClosedException) return;
    handle.store = null;
  }

  /// 文本集合的一路检索：一次回包同时给出候选与片段条数。
  ///
  /// 失败不在这里抛出，而是收进返回值：这一路与嵌入请求并发，嵌入失败时整次
  /// 查找只按关键词给出结果，文本这一路失败时退回原文，两种口径都由调用方决定。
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
    required String query,
    required int k,
    required VectorPrefilter? prefilter,
  }) async {
    try {
      final textStore = await _requireTextStore(generation);
      final result = await textStore.searchText(
        query,
        k: k,
        prefilter: prefilter,
        includeContent: false,
      );
      _requireCurrent(generation);
      return (
        entries: result.entries,
        candidates: result.hits,
        error: null,
        stack: null,
      );
    } catch (error, stack) {
      _forgetClosedStore(_textHandle, error);
      return (
        entries: 0,
        candidates: const <StoredVector>[],
        error: error,
        stack: stack,
      );
    }
  }

  /// 向量集合的一路检索；失败收进返回值，由调用方按“只用关键词”处理。
  ///
  /// 这里不抛异常：这一路的 Future 与文本一路同时投出去，文本一路先失败时调用方
  /// 已经返回，抛出来的错误就没人接收，会变成一条无人处理的异步错误。
  Future<({List<StoredVector> hits, Object? error, StackTrace? stack})>
  _vectorCandidates({
    required int generation,
    required List<double> vector,
    required int k,
    required VectorPrefilter? prefilter,
  }) async {
    try {
      final store = await _requireVectorStore(generation);
      final hits = await store.search(vector, k: k, prefilter: prefilter);
      _requireCurrent(generation);
      return (hits: hits, error: null, stack: null);
    } catch (error, stack) {
      return (hits: const <StoredVector>[], error: error, stack: stack);
    }
  }

  /// 索引规模与最近一次更新的结果，给设置页显示。
  ///
  /// 条数与来源数取文本集合：它总是参与检索，也是检索结果条数的来源。模型键
  /// 直接取当前嵌入来源，不由向量句柄给出，这样向量集合结构损坏时设置页仍能
  /// 读出正文索引的规模。读取状态会打开索引库；文本集合打不开时异常交给调用
  /// 方，设置页据此显示失败说明。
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
    final textStore = await _requireTextStore(generation);
    final text = await _useStore(_textHandle, generation, () async {
      // 三条读取都在文本集合这一条串行队列上，并发投递只省线程切换，不减
      // 队列里的工作；不要因此拆成三个 await。
      final values = await Future.wait<Object?>([
        textStore.entryCount(),
        textStore.sourceCount(),
        textStore.meta('built_at'),
      ]);
      return (
        entries: values[0]! as int,
        sources: values[1]! as int,
        builtAt: values[2] as String?,
      );
    });
    _requireCurrent(generation);
    // 向量这一份的规模单独读：它坏了不该让整页统计一起失败，但也不能不声不响
    // 地只报文本集合，让界面上与“语义检索正常”无法区分。
    int? vectorEntries;
    String? vectorProblem;
    try {
      final vectorStore = await _requireVectorStore(generation);
      vectorEntries = await _useStore(
        _vectorHandle,
        generation,
        vectorStore.entryCount,
      );
      _requireCurrent(generation);
    } catch (error) {
      if (_closed || generation != _generation) rethrow;
      vectorProblem = '$error';
    }
    return IndexStats(
      configured: true,
      entries: text.entries,
      sources: text.sources,
      modelKey: spec.indexKey,
      builtAt: text.builtAt,
      lastRefresh: _lastRefresh,
      vectorEntries: vectorEntries,
      vectorProblem: vectorProblem,
    );
  }

  /// 清空全部记录之前释放索引句柄：关闭 collection 但不关闭服务。
  ///
  /// 索引目录由删除本机数据的流程删除；嵌入来源保持配置，下一次刷新会在同一
  /// 路径重新建立 collection。已经发出的索引请求按取消处理，不会写回旧句柄。
  Future<void> release() async {
    if (_closed) return;
    _invalidateOperations();
    final text = _textHandle.store;
    final vector = _vectorHandle.store;
    final memory = _memoryHandle.store;
    _lastRefresh = null;
    // 三份 collection 各自关闭：关一份不必等另外两份。
    await Future.wait([
      _closeHandle(_textHandle, text),
      _closeHandle(_vectorHandle, vector),
      _closeHandle(_memoryHandle, memory),
    ]);
  }

  /// 关掉一份 collection 的句柄并把句柄位清空。
  ///
  /// 不排在 [handle.run] 的队列里：正在进行的打开可能还在等后台线程回包，排在
  /// 它后面会让关闭一直等下去，换空间与释放数据时整个界面跟着卡住。这里改为等
  /// 那次打开自己结束再关它：换空间之前要保证目录里的文件都已经释放，否则
  /// Windows 上紧接着改名会拿到“拒绝访问”。
  Future<void> _closeHandle(_StoreHandle handle, VectorStore? store) async {
    final opening = handle.opening;
    handle.store = null;
    handle.opening = null;
    if (store == null && opening != null) {
      try {
        store = await opening;
      } catch (_) {
        // 打不开就没有东西要关。
        store = null;
      }
    }
    if (store == null) return;
    try {
      await store.close();
    } catch (_) {
      // 关闭报错不改变“句柄已经释放”这个判断。
    }
  }

  /// 清空两份索引的条目；记忆索引与嵌入配置无关，已经在用时一并清空。
  ///
  /// 文本集合即使这次运行还没有打开过也要打开再清空，避免磁盘上留着旧索引；
  /// 向量集合只在配置了嵌入来源、知道该开哪个模型目录时清理。清空复用已经
  /// 打开的句柄，不另开一份：同一个 collection 同一时刻只允许一个句柄，另开
  /// 会撞上“索引正被占用”，也会把旧句柄留在后台线程里。
  Future<void> clear() async {
    if (_closed) return;
    _invalidateOperations();
    final generation = _generation;
    final spec = client?.spec;
    final textStore = await _requireTextStore(generation);
    await _useStore(_textHandle, generation, textStore.clear);
    if (spec != null) {
      final vectorStore = await _requireVectorStore(generation);
      await _useStore(_vectorHandle, generation, vectorStore.clear);
    }
    // 没有打开过的记忆索引不在这里新建：它只保存记忆正文，下一次召回会按
    // 记忆表重新同步。
    await _useStore(
      _memoryHandle,
      generation,
      () async => _memoryHandle.store?.clear(),
    );
    if (generation == _generation) _lastRefresh = null;
  }

  Future<void> close() {
    final closing = _closing;
    if (closing != null) return closing;
    _closed = true;
    _invalidateOperations();
    final text = _textHandle.store;
    final vector = _vectorHandle.store;
    final memory = _memoryHandle.store;
    final next = _closing = Future.wait([
      _closeHandle(_textHandle, text),
      _closeHandle(_vectorHandle, vector),
      _closeHandle(_memoryHandle, memory),
    ]);
    _client?.dispose();
    _client = null;
    return next;
  }
}

/// 一份 collection 的句柄、正在进行的打开与其串行队列。
///
/// 文本、向量与记忆各一份：换模型只把向量这一份关掉，别的一份保持打开；
/// 打开期间另一个调用复用同一个 Future，不重复建表。队列也按 collection
/// 分开，一份的写入与收尾不挡住另一份。
class _StoreHandle {
  VectorStore? store;
  Future<VectorStore>? opening;

  Future<void> _operations = Zone.root.run(Future<void>.value);

  /// 把一次读写排到这一份 collection 的队尾。
  Future<T> run<T>(Future<T> Function() operation) {
    final next = _operations.then((_) => operation());
    // 每个请求处理自己的失败，后续操作仍可关闭或重新打开索引。
    _operations = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }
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

  /// 向量集合里的片段条数；没有配置嵌入来源、或者这一份打不开时为空。
  final int? vectorEntries;

  /// 向量集合这一份打不开或读不出规模时的说明；为空表示这一份可以正常读取。
  ///
  /// 文本集合照常可用，所以整页统计不因此失败；界面按它说明语义一路没有参与。
  final String? vectorProblem;
}

/// 索引结构损坏被重建时交给本机诊断记录的说明；原文与调用栈不进入界面。
class _IndexRebuilt implements Exception {
  const _IndexRebuilt(this.reason);

  final String reason;

  @override
  String toString() => '检索索引结构损坏，已重建空索引：$reason';
}

/// 向量一路查询失败时交给本机诊断记录的说明；这次检索仍然只用关键词。
class _QueryFailed implements Exception {
  const _QueryFailed(this.reason, this.cause);

  final String reason;

  /// 失败原文；诊断记录要留着它，排查时才知道是哪一类失败。
  final Object cause;

  @override
  String toString() => '$reason：$cause';
}
