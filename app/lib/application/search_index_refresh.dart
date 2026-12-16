part of 'search_index_service.dart';

/// 单一文档混合 collection 的增量比对与嵌入刷新流水线（ADR-0124 决定第 1 条）。
extension _SearchIndexRefresh on SearchIndexService {
  Future<IndexRefreshResult> _refresh(
    int generation, {
    int? maxSources,
    bool force = false,
  }) async {
    try {
      return await _runRefresh(
        generation,
        maxSources: maxSources,
        force: force,
      );
    } finally {
      if (generation == _generation) {
        _refreshing = null;
        if (_catchUpPending) {
          _catchUpPending = false;
          scheduleMicrotask(() {
            if (_closed || generation != _generation) return;
            unawaited(
              refresh().then<void>(
                (_) {},
                onError: (Object _, StackTrace _) {},
              ),
            );
          });
        }
      }
    }
  }

  Future<IndexRefreshResult> _runRefresh(
    int generation, {
    int? maxSources,
    bool force = false,
  }) async {
    final embedding = client;
    final spec = _activeSpec;
    final now = clock();
    _catchUpPending = false;
    try {
      // 先经数据库读锁拉取来源并在等待后复核代次，避免在恢复或清库换库期间
      // 抢先打开向量存储并把上一代结果写进新库。
      final sources = await repository.semanticSources();
      _requireCurrent(generation);
      final currentEpoch = await epoch?.call() ?? '0';
      final store = await _requireStore(generation, spec);
      final cleared = await _prepareStore(
        generation,
        store,
        currentEpoch,
        withEmbedding: embedding != null,
      );
      _requireCurrent(generation);
      final keep = {for (final source in sources) source.locator.sourceKey};
      final existingMap = await _useStore(
        generation,
        () => store.indexedSources(keep.toList(growable: false)),
      );
      final targets = maxSources == null
          ? sources
          : sources.take(maxSources).toList(growable: false);

      final sendAllowed = embedding == null ? null : canSend;
      final pending = <_PendingSource>[];
      var chunked = 0;
      for (final source in targets) {
        _requireCurrent(generation);
        final key = source.locator.sourceKey;
        final existing = existingMap[key];
        final sendable =
            embedding != null && (sendAllowed?.call(source) ?? true);
        final changed =
            existing == null ||
            existing.sourceVersion != source.sourceVersion ||
            force;
        final dropVector =
            embedding != null &&
            !sendable &&
            existing != null &&
            existing.hasVector;
        // 版本未变且不需要补向量或去掉向量时不再分块；分块只对真正要写的
        // 来源做，长材料每轮重建的首要开销就在这里。
        final needsChunks =
            changed || (sendable && !existing.hasVector) || dropVector;
        final List<({int index, int start, String text})> chunks;
        if (needsChunks) {
          chunked++;
          chunks = semanticChunks(source.content);
        } else {
          chunks = const [];
        }
        final textStale =
            changed || (needsChunks && existing.chunks != chunks.length);
        final needsVector = sendable && (textStale || !existing.hasVector);
        pending.add(
          _PendingSource(
            locator: source.locator,
            sourceVersion: source.sourceVersion,
            sendable: sendable,
            chunks: chunks,
            needsTextOnly: (textStale || dropVector) && !needsVector,
            needsVector: needsVector,
            textStale: textStale,
            previousChunks: existing?.chunks ?? 0,
          ),
        );
      }
      final targetCount = targets.length;
      sources.clear();

      var textWritten = 0;
      var embedded = 0;
      var lateSkipped = 0;
      var deletedEntries = 0;
      var cached = 0;
      var embedMs = 0;
      var writeMs = 0;
      var cleanupMs = 0;
      EmbeddingSourceUnavailable? sourceDown;

      // 1. 先写入无需嵌入或不在发送范围内的来源（只写正文与标量字段）。
      final textOnlyPending = [
        for (final item in pending)
          if (item.needsTextOnly) item,
      ];
      var textStart = 0;
      while (textStart < textOnlyPending.length) {
        _requireCurrent(generation);
        var textEnd = textStart;
        var windowChunks = 0;
        while (textEnd < textOnlyPending.length) {
          final size = textOnlyPending[textEnd].chunkCount;
          if (textEnd > textStart &&
              windowChunks + size > SearchIndexService._refreshWindowChunks) {
            break;
          }
          windowChunks += size;
          textEnd++;
        }
        final window = textOnlyPending.sublist(textStart, textEnd);
        textStart = textEnd;
        final writeStarted = DateTime.now();
        final currentVersions = await repository.semanticSourceVersions([
          for (final item in window) item.locator,
        ]);
        final writes = <VectorSourceWrite>[];
        final writeItems = <_PendingSource>[];
        for (final item in window) {
          _requireCurrent(generation);
          if (currentVersions[item.locator.sourceKey] != item.sourceVersion) {
            lateSkipped++;
            item.abandoned = true;
            item.releaseChunks();
            continue;
          }
          writes.add(
            VectorSourceWrite(
              locator: item.locator,
              sourceVersion: item.sourceVersion,
              previousChunks: item.previousChunks,
              createdAt: formatDateTime(now),
              chunks: [for (final chunk in item.chunks) chunk.text],
            ),
          );
          writeItems.add(item);
        }
        try {
          if (writes.isNotEmpty) {
            deletedEntries += await _useStore(
              generation,
              () => store.writeSources(writes),
              write: true,
            );
          }
          for (final item in writeItems) {
            textWritten++;
            item.written = true;
          }
        } catch (_) {
          if (_closed || generation != _generation) rethrow;
          for (final item in writeItems) {
            item.failed = true;
          }
        } finally {
          writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
          for (final item in writeItems) {
            item.releaseChunks();
          }
        }
      }

      // 2. 再为需要嵌入的来源请求向量并连同正文一并写入同一混合集合。
      final vectorPending = [
        for (final item in pending)
          if (item.needsVector) item,
      ];
      for (final item in pending) {
        if (!item.needsVector && !item.needsTextOnly) item.releaseChunks();
      }
      if (embedding != null &&
          embedding.usesNetwork &&
          !_canUseNetwork &&
          vectorPending.isNotEmpty) {
        sourceDown = const EmbeddingSourceUnavailable('请先阅读并同意用户须知与隐私政策');
      }

      var start = 0;
      while (start < vectorPending.length && sourceDown == null) {
        _requireCurrent(generation);
        var end = start;
        var windowChunks = 0;
        while (end < vectorPending.length) {
          final size = vectorPending[end].chunkCount;
          if (end > start &&
              windowChunks + size > SearchIndexService._refreshWindowChunks) {
            break;
          }
          windowChunks += size;
          end++;
        }
        final window = vectorPending.sublist(start, end);
        final byHash = <String, List<_ChunkJob>>{};
        for (var index = 0; index < window.length; index++) {
          for (var chunk = 0; chunk < window[index].chunks.length; chunk++) {
            final text = window[index].chunks[chunk].text;
            (byHash[embeddingTextHash(text)] ??= <_ChunkJob>[]).add(
              _ChunkJob(index, chunk, text),
            );
          }
        }
        final hashes = byHash.keys.toList(growable: false);
        final vectors = <String, List<double>>{};
        final embedStarted = Stopwatch()..start();
        final embedder = embedding!;
        final writeCache = await _shouldWriteCache();
        if (hashes.isNotEmpty) {
          try {
            vectors.addAll(await embedder.lookupVectors(hashes));
          } on EmbeddingSourceUnavailable catch (error) {
            if (_closed || generation != _generation) rethrow;
            sourceDown ??= error;
          } on Object {
            if (_closed || generation != _generation) rethrow;
          }
        }
        for (final entry in byHash.entries) {
          if (vectors.containsKey(entry.key)) cached += entry.value.length;
        }
        final missing = [
          for (final hash in hashes)
            if (!vectors.containsKey(hash))
              (hash: hash, text: byHash[hash]!.first.text),
        ];
        final batches = _embedBatches(missing, (job) => job.text);
        var nextBatch = 0;
        Future<void> worker() async {
          while (sourceDown == null) {
            final index = nextBatch++;
            if (index >= batches.length) return;
            _requireCurrent(generation);
            final batch = batches[index];
            final texts = [for (final job in batch) job.text];
            var got = const <List<double>>[];
            var ok = false;
            for (
              var attempt = 0;
              attempt < SearchIndexService._embedBatchAttempts;
              attempt++
            ) {
              try {
                got = await embedder.embedBatch(texts, writeCache: writeCache);
                ok = got.length == texts.length;
              } on EmbeddingSourceUnavailable catch (error) {
                if (_closed || generation != _generation) rethrow;
                sourceDown ??= error;
                return;
              } catch (_) {
                if (_closed || generation != _generation) rethrow;
                ok = false;
              }
              if (ok) break;
            }
            if (ok) {
              for (var i = 0; i < batch.length; i++) {
                vectors[batch[i].hash] = got[i];
              }
              continue;
            }
            for (final job in batch) {
              _requireCurrent(generation);
              try {
                vectors[job.hash] = await embedder.embed(
                  job.text,
                  writeCache: writeCache,
                );
              } on EmbeddingSourceUnavailable catch (error) {
                if (_closed || generation != _generation) rethrow;
                sourceDown ??= error;
                return;
              } catch (_) {
                if (_closed || generation != _generation) rethrow;
              }
            }
          }
        }

        await Future.wait([
          for (
            var index = 0;
            index <
                math.min(SearchIndexService._embedConcurrency, batches.length);
            index++
          )
            worker(),
        ]);
        embedMs += embedStarted.elapsedMilliseconds;

        for (final entry in byHash.entries) {
          final vector = vectors[entry.key];
          if (vector == null) {
            for (final job in entry.value) {
              window[job.source].embedFailed = true;
            }
            continue;
          }
          for (final job in entry.value) {
            window[job.source].vectors[job.chunk] = vector;
          }
        }

        final writeStarted = DateTime.now();
        final currentVersions = await repository.semanticSourceVersions([
          for (final item in window) item.locator,
        ]);
        final writes = <VectorSourceWrite>[];
        final writeItems = <_PendingSource>[];
        for (final item in window) {
          _requireCurrent(generation);
          if (currentVersions[item.locator.sourceKey] != item.sourceVersion) {
            lateSkipped++;
            item.abandoned = true;
            item.releaseChunks();
            continue;
          }
          final hasVectors = !item.embedFailed && item.complete;
          if (!hasVectors) {
            item.failed = true;
            // 嵌入未拿到时如果正文已过期，仍然先写正文保证关键词检索可用。
            if (!item.textStale) {
              item.releaseChunks();
              continue;
            }
          }
          writes.add(
            VectorSourceWrite(
              locator: item.locator,
              sourceVersion: item.sourceVersion,
              previousChunks: item.previousChunks,
              createdAt: formatDateTime(now),
              chunks: [for (final chunk in item.chunks) chunk.text],
              hashes: hasVectors
                  ? [
                      for (final chunk in item.chunks)
                        embeddingTextHash(chunk.text),
                    ]
                  : const [],
              vectors: hasVectors
                  ? [
                      for (final vector in item.vectors)
                        normalizeVectorF32(vector!),
                    ]
                  : const [],
              normalized: hasVectors,
            ),
          );
          writeItems.add(item);
        }
        try {
          if (writes.isNotEmpty) {
            deletedEntries += await _useStore(
              generation,
              () => store.writeSources(writes),
              write: true,
            );
          }
          for (final item in writeItems) {
            textWritten++;
            item.written = true;
            if (!item.failed) embedded++;
          }
        } catch (_) {
          if (_closed || generation != _generation) rethrow;
          for (final item in writeItems) {
            item.failed = true;
          }
        } finally {
          writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
          for (final item in writeItems) {
            item.releaseChunks();
          }
        }
        start = end;
      }

      // 嵌入来源整体不可用而未处理的条目：如正文过期则补写正文，同时记失败。
      final fallbackWrites = <VectorSourceWrite>[];
      final fallbackItems = <_PendingSource>[];
      for (final item in vectorPending.skip(start)) {
        item.failed = true;
        if (item.textStale && item.chunks.isNotEmpty) {
          fallbackWrites.add(
            VectorSourceWrite(
              locator: item.locator,
              sourceVersion: item.sourceVersion,
              previousChunks: item.previousChunks,
              createdAt: formatDateTime(now),
              chunks: [for (final chunk in item.chunks) chunk.text],
            ),
          );
          fallbackItems.add(item);
        }
        item.releaseChunks();
      }
      if (fallbackWrites.isNotEmpty) {
        final writeStarted = DateTime.now();
        try {
          deletedEntries += await _useStore(
            generation,
            () => store.writeSources(fallbackWrites),
            write: true,
          );
          textWritten += fallbackItems.length;
        } catch (_) {
          if (_closed || generation != _generation) rethrow;
        } finally {
          writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
        }
      }

      final cleanupStarted = DateTime.now();
      var pruned = 0;
      await _useStore(generation, () async {
        if (maxSources == null) {
          pruned = await store.pruneSources(keep);
        }
        final failedKeys = {
          for (final item in pending)
            if (item.failed &&
                !existingMap.containsKey(item.locator.sourceKey) &&
                !item.written)
              item.locator.sourceKey,
        };
        final liveCount = keep.difference(failedKeys).length;
        await store.finishRefresh(
          builtAt: formatDateTime(now),
          sourceCount: liveCount,
          writtenEntries: textWritten,
          removedEntries: deletedEntries + pruned,
        );
      }, write: true);
      cleanupMs = DateTime.now().difference(cleanupStarted).inMilliseconds;
      _requireCurrent(generation);

      var skipped = 0;
      var failed = 0;
      for (final item in pending) {
        if (item.failed) {
          failed++;
          continue;
        }
        if (item.abandoned) continue;
        if (!item.written) skipped++;
      }

      final result = IndexRefreshResult(
        embedded: embedding == null ? textWritten : embedded,
        textWritten: textWritten,
        skipped: skipped,
        lateSkipped: lateSkipped,
        failed: failed,
        removed: deletedEntries + pruned,
        total: targetCount,
        cached: cached,
        failure: failed == 0 ? IndexFailure.none : IndexFailure.error,
        embedMs: embedMs,
        writeMs: writeMs,
        cleanupMs: cleanupMs,
        scanned: targetCount,
        chunked: chunked,
        cleared: cleared ? 1 : 0,
        sourceProblem: sourceDown?.message,
      );
      _lastRefresh = result;
      return result;
    } on Object {
      if (_closed || generation != _generation) {
        return const IndexRefreshResult(failure: IndexFailure.cancelled);
      }
      rethrow;
    }
  }

  String? _readShareSignature() {
    final read = shareSignature;
    if (read == null) return null;
    try {
      return read();
    } on Object {
      return null;
    }
  }

  Future<bool> _prepareStore(
    int generation,
    VectorStore store,
    String currentEpoch, {
    required bool withEmbedding,
  }) async {
    final epochMatches =
        await _useStore(generation, () => store.meta('epoch')) == currentEpoch;
    final signature = withEmbedding ? _readShareSignature() : null;
    final storedSignature = signature == null
        ? null
        : await _useStore(generation, () => store.meta('share_signature'));
    if (!epochMatches) {
      await _useStore(generation, () async {
        await store.clear();
        await store.setMeta('epoch', currentEpoch);
        if (signature != null) {
          await store.setMeta('share_signature', signature);
        }
      }, write: true);
      return true;
    }
    // 可发送范围变化不清集合：能继续发送的来源保留向量与正文，范围外的
    // 来源在逐来源比对时只去掉向量、保留全文，范围从无到有再按需补向量。
    if (signature != null && storedSignature != signature) {
      await _useStore(
        generation,
        () => store.setMeta('share_signature', signature),
        write: true,
      );
    }
    return false;
  }

  Future<bool> _shouldWriteCache() async {
    final probe = cacheWrites;
    if (probe == null) return false;
    try {
      return await probe();
    } on Object {
      return false;
    }
  }

  List<List<T>> _embedBatches<T>(List<T> jobs, String Function(T) textOf) {
    final batches = <List<T>>[];
    var current = <T>[];
    var chars = 0;
    for (final job in jobs) {
      final length = textOf(job).length;
      if (current.isNotEmpty &&
          (current.length >= SearchIndexService._embedBatchMaxItems ||
              chars + length > SearchIndexService._embedBatchMaxChars)) {
        batches.add(current);
        current = <T>[];
        chars = 0;
      }
      current.add(job);
      chars += length;
    }
    if (current.isNotEmpty) batches.add(current);
    return batches;
  }
}

class _PendingSource {
  _PendingSource({
    required this.locator,
    required this.sourceVersion,
    required this.sendable,
    required List<({int index, int start, String text})> chunks,
    required this.needsTextOnly,
    required this.needsVector,
    required this.textStale,
    required this.previousChunks,
  }) : _chunks = chunks,
       chunkCount = chunks.length,
       vectors = List<List<double>?>.filled(chunks.length, null);

  final SemanticLocator locator;
  final String sourceVersion;
  final bool sendable;
  final int chunkCount;
  final bool needsTextOnly;
  final bool needsVector;
  final bool textStale;
  final int previousChunks;
  final List<List<double>?> vectors;

  List<({int index, int start, String text})>? _chunks;
  List<({int index, int start, String text})> get chunks => _chunks ?? const [];
  void releaseChunks() => _chunks = null;

  bool written = false;
  bool abandoned = false;
  bool embedFailed = false;
  bool failed = false;

  bool get complete => vectors.every((vector) => vector != null);
}

class _ChunkJob {
  const _ChunkJob(this.source, this.chunk, this.text);

  final int source;
  final int chunk;
  final String text;
}
