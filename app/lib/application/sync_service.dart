import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../data/asset_store.dart';
import '../data/attachment_store.dart' show AttachmentColumns;
import '../data/cloud/server_client.dart';
import '../data/db/raw_executor.dart';
import '../data/repository/sync_repository.dart';
import '../domain/models/sync_conflict.dart';
import '../domain/models/server_models.dart';
import '../domain/rules/schema_version.dart';
import '../domain/rules/time_policy.dart';
import 'account_service.dart';
part 'sync_audit.dart';

/// 账号与服务实例共同决定本机隔离空间标识。
String syncScopeFor(String userId, String origin) =>
    sha256.convert(utf8.encode('$userId|$origin')).toString().substring(0, 32);

/// 重建或接收的确认只对当时的账号、本机库和云端状态有效。
typedef RebaselineConfirmation = ({
  int epoch,
  int databaseEpoch,
  ServerSyncState state,
});

/// 自动同步所用的延时定时器工厂；默认使用 [Timer]，用例注入可手动触发的实现。
typedef SyncTimerFactory = Timer Function(
  Duration delay,
  void Function() callback,
);

class SyncSchemaMismatch implements Exception {
  const SyncSchemaMismatch({
    required this.server,
    required this.client,
    this.reason,
  });

  final int server;
  final int client;
  final String? reason;

  @override
  String toString() => reason ?? '服务端接受同步协议 v$server，本机是 v$client；升级应用或服务端后再同步';
}

void _checkSyncVersions(ServerSyncState state) {
  if (state.protocolVersion != zhixinSyncProtocolVersion) {
    throw SyncSchemaMismatch(
      server: state.protocolVersion,
      client: zhixinSyncProtocolVersion,
    );
  }
  final issue = schemaVersionIssue(state.schemaVersion);
  if (issue != null) {
    throw SyncSchemaMismatch(
      server: state.schemaVersion,
      client: zhixinSchemaVersion,
      reason: issue,
    );
  }
}

class SyncIdentityChanged implements Exception {
  const SyncIdentityChanged();

  @override
  String toString() => '账号或服务实例已经变化，这次同步没有完成';
}

class SyncNetworkDisabled implements Exception {
  const SyncNetworkDisabled();

  @override
  String toString() => '请先阅读并同意用户须知与隐私政策后再同步';
}

/// 同步进行期间本机库被整库替换（恢复、清空或接收云端），旧代次的写入必须放弃。
///
/// 与 [SyncIdentityChanged] 区分开：账号没有变化，变的是本机库本身，所以换库之后
/// 不能把旧一轮的游标、回执与拉取到的行写进新库，也不该按账号失效提示用户重登。
class SyncDatabaseReplaced implements Exception {
  const SyncDatabaseReplaced();

  @override
  String toString() => '本机数据库已经在同步期间被替换，这次同步没有完成';
}

enum SyncPhase { preparing, uploading, pushing, pulling, downloading }

/// 只记录计数与当前文件的传输量，通知不需要接触文件名或学习内容。
class SyncProgress {
  const SyncProgress(
    this.phase, {
    this.records = 0,
    this.completed = 0,
    this.total = 0,
    this.bytes = 0,
    this.size = 0,
  });
  final SyncPhase phase;
  final int records;
  final int completed;
  final int total;
  final int bytes;
  final int size;
}

class SyncStatus {
  const SyncStatus({
    required this.signedIn,
    required this.accountLabel,
    required this.autoSync,
    required this.syncing,
    required this.pendingCommits,
    this.pendingAssets = 0,
    required this.localHead,
    required this.serverHead,
    required this.needsBootstrap,
    this.baselineNeedsConfirmation = false,
    this.firstPushInterrupted = false,
    this.restoreNeedsConfirmation = false,
    this.lastSyncedAt,
    this.lastError,
    this.offline = false,
    this.conflictCount = 0,
    this.conflictReason,
    this.conflictsTruncated = false,
  });

  final bool signedIn;

  final String accountLabel;
  final bool autoSync;
  final bool syncing;
  final int pendingCommits;
  final int pendingAssets;
  final int localHead;
  final int? serverHead;
  final bool needsBootstrap;

  final bool baselineNeedsConfirmation;

  /// 首次同步已经上传过一批记录，但本机没有留下同步世代：可能是进程中断或
  /// 回执丢失。此后云端已有行不代表数据来自其他设备，仍应继续上传本机记录。
  final bool firstPushInterrupted;

  final bool restoreNeedsConfirmation;

  final DateTime? lastSyncedAt;
  final String? lastError;
  final bool offline;

  /// 本机隔离的冲突行条数；这些行没有写入本机，游标已经越过它们。
  final int conflictCount;

  /// 最近一条冲突的原因；没有冲突时为空。
  final String? conflictReason;

  /// 隔离记录曾经超过上限，更早的记录已经丢弃。
  final bool conflictsTruncated;
}

class SyncResult {
  const SyncResult({
    this.pulledCommits = 0,
    this.pushedCommits = 0,
    this.uploadedAssets = 0,
    this.downloadedAssets = 0,
  });

  final int pulledCommits;
  final int pushedCommits;
  final int uploadedAssets;
  final int downloadedAssets;

  bool get changed =>
      pulledCommits > 0 ||
      pushedCommits > 0 ||
      uploadedAssets > 0 ||
      downloadedAssets > 0;
}

class SyncRosterDevice {
  const SyncRosterDevice({
    required this.deviceId,
    this.alias = '',
    this.syncedSeq = 0,
    this.lastSeen,
  });

  factory SyncRosterDevice.fromServer(ServerDevice device) => SyncRosterDevice(
    deviceId: device.deviceId,
    alias: device.alias,
    syncedSeq: device.syncedSeq,
    lastSeen: device.lastSeen,
  );

  final String deviceId;
  final String alias;

  final int syncedSeq;

  final DateTime? lastSeen;

  String get trimmedAlias => alias.trim();
}

/// 同步为什么不能再按原游标继续。
enum SyncGenerationCause {
  /// 页内 `reset_required`：云端已经重建，旧游标整体失效。
  resetRequired,

  /// 云端世代与服务端确认的世代不同，或 409 返回 `generation_mismatch`。
  generationMismatch,

  /// 同一世代下本机游标超过了云端 head，说明本机位置不可信。
  cursorBeyondHead,

  /// 云端已有行，而本机从未开始首推，两边都有数据，不能自动合并。
  cloudRowsOnFreshInstall,
}

class SyncGenerationChanged implements Exception {
  const SyncGenerationChanged([
    this.cause = SyncGenerationCause.generationMismatch,
  ]);

  final SyncGenerationCause cause;

  @override
  String toString() => switch (cause) {
    SyncGenerationCause.resetRequired =>
      '云端已重建，旧同步位置失效。已暂停同步并保留本机记录，请先备份本机数据，再核对云端内容。',
    SyncGenerationCause.generationMismatch =>
      '云端世代已变化，已暂停同步并保留本机记录。请先备份本机数据，再核对云端内容。',
    SyncGenerationCause.cursorBeyondHead =>
      '本机同步位置超过云端记录，已暂停同步。请核对本机与云端数据后再继续。',
    SyncGenerationCause.cloudRowsOnFreshInstall =>
      '本机与云端都有数据，不能自动合并。已暂停同步，请先备份本机数据，再核对云端内容。',
  };
}

class SyncService {
  SyncService({
    required this.account,
    required this.database,
    required this.assets,
    required this.cache,
    required this.clock,
    required this.recordFailure,
    this.receiveCloud,
    this.pullOnly = false,
    this.progressTarget,
    bool Function()? networkAllowed,
    int Function()? databaseEpoch,
    SyncTimerFactory? timerFactory,
  }) : _allowNetwork = networkAllowed,
       _databaseEpochSource = databaseEpoch,
       _timerFactory = timerFactory ?? Timer.new,
       repo = SyncRepository(database, clock: clock);
  final AccountService account;
  final RawDatabase database;
  final AssetStore assets;
  final AttachmentCache cache;
  final Clock clock;
  final void Function(Object, StackTrace, {required String kind}) recordFailure;
  final bool Function()? _allowNetwork;

  /// 本机库的换库代次（整库恢复、清空与接收云端都会推进）；为空时不判代次。
  final int Function()? _databaseEpochSource;
  final SyncTimerFactory _timerFactory;
  final Future<SyncResult?> Function(
    RebaselineConfirmation confirmation,
    Future<bool> Function(String packagePath) saveBackup,
  )?
  receiveCloud;
  final bool pullOnly;
  // 整库接收在临时库运行，界面仍订阅主库的同步服务。
  final SyncService? progressTarget;
  final _progressEvents = StreamController<SyncProgress?>.broadcast();
  final _cachedImages = StreamController<String>.broadcast();
  Stream<String> get cachedImages => _cachedImages.stream;
  Stream<SyncProgress?> get progressEvents => _progressEvents.stream;
  SyncProgress? _progress;
  SyncProgress? get progress => _progress;

  void _report(SyncProgress? value) {
    if (_progressEvents.isClosed) return;
    _progress = value;
    _progressEvents.add(value);
    progressTarget?._report(value);
  }

  final SyncRepository repo;
  bool get _canUseNetwork => _allowNetwork?.call() ?? true;
  Timer? _timer;
  int _scheduleEpoch = 0;

  /// 写入之后默认隔一档再排期：连续编辑合成一轮推送，不必每写一次发一次请求。
  static const Duration defaultScheduleDelay = Duration(seconds: 5);

  int _databaseEpoch() => _databaseEpochSource?.call() ?? 0;

  /// 换库之后旧代次的同步与附件核对都不能再写库。
  void _checkDatabaseUnchanged(int epoch) {
    if (_databaseEpoch() != epoch) throw const SyncDatabaseReplaced();
  }

  /// 记下这一轮开始时的身份与换库代次；发请求、写库前后都用返回的函数复核。
  void Function() _guard() {
    final epoch = account.identityEpoch;
    final databaseEpoch = _databaseEpoch();
    return () {
      if (!_canUseNetwork) {
        throw const SyncNetworkDisabled();
      }
      if (_closed || account.identityEpoch != epoch) {
        throw const SyncIdentityChanged();
      }
      _checkDatabaseUnchanged(databaseEpoch);
    };
  }

  /// 连续瞬时失败已经重试的次数；暂停取消定时器时保留，恢复后接着退避。
  int _retryCount = 0;

  /// 下一次重试的等待时长；暂停取消的正是这个定时器，恢复时原样补排。
  Duration? _nextRetryDelay;

  void _cancelSchedule() {
    _scheduleEpoch++;
    _timer?.cancel();
    _timer = null;
  }

  Future<SyncResult>? _running;
  bool _closed = false;
  int _paused = 0;
  int? _head;
  DateTime? _last;
  String? _error;
  bool _pullRequested = false;
  bool _offline = false;

  bool get syncing => _running != null;
  List<SyncRosterDevice> devices = const [];

  /// 读取设备名册。[bestEffort] 为真时只更新能读到的名册并把失败记进诊断，
  /// 供账号摘要使用：名册读不到不应把已保留的登录态改画成未登录。
  Future<void> refreshDevices({bool bestEffort = false}) async {
    if (!_canUseNetwork) return;
    final epoch = account.identityEpoch;
    final id = await account.deviceId();
    try {
      final list = await account.call((c, t) => c.devices(t, deviceId: id));
      if (epoch == account.identityEpoch) {
        devices = list.map(SyncRosterDevice.fromServer).toList();
      }
    } catch (error, stack) {
      if (!bestEffort) rethrow;
      // 会话确实失效时账号服务已经开始清理身份，不能把它当成名册故障吞掉。
      if (error is AccountSignedOut) rethrow;
      recordFailure(error, stack, kind: 'sync_roster');
    }
  }

  Future<void> renameDevice(String id, String alias) async {
    await account.call((c, t) => c.renameDevice(t, deviceId: id, alias: alias));
    await refreshDevices();
  }

  Future<SyncStatus> status() async {
    final user = await account.snapshot();
    final cursor = await repo.cursor();
    final count = await repo.pendingCount();
    final firstPushInterrupted =
        cursor.generation == 0 && await repo.baselinePushStarted();
    // 未登录的账号卡不展示同步时间；同时避免给只读本机状态的未登录页面
    // 增加一次没有用处的数据库往返。
    final lastSyncedAt =
        _last ?? (user.signedIn ? await repo.lastSyncedAt() : null);
    final conflicts = user.signedIn
        ? await repo.conflicts()
        : const SyncConflictSummary();
    return SyncStatus(
      signedIn: user.signedIn,
      accountLabel: user.displayLabel,
      autoSync: user.autoSync,
      syncing: syncing,
      pendingCommits: count,
      pendingAssets: user.signedIn ? (await repo.pendingAssets()).length : 0,
      localHead: cursor.lastSeq,
      serverHead: _head,
      needsBootstrap: cursor.generation == 0,
      restoreNeedsConfirmation: await repo.needsRebaseline(),
      baselineNeedsConfirmation:
          cursor.generation == 0 && (count > 0 || await repo.hasLocalRows()),
      firstPushInterrupted: firstPushInterrupted,
      lastSyncedAt: lastSyncedAt,
      lastError: _error,
      offline: _offline,
      conflictCount: conflicts.count,
      conflictReason: conflicts.latest?.reason,
      conflictsTruncated: conflicts.truncated,
    );
  }

  /// 自动同步是否值得在后台重试：断网、超时、限流与服务端 5xx 属于瞬时失败；
  /// 认证、参数与世代变化要等用户处理，不在后台反复重试。
  static bool isTransientFailure(Object error) =>
      error is ServerProblem &&
      !error.isDailyTransferLimit &&
      (error.status == 0 ||
          error.status == 408 ||
          error.status == 429 ||
          error.status >= 500);

  /// 回到前台或打开学习库时，另一台设备可能已有改动。首轮由启动流程安排，
  /// 已排期的写入与失败重试沿用原定时间，连续切换页面也不重复拉取。
  Future<void> refreshIfStale({
    Duration minAge = const Duration(seconds: 30),
    bool online = false,
  }) async {
    final last = _last;
    if (_closed ||
        !_canUseNetwork ||
        _paused > 0 ||
        syncing ||
        (last == null && _error == null)) {
      return;
    }
    if (last != null) {
      final age = clock().difference(last);
      if (!age.isNegative && !online && age < minAge) return;
    }
    if (_error != null && !_offline && !online && _retryCount >= 3) return;
    _pullRequested = true;
    if (!online && (_timer?.isActive ?? false)) return;
    try {
      await schedule(delay: Duration.zero);
    } catch (error, stack) {
      recordFailure(error, stack, kind: 'sync_schedule');
    }
  }

  DateTime? _firstEdit;
  Future<void> Function()? _flushDuringUpload;
  Future<void>? _urgent;

  Future<void> flushEdits() async {
    if (_firstEdit != null &&
        _paused == 0 &&
        !_closed &&
        _canUseNetwork &&
        _nextRetryDelay == null) {
      await schedule(delay: Duration.zero);
    }
  }

  Future<void> scheduleEdit() async {
    final now = clock();
    final elapsed = now.difference(_firstEdit ??= now);
    final delay = (10000 - elapsed.inMilliseconds).clamp(0, 3000);
    await schedule(delay: Duration(milliseconds: delay));
  }

  /// 安排一轮自动同步。
  ///
  /// [keepBackoff] 为真时沿用当前的重试档位：暂停结束补排不能把连续瞬时
  /// 失败后的退避间隔重置回五秒，新提交触发的排期则从五秒重新开始。
  Future<void> schedule({
    Duration delay = defaultScheduleDelay,
    bool keepBackoff = false,
  }) async {
    _cancelSchedule();
    if (!keepBackoff) {
      _retryCount = 0;
      _nextRetryDelay = null;
    }
    final ticket = _scheduleEpoch;
    final identity = account.identityEpoch;
    bool sameSession() =>
        identity == account.identityEpoch && !_closed && _canUseNetwork;
    bool valid() => ticket == _scheduleEpoch && _paused == 0 && sameSession();
    if (!valid() || !await account.autoSync() || !valid()) return;
    Future<void> attempt() async {
      var started = false;
      try {
        if (valid()) _firstEdit = null;
        while (valid()) {
          final running = _running;
          if (running != null) {
            final flush = _flushDuringUpload;
            if (flush != null && _urgent == null) {
              _urgent = flush().whenComplete(() {
                _urgent = null;
              });
              await _urgent;
            }
            try {
              await running;
            } catch (_) {
              // 本机再次编辑会使上一轮拉取中止，仍需复查待推记录。
            }
            if (!valid() || !await _hasPendingWork()) return;
            continue;
          }
          if (!await account.autoSync() || !valid()) return;
          final info = await status();
          if (!valid()) return;
          if (_running != null) continue;
          if (info.signedIn &&
              !info.restoreNeedsConfirmation &&
              !info.baselineNeedsConfirmation &&
              (info.pendingCommits > 0 ||
                  info.pendingAssets > 0 ||
                  _last == null ||
                  _nextRetryDelay != null ||
                  _pullRequested)) {
            // 推送回执可能已经清空待推队列，后续拉取中断仍要按原计划重试。
            _nextRetryDelay = null;
            started = true;
            await syncNow();
          }
          return;
        }
      } catch (e, st) {
        // 暂停会撤销排期并等待在途同步。此时断网仍须记下下一档退避，
        // 否则推送已出队、拉取未完成时，恢复后找不到待重试的工作。
        final paused = started && _paused > 0 && sameSession();
        if (e is SyncNetworkDisabled ||
            e is SyncDatabaseReplaced ||
            (!paused && !valid())) {
          return;
        }
        if (isTransientFailure(e) && _retryCount < 3) {
          final wait = Duration(seconds: 5 << _retryCount);
          _retryCount++;
          _nextRetryDelay = wait;
          if (!paused) _timer = _timerFactory(wait, attempt);
          return;
        }
        if (!paused) recordFailure(e, st, kind: 'auto_sync');
      }
    }

    _timer = _timerFactory(delay, attempt);
  }

  Future<void> releaseSyncCursor() async {
    _cancelSchedule();
    _retryCount = 0;
    _nextRetryDelay = null;
    _firstEdit = null;
    _offline = false;
    devices = const [];
    _head = null;
    _last = null;
    _error = null;
    _pullRequested = false;
  }

  Future<void> clearState({bool forgetPosition = false}) async {
    await releaseSyncCursor();
    if (forgetPosition) await repo.resetCursor();
  }

  /// 本机隔离的冲突行；冲突面板与同步状态共用这一份读取。
  Future<SyncConflictSummary> conflicts() => repo.conflicts();

  /// 只清空冲突记录，不改游标，也不重新拉取。
  Future<void> ignoreConflicts() async {
    if (_closed) throw const SyncIdentityChanged();
    await repo.clearConflicts();
  }

  /// 清空冲突记录并把游标回退到最早一条冲突之前，再按自动同步设置排期。
  ///
  /// 返回是否真的回退了游标，以及是否排上了下一轮同步。本机业务行不改写；
  /// 已经同步过的后续行会在下一轮拉取时重新应用（ADR-0158）。
  Future<({bool moved, bool scheduled})> retryConflicts() async {
    if (!_canUseNetwork) throw const SyncNetworkDisabled();
    if (_closed) throw const SyncIdentityChanged();
    if (_paused > 0) throw StateError('同步已暂停，请稍后再试');
    if (_running != null) throw StateError('同步正在进行，请稍后再试');
    final moved = await repo.retryConflicts();
    _retryCount = 0;
    _nextRetryDelay = null;
    if (!moved) return (moved: false, scheduled: false);
    // 回退之后即使本机没有待推行也要拉取一轮，排期条件靠这个标记放行。
    _pullRequested = true;
    final autoSync = await account.autoSync();
    await schedule(delay: const Duration(seconds: 1));
    return (moved: true, scheduled: autoSync && _canUseNetwork);
  }

  Future<T> withSyncPaused<T>(Future<T> Function() action) async {
    _paused++;
    _cancelSchedule();
    try {
      try {
        await _running;
      } catch (_) {}
      return await action();
    } finally {
      _paused--;
      if (_paused == 0) unawaited(_scheduleIfPending());
    }
  }

  Future<bool> _hasPendingWork() async =>
      _nextRetryDelay != null ||
      _pullRequested ||
      await repo.pendingCount() > 0 ||
      (await repo.pendingAssets()).isNotEmpty;

  /// 暂停会取消定时器，恢复后补排尚未完成的拉取、推送和附件核对。
  Future<void> _scheduleIfPending() async {
    if (_closed || !_canUseNetwork) return;
    try {
      if (!await _hasPendingWork()) return;
      // 暂停取消的是定时器，不是退避档位：恢复后按当前档位补排。
      await schedule(
        delay: _nextRetryDelay ?? const Duration(seconds: 5),
        keepBackoff: true,
      );
    } catch (_) {
      // 补排失败留到下一次提交或启动，不覆盖调用方已经拿到的结果。
    }
  }

  Future<void> close() async {
    _closed = true;
    _cancelSchedule();
    try {
      await _running;
    } catch (_) {}
    unawaited(_progressEvents.close());
    unawaited(_cachedImages.close());
  }

  Future<RebaselineConfirmation> prepareRebaseline() async {
    final check = _guard();
    check();
    final epoch = account.identityEpoch;
    final databaseEpoch = _databaseEpoch();
    final state = await account.call((c, t) {
      check();
      return c.syncState(t);
    });
    check();
    _checkSyncVersions(state);
    return (epoch: epoch, databaseEpoch: databaseEpoch, state: state);
  }

  Future<SyncResult> syncNow({bool confirmBaseline = false}) =>
      _start(confirmed: confirmBaseline);
  Future<SyncResult> confirmRestore(RebaselineConfirmation confirmation) =>
      _start(restore: true, confirmation: confirmation);

  Future<SyncResult> _start({
    bool confirmed = false,
    bool restore = false,
    RebaselineConfirmation? confirmation,
  }) {
    if (!_canUseNetwork) return Future.error(const SyncNetworkDisabled());
    if (_paused > 0 ||
        _closed ||
        (confirmation != null && confirmation.epoch != account.identityEpoch)) {
      return Future.error(const SyncIdentityChanged());
    }
    if (confirmation != null &&
        confirmation.databaseEpoch != _databaseEpoch()) {
      return Future.error(const SyncDatabaseReplaced());
    }
    if (_running != null) {
      return Future.error(StateError('已有同步任务正在进行'));
    }
    _report(const SyncProgress(SyncPhase.preparing));
    return _running = _run(confirmed, restore, confirmation?.state)
        .whenComplete(() {
          _running = null;
          _report(null);
        });
  }

  // 世代和行数相同也可能是另一台设备重建的，逐页核对提交时的快照。
  Future<ServerSyncRebaselineResult> _verifyRebaseline(
    ServerSyncState before,
    List<SyncPushRowInput> sent,
    Future<ServerSyncState> Function() state,
    Future<ServerSyncPullResult> Function(int generation, int after) pull,
  ) async {
    final generation = before.generation + 1;
    void require(bool matches) {
      if (!matches) throw StateError('未能核实云端重建结果，请核对云端记录后再操作');
    }

    // 重建请求可能已经在服务端提交，只是回执在网络上丢失；服务端提交事务与
    // 读取 state 之间有几个请求的间隔，先等世代推进再逐页核对。
    Future<void> waitForGeneration() async {
      for (var attempt = 0; ; attempt++) {
        final current = await state();
        if (current.generation == generation) return;
        if (attempt >= 4) {
          throw StateError('未能核实云端重建结果，请核对云端记录后再操作');
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
    }

    Future<void> verifyState() async {
      final current = await state();
      _checkSyncVersions(current);
      require(
        current.generation == generation &&
            current.head == sent.length &&
            current.protocolVersion == before.protocolVersion &&
            current.schemaVersion == before.schemaVersion,
      );
    }

    // 同步载荷只含 SQLite 标量，JSON 对象的字段顺序不参与比较。
    bool samePayload(Map<String, Object?>? a, Map<String, Object?>? b) {
      if (a == null || b == null) return a == b;
      return a.length == b.length &&
          a.entries.every((e) => b.containsKey(e.key) && b[e.key] == e.value);
    }

    bool sameTime(String? a, String? b) =>
        a == b ||
        (a != null &&
            b != null &&
            DateTime.parse(a).isAtSameMomentAs(DateTime.parse(b)));
    await waitForGeneration();
    await verifyState();
    var after = 0;
    while (after < sent.length) {
      final page = await pull(generation, after);
      require(
        !page.resetRequired &&
            page.generation == generation &&
            page.head == sent.length &&
            page.rows.isNotEmpty &&
            after + page.rows.length <= sent.length,
      );
      for (final row in page.rows) {
        final input = sent[after++];
        require(
          row.serverSeq == after &&
              row.tableName == input.tableName &&
              row.rowId == input.rowId &&
              sameTime(row.updatedAt, input.updatedAt) &&
              sameTime(row.deletedAt, input.deletedAt) &&
              samePayload(row.payload, input.payload),
        );
      }
      require(page.hasMore == (after < sent.length));
    }
    await verifyState();
    return ServerSyncRebaselineResult(head: after, generation: generation);
  }

  void _validateRebaseline(List<SyncPushRowInput> rows, ServerSyncState state) {
    if (rows.length > 50000) {
      throw StateError('整库共 ${rows.length} 行，超过 50000 行限制');
    }
    var size = utf8.encode(jsonEncode(state.rebaselineBody(const []))).length;
    for (final row in rows) {
      final payloadSize = utf8.encode(jsonEncode(row.payload)).length;
      if (payloadSize > 2 << 20) {
        throw StateError('单行数据 $payloadSize 字节，超过 2 MiB 限制');
      }
      size += utf8.encode(jsonEncode(row.toJson())).length;
    }
    if (rows.isNotEmpty) size += rows.length - 1;
    if (size > 32 << 20) {
      throw StateError('整库请求 $size 字节，超过 32 MiB 限制');
    }
  }

  // 单件损坏或服务端暂时读不到时继续核对其余原件，账号、额度、网络
  // 或本机写入出错时停止领取新任务。
  static bool _stopAssetDownloads(Object error) => switch (error) {
    ServerProblem() =>
      error.isDailyTransferLimit ||
          error.isUnauthorized ||
          error.status == 403 ||
          error.status == 429 ||
          error.status == 0,
    FormatException() => false,
    _ => true,
  };

  /// 低频核对本机全部附件：只为缺失或损坏的哈希重新下载。
  ///
  /// 常规同步只校验并下载清单内的附件，不再每轮把所有存量文件读一遍
  /// 算哈希；存量核对交给后台维护定时调用这里，网络不可用或未登录时直接跳过。
  Future<int> verifyAssets() async {
    if (!_closed && _paused == 0) await ServerClient.cleanPartials(_parts);
    if (!_canUseNetwork || _closed || _paused > 0 || syncing) return 0;
    final check = _guard();
    final user = await account.snapshot();
    if (user.session == null) return 0;
    check();
    final hashes = await AssetStore.currentHashes(database);
    hashes.removeAll(await repo.pendingAssets());
    final staging = await Directory.systemTemp.createTemp("zhixin-verify-");
    try {
      var fetched = 0;
      Object? failure;
      StackTrace? trace;
      for (final hash in hashes) {
        check();
        if (_paused > 0 || syncing) break;
        if (await assets.verify(database, hash)) continue;
        check();
        final file = File('${staging.path}/$hash');
        try {
          await account.call((c, t) {
            check();
            return c.blobDownloadFile(t, hash, file, resumeDir: _parts);
          });
        } catch (error, stack) {
          check();
          if (_stopAssetDownloads(error)) rethrow;
          failure ??= error;
          trace ??= stack;
          continue;
        }
        check();
        // 每件下载完成就保存，换库与写入原件、缓存共用同一把锁。
        await database.transaction((txn) async {
          check();
          await assets.putFile(txn, hash, file);
          if (await file.length() <= 32 * 1024 * 1024) {
            check();
            await cache.write(hash, await file.readAsBytes());
          }
        });
        await file.delete();
        fetched++;
      }
      if (failure != null) Error.throwWithStackTrace(failure, trace!);
      return fetched;
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// 首推已经排队、云端却已有行时，核对这些行是否都来自本机的这次首推。
  ///
  /// 首推标记在排队时就落盘，回执丢失之后重启仍要继续上传本机记录；可这个标记
  /// 无法区分“服务端已经有本机上一轮发出去的一部分行”和“云端已经有另一台设备
  /// 的整库”，两者都表现为 `head > 0`。这里按本机现行行逐行核对云端：主键必须在
  /// 本机，时间戳不能比本机的新，删除事实一致。任一行不符就说明云端有本机没有
  /// 推过的内容，应按“本机与云端都有数据”处理，而不是直接合并。
  ///
  /// 只读，不改游标、不落库；调用方据此决定继续首推还是先备份再接收云端。
  Future<bool> firstPushMatchesCloud(ServerSyncState state) async {
    final check = _guard();
    check();
    final device = await account.deviceId();
    final local = <String, SyncPushRowInput>{
      for (final row in await repo.snapshot(all: true))
        '${row.tableName}|${row.rowId}': row,
    };
    // 本机一行只推一行，云端行数比本机多就不可能全来自这一次首推。
    if (state.head > local.length) return false;
    var after = 0;
    while (after < state.head) {
      final page = await account.call(
        (client, token) => client.pullRows(
          token,
          generation: state.generation,
          afterSeq: after,
          deviceId: device,
        ),
      );
      check();
      if (page.resetRequired || page.generation != state.generation) {
        throw const SyncGenerationChanged(
          SyncGenerationCause.generationMismatch,
        );
      }
      // 服务端应保证页内序号严格递增；空页或不推进就不再请求，按云端不可信处理。
      if (page.rows.isEmpty) return false;
      for (final row in page.rows) {
        final known = local['${row.tableName}|${row.rowId}'];
        if (known == null) return false;
        if (DateTime.parse(row.updatedAt)
            .isAfter(DateTime.parse(known.updatedAt))) {
          return false;
        }
        if (row.isDeleted != (known.deletedAt != null)) return false;
      }
      final next = page.rows.last.serverSeq;
      if (next <= after) return false;
      after = next;
      if (!page.hasMore) break;
    }
    return true;
  }

  /// 两个下载位共用去重后的任务，慢文件不占用另一个下载位。校验和缓存
  /// 写入都在数据库事务之外，只有成功完成或已无引用时才清除任务。
  Directory get _parts => Directory(
    '${assets.filesDir ?? account.syncPreferences.filesDir}/.sync-transfer',
  );

  Future<int> _downloadAssets(
    AttachmentColumns columns,
    Directory staging,
    int pulled,
    void Function() check,
  ) async {
    final pending = await repo.pendingAssets();
    if (pending.isEmpty) return 0;
    final current = await AssetStore.currentHashes(database, columns: columns);
    final images = await columns.scan(database, imagesOnly: true);
    final queue = [
      ...pending.where(images.contains),
      ...pending.where((hash) => !images.contains(hash)),
    ].iterator;
    var completed = 0, downloaded = 0;
    final transfers = <String, (int, int)>{};
    void report() {
      final (bytes, size) = transfers.values.firstOrNull ?? (0, 0);
      _report(
        SyncProgress(
          SyncPhase.downloading,
          records: pulled,
          completed: completed,
          total: pending.length,
          bytes: bytes,
          size: size,
        ),
      );
    }

    Object? failure;
    StackTrace? trace;
    var stop = false;
    Future<void> worker() async {
      while (!stop && queue.moveNext()) {
        final hash = queue.current;
        check();
        try {
          if (current.contains(hash)) {
            final file = File('${staging.path}/$hash');
            if (!await assets.verify(database, hash)) {
              check();
              await account.call((client, token) {
                check();
                return client.blobDownloadFile(
                  token,
                  hash,
                  file,
                  resumeDir: _parts,
                  onProgress: (bytes, size) {
                    transfers[hash] = (bytes, size);
                    report();
                  },
                );
              });
              check();
              await assets.putFile(database, hash, file);
              await file.delete();
              downloaded++;
            }
            check();
            if (images.contains(hash)) {
              final original = await assets.fileFor(database, hash);
              if (await original.length() <= 32 * 1024 * 1024) {
                final image = await cache.write(
                  hash,
                  await original.readAsBytes(),
                );
                check();
                _cachedImages.add(image.path);
              }
            }
          }
          check();
          await repo.finishAsset(hash, check);
          completed++;
        } catch (error, stack) {
          check();
          // 单件下载失败不影响其余附件。账号失效、额度耗尽或本机写入
          // 失败时不再取新任务，等另一项收尾后统一交给原有重试策略。
          final fatal = _stopAssetDownloads(error);
          // 多个单件失败时，先到的 404 不能阻止后到的 5xx 触发退避重试。
          final previous = failure;
          final needsRetry =
              previous != null &&
              isTransientFailure(error) &&
              !isTransientFailure(previous);
          if (!stop && (previous == null || fatal || needsRetry)) {
            failure = error;
            trace = stack;
          }
          stop = stop || fatal;
        } finally {
          transfers.remove(hash);
          report();
        }
      }
    }

    report();
    await Future.wait([worker(), worker()]);
    check();
    if (failure != null) Error.throwWithStackTrace(failure!, trace!);
    return downloaded;
  }

  Future<SyncResult> _run(
    bool confirmed,
    bool restore,
    ServerSyncState? expected,
  ) async {
    final check = _guard();

    Future<T> request<T>(Future<T> Function(ServerClient, String) send) async {
      check();
      final result = await account.call((client, token) {
        check();
        return send(client, token);
      });
      check();
      return result;
    }

    final staging = await Directory.systemTemp.createTemp("zhixin-sync-");
    try {
      final device = await account.deviceId();
      final state = await request((c, t) => c.syncState(t, deviceId: device));
      _checkSyncVersions(state);
      _offline = false;
      if (restore != await repo.needsRebaseline()) {
        throw StateError('恢复后请先确认重建云端');
      }
      if (restore &&
          (expected == null ||
              expected.head != state.head ||
              expected.generation != state.generation)) {
        throw StateError('确认后云端数据已变化，请重新核对');
      }
      final cursor = await repo.cursor();
      final generation = state.generation;
      if (generation < 1 || state.head < 0) {
        throw const FormatException('无效的同步状态');
      }
      if (!restore &&
          cursor.generation != 0 &&
          (cursor.generation != generation || cursor.lastSeq > state.head)) {
        check();
        await account.setAutoSync(false);
        throw SyncGenerationChanged(
          cursor.generation == generation
              ? SyncGenerationCause.cursorBeyondHead
              : SyncGenerationCause.generationMismatch,
        );
      }
      final baselinePushStarted =
          cursor.generation == 0 && await repo.baselinePushStarted();
      if (!restore && cursor.generation == 0 && await repo.hasLocalRows()) {
        check();
        // 云端有行且本机从未开始首推时，那些行来自其他设备，不能直接合并；
        // 已经开始首推但游标没落下时，还要核对云端这些行确实来自本机的待推
        // 快照：回执丢失可以继续上传，另一台设备的整库则同样不能合并。
        if (state.head > 0 &&
            (!baselinePushStarted || !await firstPushMatchesCloud(state))) {
          await account.setAutoSync(false);
          throw const SyncGenerationChanged(
            SyncGenerationCause.cloudRowsOnFreshInstall,
          );
        }
        if (!confirmed) throw StateError('请先确认首次同步');
        await repo.queueBaseline(check);
      }
      final rows = !restore && await repo.pendingCount() == 0
          ? <SyncPushRowInput>[]
          : await repo.snapshot(all: restore);
      if (!restore &&
          cursor.generation == 0 &&
          rows.isNotEmpty &&
          (!confirmed || (state.head > 0 && !baselinePushStarted))) {
        throw StateError('本机记录已变化，请重新确认首次同步');
      }
      if (pullOnly && (restore || rows.isNotEmpty)) {
        throw StateError('接收库不能上传数据');
      }
      if (restore) _validateRebaseline(rows, state);
      var uploaded = 0, downloaded = 0, pushed = 0, pulled = 0;
      _head = state.head;
      final pending = await repo.pendingAssets();
      final caughtUp =
          !restore &&
          !pullOnly &&
          cursor.generation == generation &&
          cursor.lastSeq == state.head &&
          rows.isEmpty &&
          pending.isEmpty;
      if (!caughtUp) {
        final columns = await AttachmentColumns.discover(database);
        final hashes = <String>{};
        for (final row in rows) {
          final data = row.payload;
          if (data == null) continue;
          hashes.addAll(
            AttachmentColumns.values(
              data.keys.where(AttachmentColumns.isReference),
              data,
            ).where(AssetStore.isHash),
          );
        }
        if (!restore) hashes.removeAll(pending);
        Future<void> push(List<SyncPushRowInput> rows) async {
          for (var i = 0; i < rows.length;) {
            final batch = <SyncPushRowInput>[];
            var size = 128;
            while (i < rows.length && batch.length < 200) {
              final bytes =
                  utf8.encode(jsonEncode(rows[i].toJson())).length + 1;
              if (size + bytes > 16 << 20) {
                if (batch.isEmpty) throw StateError('记录超过同步大小限制');
                break;
              }
              size += bytes;
              batch.add(rows[i++]);
            }
            final ack = await request(
              (c, t) => c.pushRows(
                t,
                generation: generation,
                rows: batch,
                deviceId: device,
              ),
            );
            check();
            await repo.acknowledge(
              batch,
              ack,
              generation: generation,
              checkIdentity: check,
            );
            pushed += ack.rows.where((r) => r.accepted).length;
            _report(
              SyncProgress(SyncPhase.pushing, completed: i, total: rows.length),
            );
          }
        }

        bool independent(SyncPushRowInput row) => const {
          'plan_item',
          'tag',
          'setting',
          'memory',
        }.contains(row.tableName);
        if (!pullOnly && hashes.isNotEmpty) {
          final existing = await request((c, t) => c.blobsExist(t, hashes));
          final missing = hashes.difference(existing);
          void uploading(int bytes, int size) => _report(
            SyncProgress(
              SyncPhase.uploading,
              completed: uploaded,
              total: missing.length,
              bytes: bytes,
              size: size,
            ),
          );
          // 首推与重建仍按完整快照提交。普通同步先发送无外键和附件依赖的行。
          final streamEdits =
              missing.isNotEmpty && !restore && cursor.generation != 0;
          if (streamEdits) {
            await push(rows.where(independent).toList());
            rows.removeWhere(independent);
            _flushDuringUpload = () async {
              check();
              if (!await account.autoSync()) return;
              final latest = await repo.snapshot(onlyIndependent: true);
              check();
              await push(latest.where(independent).toList());
            };
          }
          try {
            for (final hash in missing) {
              uploading(0, 0);
              final file = await assets.fileFor(database, hash);
              if (!await assets.verify(database, hash)) {
                throw StateError('本机附件缺失或损坏');
              }
              check();
              await account.ensureBlobUploaded(
                hash,
                file,
                checkExistsFirst: false,
                onProgress: uploading,
                beforeSend: check,
              );
              check();
              uploaded++;
            }
          } finally {
            _flushDuringUpload = null;
            await _urgent;
          }
        }
        if (rows.isNotEmpty) {
          _report(SyncProgress(SyncPhase.pushing, total: rows.length));
        }
        if (restore) {
          final latest = await request(
            (c, t) => c.syncState(t, deviceId: device),
          );
          _checkSyncVersions(latest);
          if (latest.generation != generation || latest.head != state.head) {
            throw StateError('确认后云端数据已变化，请重新核对');
          }
          ServerSyncRebaselineResult result;
          try {
            result = await request(
              (c, t) => c.rebaseline(
                t,
                expected: state,
                rows: rows,
                deviceId: device,
              ),
            );
            if (result.generation != generation + 1 ||
                result.head != rows.length) {
              throw const FormatException('无效的重建回执');
            }
          } catch (error) {
            check();
            if (error is ServerProblem &&
                error.status >= 400 &&
                error.status < 500 &&
                error.status != 408) {
              rethrow;
            }
            result = await _verifyRebaseline(
              state,
              rows,
              () => request((c, t) => c.syncState(t, deviceId: device)),
              (gen, after) => request(
                (c, t) => c.pullRows(
                  t,
                  generation: gen,
                  afterSeq: after,
                  deviceId: device,
                ),
              ),
            );
          }
          await repo.finishRebaseline(rows, result, check);
          pushed = rows.length;
          _head = result.head;
        } else {
          await push(rows);
          var after = (await repo.cursor()).lastSeq;
          _report(const SyncProgress(SyncPhase.pulling));
          while (true) {
            final page = await request(
              (c, t) => c.pullRows(
                t,
                generation: generation,
                afterSeq: after,
                deviceId: device,
              ),
            );
            if (page.resetRequired || page.generation != generation) {
              check();
              await account.setAutoSync(false);
              throw SyncGenerationChanged(
                page.resetRequired
                    ? SyncGenerationCause.resetRequired
                    : SyncGenerationCause.generationMismatch,
              );
            }
            check();
            after = await repo.applyPage(
              page,
              after: after,
              generation: generation,
              checkIdentity: check,
            );
            pulled += page.rows.length;
            _report(SyncProgress(SyncPhase.pulling, records: pulled));
            _head = page.head;
            if (!page.hasMore) break;
          }
          downloaded = await _downloadAssets(columns, staging, pulled, check);
        }
      }
      check();
      final syncedAt = clock();
      await repo.markSynced(syncedAt);
      _last = syncedAt;
      _error = null;
      _pullRequested = false;
      _retryCount = 0;
      _nextRetryDelay = null;
      return SyncResult(
        pulledCommits: pulled,
        pushedCommits: pushed,
        uploadedAssets: uploaded,
        downloadedAssets: downloaded,
      );
    } on SyncDatabaseReplaced {
      // 整库已经替换：这一次的剩余写入全部放弃，也不覆盖新库上的状态说明。
      rethrow;
    } on ServerProblem catch (e) {
      if (e.isConflict && e.extra['reason'] == 'baseline_changed') {
        _error = '确认后云端数据已变化，请重新核对';
        throw StateError(_error!);
      }
      if (e.isConflict && e.extra['reason'] == 'generation_mismatch') {
        check();
        await account.setAutoSync(false);
        _error = const SyncGenerationChanged(
          SyncGenerationCause.generationMismatch,
        ).toString();
        throw const SyncGenerationChanged(
          SyncGenerationCause.generationMismatch,
        );
      }
      // 账号卡与账号管理直接展示这条状态说明。异常原文只交给调用方写诊断，
      // 这里保留面向用户的说明，避免把 ServerProblem(0 offline) 一类文本画上屏。
      _offline = e.status == 0;
      _error = e.userMessage;
      rethrow;
    } catch (e) {
      _error = e.toString();
      rethrow;
    } finally {
      await staging.delete(recursive: true);
    }
  }
}
