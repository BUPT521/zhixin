import 'dart:async';

import 'package:flutter/widgets.dart' show WidgetsBinding;

import 'app_composition.dart';
import 'data/attachment_store.dart';

/// 首帧之后的后台维护：附件整理、单集合混合索引刷新、同步调度与匿名上报。
class AppMaintenance {
  AppMaintenance(this._composition);

  final AppComposition _composition;

  static const Duration searchIndexQuietPeriod = Duration(seconds: 3);

  Timer? _searchIndexRefreshTimer;
  bool _disposed = false;

  void scheduleAttachmentMaintenance() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_disposed) return;
      unawaited(maintainAttachments());
    });
  }

  Future<void> maintainAttachments() async {
    if (_composition.closing) return;
    try {
      await AttachmentStore(filesDir: _composition.paths.filesDir)
          .cleanupUnreferenced(_composition.db);
      await _composition.gate.shared(
        () => _composition.assets.collectOrphanFiles(_composition.db),
      );
    } catch (error, stack) {
      _composition.crashLog.record(error, stack, kind: 'cleanup_attachments');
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
      if (_disposed || !_composition.networkAllowed) return;
      unawaited(
        _composition.activeReport?.reportIfDue() ?? Future<void>.value(),
      );
    });
  }

  void onCommitted(Set<String> tables) {
    final sync = _composition.sync;
    if (sync != null) unawaited(sync.schedule());
    if (!tables.any(AppComposition.searchIndexSourceTables.contains)) return;
    refreshSearchIndex();
  }

  void refreshSearchIndex() {
    final index = _composition.currentSearchIndex;
    if (index == null || index.closed) return;
    cancelIndexTimer();
    _searchIndexRefreshTimer = Timer(searchIndexQuietPeriod, () {
      _searchIndexRefreshTimer = null;
      refreshSearchIndexNow();
    });
  }

  void refreshSearchIndexNow() {
    unawaited(refreshSearchIndexNowAndWait());
  }

  Future<void> refreshSearchIndexNowAndWait() async {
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

  void dispose() {
    _disposed = true;
    cancelIndexTimer();
  }
}
