import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/sync_service.dart';
import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_switch.dart';
import '../shared/format.dart';
import '../shared/workspace_widgets.dart';
import 'sync_progress.dart';

class TransferPage extends StatefulWidget {
  const TransferPage({super.key, this.hash, this.name});
  final String? hash;
  final String? name;

  @override
  State<TransferPage> createState() => _TransferPageState();
}

class _TransferPageState extends State<TransferPage> {
  final _scroll = ScrollController();
  SyncService? _service;
  StreamSubscription<void>? _tasks;
  StreamSubscription<SyncProgress?>? _events;
  String? _notice;
  String? _presence;
  bool _loaded = false;
  bool _showSettings = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final service = AppScope.of(context).accountServices.sync;
    if (identical(_service, service)) return;
    _service = service;
    _loaded = false;
    unawaited(_tasks?.cancel());
    unawaited(_events?.cancel());
    _tasks = service.transfers.changes.listen((_) {
      if (mounted && identical(service, _service)) setState(() {});
    });
    _events = service.progressEvents.listen((value) {
      if (value == null && mounted && identical(service, _service)) {
        unawaited(_refresh());
      }
    });
    unawaited(_refresh());
  }

  @override
  void dispose() {
    unawaited(_tasks?.cancel());
    unawaited(_events?.cancel());
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _act(Future<void> Function() action) async {
    final service = _service;
    if (_notice != null) setState(() => _notice = null);
    try {
      await action();
    } catch (e, st) {
      if (!mounted || !identical(_service, service)) return;
      service?.recordFailure(e, st, kind: 'transfer_action');
      setState(() => _notice = '操作未完成，请检查账号、网络和可用空间后重试。');
    }
  }

  Future<void> _refresh() => _act(() async {
    final service = _service!;
    await service.transfers.refresh();
    if (!mounted || !identical(service, _service)) return;
    setState(() => _loaded = true);
    final hash = widget.hash;
    if (hash != null && service.transfers.item(hash) == null) {
      final state = await service.transfers.presence(hash);
      if (mounted && identical(service, _service)) {
        setState(() => _presence = state);
      }
    }
  });

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final tasks = _service!.transfers;
    final all = tasks.items.toList();
    final focus = widget.hash;
    final shown = focus == null
        ? all
        : all.where((task) => task.hash == focus).toList();
    final rows = [
      ...shown.where((task) => task.state != AttachmentState.complete),
      ...shown.where((task) => task.state == AttachmentState.complete),
    ];
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: Text(focus == null ? '传输管理' : '原件传输'),
        showBack: true,
      ),
      child: ListView.builder(
        controller: _scroll,
        dragStartBehavior: pageDragStartBehavior,
        padding: theme.space.scrollInsets(context, bottom: 96),
        itemCount: rows.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeading(
                  first: true,
                  title: widget.name ?? '同步附件',
                  subtitle:
                      rows.any(
                        (task) =>
                            task.state != AttachmentState.complete &&
                            task.state != AttachmentState.cancelled,
                      )
                      ? '暂停后可续传，取消后需重新传输。已有原件不会删除。'
                      : null,
                ),
                if (focus == null)
                  const SyncProgressLine(attachmentsOnly: true),
                if (_loaded && rows.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: forui.FButton(
                      mainAxisSize: MainAxisSize.min,
                      variant: forui.FButtonVariant.secondary,
                      onPress: () =>
                          setState(() => _showSettings = !_showSettings),
                      child: Text(_showSettings ? '收起传输设置' : '传输设置'),
                    ),
                  ),
                if (_notice != null)
                  InlineNotice(message: _notice!, onRetry: _refresh),
                if (!_loaded && _notice == null) const DelayedListSkeleton(),
                if (_loaded && rows.isEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.space.md),
                    child: Text(
                      focus == null ? '没有待传输的附件' : (_presence ?? '正在核对原件位置'),
                      style: theme.text.bodyMedium,
                    ),
                  ),
                if (_loaded && (rows.isEmpty || _showSettings))
                  _settings(context, tasks),
                SizedBox(height: theme.space.md),
              ],
            );
          }
          final task = rows[index - 1];
          return Padding(
            key: ValueKey(task.hash),
            padding: EdgeInsets.only(bottom: theme.space.sm),
            child: _row(context, tasks, task),
          );
        },
      ),
    );
  }

  Widget _row(
    BuildContext context,
    SyncTransfers tasks,
    AttachmentTransfer task,
  ) {
    final theme = context.zhixin;
    final running =
        task.state == AttachmentState.active ||
        task.state == AttachmentState.queued;
    final count = task.size > 0
        ? '${formatBytes(task.bytes)} / ${formatBytes(task.size)}'
        : task.bytes > 0
        ? formatBytes(task.bytes)
        : null;
    final eta = task.state == AttachmentState.active
        ? SyncProgress(
            task.upload ? SyncPhase.uploading : SyncPhase.downloading,
            size: task.size,
            bytes: task.bytes,
            bytesPerSecond: task.bytesPerSecond,
          ).remainingText
        : null;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              task.name,
              style: theme.text.bodyMedium,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            SizedBox(height: theme.space.xs),
            Text(
              [
                task.upload ? '上传' : '下载',
                task.status,
                ?count,
                ?eta,
              ].join(' · '),
              style: theme.text.bodySmall.copyWith(
                color: task.state == AttachmentState.failed
                    ? theme.colors.error
                    : theme.colors.onSurfaceVariant,
              ),
            ),
            if (task.state != AttachmentState.complete) ...[
              SizedBox(height: theme.space.sm),
              Wrap(
                spacing: theme.space.sm,
                runSpacing: theme.space.sm,
                children: [
                  if (running)
                    _button('暂停', () => tasks.pause(task.hash))
                  else if (task.state != AttachmentState.waiting ||
                      task.detail == '打开材料后下载')
                    _button(switch (task.state) {
                      AttachmentState.cancelled => '重新开始',
                      AttachmentState.waiting => '现在下载',
                      AttachmentState.failed => '重试',
                      _ => '继续',
                    }, () => tasks.resume(task.hash)),
                  if (task.state != AttachmentState.cancelled)
                    _button('取消传输', () => tasks.cancel(task.hash)),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _button(
    String label,
    Future<void> Function() action, {
    bool selected = false,
  }) => forui.FButton(
    mainAxisSize: MainAxisSize.min,
    variant: selected
        ? forui.FButtonVariant.primary
        : forui.FButtonVariant.secondary,
    onPress: () => _act(action),
    child: Text(label),
  );

  Widget _settings(BuildContext context, SyncTransfers tasks) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeading(title: '本机传输设置'),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ZhixinSwitch(
                  value: tasks.onDemand,
                  label: const Text('按需下载原件'),
                  description: const Text('文字和图片照常同步，其他原件等打开材料时再下载。'),
                  onChange: (v) => _act(() => tasks.configure(onDemand: v)),
                ),
                SizedBox(height: theme.space.md),
                ZhixinSwitch(
                  value: tasks.wifiOnly,
                  label: const Text('仅在 Wi-Fi 下传输'),
                  description: const Text('只限制同步附件，不限制整库备份或手动解析。'),
                  onChange: (v) => _act(() => tasks.configure(wifiOnly: v)),
                ),
                if (!tasks.wifiOnly) ...[
                  SizedBox(height: theme.space.lg),
                  Text('计费网络每日限额', style: theme.text.bodyMedium),
                  SizedBox(height: theme.space.xs),
                  Text(
                    '今日已用约 ${formatBytes(tasks.used)}，达到限额后暂停传输。',
                    style: theme.text.bodySmall,
                  ),
                  SizedBox(height: theme.space.sm),
                  Wrap(
                    spacing: theme.space.sm,
                    runSpacing: theme.space.sm,
                    children: [
                      for (final mb in const [0, 50, 200, 500])
                        _button(
                          mb == 0 ? '不限' : '$mb MB',
                          () => tasks.configure(limit: mb * 1024 * 1024),
                          selected: tasks.limit == mb * 1024 * 1024,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
