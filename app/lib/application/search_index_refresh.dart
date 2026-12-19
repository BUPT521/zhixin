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
      // 先经数据库读锁做轻量扫描：只取定位、时间字段与正文长度，不读取正文；
      // 扫描之后复核代次，避免在恢复或清库换库期间抢先打开向量存储并把上一代
      // 结果写进新库。正文、切片与嵌入结果只在各自的窗口里持有，窗口之间的
      // 数据在写入并确认后释放。
      final stamps = await repository.semanticSourceStamps();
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
      final keep = {for (final stamp in stamps) stamp.locator.sourceKey};
      final existingMap = await _useStore(
        generation,
        () => store.indexedSources(keep.toList(growable: false)),
      );
      final stored = await _readSourceStamps(generation, store);
      final targets = maxSources == null
          ? stamps
          : stamps.take(maxSources).toList(growable: false);

      final sendAllowed = embedding == null ? null : canSend;
      final planned = <_PlannedSource>[];
      for (final target in targets) {
        _requireCurrent(generation);
        final existing = existingMap[target.locator.sourceKey];
        final vectorEligible = isSemanticVectorSource(target.locator);
        final sendable =
            embedding != null &&
            vectorEligible &&
            (sendAllowed?.call(
                  SemanticSource(
                    locator: target.locator,
                    // 未变化的来源不再读正文，范围过滤只依据定位判断。
                    content: '',
                    sourceVersion: existing?.sourceVersion ?? '',
                  ),
                ) ??
                true);
        final stampMatched =
            !force &&
            existing != null &&
            stored[target.locator.sourceKey] == target.stamp;
        final dropVector =
            embedding != null &&
            !sendable &&
            existing != null &&
            existing.hasVector;
        // 版本戳没变、也不需要补向量或去掉向量时，不读正文也不分块。
        final needsBody =
            !stampMatched || dropVector || (sendable && !existing.hasVector);
        planned.add(
          _PlannedSource(
            locator: target.locator,
            stamp: target.stamp,
            contentBytes: target.contentBytes,
            existing: existing,
            sendable: sendable,
            stampMatched: stampMatched,
            needsBody: needsBody,
          ),
        );
      }
      final targetCount = targets.length;
      stamps.clear();

      final textPlanned = <_PlannedSource>[];
      final vectorPlanned = <_PlannedSource>[];
      var skipped = 0;
      for (final item in planned) {
        if (!item.needsBody) {
          skipped++;
        } else if (item.sendable) {
          vectorPlanned.add(item);
        } else {
          textPlanned.add(item);
        }
      }
      planned.clear();

      var textWritten = 0;
      var embedded = 0;
      var lateSkipped = 0;
      var deletedEntries = 0;
      var cached = 0;
      var embedMs = 0;
      var writeMs = 0;
      var cleanupMs = 0;
      var flushMs = 0;
      var optimizeMs = 0;
      var optimized = false;
      var contentRead = 0;
      var chunked = 0;
      var writtenEntries = 0;
      var failed = 0;
      final confirmedStamps = <String, String>{};
      final failedNewKeys = <String>{};
      EmbeddingSourceUnavailable? sourceDown;
      final vectorChunkLimit = _refreshVectorWindowChunks(spec);

      void markFailed(_PendingSource item) {
        if (item.failed) return;
        item.failed = true;
        failed++;
        if (!existingMap.containsKey(item.locator.sourceKey) && !item.written) {
          failedNewKeys.add(item.locator.sourceKey);
        }
      }

      void markWritten(_PendingSource item) {
        if (!item.written) {
          item.written = true;
          failedNewKeys.remove(item.locator.sourceKey);
        }
        item.stampConfirmed = true;
        confirmedStamps[item.locator.sourceKey] = item.stamp;
      }

      _PendingSource buildPending(
        _PlannedSource plannedSource,
        SemanticSource body,
      ) {
        contentRead++;
        final existing = plannedSource.existing;
        final changed = plannedSource.stampMatched
            ? false
            : (existing == null ||
                  existing.sourceVersion != body.sourceVersion ||
                  force);
        final sendable = plannedSource.sendable;
        final dropVector =
            embedding != null &&
            !sendable &&
            existing != null &&
            existing.hasVector;
        final needsChunks =
            changed ||
            (sendable && existing != null && !existing.hasVector) ||
            dropVector;
        final List<({int index, int start, String text})> chunks;
        if (needsChunks) {
          chunked++;
          chunks = semanticPageChunks(
            body.content,
            blocks: body.semanticBlocks,
          );
        } else {
          chunks = const [];
        }
        final textStale =
            changed ||
            (needsChunks &&
                existing != null &&
                existing.chunks != chunks.length);
        final needsVector =
            sendable &&
            chunks.isNotEmpty &&
            (textStale || existing == null || !existing.hasVector);
        final needsText = textStale || dropVector;
        final source = _PendingSource(
          locator: plannedSource.locator,
          sourceVersion: body.sourceVersion,
          sendable: sendable,
          chunks: chunks,
          needsText: needsText,
          needsVector: needsVector,
          textStale: textStale,
          previousChunks: existing?.chunks ?? 0,
          stamp: plannedSource.stamp,
        );
        // 正文版本与索引一致且不需要改向量时，这一轮就确认它的戳。
        if (!source.needsText && !source.needsVector) {
          source.stampConfirmed = true;
        }
        return source;
      }

      /// 只写正文的窗口，包括嵌入来源不可用时退回正文的窗口。
      Future<void> writeTextOnly(
        List<_PendingSource> items, {
        bool keepForVector = false,
      }) async {
        if (items.isEmpty) return;
        var start = 0;
        while (start < items.length) {
          _requireCurrent(generation);
          final end = _refreshChunkWindowEnd(
            items,
            start,
            SearchIndexService._refreshWindowChunks,
          );
          final window = items.sublist(start, end);
          start = end;
          final writeStarted = DateTime.now();
          final currentVersions = await repository.semanticSourceVersions([
            for (final item in window) item.locator,
          ]);
          final writes = <VectorSourceWrite>[];
          final writeItems = <_PendingSource>[];
          var entriesToWrite = 0;
          for (final item in window) {
            _requireCurrent(generation);
            if (currentVersions[item.locator.sourceKey] != item.sourceVersion) {
              lateSkipped++;
              item.abandoned = true;
              if (!existingMap.containsKey(item.locator.sourceKey)) {
                failedNewKeys.add(item.locator.sourceKey);
              }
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
            entriesToWrite += item.chunkCount;
          }
          try {
            if (writes.isNotEmpty) {
              deletedEntries += await _useStore(
                generation,
                () => store.writeSources(writes),
                write: true,
              );
              writtenEntries += entriesToWrite;
              textWritten += writeItems.length;
              for (final item in writeItems) {
                markWritten(item);
              }
            }
          } catch (_) {
            if (_closed || generation != _generation) rethrow;
            for (final item in writeItems) {
              markFailed(item);
            }
          } finally {
            writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
            for (final item in window) {
              if (!keepForVector ||
                  !item.needsVector ||
                  item.failed ||
                  item.abandoned) {
                item.releaseChunks();
              }
            }
          }
        }
      }

      /// 向量来源整体不可用时，只记下失败并释放切片；正文已在上一步确认写入。
      Future<void> failVector(List<_PendingSource> items) async {
        if (items.isEmpty) return;
        for (final item in items) {
          markFailed(item);
          item.releaseChunks();
        }
      }

      // 1. 先按来源窗口处理无需嵌入或不在发送范围内的来源，只写正文与标量字段。
      var textStart = 0;
      while (textStart < textPlanned.length) {
        _requireCurrent(generation);
        final end = _refreshSourceWindowEnd(
          textPlanned,
          textStart,
          (item) => item.contentBytes,
        );
        final plannedWindow = textPlanned.sublist(textStart, end);
        textStart = end;
        final bodies = await repository.semanticSourcesFor([
          for (final item in plannedWindow) item.locator,
        ]);
        final pendingWindow = <_PendingSource>[];
        for (final plannedSource in plannedWindow) {
          _requireCurrent(generation);
          final body = bodies[plannedSource.locator.sourceKey];
          if (body == null) {
            // 扫描之后被删除或正文已清空：它不再是来源，从保留集合里去掉，
            // 让收尾清理删掉索引里的旧条目。
            keep.remove(plannedSource.locator.sourceKey);
            continue;
          }
          if (body.content.trim().isEmpty) {
            keep.remove(plannedSource.locator.sourceKey);
            continue;
          }
          final item = buildPending(plannedSource, body);
          if (item.stampConfirmed) {
            skipped++;
            confirmedStamps[item.locator.sourceKey] = item.stamp;
            continue;
          }
          pendingWindow.add(item);
        }
        bodies.clear();
        await writeTextOnly(pendingWindow);
      }
      textPlanned.clear();

      // 2. 再按来源窗口处理需要嵌入的来源：读正文、分块并先确认全文写入，
      // 在正文立即可查之后才进入嵌入与向量写入；窗口结束后释放原文与切片。
      var vectorStart = 0;
      while (vectorStart < vectorPlanned.length) {
        _requireCurrent(generation);
        final end = _refreshSourceWindowEnd(
          vectorPlanned,
          vectorStart,
          (item) => item.contentBytes,
        );
        final plannedWindow = vectorPlanned.sublist(vectorStart, end);
        vectorStart = end;
        final bodies = await repository.semanticSourcesFor([
          for (final item in plannedWindow) item.locator,
        ]);
        final pendingWindow = <_PendingSource>[];
        for (final plannedSource in plannedWindow) {
          _requireCurrent(generation);
          final body = bodies[plannedSource.locator.sourceKey];
          if (body == null) {
            keep.remove(plannedSource.locator.sourceKey);
            continue;
          }
          if (body.content.trim().isEmpty) {
            keep.remove(plannedSource.locator.sourceKey);
            continue;
          }
          final item = buildPending(plannedSource, body);
          if (item.stampConfirmed) {
            skipped++;
            confirmedStamps[item.locator.sourceKey] = item.stamp;
            continue;
          }
          pendingWindow.add(item);
        }
        bodies.clear();

        // 全文阶段先于嵌入：新增或改过的页在嵌入请求发出之前已经能按全文与
        // 字面检索命中；嵌入失败时不再回滚正文，等到下一次刷新只补向量。
        await writeTextOnly([
          for (final item in pendingWindow)
            if (item.needsText) item,
        ], keepForVector: true);
        final pendingVectors = <_PendingSource>[];
        for (final item in pendingWindow) {
          if (item.needsVector && !item.failed && !item.abandoned) {
            pendingVectors.add(item);
          } else {
            item.releaseChunks();
          }
        }
        if (pendingVectors.isEmpty) continue;

        if (sourceDown == null &&
            embedding != null &&
            embedding.usesNetwork &&
            !_canUseNetwork) {
          sourceDown = const EmbeddingSourceUnavailable('请先阅读并同意用户须知与隐私政策');
        }
        if (sourceDown != null) {
          await failVector(pendingVectors);
          continue;
        }

        var start = 0;
        while (start < pendingVectors.length) {
          if (sourceDown != null) {
            await failVector(pendingVectors.sublist(start));
            break;
          }
          _requireCurrent(generation);
          final windowEnd = _refreshChunkWindowEnd(
            pendingVectors,
            start,
            vectorChunkLimit,
          );
          final window = pendingVectors.sublist(start, windowEnd);
          start = windowEnd;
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
                  got = await embedder.embedBatch(
                    texts,
                    purpose: EmbeddingPurpose.document,
                    writeCache: writeCache,
                  );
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
                    purpose: EmbeddingPurpose.document,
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
                  math.min(
                    SearchIndexService._embedConcurrency,
                    batches.length,
                  );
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
          var entriesToWrite = 0;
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
              markFailed(item);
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
                hashes: [
                  for (final chunk in item.chunks)
                    embeddingTextHash(chunk.text),
                ],
                vectors: [
                  for (final vector in item.vectors)
                    normalizeVectorF32(vector!),
                ],
                normalized: true,
              ),
            );
            writeItems.add(item);
            entriesToWrite += item.chunkCount;
          }
          try {
            if (writes.isNotEmpty) {
              deletedEntries += await _useStore(
                generation,
                () => store.writeSources(writes),
                write: true,
              );
              writtenEntries += entriesToWrite;
              for (final item in writeItems) {
                markWritten(item);
                if (!item.failed) embedded++;
              }
            }
          } catch (_) {
            if (_closed || generation != _generation) rethrow;
            for (final item in writeItems) {
              markFailed(item);
            }
          } finally {
            writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
            for (final item in window) {
              item.releaseChunks();
            }
          }
        }
      }
      vectorPlanned.clear();

      final cleanupStarted = DateTime.now();
      var pruned = 0;
      await _useStore(generation, () async {
        if (maxSources == null) {
          pruned = await store.pruneSources(keep);
        }
        final liveCount = keep.length - failedNewKeys.length;
        final maintenance = await store.finishRefresh(
          builtAt: formatDateTime(now),
          sourceCount: liveCount,
          writtenEntries: writtenEntries,
          removedEntries: deletedEntries + pruned,
        );
        flushMs = maintenance.flushMs;
        optimizeMs = maintenance.optimizeMs;
        optimized = maintenance.optimized;
      }, write: true);
      cleanupMs = DateTime.now().difference(cleanupStarted).inMilliseconds;
      _requireCurrent(generation);

      // 来源戳表与这一轮的索引状态一起收尾：只有索引里确实已是对应版本的来源
      // 才更新戳；失败、迟到跳过或本轮还没轮到的来源保留旧戳，下一次刷新按旧戳
      // 重新读正文。戳写不进状态文件时只是下一轮多读一次正文，不影响索引内容。
      final nextStamps = <String, String>{
        for (final entry in stored.entries)
          if (keep.contains(entry.key)) entry.key: entry.value,
      };
      for (final entry in confirmedStamps.entries) {
        if (keep.contains(entry.key)) nextStamps[entry.key] = entry.value;
      }
      if (!_sameSourceStamps(stored, nextStamps)) {
        try {
          await _useStore(
            generation,
            () => store.setMeta(
              'source_stamps',
              nextStamps.isEmpty ? '' : jsonEncode(nextStamps),
            ),
            write: true,
          );
        } on Object {
          if (_closed || generation != _generation) rethrow;
        }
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
        flushMs: flushMs,
        optimizeMs: optimizeMs,
        optimized: optimized,
        scanned: targetCount,
        contentRead: contentRead,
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

  Future<IndexRefreshResult> _refreshChanged(
    int generation,
    List<SemanticLocator> locators,
  ) async {
    try {
      return await _runChangedRefresh(generation, locators);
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

  /// 只处理已经由提交行解析出来的来源；全量扫描只在索引未建好、代次或可发送
  /// 范围变化时兜底。这里不维护来源戳表，下一次全量核对会补上。
  Future<IndexRefreshResult> _runChangedRefresh(
    int generation,
    List<SemanticLocator> locators,
  ) async {
    final embedding = client;
    final spec = _activeSpec;
    final now = clock();
    _catchUpPending = false;
    try {
      final currentEpoch = await epoch?.call() ?? '0';
      final store = await _requireStore(generation, spec);
      final epochMatches =
          await _useStore(generation, () => store.meta('epoch')) ==
          currentEpoch;
      final signature = embedding != null ? _readShareSignature() : null;
      final storedSignature = signature == null
          ? null
          : await _useStore(generation, () => store.meta('share_signature'));
      final builtAt = await _useStore(generation, () => store.meta('built_at'));
      _requireCurrent(generation);
      if (!epochMatches ||
          builtAt == null ||
          (signature != null && storedSignature != signature)) {
        return await _runRefresh(generation);
      }

      final existingMap = await _useStore(
        generation,
        () => store.indexedSources([
          for (final locator in locators) locator.sourceKey,
        ]),
      );
      final previousSources = await _useStore(generation, store.sourceCount);
      _requireCurrent(generation);

      var textWritten = 0;
      var embedded = 0;
      var skipped = 0;
      var lateSkipped = 0;
      var failed = 0;
      var cached = 0;
      var embedMs = 0;
      var writeMs = 0;
      var cleanupMs = 0;
      var flushMs = 0;
      var optimizeMs = 0;
      var optimized = false;
      var contentRead = 0;
      var chunked = 0;
      var writtenEntries = 0;
      var deletedEntries = 0;
      var removedSources = 0;
      final newWrittenKeys = <String>{};
      EmbeddingSourceUnavailable? sourceDown;
      final vectorChunkLimit = _refreshVectorWindowChunks(spec);

      void markFailed(_PendingSource item) {
        if (item.failed) return;
        item.failed = true;
        failed++;
      }

      void markWritten(_PendingSource item) {
        item.written = true;
        item.stampConfirmed = true;
        if (!existingMap.containsKey(item.locator.sourceKey)) {
          newWrittenKeys.add(item.locator.sourceKey);
        }
      }

      Future<void> writeTextPending(
        List<_PendingSource> items, {
        bool keepForVector = false,
      }) async {
        if (items.isEmpty) return;
        var start = 0;
        while (start < items.length) {
          _requireCurrent(generation);
          final end = _refreshChunkWindowEnd(
            items,
            start,
            SearchIndexService._refreshWindowChunks,
          );
          final window = items.sublist(start, end);
          start = end;
          final writeStarted = DateTime.now();
          final currentVersions = await repository.semanticSourceVersions([
            for (final item in window) item.locator,
          ]);
          final writes = <VectorSourceWrite>[];
          final writeItems = <_PendingSource>[];
          var entriesToWrite = 0;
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
            entriesToWrite += item.chunkCount;
          }
          try {
            if (writes.isNotEmpty) {
              deletedEntries += await _useStore(
                generation,
                () => store.writeSources(writes),
                write: true,
              );
              writtenEntries += entriesToWrite;
              textWritten += writeItems.length;
              for (final item in writeItems) {
                markWritten(item);
              }
            }
          } catch (_) {
            if (_closed || generation != _generation) rethrow;
            for (final item in writeItems) {
              markFailed(item);
            }
          } finally {
            writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
            for (final item in window) {
              if (!keepForVector ||
                  !item.needsVector ||
                  item.failed ||
                  item.abandoned) {
                item.releaseChunks();
              }
            }
          }
        }
      }

      Future<void> failVector(List<_PendingSource> items) async {
        if (items.isEmpty) return;
        for (final item in items) {
          markFailed(item);
          item.releaseChunks();
        }
      }

      var windowStart = 0;
      while (windowStart < locators.length) {
        _requireCurrent(generation);
        final windowEnd = math.min(windowStart + 8, locators.length);
        final locatorWindow = locators.sublist(windowStart, windowEnd);
        windowStart = windowEnd;
        final bodies = await repository.semanticSourcesFor(locatorWindow);
        final missing = <SemanticLocator>[];
        final textPending = <_PendingSource>[];
        final vectorPending = <_PendingSource>[];
        for (final locator in locatorWindow) {
          _requireCurrent(generation);
          final key = locator.sourceKey;
          final existing = existingMap[key];
          final body = bodies[key];
          if (body == null) {
            if (existing != null) missing.add(locator);
            continue;
          }
          if (locator.kind == 'material_page' && body.content.trim().isEmpty) {
            if (existing != null) missing.add(locator);
            continue;
          }
          contentRead++;
          final sendable =
              embedding != null &&
              isSemanticVectorSource(locator) &&
              (canSend?.call(
                    SemanticSource(
                      locator: locator,
                      content: '',
                      sourceVersion: existing?.sourceVersion ?? '',
                    ),
                  ) ??
                  true);
          final changed =
              existing == null || existing.sourceVersion != body.sourceVersion;
          final dropVector =
              embedding != null &&
              !sendable &&
              existing != null &&
              existing.hasVector;
          final needsChunks =
              changed || (sendable && !existing.hasVector) || dropVector;
          final List<({int index, int start, String text})> chunks;
          if (needsChunks) {
            chunked++;
            chunks = semanticPageChunks(
              body.content,
              blocks: body.semanticBlocks,
            );
          } else {
            chunks = const [];
          }
          final textStale =
              changed || (needsChunks && existing.chunks != chunks.length);
          final needsVector =
              sendable &&
              chunks.isNotEmpty &&
              (textStale || !existing.hasVector);
          final needsText = textStale || dropVector;
          final item = _PendingSource(
            locator: locator,
            sourceVersion: body.sourceVersion,
            sendable: sendable,
            chunks: chunks,
            needsText: needsText,
            needsVector: needsVector,
            textStale: textStale,
            previousChunks: existing?.chunks ?? 0,
            stamp: '',
          );
          if (!item.needsText && !item.needsVector) {
            skipped++;
            continue;
          }
          if (item.needsText) textPending.add(item);
          if (item.needsVector) vectorPending.add(item);
        }
        bodies.clear();

        if (missing.isNotEmpty) {
          final writeStarted = DateTime.now();
          final writes = <VectorSourceWrite>[
            for (final locator in missing)
              VectorSourceWrite(
                locator: locator,
                sourceVersion: existingMap[locator.sourceKey]!.sourceVersion,
                previousChunks: existingMap[locator.sourceKey]!.chunks,
                createdAt: formatDateTime(now),
                chunks: const [],
              ),
          ];
          try {
            deletedEntries += await _useStore(
              generation,
              () => store.writeSources(writes),
              write: true,
            );
            removedSources += writes.length;
          } catch (_) {
            if (_closed || generation != _generation) rethrow;
            failed += writes.length;
          } finally {
            writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
          }
        }

        await writeTextPending(textPending, keepForVector: true);

        final pendingVectors = <_PendingSource>[];
        for (final item in vectorPending) {
          if (item.needsVector && !item.failed && !item.abandoned) {
            pendingVectors.add(item);
          } else {
            item.releaseChunks();
          }
        }
        if (pendingVectors.isEmpty) continue;
        if (sourceDown == null &&
            embedding != null &&
            embedding.usesNetwork &&
            !_canUseNetwork) {
          sourceDown = const EmbeddingSourceUnavailable('请先阅读并同意用户须知与隐私政策');
        }
        if (sourceDown != null) {
          await failVector(pendingVectors);
          continue;
        }

        var start = 0;
        while (start < pendingVectors.length) {
          if (sourceDown != null) {
            await failVector(pendingVectors.sublist(start));
            break;
          }
          _requireCurrent(generation);
          final end = _refreshChunkWindowEnd(
            pendingVectors,
            start,
            vectorChunkLimit,
          );
          final window = pendingVectors.sublist(start, end);
          start = end;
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
          final missingHashes = [
            for (final hash in hashes)
              if (!vectors.containsKey(hash))
                (hash: hash, text: byHash[hash]!.first.text),
          ];
          final batches = _embedBatches(missingHashes, (job) => job.text);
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
                  got = await embedder.embedBatch(
                    texts,
                    purpose: EmbeddingPurpose.document,
                    writeCache: writeCache,
                  );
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
                    purpose: EmbeddingPurpose.document,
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
                  math.min(
                    SearchIndexService._embedConcurrency,
                    batches.length,
                  );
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
          var entriesToWrite = 0;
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
              markFailed(item);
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
                hashes: [
                  for (final chunk in item.chunks)
                    embeddingTextHash(chunk.text),
                ],
                vectors: [
                  for (final vector in item.vectors)
                    normalizeVectorF32(vector!),
                ],
                normalized: true,
              ),
            );
            writeItems.add(item);
            entriesToWrite += item.chunkCount;
          }
          try {
            if (writes.isNotEmpty) {
              deletedEntries += await _useStore(
                generation,
                () => store.writeSources(writes),
                write: true,
              );
              writtenEntries += entriesToWrite;
              for (final item in writeItems) {
                markWritten(item);
                if (!item.failed) embedded++;
              }
            }
          } catch (_) {
            if (_closed || generation != _generation) rethrow;
            for (final item in writeItems) {
              markFailed(item);
            }
          } finally {
            writeMs += DateTime.now().difference(writeStarted).inMilliseconds;
            for (final item in window) {
              item.releaseChunks();
            }
          }
        }
      }

      final cleanupStarted = DateTime.now();
      final sourceCount = math.max(
        0,
        previousSources + newWrittenKeys.length - removedSources,
      );
      await _useStore(generation, () async {
        final maintenance = await store.finishRefresh(
          builtAt: formatDateTime(now),
          sourceCount: sourceCount,
          writtenEntries: writtenEntries,
          removedEntries: deletedEntries,
        );
        flushMs = maintenance.flushMs;
        optimizeMs = maintenance.optimizeMs;
        optimized = maintenance.optimized;
      }, write: true);
      cleanupMs = DateTime.now().difference(cleanupStarted).inMilliseconds;
      _requireCurrent(generation);

      final result = IndexRefreshResult(
        embedded: embedding == null ? textWritten : embedded,
        textWritten: textWritten,
        skipped: skipped,
        lateSkipped: lateSkipped,
        failed: failed,
        removed: deletedEntries,
        total: locators.length,
        cached: cached,
        failure: failed == 0 ? IndexFailure.none : IndexFailure.error,
        embedMs: embedMs,
        writeMs: writeMs,
        cleanupMs: cleanupMs,
        flushMs: flushMs,
        optimizeMs: optimizeMs,
        optimized: optimized,
        scanned: locators.length,
        contentRead: contentRead,
        chunked: chunked,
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

  /// 读回上次刷新保存的来源戳表；旧状态、空串或损坏内容都按没有戳处理。
  Future<Map<String, String>> _readSourceStamps(
    int generation,
    VectorStore store,
  ) async {
    final raw = await _useStore(generation, () => store.meta('source_stamps'));
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return <String, String>{};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on FormatException {
      return <String, String>{};
    }
  }

  bool _sameSourceStamps(Map<String, String> left, Map<String, String> right) {
    if (left.length != right.length) return false;
    for (final entry in left.entries) {
      if (right[entry.key] != entry.value) return false;
    }
    return true;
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

/// 逐来源判定之后、读正文之前的一条来源：记录定位、轻量戳与是否需要读正文。
class _PlannedSource {
  _PlannedSource({
    required this.locator,
    required this.stamp,
    required this.contentBytes,
    required this.existing,
    required this.sendable,
    required this.stampMatched,
    required this.needsBody,
  });

  final SemanticLocator locator;
  final String stamp;
  final int contentBytes;
  final IndexedSource? existing;
  final bool sendable;
  final bool stampMatched;
  final bool needsBody;
}

class _PendingSource {
  _PendingSource({
    required this.locator,
    required this.sourceVersion,
    required this.sendable,
    required List<({int index, int start, String text})> chunks,
    required this.needsText,
    required this.needsVector,
    required this.textStale,
    required this.previousChunks,
    required this.stamp,
  }) : _chunks = chunks,
       chunkCount = chunks.length,
       vectors = List<List<double>?>.filled(chunks.length, null);

  final SemanticLocator locator;
  final String sourceVersion;
  final bool sendable;
  final int chunkCount;
  final bool needsText;
  final bool needsVector;
  final bool textStale;
  final int previousChunks;
  final List<List<double>?> vectors;
  final String stamp;

  List<({int index, int start, String text})>? _chunks;
  List<({int index, int start, String text})> get chunks => _chunks ?? const [];
  void releaseChunks() => _chunks = null;

  bool written = false;
  bool abandoned = false;
  bool embedFailed = false;
  bool failed = false;

  /// 这一轮结束时索引里这条来源已确认是对应 [stamp] 的版本，可以记下新戳。
  bool stampConfirmed = false;

  bool get complete => vectors.every((vector) => vector != null);
}

class _ChunkJob {
  const _ChunkJob(this.source, this.chunk, this.text);

  final int source;
  final int chunk;
  final String text;
}

/// 单次刷新窗口可放多少来源与正文；窗口结束即释放原文与切片。
int _refreshSourceWindowEnd<T>(
  List<T> items,
  int start,
  int Function(T item) bytesOf,
) {
  var end = start;
  var bytes = 0;
  while (end < items.length) {
    final size = bytesOf(items[end]);
    if (end > start &&
        (end - start >= SearchIndexService._refreshWindowSources ||
            bytes + size > SearchIndexService._refreshWindowBytes)) {
      break;
    }
    bytes += size;
    end++;
  }
  return end;
}

/// 单个写入窗口最多包含多少片段；第一条来源超过上限时仍然由它单独成窗。
int _refreshChunkWindowEnd(List<_PendingSource> items, int start, int limit) {
  var end = start;
  var chunks = 0;
  while (end < items.length) {
    final size = items[end].chunkCount;
    if (end > start && chunks + size > limit) break;
    chunks += size;
    end++;
  }
  return end;
}

/// 按向量维度折算一个窗口的片段上限，避免高维模型下向量与切片同时放大。
int _refreshVectorWindowChunks(EmbeddingModelSpec spec) {
  final perChunkBytes = math.max(1, spec.dim) * 12;
  final byBudget =
      SearchIndexService._refreshWindowVectorBytes ~/ perChunkBytes;
  return math.max(
    16,
    math.min(SearchIndexService._refreshWindowChunks, byBudget),
  );
}
