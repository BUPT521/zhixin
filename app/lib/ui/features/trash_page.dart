import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/trash_service.dart';
import '../../domain/rules/time_format.dart' show sourceTime;
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../design/theme.dart';
import '../design/zhixin_chip.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';
import 'navigation.dart';

/// 回收站：保留期内可以还原，到期或提前清理后本机不可恢复（02 第 3.9 节）。
///
/// 只列本机有正文的删除，云端墓碑不在这一页出现；缺失附件的条目给出说明并
/// 禁用还原，清理需要二次确认，等待同步确认的删除先不清理。清理之后本机只留
/// 一条不带正文的墓碑，所以这一页也不会再显示它。
class TrashPage extends StatelessWidget {
  const TrashPage({super.key});

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    return ValueListenableBuilder<int>(
      valueListenable: scope.dataVersion,
      builder: (_, version, _) =>
          _TrashList(key: ValueKey((scope, version)), version: version),
    );
  }
}

class _TrashList extends StatefulWidget {
  const _TrashList({required super.key, required this.version});
  final int version;

  @override
  State<_TrashList> createState() => _TrashPageState();
}

class _TrashPageState extends State<_TrashList> {
  List<TrashEntry>? _entries;
  TrashKind? _filter;
  final _query = TextEditingController();
  String _title = '';
  String? _notice;
  bool _busy = false;
  bool _loading = false;
  bool get _blocked => _busy || _loading || _notice != null;
  final ScrollController _scroll = ScrollController();

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_entries == null && !_loading && _notice == null) _load();
  }

  @override
  void dispose() {
    _query.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _filterTitle(String text) {
    final term = text.trim().toLowerCase();
    if (_title != term) setState(() => _title = term);
  }

  void _clearFilters() {
    _query.clear();
    setState(() {
      _title = '';
      _filter = null;
    });
  }

  Future<void> _load() async {
    final scope = AppScope.of(context);
    if (_loading || !scope.isCurrentData(widget.version)) return;
    setState(() => _loading = true);
    try {
      final entries = await scope.data.trash.entries();
      if (!mounted || !scope.isCurrentData(widget.version)) return;
      if (entries.isEmpty) _query.clear();
      setState(() {
        if (entries.isEmpty) {
          _filter = null;
          _title = '';
        }
        _entries = entries;
        _notice = null;
      });
    } catch (error, stack) {
      if (!mounted || !scope.isCurrentData(widget.version)) return;
      setState(() {
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取回收站',
          kind: 'trash_read',
          kept: _entries == null ? null : '刷新后方可操作',
          next: retryInline,
        );
      });
    } finally {
      _loading = false;
    }
  }

  // 已还原、已清理或已变化的删除记录不能在重读失败后重新出现。
  void _discard(TrashEntry entry) {
    setState(() => _entries = _entries!.where((e) => e != entry).toList());
  }

  Future<void> _restore(TrashEntry entry) async {
    final scope = AppScope.of(context);
    if (_blocked || !scope.isCurrentData(widget.version)) return;
    setState(() => _busy = true);
    try {
      await scope.data.trash.restore(entry);
      if (!mounted || !scope.isCurrentData(widget.version)) return;
      _discard(entry);
      _showRestored(entry);
    } catch (error, stack) {
      if (!mounted || !scope.isCurrentData(widget.version)) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '还原这条内容',
          kind: 'trash_restore',
          next: retryAgain,
        ),
      );
    } finally {
      if (mounted) await _load();
      if (mounted) setState(() => _busy = false);
    }
  }

  // 支持直接定位的内容才给“打开”。继续还原下一条时不离开回收站。
  void _showRestored(TrashEntry entry) {
    final message = '已还原「${entry.title}」';
    final Future<void> Function(BuildContext, String)? open =
        switch (entry.kind) {
          TrashKind.conversation => openDiscussion,
          TrashKind.material => openMaterial,
          TrashKind.question => openLearning,
          TrashKind.goal || TrashKind.planItem || TrashKind.memory => null,
        };
    if (open == null) {
      showToast(context, message);
      return;
    }
    final scope = AppScope.of(context);
    final version = widget.version;
    final navigator = Navigator.of(context);
    showActionToast(
      context,
      message,
      label: '打开',
      onPressed: () async {
        if (!navigator.mounted || !scope.isCurrentData(version)) return;
        await open(navigator.context, entry.id);
        // 用户在详情页可能又删除了刚才还原的内容。
        if (mounted && scope.isCurrentData(version)) await _load();
      },
    );
  }

  Future<void> _purge(TrashEntry entry) async {
    if (_blocked) return;
    setState(() => _busy = true);
    try {
      await _confirmAndPurge(entry);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirmAndPurge(TrashEntry entry) async {
    final scope = AppScope.of(context);
    final first = await confirmZhixin(
      context: context,
      title: '提前清理「${entry.title}」',
      content: const Text('清理后本机内容与附件无法恢复，其他设备与已有备份不受影响。'),
      confirmLabel: '继续',
      destructive: true,
    );
    if (!first || !mounted || !scope.isCurrentData(widget.version)) return;
    final second = await confirmZhixin(
      context: context,
      title: '再次确认清理',
      content: Text('永久清理本机的“${entry.title}”及其附件？清理后无法还原。'),
      confirmLabel: '清理',
      destructive: true,
    );
    if (!second || !mounted || !scope.isCurrentData(widget.version)) return;
    try {
      final result = await scope.data.trash.purge(entry);
      if (!mounted || !scope.isCurrentData(widget.version)) return;
      if (result != TrashPurgeResult.deferred) _discard(entry);
      showToast(context, switch (result) {
        TrashPurgeResult.deferred => '这次删除还在等待同步确认，稍后再清理',
        TrashPurgeResult.stale => '这条记录已变化，未清理',
        TrashPurgeResult.purged => '已清理「${entry.title}」',
      });
    } catch (error, stack) {
      if (!mounted || !scope.isCurrentData(widget.version)) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '清理这条内容',
          kind: 'trash_purge',
          next: retryAgain,
        ),
      );
    } finally {
      if (mounted) await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final entries = _entries;
    final visible = entries == null ? const <TrashEntry>[] : _filtered(entries);
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(title: const Text('回收站'), showBack: true),
      child: Builder(
        builder: (context) => ListView.builder(
          controller: _scroll,
          dragStartBehavior: pageDragStartBehavior,
          padding: theme.space.scrollInsets(context),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          itemCount: visible.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) return _controls(theme, entries, visible.isEmpty);
            final entry = visible[index - 1];
            return Padding(
              key: ValueKey((entry.kind, entry.id, entry.deletedAt)),
              padding: EdgeInsets.only(bottom: theme.space.sm),
              child: _entryCard(theme, entry),
            );
          },
        ),
      ),
    );
  }

  List<TrashEntry> _filtered(List<TrashEntry> entries) {
    if (_filter == null && _title.isEmpty) return entries;
    return [
      for (final entry in entries)
        if ((_filter == null || entry.kind == _filter) &&
            (_title.isEmpty || entry.title.toLowerCase().contains(_title)))
          entry,
    ];
  }

  Widget _controls(ZhixinTheme theme, List<TrashEntry>? entries, bool empty) {
    final notice = _notice;
    if (entries == null) {
      return notice == null
          ? const DelayedListSkeleton()
          : InlineNotice(message: notice, onRetry: _load);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (entries.length > 8 || _query.text.isNotEmpty) ...[
          ZhixinSearchField(
            key: const ValueKey('trash-query'),
            controller: _query,
            hint: '查找标题',
            clearButtonKey: const ValueKey('trash-query-clear'),
            onChanged: _filterTitle,
            onSubmitted: _filterTitle,
          ),
          SizedBox(height: theme.space.sm),
        ],
        if (entries.isNotEmpty) ...[
          _filters(),
          SizedBox(height: theme.space.sm),
        ],
        if (notice != null)
          InlineNotice(message: notice, onRetry: _load)
        else if (entries.isEmpty && !_loading)
          const EmptyCard(
            icon: FLucideIcons.trash2,
            title: '回收站是空的',
            description: '已删除内容在本机保留 14 天，到期自动清理。',
          )
        else if (empty && !_loading)
          EmptyCard.filtered(
            title: _title.isEmpty ? '没有这一类内容' : '没有匹配的标题',
            onClear: _clearFilters,
          ),
      ],
    );
  }

  Widget _filters() => Wrap(
    children: [
      for (final kind in <TrashKind?>[null, ...TrashKind.values])
        ZhixinChip(
          label: kind?.label ?? '全部',
          selected: _filter == kind,
          exclusive: true,
          onPressed: () => setState(() => _filter = kind),
        ),
    ],
  );

  Widget _entryCard(ZhixinTheme theme, TrashEntry entry) {
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final now = AppScope.of(context).timePolicy.now;
    final expired = entry.expiredAt(now);
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: theme.space.sm,
              children: [
                StatusTag(entry.kind.label),
                Text(
                  '${sourceTime(entry.deletedAt, now: now)} 删除',
                  style: muted,
                ),
              ],
            ),
            SizedBox(height: theme.space.tight),
            Text(
              entry.title,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.text.bodyLarge,
            ),
            SizedBox(height: theme.space.tight),
            Text(
              [
                if (entry.detail.isNotEmpty && entry.detail != entry.kind.label)
                  entry.detail,
                expired ? '已到期' : '保留至 ${dateText(entry.expiresAt)}',
              ].join(' · '),
              style: muted,
            ),
            if (entry.missingAttachments.isNotEmpty) ...[
              SizedBox(height: theme.space.tight),
              Text(
                '缺少 ${entry.missingAttachments.length} 个附件，需先从备份恢复',
                style: muted.copyWith(color: theme.colors.error),
              ),
            ],
            SizedBox(height: theme.space.sm),
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: theme.space.tight,
                runSpacing: theme.space.tight,
                children: [
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    mainAxisSize: MainAxisSize.min,
                    size: forui.FButtonSizeVariant.sm,
                    onPress: _blocked ? null : () => _purge(entry),
                    child: const Text('提前清理'),
                  ),
                  forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    size: forui.FButtonSizeVariant.sm,
                    onPress: _blocked || entry.missingAttachments.isNotEmpty
                        ? null
                        : () => _restore(entry),
                    child: const Text('还原'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
