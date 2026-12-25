import 'dart:async';

import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'app_composition.dart';
import 'application/search_index_service.dart';
import 'data/asset_store.dart';
import 'data/attachment_store.dart';
import 'data/db/drift/tables.dart' show syncedTableNames;
import 'data/db/root_zone.dart';
import 'data/db/sqlite_settings.dart';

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

  final SearchIndexChangeQueue _indexChanges = SearchIndexChangeQueue(
    tables: {
      ...AppComposition.searchIndexSourceTables,
      ...AppComposition.searchIndexParentTables,
    },
  );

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
      if (_composition.currentSearchIndex?.configured == true) {
        unawaited(refreshSearchIndexNowAndWait());
      }
      unawaited(
        _composition.activeReport?.reportIfDue() ?? Future<void>.value(),
      );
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
      // 删除只把页退回 freelist，库文件不回落；在独占写锁内、事务之外归还有限
      // 步空闲页。失败只记录，不阻断后面的缓存重建。
      await reclaimFreePages();
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'vacuum_storage');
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
    if (_disposed || _composition.closing) return;
    // 预检残留不参与恢复，首帧后再扫描系统临时目录，期间不持有数据库锁。
    await _composition.dataPackages.cleanStaleStagingDirectories(
      shouldStop: () => _disposed || _composition.closing,
    );
  }

  /// 归还维护段删除后留在 freelist 的空闲页。
  ///
  /// 一次只回收 [zhixinIncrementalVacuumPages] 页，避免启动首跑与周期维护长时间
  /// 占用写锁；只对主业务库执行，只读副本、导出临时库与预检暂存库不经过这里。
  Future<void> reclaimFreePages() =>
      _composition.db.runExclusiveStatement(incrementalVacuumStatement());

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

  void onCommitted(
    Set<String> tables, [
    Map<String, Set<String>> rows = const {},
  ]) {
    if (_disposed || _composition.closing) return;
    final sync = _composition.sync;
    if (shouldScheduleSync(tables) &&
        sync != null &&
        _composition.networkAllowed) {
      unawaited(
        sync
            .schedule(delay: const Duration(milliseconds: 750))
            .then<void>(
              (_) {},
              onError: (Object error, StackTrace stack) {
                _composition.crashLog.record(
                  error,
                  stack,
                  kind: 'sync_schedule',
                );
              },
            ),
      );
    }
    final tracked = {
      ...AppComposition.searchIndexSourceTables,
      ...AppComposition.searchIndexParentTables,
    };
    if (!tables.any(tracked.contains)) return;
    _indexChanges.add(tables, rows);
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
      unawaited(_refreshScheduledIndex(expectedEpoch: scheduledEpoch));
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

  /// 定时器到点后的索引更新：有明确的变更行时只处理这些来源，否则全量扫描。
  ///
  /// 解析不出行到来源的定位（例如行已被彻底删除，或表结构不认识）时退回全量。
  /// 失败或迟到跳过的批次放回队列，等下一次提交或定期核对再处理。
  Future<void> _refreshScheduledIndex({int? expectedEpoch}) async {
    if (_disposed || _composition.closing) return;
    if (expectedEpoch != null && expectedEpoch != _composition.operationEpoch) {
      return;
    }
    if (expectedEpoch != null) {
      try {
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
    final batch = _indexChanges.take();
    if (batch.isEmpty) return;
    try {
      IndexRefreshResult result;
      if (batch.fullScan) {
        result = await index.refresh();
      } else {
        final resolved = await _composition.semanticLocatorsForIndexRows(
          batch.rows,
        );
        if (resolved.unresolved) {
          result = await index.refresh();
        } else if (resolved.locators.isEmpty) {
          return;
        } else {
          result = await index.refreshChanged(resolved.locators);
        }
      }
      if (result.failure != IndexFailure.none ||
          result.failed > 0 ||
          result.lateSkipped > 0) {
        _indexChanges.putBack(batch);
      }
    } catch (error, stack) {
      _indexChanges.putBack(batch);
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
    _indexChanges.clear();
    _maintenanceTimer?.cancel();
    _maintenanceTimer = null;
    await _attachments;
  }
}

/// 一次索引更新要处理的变更行：没有精确行时 [fullScan] 为真。
class SearchIndexChangeBatch {
  const SearchIndexChangeBatch({required this.fullScan, required this.rows});

  final bool fullScan;
  final Map<String, Set<String>> rows;

  bool get isEmpty =>
      !fullScan && rows.values.every((identifiers) => identifiers.isEmpty);
}

/// 提交回调累积下来的索引待处理行。
///
/// 同一行多次编辑只留一份；没有行明细的表变化（例如直接按条件删除、旧写入口）
/// 或父记录变化都合并成全量扫描标记。批次取出后新来的变更继续留在队列里，旧批次
/// 处理失败时可以放回并与新变更合并。
class SearchIndexChangeQueue {
  SearchIndexChangeQueue({required this.tables});

  final Set<String> tables;
  final Map<String, Set<String>> _rows = {};
  bool _fullScan = false;

  bool get isEmpty => !_fullScan && _rows.isEmpty;

  void add(Set<String> changedTables, Map<String, Set<String>> rows) {
    for (final table in changedTables) {
      if (!tables.contains(table)) continue;
      final identifiers = rows[table];
      if (identifiers == null || identifiers.isEmpty) {
        _fullScan = true;
        continue;
      }
      _rows.putIfAbsent(table, () => <String>{}).addAll(identifiers);
    }
  }

  SearchIndexChangeBatch take() {
    final batch = SearchIndexChangeBatch(
      fullScan: _fullScan,
      rows: {
        for (final entry in _rows.entries)
          entry.key: Set<String>.of(entry.value),
      },
    );
    _fullScan = false;
    _rows.clear();
    return batch;
  }

  void putBack(SearchIndexChangeBatch batch) {
    if (batch.fullScan) {
      _fullScan = true;
      _rows.clear();
      return;
    }
    for (final entry in batch.rows.entries) {
      _rows.putIfAbsent(entry.key, () => <String>{}).addAll(entry.value);
    }
  }

  void clear() {
    _fullScan = false;
    _rows.clear();
  }
}
