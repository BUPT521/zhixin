part of 'search_index_service.dart';

/// 记忆索引：把当前记忆表同步进一份只做全文索引的 collection，再按查询排序。
///
/// 这里是检索索引服务的 part：记忆索引与检索索引共用同一个实例的代次、句柄
/// 队列与读取位置登记（[IndexCursorNames.memory]），拆成独立类要先把这些状态
/// 抽成一个对象；本轮先把这段代码从主文件分出来，`MemoryRelevanceRanker` 的
/// 接口与排序结果都不变。
extension _SearchIndexMemory on SearchIndexService {
  /// 取记忆索引句柄；第一次排序时才在后台 isolate 里打开并建表。
  Future<VectorStore> requireMemoryStore(int generation) =>
      _requireStoreHandle(_memoryHandle, generation, _openMemoryCollection);

  Future<VectorStore> _openMemoryCollection() async {
    final opener = _openMemoryStore;
    return opener != null
        ? await opener()
        : await IsolateVectorStore.open(
            path: memoryIndexDirectory,
            // 记忆只做全文索引：正文多是个人说明，共享范围按材料定义，没有覆盖
            // 记忆；而且一次回答最多带入四十条，正文本来就会整段进提示词。
            spec: textOnlyModelSpec,
            logDirectory: indexLogPath,
            onRebuild: _recordRebuild,
          );
  }

  /// 记忆召回的排序：先按当前记忆表同步索引，再在候选里按查询相关度给出先后。
  ///
  /// 只维护记忆正文的全文索引，不调用嵌入来源：记忆正文是个人说明，嵌入来源
  /// 的共享范围按材料定义，没有覆盖记忆，联网发送需要单独的决定；而且一次回答
  /// 最多带入四十条记忆，正文本来就会整段进提示词，向量排序的收益有限。索引
  /// 不可用或同步失败时返回空值，调用方退回本机的二元组排序。
  ///
  /// [memories] 是当前有效且未过期的全部记忆，[candidateIds] 是本次范围内由
  /// 仓库筛出的候选；同步以 [memories] 为准，删除不在其中的来源。
  Future<List<String>?> memoryRelevanceOrder({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
  }) => _memorySearchIds(
    query: query,
    memories: memories,
    candidateIds: candidateIds,
    limit: candidateIds.length,
  );

  /// 主动读记忆的命中：按 [memories] 同步之后，在 [candidateIds] 里取最相关
  /// 的前 [limit] 条。
  Future<List<String>?> memorySearchOrder({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
    required int limit,
  }) => _memorySearchIds(
    query: query,
    memories: memories,
    candidateIds: candidateIds,
    limit: limit,
  );

  Future<List<String>?> _memorySearchIds({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
    required int limit,
  }) async {
    final text = query.trim();
    if (_closed || text.isEmpty || candidateIds.isEmpty) return null;
    final generation = _generation;
    try {
      final store = await requireMemoryStore(generation);
      final currentEpoch = await epoch?.call() ?? '0';
      // 每条记忆的来源版本只算一次：要不要同步、命中是否仍是当前正文都用它。
      final versions = <String, String>{
        for (final memory in memories) memory.id: memorySourceVersion(memory),
      };
      // 读取位置在同步之前读：这一轮同步之后再推进，期间到达的提交留给下一轮。
      final memoryHead = await _readHeadCommit();
      await _serialMemorySync(() async {
        final synced = _memorySynced;
        if (synced != null &&
            synced.matches(store, generation, currentEpoch, versions)) {
          // 记忆与上一次同步完全一致：不再逐条核对索引，只把读取位置跟上。
          if (memoryHead != synced.head) {
            await _advanceIndexPosition(IndexCursorNames.memory, memoryHead);
            synced.head = memoryHead;
          }
          return;
        }
        // 同步进行中或失败时不留旧状态：下一次一定重新核对。
        _memorySynced = null;
        await _syncMemoryStore(
          store,
          generation,
          currentEpoch,
          memories,
          versions,
        );
        // 记忆索引的读取位置只登记进度，不阻止裁剪；召回本身每次按记忆表的
        // 版本判断要不要重写，所以位置落后不会漏掉内容（方案 3.12）。
        await _advanceIndexPosition(IndexCursorNames.memory, memoryHead);
        _requireCurrent(generation);
        _memorySynced = _MemorySyncState(
          store: store,
          generation: generation,
          epoch: currentEpoch,
          versions: versions,
          head: memoryHead,
        );
      });
      final candidates = {for (final id in candidateIds) memorySourceKey(id)};
      // 候选覆盖全部有效记忆时预过滤没有意义，省掉一条可能上千项的 `in (...)`。
      final prefilter = candidateIds.length >= memories.length
          ? null
          : SourceKeysVectorPrefilter(candidates);
      // 每条记忆是若干正文片段加一块检索线索，按片段取 [limit] 条去重之后会
      // 少于 [limit] 条记忆，所以这里先取四倍再按记忆编号去重。
      final hits = await _useStore(
        _memoryHandle,
        generation,
        () => store.searchText(
          ftsQuery(text),
          k: math.min(400, limit * 4),
          prefilter: prefilter,
          includeContent: false,
        ),
      );
      _requireCurrent(generation);
      final order = <String>[];
      final seen = <String>{};
      for (final hit in hits.hits) {
        final id = memoryIdOf(hit.sourceKey);
        if (id == null || !seen.add(id)) continue;
        // 只认可与当前正文一致的结果：同步期间被编辑或删除的条目不参与排序。
        if (versions[id] != hit.sourceVersion) continue;
        order.add(id);
      }
      return order.length > limit ? order.sublist(0, limit) : order;
    } on Object {
      return null;
    }
  }

  /// 记忆同步一次只跑一份：两份同步交错时，索引里的条目可能一半来自旧的
  /// 记忆列表、一半来自新的，而记下的同步状态只对得上其中一份。
  Future<void> _serialMemorySync(Future<void> Function() body) {
    final next = _memorySyncQueue.then((_) => body());
    _memorySyncQueue = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// 按 [memories] 同步记忆索引：数据代次变了先清空，再逐条补写版本不同的
  /// 来源，最后删掉不在列表里的来源。
  Future<void> _syncMemoryStore(
    VectorStore store,
    int generation,
    String currentEpoch,
    List<Memory> memories,
    Map<String, String> versions,
  ) async {
    final now = clock();
    final storedEpoch = await _useStore(
      _memoryHandle,
      generation,
      () => store.meta('epoch'),
    );
    if (storedEpoch != currentEpoch) {
      // 与检索索引同一处理：先归零再清空，下一次按当前记忆表整份同步。
      await _resetIndexPosition(IndexCursorNames.memory);
      await _useStore(_memoryHandle, generation, () async {
        await store.clear();
        await store.setMeta('epoch', currentEpoch);
      });
    }
    final keys = [for (final memory in memories) memorySourceKey(memory.id)];
    final indexed = keys.isEmpty
        ? const <String, IndexedSource>{}
        : await _useStore(
            _memoryHandle,
            generation,
            () => store.indexedSources(keys),
          );
    var written = 0;
    // 版本或片段数不同的记忆攒成窗口批量写入：逐条 replaceSource 在上百条记忆
    // 时是上百次跨线程往返，与检索索引全量刷新同一口径按片段数切窗口。
    final pending = <VectorSourceWrite>[];
    for (final memory in memories) {
      _requireCurrent(generation);
      final chunks = memoryTexts(memory);
      if (chunks.isEmpty) continue;
      final key = memorySourceKey(memory.id);
      final version = versions[memory.id]!;
      final existing = indexed[key];
      if (existing != null &&
          existing.sourceVersion == version &&
          existing.chunks == chunks.length) {
        continue;
      }
      pending.add(
        VectorSourceWrite(
          locator: memoryLocator(memory.id),
          sourceVersion: version,
          chunks: chunks,
          previousChunks: existing?.chunks ?? 0,
          createdAt: formatDateTime(now),
        ),
      );
      written += chunks.length;
    }
    var start = 0;
    while (start < pending.length) {
      _requireCurrent(generation);
      var end = start;
      var windowChunks = 0;
      while (end < pending.length) {
        final size = pending[end].chunks.length;
        if (end > start &&
            windowChunks + size > SearchIndexService._refreshWindowChunks) {
          break;
        }
        windowChunks += size;
        end++;
      }
      final window = pending.sublist(start, end);
      start = end;
      await _useStore(
        _memoryHandle,
        generation,
        () => store.writeSources(window),
      );
    }
    await _useStore(_memoryHandle, generation, () async {
      final removed = await store.pruneSources(keys.toSet());
      if (written > 0 || removed > 0) {
        await store.finishRefresh(
          builtAt: formatDateTime(now),
          sourceCount: keys.length,
          writtenEntries: written,
          removedEntries: removed,
        );
      }
    });
  }

  /// 一条记忆写进全文索引的切片：正文切成带重叠的块，检索线索单独一块。
  ///
  /// 线索是写入时顺带给出的“用户可能怎样问到它”的短语，补的是正文用词不
  /// 重合的缺口，只进索引、不在界面显示（ADR-0051 决定第 7 条）。
  List<String> memoryTexts(Memory memory) {
    final chunks = [
      for (final chunk in semanticChunks(memory.content)) chunk.text,
    ];
    final terms = memory.searchTerms.trim();
    if (terms.isNotEmpty) chunks.add(terms);
    return chunks;
  }
}

/// 记忆索引上一次同步完成时的状态。
///
/// 下一次召回读到的记忆与这里记下的版本完全一致、索引句柄与两种代次也没变
/// 时，索引内容就是当前记忆表的样子，不必再跨 isolate 逐条核对。清空、释放
/// 与关闭都会推进代次，结构损坏重建只发生在打开时、会换一个新句柄，所以这几
/// 种情况都对不上，下一次照常同步。
class _MemorySyncState {
  _MemorySyncState({
    required this.store,
    required this.generation,
    required this.epoch,
    required this.versions,
    required this.head,
  });

  final VectorStore store;
  final int generation;
  final String epoch;

  /// 记忆编号到来源版本。
  final Map<String, String> versions;

  /// 已经登记到读取位置的 `HEAD`；只用来省掉重复登记。
  int? head;

  bool matches(
    VectorStore store,
    int generation,
    String epoch,
    Map<String, String> versions,
  ) {
    if (!identical(store, this.store) ||
        generation != this.generation ||
        epoch != this.epoch ||
        versions.length != this.versions.length) {
      return false;
    }
    for (final entry in versions.entries) {
      if (this.versions[entry.key] != entry.value) return false;
    }
    return true;
  }
}
