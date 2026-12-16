import 'dart:async';

import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'app_composition.dart';
import 'data/asset_store.dart';
import 'data/attachment_store.dart';
import 'data/db/drift/tables.dart' show syncedTableNames;
import 'data/db/root_zone.dart';

/// 首帧之后的后台维护：附件整理、单集合混合索引刷新、同步调度与匿名上报。
class AppMaintenance {
  AppMaintenance(
    this._composition, {
    this.maintenanceInterval = defaultMaintenanceInterval,
  });

  final AppComposition _composition;

  /// 启动后首帧执行一次回收；长期不退出时按这个间隔补跑，跨天与同步完成
  /// 之后的清理都靠这几次执行覆盖，不必等下次启动。
  static const Duration defaultMaintenanceInterval = Duration(hours: 6);
  final Duration maintenanceInterval;

  static const Duration searchIndexQuietPeriod = Duration(seconds: 3);

  Timer? _searchIndexRefreshTimer;
  Timer? _maintenanceTimer;
  bool _disposed = false;

  void scheduleAttachmentMaintenance() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      unawaited(maintainAttachments());
    });
    _maintenanceTimer ??= Timer.periodic(maintenanceInterval, (_) {
      if (_disposed || _composition.closing) {
        _maintenanceTimer?.cancel();
        _maintenanceTimer = null;
        return;
      }
      unawaited(maintainAttachments());
      unawaited(maintainAssetPresence());
    });
  }

  Future<void>? _attachments;

  Future<void>? _presence;

  /// 后台低频核对存量附件；常规同步不再每轮全量校验，缺口在这里补上。
  Future<void> maintainAssetPresence() {
    if (_disposed || _composition.closing) return Future<void>.value();
    return _presence ??= runWithRealAsync(
      () => _maintainAssetPresence().whenComplete(() => _presence = null),
    );
  }

  Future<void> _maintainAssetPresence() async {
    final sync = _composition.sync;
    if (sync == null || !_composition.networkAllowed) return;
    try {
      await sync.verifyAssets();
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'verify_assets');
    }
  }

  Future<void> maintainAttachments() {
    if (_disposed) return Future<void>.value();
    return _attachments ??= runWithRealAsync(
      () => _maintainAttachments().whenComplete(() => _attachments = null),
    );
  }

  Future<void> _maintainAttachments() async {
    if (_composition.closing) return;
    try {
      // 扫描与删除期间持有共享锁，空间切换与业务写入等独占操作等清理结束。
      await _composition.gate.shared(() async {
        await AttachmentStore(
          filesDir: _composition.paths.filesDir,
          isProtected: _composition.attachmentCache.protects,
          clock: _composition.clock,
        ).cleanupUnreferenced(_composition.db);
      });
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'cleanup_attachments');
    }
    if (_disposed || _composition.closing) return;
    try {
      // 过了保留期的软删除行先清理正文与回执；待推删除未确认时这一条留到
      // 下一轮，附件回收会在之后的执行里跟上（01 第 8.2 节）。
      await _composition.trash.purgeExpired();
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'cleanup_trash');
    }
    if (_disposed || _composition.closing) return;
    try {
      // 回收原件与过期回执都要删数据库行，必须占用独占写锁；保活集合在同一
      // 段锁内重算，避免把刚刚提交引用的附件当成孤儿。
      await _composition.gate.exclusive(() async {
        final keep = await AssetStore.retainedHashes(
          _composition.db,
          now: _composition.clock(),
        );
        await _composition.assets.collectGarbage(_composition.db, keep: keep);
        await _composition.receipts.prune();
      });
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'cleanup_storage');
    }
    if (_disposed || _composition.closing) return;
    try {
      await _composition.gate.shared(() async {
        final cache = _composition.attachmentCache;
        if (!await cache.needsRebuild) return;
        await cache.rebuild(_composition.db, _composition.assets);
        await cache.clearPendingRebuild();
      });
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'rebuild_attachments');
    }
  }

  void scheduleActiveReport() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed || _composition.closing || !_composition.networkAllowed) {
        return;
      }
      unawaited(
        _composition.activeReport?.reportIfDue() ?? Future<void>.value(),
      );
    });
  }

  void onCommitted(Set<String> tables) {
    if (_disposed || _composition.closing) return;
    final sync = _composition.sync;
    if (shouldScheduleSync(tables) &&
        sync != null &&
        _composition.networkAllowed) {
      unawaited(
        sync.schedule().then<void>(
          (_) {},
          onError: (Object error, StackTrace stack) {
            _composition.crashLog.record(error, stack, kind: 'sync_schedule');
          },
        ),
      );
    }
    if (!tables.any(AppComposition.searchIndexSourceTables.contains)) return;
    refreshSearchIndex();
  }

  /// 提交之后是否要调度同步。
  ///
  /// 回执出队只会触及队列和游标，远端落库也不应再次调度同步；只有业务行与
  /// 待推队列同时变化时才安排一轮，避免空同步反复调度。
  static bool shouldScheduleSync(Set<String> tables) =>
      tables.contains('sync_outbox') && tables.any(syncedTableNames.contains);

  void refreshSearchIndex() {
    if (_disposed || _composition.closing) return;
    final index = _composition.currentSearchIndex;
    if (index == null || index.closed) return;
    cancelIndexTimer();
    final scheduledEpoch = _composition.operationEpoch;
    _searchIndexRefreshTimer = Timer(searchIndexQuietPeriod, () {
      _searchIndexRefreshTimer = null;
      unawaited(refreshSearchIndexNowAndWait(expectedEpoch: scheduledEpoch));
    });
  }

  void refreshSearchIndexNow() {
    unawaited(refreshSearchIndexNowAndWait());
  }

  Future<void> refreshSearchIndexNowAndWait({int? expectedEpoch}) async {
    if (_disposed || _composition.closing) return;
    if (expectedEpoch != null && expectedEpoch != _composition.operationEpoch) {
      return;
    }
    if (expectedEpoch != null) {
      try {
        // 提交留下的定时器若撞上恢复或换库持锁，先经过共享访问等换库结束，再按代次丢弃旧任务。
        await _composition.gate.shared(() => Future<void>.value());
      } catch (_) {
        return;
      }
      if (_disposed ||
          _composition.closing ||
          expectedEpoch != _composition.operationEpoch) {
        return;
      }
    }
    final index = _composition.currentSearchIndex;
    if (index == null || index.closed) return;
    try {
      await index.refresh();
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'semantic_index');
    }
  }

  void cancelIndexTimer() {
    _searchIndexRefreshTimer?.cancel();
    _searchIndexRefreshTimer = null;
  }

  Future<void> dispose() async {
    _disposed = true;
    cancelIndexTimer();
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    await _attachments;
  }
}
