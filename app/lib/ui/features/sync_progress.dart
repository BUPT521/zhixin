import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/sync_service.dart';
import '../../domain/rules/byte_size.dart';
import '../design/theme.dart';

extension SyncProgressText on SyncProgress {
  int? get percent => size > 0 ? (bytes * 100 ~/ size).clamp(0, 100) : null;

  String? get remainingText {
    if (bytesPerSecond <= 0 || size <= bytes || size <= 0) return null;
    final seconds = ((size - bytes) / bytesPerSecond).ceil();
    if (seconds < 60) return '约剩 $seconds 秒';
    if (seconds < 3600) return '约剩 ${(seconds / 60).ceil()} 分钟';
    return '约剩 ${(seconds / 3600).toStringAsFixed(1)} 小时';
  }

  String get label {
    switch (phase) {
      case SyncPhase.preparing:
        return '正在核对同步状态';
      case SyncPhase.pushing:
        return '正在上传记录 $completed/$total 条';
      case SyncPhase.pulling:
        return records == 0 ? '正在获取云端记录' : '已接收 $records 条记录';
      case SyncPhase.uploading:
      case SyncPhase.downloading:
        final action = phase == SyncPhase.uploading ? '上传' : '下载';
        final speed = bytesPerSecond > 0
            ? ' · ${formatBytes(bytesPerSecond)}/s'
            : '';
        final count = '附件$action · 已完成 $completed/$total$speed';
        if (size <= 0) {
          return bytes == 0 ? count : '$count · ${formatBytes(bytes)}';
        }
        final eta = remainingText == null ? '' : ' · $remainingText';
        final detail = '${formatBytes(bytes)} / ${formatBytes(size)}';
        return bytes >= size
            ? '$count · 正在核对 $detail'
            : '$count · $detail（$percent%）$eta';
    }
  }
}

/// 账号卡只在一轮开始和结束时刷新，字节更新由进度条单独订阅。
mixin LiveSyncStatus<T extends StatefulWidget> on State<T> {
  SyncStatus? syncStatus;
  StreamSubscription<bool>? _subscription;
  SyncService? _service;
  bool get syncActive => _service?.progress != null;

  /// 新一轮可能来自后台或另一个页面，上一轮手动同步的失败提示不再适用。
  void onSyncStarted();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final service = AppScope.of(context).accountServices.sync;
    if (_service == service) return;
    unawaited(_subscription?.cancel());
    _service = service;
    _subscription = service.progressEvents
        .map((e) => e != null)
        .distinct()
        .listen((active) async {
          if (!mounted || service != _service) return;
          setState(() {
            if (active) onSyncStarted();
          });
          if (active) return;
          try {
            final latest = await service.status();
            if (mounted && service == _service) {
              setState(() => syncStatus = latest);
            }
          } catch (error, stack) {
            service.recordFailure(error, stack, kind: 'sync_status');
          }
        });
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    super.dispose();
  }
}

class SyncProgressLine extends StatelessWidget {
  const SyncProgressLine({
    super.key,
    this.attachmentsOnly = false,
    this.card = false,
    this.margin,
    @visibleForTesting this.events,
    @visibleForTesting this.initial,
  });
  final bool attachmentsOnly;
  final bool card;
  final EdgeInsetsGeometry? margin;
  final Stream<SyncProgress?>? events;
  final SyncProgress? initial;

  @override
  Widget build(BuildContext context) {
    final service = events == null
        ? AppScope.of(context).accountServices.sync
        : null;
    final theme = context.zhixin;
    final metaStyle = theme.text.caption.copyWith(
      color: theme.colors.onSurfaceVariant,
      fontFeatures: theme.text.figures.fontFeatures,
    );
    return StreamBuilder<SyncProgress?>(
      stream: events ?? service!.progressEvents,
      initialData: events == null ? service!.progress : initial,
      builder: (context, snapshot) {
        final value = snapshot.data;
        if (value == null ||
            (attachmentsOnly &&
                value.phase != SyncPhase.downloading &&
                value.phase != SyncPhase.uploading)) {
          return const SizedBox.shrink();
        }
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (value.phase == SyncPhase.downloading && value.records > 0)
              Text('已接收 ${value.records} 条记录', style: metaStyle),
            Text(value.label, style: metaStyle),
            SizedBox(height: theme.space.xs),
            if (value.size > 0)
              SizedBox(
                height: 4,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(2),
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: ColoredBox(
                          color: theme.colors.surfaceContainerHigh,
                        ),
                      ),
                      FractionallySizedBox(
                        widthFactor: (value.bytes / value.size).clamp(0.0, 1.0),
                        heightFactor: 1,
                        child: ColoredBox(color: theme.colors.primary),
                      ),
                    ],
                  ),
                ),
              )
            else
              forui.FProgress(
                semanticsLabel: '正在同步',
                style: forui.FProgressStyle(
                  constraints: const BoxConstraints.tightFor(height: 4),
                  trackDecoration: BoxDecoration(
                    color: theme.colors.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(2),
                  ),
                  fillDecoration: BoxDecoration(
                    color: theme.colors.primary,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
          ],
        );
        if (card) {
          return Container(
            margin: margin,
            padding: EdgeInsets.symmetric(
              horizontal: theme.space.md,
              vertical: theme.space.sm,
            ),
            decoration: theme.cardDecoration,
            child: content,
          );
        }
        return Padding(
          padding: margin ?? EdgeInsets.symmetric(vertical: theme.space.sm),
          child: content,
        );
      },
    );
  }
}
