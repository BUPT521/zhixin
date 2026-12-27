part of 'sync_service.dart';

enum AttachmentState {
  queued,
  active,
  waiting,
  paused,
  cancelled,
  failed,
  complete,
}

/// 上传仍由 sync_outbox 驱动，下载仍由 sync_asset_* 驱动。这里只保存用户选择和传输中的显示数据。
class AttachmentTransfer {
  AttachmentTransfer(this.hash, {required this.upload});

  final String hash;
  final bool upload;
  String? title;
  bool image = false;
  AttachmentState state = AttachmentState.queued;
  int bytes = 0;
  int size = 0;
  int bytesPerSecond = 0;
  final _elapsed = Stopwatch();
  int _lastBytes = 0;

  void _sample(int bytes) {
    final ms = _elapsed.elapsedMilliseconds;
    if (ms < 1000) return;
    final rate = ((bytes - _lastBytes) * 1000 ~/ ms).clamp(0, bytes);
    bytesPerSecond = bytesPerSecond == 0
        ? rate
        : (bytesPerSecond * 3 + rate) ~/ 4;
    _lastBytes = bytes;
    _elapsed.reset();
  }

  String? detail;

  String get name =>
      title ?? '${image ? "图片" : "附件"} · ${hash.substring(0, 10)}';
  String get status => switch (state) {
    AttachmentState.queued => upload ? '本机待上传' : '云端待下载',
    AttachmentState.active => upload ? '正在上传' : '正在下载',
    AttachmentState.waiting => detail ?? '等待传输',
    AttachmentState.paused => '已暂停',
    AttachmentState.cancelled => '已取消',
    AttachmentState.failed => detail ?? '传输失败',
    AttachmentState.complete => '本机和云端均可用',
  };
}

class SyncTransfers {
  SyncTransfers._(this._sync);
  final SyncService _sync;
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;
  final _items = <String, AttachmentTransfer>{};
  final _active = <String, RequestCancelToken>{};
  final _paused = <String>{};
  final _cancelled = <String>{};
  final _requested = <String>{};
  // 本次本地导出需要的原件，不写入用户的传输偏好。
  Set<String> _backupRequests = const {};
  bool _onDemand = false, _wifiOnly = false, _metered = false;
  int _limit = 0, _used = 0, _saved = 0;
  String _day = '';
  int? _identity;
  AtomicJsonFile? _file;
  Future<void>? _loading;

  // 整库接收使用临时目录和独立任务，但网络限制与当日用量属于当前账号。
  SyncTransfers get _budget =>
      _sync.pullOnly ? _sync.progressTarget?.transfers ?? this : this;

  bool get onDemand => _onDemand;
  bool get wifiOnly => _wifiOnly;
  bool get metered => _metered;
  int get limit => _limit;
  int get used => _today == _day ? _used : 0;
  String get _today =>
      _sync.clock().toLocal().toIso8601String().substring(0, 10);
  Iterable<AttachmentTransfer> get items => _items.values;
  AttachmentTransfer? item(String hash) => _items[hash];

  void _emit() {
    if (!_changes.isClosed) _changes.add(null);
  }

  Future<void> _init() {
    final identity = _sync.account.identityEpoch;
    if (_identity != identity) {
      _identity = identity;
      _items.clear();
      _file = null;
      _loading = _load(identity);
    }
    return _loading!;
  }

  Future<void> _load(int identity) async {
    if (_budget != this) await _budget._init();
    final account = _sync.account;
    final owner = await account.syncPreferences.lastIdentity();
    final key = sha256.convert(utf8.encode(owner)).toString();
    final file = AtomicJsonFile(p.join(_sync._parts.path, 'tasks-$key.json'));
    final data = await file.read();
    if (_sync._closed || identity != account.identityEpoch) {
      throw const SyncIdentityChanged();
    }
    _file = file;
    void restore(Set<String> target, String key) {
      target.clear();
      if (data[key] case final List list) {
        target.addAll(list.whereType<String>().where(AssetStore.isHash));
      }
    }

    restore(_paused, 'paused');
    restore(_cancelled, 'cancelled');
    restore(_requested, 'requested');
    _wifiOnly = data['wifi'] == true;
    _onDemand = data['on_demand'] == true;
    _limit = data['limit'] is int ? data['limit'] as int : 0;
    _day = _today;
    _saved = _used = data['day'] == _day && data['used'] is int
        ? data['used'] as int
        : 0;
  }

  Future<void> _persist() async {
    if (_file == null || _identity != _sync.account.identityEpoch) return;
    final usedNow = _used;
    _saved = usedNow;
    await _file!.writeText(
      jsonEncode({
        'paused': _paused.toList(),
        'cancelled': _cancelled.toList(),
        'requested': _requested.toList(),
        'wifi': _wifiOnly,
        'on_demand': _onDemand,
        'limit': _limit,
        'day': _day,
        'used': usedNow,
      }),
    );
  }

  String? get _networkBlock {
    final budget = _budget;
    if (!budget.metered) return null;
    if (budget.wifiOnly) return '等待 Wi-Fi 等非计费网络';
    if (budget.limit > 0 && budget.used >= budget.limit) return '已达到今日计费网络上限';
    return null;
  }

  Future<void> _updateNetwork() async {
    final budget = _budget;
    final probe = _sync.isUnmetered ?? budget._sync.isUnmetered;
    if (probe == null) return;
    try {
      budget._metered = !await probe();
    } catch (_) {
      // 网络类型未知时仍遵守用户的流量限制。
      budget._metered = true;
    }
    _enforce();
  }

  Future<void> configure({bool? onDemand, bool? wifiOnly, int? limit}) async {
    await _init();
    _onDemand = onDemand ?? _onDemand;
    _wifiOnly = wifiOnly ?? _wifiOnly;
    _limit = limit ?? _limit;
    await _persist();
    await _updateNetwork();
    _enforce();
    await _sync.schedule(delay: Duration.zero);
  }

  Future<void> pause(String hash) async {
    await _init();
    if (!_items.containsKey(hash)) return;
    _paused.add(hash);
    _requested.remove(hash);
    _active[hash]?.pause();
    _enforce();
    await _persist();
  }

  Future<void> cancel(String hash) async {
    await _init();
    if (!_items.containsKey(hash)) return;
    _cancelled.add(hash);
    _paused.remove(hash);
    _requested.remove(hash);
    final token = _active[hash];
    token?.cancel();
    _enforce();
    await _persist();
    if (token == null && _cancelled.contains(hash)) await _discard(hash);
  }

  Future<void> _discard(String hash) async {
    if (_sync._closed || _identity != _sync.account.identityEpoch) return;
    final root = await _sync.assets.directoryFor(_sync.database);
    await ServerClient.discardBlobDownload(
      Directory(p.join(root.path, '.resume')),
      hash,
    );
  }

  Future<void> resume(String hash) async {
    await _init();
    final task = _items[hash];
    if (task == null || task.state == AttachmentState.complete) return;
    _paused.remove(hash);
    _cancelled.remove(hash);
    if (!task.upload) _requested.add(hash);
    task.state = AttachmentState.queued;
    _enforce();
    await _persist();
    if (_networkBlock != null) return;
    final running = _sync._running;
    if (running != null) {
      try {
        await running;
      } catch (_) {}
    }
    if (_sync._closed ||
        _identity != _sync.account.identityEpoch ||
        _sync.syncing ||
        task.state == AttachmentState.complete) {
      return;
    }
    if (!await _sync.account.autoSync()) {
      await _sync.syncNow();
    } else {
      await _sync.schedule(delay: Duration.zero);
    }
  }

  Future<String> presence(String hash) async {
    if (!AssetStore.isHash(hash)) return '附件标识无效';
    final local = await (await _sync.assets.fileFor(
      _sync.database,
      hash,
    )).exists();
    final name = local ? '本机已有原件' : '本机未下载';
    if (!_sync._canUseNetwork || !(await _sync.account.snapshot()).signedIn) {
      return name;
    }
    final check = _sync._guard();
    try {
      final found = await _sync.account.call((c, t) {
        check();
        return c.blobsExist(t, [hash]);
      });
      check();
      return '$name · ${found.contains(hash) ? "云端已有原件" : "云端未找到原件"}';
    } on ServerProblem {
      return '$name · 云端状态暂时无法核对';
    }
  }

  /// 管理页打开时从两份持久队列重建清单，无需联网或读取附件正文。
  Future<void> refresh() async {
    await _init();
    await _updateNetwork();
    final repo = _sync.repo;
    final columns = await AttachmentColumns.discover(_sync.database);
    final pending = await repo.pendingAssets();
    final uploads = <String>{};
    for (final row in await repo.pushPlan()) {
      if (row.payload case final payload?) {
        uploads.addAll(
          columns.inPayload(row.tableName, payload).where(AssetStore.isHash),
        );
      }
    }
    uploads.removeAll(pending);
    final all = {...uploads, ...pending};
    final labels = <String, String>{};
    if (all.isNotEmpty) {
      final scanned = await columns.scanWithImages(
        _sync.database,
        only: all,
        labels: labels,
      );
      for (final hash in all) {
        final task = _register(hash, uploads.contains(hash));
        task.title = labels[hash];
        task.image = scanned.images.contains(hash);
      }
    }
    if (!_sync.syncing && _backupRequests.isEmpty) {
      _items.removeWhere(
        (key, task) =>
            !all.contains(key) &&
            task.state != AttachmentState.complete &&
            !_active.containsKey(key),
      );
    }
    _enforce();
  }

  AttachmentTransfer _register(String hash, bool upload) {
    final old = _items[hash];
    if (old != null && old.upload == upload) return old;
    return _items[hash] = AttachmentTransfer(hash, upload: upload);
  }

  bool _allowed(AttachmentTransfer task) {
    final hash = task.hash;
    String? waiting = _networkBlock;
    if (waiting == null &&
        !_sync.pullOnly &&
        !task.upload &&
        !task.image &&
        _onDemand &&
        !_requested.contains(hash) &&
        !_backupRequests.contains(hash) &&
        !_sync._preferred.contains(hash)) {
      waiting = '打开材料后下载';
    }
    if (_cancelled.contains(hash)) {
      task.state = AttachmentState.cancelled;
    } else if (_paused.contains(hash)) {
      task.state = AttachmentState.paused;
    } else if (waiting != null) {
      task.state = AttachmentState.waiting;
      task.detail = waiting;
    } else {
      if (task.state != AttachmentState.failed &&
          task.state != AttachmentState.active) {
        task.state = AttachmentState.queued;
      }
      return true;
    }
    return false;
  }

  void _enforce() {
    for (final task in items) {
      if (task.state == AttachmentState.complete) continue;
      if (!_allowed(task)) _active[task.hash]?.pause();
    }
    _emit();
  }

  Future<void> _prepare(
    Iterable<String> hashes, {
    required bool upload,
    Set<String>? images,
  }) async {
    await _init();
    await _updateNetwork();
    for (final hash in hashes) {
      final task = _register(hash, upload);
      task.image = images?.contains(hash) ?? false;
      if (task.state == AttachmentState.complete) task.bytes = task.size = 0;
      _allowed(task);
    }
    _emit();
  }

  void _progress(AttachmentTransfer task, int bytes, int size) {
    final delta = bytes - task.bytes;
    task._sample(bytes);
    task.bytes = bytes;
    if (size > 0) task.size = size;
    final budget = _budget;
    if (budget.metered && delta > 0) {
      if (budget._identity != _identity) return;
      budget._recordUsage(delta);
      if (_networkBlock != null && bytes < size) _enforce();
    }
    _emit();
  }

  void _recordUsage(int delta) {
    if (_day != _today) {
      _day = _today;
      _saved = _used = 0;
    }
    _used += delta;
    if (_used - _saved >= 1 << 20) {
      unawaited(
        _persist().catchError((Object e, StackTrace st) {
          _sync.recordFailure(e, st, kind: 'transfer_usage');
        }),
      );
    }
  }

  Future<bool> _run(
    String hash,
    RequestCancelToken parent,
    Future<void> Function(
      RequestCancelToken token,
      void Function(int, int) progress,
    )
    work,
  ) async {
    final task = _items[hash]!;
    if (!_allowed(task)) return false;
    final token = _active[hash] = RequestCancelToken();
    final sub = parent.whenCancelled.asStream().listen((_) => token.cancel());
    final budget = _budget;
    final network = budget == this
        ? null
        : budget.changes.listen((_) {
            if (_networkBlock != null) token.pause();
          });
    task._elapsed
      ..reset()
      ..start();
    task._lastBytes = task.bytes;
    task.bytesPerSecond = 0;
    task.state = AttachmentState.active;
    task.detail = null;
    _emit();
    try {
      if (parent.isCancelled) throw const ServerProblem.cancelled();
      await work(token, (n, total) => _progress(task, n, total));
      task.state = AttachmentState.complete;
      final changed = _requested.remove(hash);
      if (changed) await _persist();
      return true;
    } catch (e) {
      if (token.isCancelled && !parent.isCancelled && !_sync._closed) {
        _allowed(task);
        return false;
      }
      task.state = AttachmentState.failed;
      task.detail = switch (e) {
        ServerProblem(:final status) when status == 404 => '云端原件缺失，请在原设备补传',
        ServerProblem(:final code)
            when code == 'upstream_failed' || code == 'direct_expired' =>
          '对象存储暂时不可用，请稍后重试',
        ServerProblem() => e.userMessage,
        FormatException() => '文件校验未通过，请重新传输',
        FileSystemException() => '本机读写失败，请检查可用空间和存储权限',
        _ => '本机原件缺失或损坏，请检查原文件',
      };
      rethrow;
    } finally {
      task._elapsed.stop();
      await network?.cancel();
      await sub.cancel();
      _active.remove(hash);
      if (_cancelled.contains(hash)) await _discard(hash);
      if (budget._used != budget._saved) await budget._persist();
      _emit();
    }
  }

  void _trim() {
    final done = items
        .where((x) => x.state == AttachmentState.complete)
        .toList();
    for (final task in done.take(done.length > 30 ? done.length - 30 : 0)) {
      _items.remove(task.hash);
    }
    _emit();
  }
}
