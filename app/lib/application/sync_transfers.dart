part of 'sync_service.dart';

/// 每个方向独立退避。已在途的文件继续完成，释放出的名额按新窗口使用。
class _TransferWindow {
  int limit = 4;
  int _successes = 0;
  int? _recentRate;
  void sample(int bytes, Duration elapsed) {
    if (bytes < 1024 * 1024 || elapsed.inMilliseconds < 1000) return;
    final rate = bytes * 1000 ~/ elapsed.inMilliseconds;
    final previous = _recentRate;
    _recentRate = previous == null ? rate : (previous * 3 + rate) ~/ 4;
    // 大文件速度骤降时只缩减一个并发位，连续成功仍由 success 逐步放开。
    if (previous != null && rate * 3 < previous && limit > 1) {
      limit--;
      _successes = 0;
    }
  }

  DateTime? _resumeAt;

  void slowDown(ServerProblem problem) {
    if (!SyncService._transientResponse(problem)) return;
    limit = (limit + 1) ~/ 2;
    _successes = 0;
    final delay = problem.retryAfterSeconds ?? 0;
    if (delay > 0 && !problem.deferTransferRetry) {
      final next = DateTime.now().add(Duration(seconds: delay));
      if (_resumeAt == null || next.isAfter(_resumeAt!)) _resumeAt = next;
    }
  }

  void success() {
    if (++_successes >= 4 && limit < 4) {
      limit++;
      _successes = 0;
    }
  }

  Future<void> wait(RequestCancelToken cancel) async {
    while (!cancel.isCancelled && _resumeAt != null) {
      final delay = _resumeAt!.difference(DateTime.now());
      if (delay <= Duration.zero) break;
      final done = Completer<void>();
      final timer = Timer(delay, done.complete);
      await Future.any([done.future, cancel.whenCancelled]);
      timer.cancel();
    }
    if (cancel.isCancelled) throw const ServerProblem.cancelled();
  }
}

/// 失败的附件保留在原队列中。只有账号、配额和网络整体不可用时才停止领取新任务。
class _TransferQueue {
  _TransferQueue(this.window, this.cancel, this.check, this.preferred);
  final _TransferWindow window;
  final RequestCancelToken cancel;
  final void Function() check;
  final Set<String> preferred;
  Object? _error;
  StackTrace? _trace;
  bool _stop = false;

  void throwIfFailed() {
    if (_error != null) Error.throwWithStackTrace(_error!, _trace!);
  }

  Future<void> run(
    Set<String> remaining,
    Future<void> Function(String hash, int attempt) transfer,
  ) async {
    var running = 0;
    final done = Completer<void>();
    final attempts = <String, int>{};
    void pump() {
      while (!_stop && running < window.limit && remaining.isNotEmpty) {
        final hash =
            preferred.where(remaining.contains).firstOrNull ?? remaining.first;
        remaining.remove(hash);
        running++;
        () async {
          final attempt = attempts[hash] ?? 0;
          try {
            await window.wait(cancel);
            if (_stop) return;
            check();
            await transfer(hash, attempt);
            window.success();
          } catch (error, stack) {
            if (error is ServerProblem) window.slowDown(error);
            final defer =
                error is ServerProblem &&
                error.deferTransferRetry &&
                SyncService._transientResponse(error);
            if (!defer &&
                SyncService.isTransientFailure(error) &&
                attempt < 2 &&
                !cancel.isCancelled) {
              attempts[hash] = attempt + 1;
              // 让其它附件先用空闲位。限流时所有新请求还须等待 Retry-After。
              await Future.any<void>([
                Future<void>.delayed(Duration(milliseconds: 250 << attempt)),
                cancel.whenCancelled,
              ]);
              remaining.add(hash);
            } else {
              final fatal =
                  defer ||
                  (error is! StateError &&
                      SyncService._stopAssetDownloads(error));
              if (!_stop &&
                  (_error == null ||
                      fatal ||
                      SyncService.isTransientFailure(error))) {
                _error = error;
                _trace = stack;
              }
              _stop = _stop || fatal;
            }
          } finally {
            running--;
            pump();
          }
        }();
      }
      if (running == 0 && !done.isCompleted) done.complete();
    }

    pump();
    await done.future;
    check();
  }
}

/// 已完成文件的字节数保留在累计量中。未知总长度时只展示累计字节和件数。
class _TransferProgress {
  _TransferProgress(this.phase, this.total, this.report, {this.records = 0});
  final SyncPhase phase;
  final int total;
  final int records;
  final void Function(SyncProgress) report;
  final _bytes = <String, int>{};
  final _sizes = <String, int>{};
  final _elapsed = Stopwatch()..start();
  int _completed = 0, _received = 0, _totalSize = 0;
  int _lastMs = 0, _lastBytes = 0, _rate = 0;

  void prepare(Map<String, int> sizes) {
    _sizes.addAll(sizes);
    _totalSize = sizes.values.fold<int>(0, (sum, size) => sum + size);
    emit();
  }

  void update(String hash, int bytes, int size) {
    _received += bytes - (_bytes[hash] ?? 0);
    _bytes[hash] = bytes;
    if (size >= 0) {
      _totalSize += size - (_sizes[hash] ?? 0);
      _sizes[hash] = size;
    }
    emit();
  }

  void finish(String hash) {
    _completed++;
    final size = _sizes[hash] ?? _bytes[hash] ?? 0;
    update(hash, size, size);
  }

  void emit() {
    final now = _elapsed.elapsedMilliseconds;
    if (now - _lastMs >= 1000) {
      final sample = ((_received - _lastBytes) * 1000 ~/ (now - _lastMs)).clamp(
        0,
        _received,
      );
      _rate = _rate == 0 ? sample : (_rate * 3 + sample) ~/ 4;
      _lastMs = now;
      _lastBytes = _received;
    }
    report(
      SyncProgress(
        phase,
        records: records,
        total: total,
        completed: _completed,
        bytes: _received,
        size: _sizes.length == total ? _totalSize : 0,
        bytesPerSecond: _rate,
      ),
    );
  }
}

/// 只合并已经通过本机核对且即将下载的请求，避免未使用的签名消耗额度。
class _DownloadBatch {
  _DownloadBatch(this.account, this.directory, this.cancel, this.check);
  final AccountService account;
  final Directory directory;
  final RequestCancelToken cancel;
  final void Function() check;
  final _waiting = <String, Completer<BlobDownloadTicket?>>{};
  Timer? _timer;
  bool _unsupported = false;

  Future<BlobDownloadTicket?> get(String hash) async {
    if (_unsupported || await ServerClient.hasBlobResume(directory, hash)) {
      return null;
    }
    final item = _waiting[hash] = Completer<BlobDownloadTicket?>();
    _timer ??= Timer(const Duration(milliseconds: 12), _flush);
    if (_waiting.length == 4) unawaited(_flush());
    return item.future;
  }

  Future<void> _flush() async {
    _timer?.cancel();
    _timer = null;
    final batch = Map.of(_waiting);
    _waiting.clear();
    Map<String, BlobDownloadTicket> tickets = const {};
    try {
      if (batch.length > 1 && !_unsupported) {
        tickets = await account.call((client, token) {
          check();
          return client.blobDownloadTickets(
            token,
            batch.keys,
            cancelToken: cancel,
            resumeDirectory: directory,
          );
        });
        if (tickets.isEmpty) _unsupported = true;
      }
    } catch (e, st) {
      if (e is ServerProblem && (e.status == 404 || e.status == 405)) {
        _unsupported = true;
      } else {
        for (final item in batch.values) {
          item.completeError(e, st);
        }
        return;
      }
    }
    for (final entry in batch.entries) {
      entry.value.complete(tickets[entry.key]);
    }
  }
}

extension BackupAssetTransfers on SyncService {
  /// 在生成快照之前记住账号和库的代次。只补本次所缺的原件，不拉取或推送业务行。
  Future<String?> Function(Set<String>) backupAssetFetcher() {
    final check = _guard();
    return (missing) async {
      if (!_canUseNetwork) return '请允许联网后重试';
      check();
      if (_paused > 0) return '请稍后重试';
      return withSyncPaused(() async {
        // 正在进行的同步和后台核对可能已经补齐部分原件。共用断点目录前等它们退出。
        try {
          await _verification;
        } catch (_) {
          // 本次只按快照中的缺件重新核对。
        }
        check();
        if (!(await account.snapshot()).signedIn) return '请在有原件的设备上导出';
        check();
        final staging = await _createStagingDir('zhixin-sync-');
        final cancel = _transferCancel = RequestCancelToken();
        final identity = _watchIdentity(cancel);
        transfers._backupRequests = missing;
        try {
          check();
          final columns = await AttachmentColumns.discover(database);
          await _downloadAssets(columns, staging, 0, check, backup: missing);
          check();
          if (missing.every(
            (hash) => transfers.item(hash)?.state == AttachmentState.complete,
          )) {
            return null;
          }
          return transfers._networkBlock ?? '请在“传输管理”中检查暂停或取消的下载';
        } on ServerProblem catch (error) {
          check();
          return error.status == 404 ? '请在原设备上同步缺少的原件' : error.userMessage;
        } on FormatException {
          return '原件校验未通过，请重新下载';
        } finally {
          await identity.cancel();
          _transferCancel = null;
          transfers._backupRequests = const {};
          transfers._trim();
          _report(null);
          try {
            await staging.delete(recursive: true);
          } on PathNotFoundException {
            // 空间已关闭或临时目录已清理。
          }
        }
      });
    };
  }
}

extension _AssetTransfers on SyncService {
  Future<int> _downloadAssets(
    AttachmentColumns columns,
    Directory staging,
    int pulled,
    void Function() check, {
    Set<String>? backup,
  }) async {
    final pending = backup ?? await repo.pendingAssets();
    if (pending.isEmpty) return 0;
    final scanned = await columns.scanWithImages(database, only: pending);
    // 备份还要保留回收站里的原件，下载范围取自快照，当前库只用来识别图片。
    final requiredHashes = backup ?? scanned.all;
    check();
    final resume = Directory(p.join(staging.parent.parent.path, '.resume'));
    await ServerClient.pruneBlobDownloads(resume);
    final cancel = _transferCancel!;
    final batch = _DownloadBatch(account, resume, cancel, check);
    final queue = _TransferQueue(_downloadWindow, cancel, check, _preferred);
    final remaining = {...pending.where(scanned.images.contains), ...pending};
    await transfers._prepare(remaining, upload: false, images: scanned.images);
    if (!pullOnly) {
      remaining.removeWhere(
        (hash) =>
            requiredHashes.contains(hash) &&
            !transfers._allowed(transfers._items[hash]!),
      );
    }
    if (remaining.isEmpty) return 0;
    final progress = _TransferProgress(
      SyncPhase.downloading,
      remaining.length,
      _report,
      records: pulled,
    )..emit();
    var downloaded = 0;
    await queue.run(remaining, (hash, attempt) async {
      if (requiredHashes.contains(hash)) {
        final timer = Stopwatch()..start();
        var bytes = 0;
        final done = await transfers._run(hash, cancel, (token, track) async {
          final file = File(p.join(staging.path, hash));
          if (!await assets.verify(database, hash)) {
            check();
            final ticket = await batch.get(hash);
            if (token.isCancelled) throw const ServerProblem.cancelled();
            if (ticket != null && !ticket.denied) {
              track(0, ticket.size);
              progress.update(hash, 0, ticket.size);
            }
            await account.call((client, auth) {
              check();
              return client.blobDownloadFile(
                auth,
                hash,
                file,
                onProgress: (n, size) {
                  bytes = n;
                  track(n, size);
                  progress.update(hash, n, size);
                },
                ticket: ticket,
                resumeDirectory: resume,
                cancelToken: token,
              );
            });
            check();
            await assets.putFile(
              database,
              hash,
              file,
              verified: true,
              move: true,
            );
            downloaded++;
          }
          check();
          if (scanned.images.contains(hash)) {
            final original = await assets.fileFor(database, hash);
            if (await original.length() <= 32 * 1024 * 1024) {
              final image = await cache.writeFromFile(
                hash,
                original,
                verified: true,
              );
              check();
              _cachedImages.add(image.path);
            }
          }
        });
        if (!done) {
          if (pullOnly) throw _SyncStateError('接收云端数据需要所有原件，请检查传输设置与网络');
          return;
        }
        _downloadWindow.sample(bytes, timer.elapsed);
      }
      check();
      await repo.finishAsset(hash, check);
      progress.finish(hash);
    });
    queue.throwIfFailed();
    return downloaded;
  }

  Future<({int uploaded, _TransferQueue queue})> _uploadAssets(
    Set<String> missing,
    Set<String> ready,
    void Function() check,
  ) async {
    final cancel = _transferCancel!;
    final queue = _TransferQueue(_uploadWindow, cancel, check, _preferred);
    var uploaded = 0;
    await transfers._prepare(missing, upload: true);
    final lengths = <String, int>{};
    for (final hash in missing) {
      check();
      if (!transfers._allowed(transfers._items[hash]!)) continue;
      final file = await assets.fileFor(database, hash);
      try {
        lengths[hash] = await file.length();
      } on FileSystemException {
        lengths[hash] = 0;
      }
    }
    final remaining = lengths.keys.toList()
      ..sort((a, b) => lengths[a]!.compareTo(lengths[b]!));
    if (remaining.isEmpty) return (uploaded: 0, queue: queue);
    final progress = _TransferProgress(
      SyncPhase.uploading,
      remaining.length,
      _report,
    );
    for (final hash in remaining) {
      transfers._items[hash]!.size = lengths[hash]!;
    }
    progress.prepare(lengths);
    await queue.run(remaining.toSet(), (hash, attempt) async {
      final timer = Stopwatch()..start();
      final done = await transfers._run(hash, cancel, (token, track) async {
        final file = await assets.fileFor(database, hash);
        if (attempt == 0 && !await assets.verify(database, hash)) {
          throw _SyncStateError('本机附件缺失或损坏');
        }
        check();
        await account.ensureBlobUploaded(
          hash,
          file,
          checkExistsFirst: attempt > 0,
          onProgress: (bytes, size) {
            track(bytes, size);
            progress.update(hash, bytes, size);
          },
          beforeSend: check,
          cancelToken: token,
        );
      });
      if (!done) return;
      _uploadWindow.sample(lengths[hash]!, timer.elapsed);
      check();
      ready.add(hash);
      uploaded++;
      progress.finish(hash);
    });
    return (uploaded: uploaded, queue: queue);
  }
}
