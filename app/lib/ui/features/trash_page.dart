import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/trash_service.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../design/theme.dart';
import '../design/zhixin_chip.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

/// 回收站：保留期内可以还原，到期或提前清理后本机不可恢复（02 第 3.9 节）。
///
/// 只列本机有正文的删除，云端墓碑不在这一页出现；缺失附件的条目给出说明并
/// 禁用还原，清理需要二次确认，等待同步确认的删除先不清理。清理之后本机只留
/// 一条不带正文的墓碑，所以这一页也不会再显示它。
class TrashPage extends StatefulWidget {
  const TrashPage({super.key});

  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  List<TrashEntry>? _entries;
  TrashKind? _filter;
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
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (_loading) return;
    _loading = true;
    try {
      final entries = await AppScope.of(context).data.trash.entries();
      if (!mounted) return;
      setState(() {
        _entries = entries;
        _notice = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '读取回收站',
          kind: 'trash_read',
          kept: _entries == null ? null : '刷新成功前暂不能还原或清理条目',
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
    if (_blocked) return;
    setState(() => _busy = true);
    try {
      await AppScope.of(context).data.trash.restore(entry);
      if (!mounted) return;
      _discard(entry);
      showToast(context, '已还原「${entry.title}」');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '还原这条内容',
          kind: 'trash_restore',
          kept: '这条内容仍在回收站',
          next: retryAgain,
        ),
      );
    } finally {
      if (mounted) await _load();
      if (mounted) setState(() => _busy = false);
    }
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
    final first = await confirmZhixin(
      context: context,
      title: '提前清理「${entry.title}」',
      content: const Text('清理后本机正文与附件无法恢复，回收站条目会移除；其他设备与已有备份不受影响。确定现在清理？'),
      confirmLabel: '继续',
      destructive: true,
    );
    if (!first || !mounted) return;
    final second = await confirmZhixin(
      context: context,
      title: '再次确认清理',
      content: const Text('这会清空本机的正文与附件、删除撤销回执，只保留一条删除标记，之后无法在回收站还原。'),
      confirmLabel: '清理',
      destructive: true,
    );
    if (!second || !mounted) return;
    try {
      final result = await AppScope.of(context).data.trash.purge(entry);
      if (!mounted) return;
      if (result != TrashPurgeResult.deferred) _discard(entry);
      showToast(context, switch (result) {
        TrashPurgeResult.deferred => '这次删除还在等待同步确认，稍后再清理',
        TrashPurgeResult.stale => '这条记录已变化，未清理',
        TrashPurgeResult.purged => '已清理「${entry.title}」',
      });
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '清理这条内容',
          kind: 'trash_purge',
          kept: '这条内容仍在回收站',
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
    final visible = entries == null
        ? const <TrashEntry>[]
        : _filter == null
        ? entries
        : entries.where((entry) => entry.kind == _filter).toList();
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(title: const Text('回收站'), showBack: true),
      child: Builder(
        builder: (context) => entries == null
            ? ListView(
                controller: _scroll,
                padding: theme.space.scrollInsets(context),
                children: [
                  if (_notice != null)
                    InlineNotice(message: _notice!, onRetry: _load)
                  else
                    const DelayedListSkeleton(),
                ],
              )
            : ListView(
                controller: _scroll,
                padding: theme.space.scrollInsets(context),
                children: [
                  _intro(theme),
                  SizedBox(height: theme.space.sm),
                  _filters(),
                  SizedBox(height: theme.space.sm),
                  if (_notice != null)
                    InlineNotice(message: _notice!, onRetry: _load),
                  if (visible.isEmpty && _notice == null && !_loading)
                    EmptyCard(
                      icon: FLucideIcons.trash2,
                      title: _filter == null ? '回收站是空的' : '没有这一类内容',
                      description: _filter == null
                          ? '删除的标签、材料、题目、待办、记忆与讨论会在这里保留 14 天。'
                          : '换一个类型看看，或返回继续学习。',
                    )
                  else
                    for (final entry in visible) ...[
                      _entryCard(theme, entry),
                      SizedBox(height: theme.space.sm),
                    ],
                ],
              ),
      ),
    );
  }

  Widget _intro(ZhixinTheme theme) => Padding(
    padding: EdgeInsets.only(bottom: theme.space.tight),
    child: Text(
      '删除的内容在本机保留 14 天，只有本机还有正文与附件时才能还原。'
      '到期或提前清理只清空本机保存的正文与附件，保留一条删除标记；'
      '整库备份仍可能含旧数据。',
      style: theme.text.bodySmall.copyWith(
        color: theme.colors.onSurfaceVariant,
      ),
    ),
  );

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
    final expired = entry.expiredAt(AppScope.of(context).timePolicy.now);
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                StatusTag(entry.kind.label),
                const Spacer(),
                Text(dateText(entry.deletedAt), style: muted),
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
              '${entry.detail} · '
              '${expired ? '已到期' : '保留至 ${dateText(entry.expiresAt)}'}',
              style: muted,
            ),
            if (entry.missingAttachments.isNotEmpty) ...[
              SizedBox(height: theme.space.tight),
              Text(
                '本机缺少 ${entry.missingAttachments.length} 个附件，'
                '请先从备份恢复后再还原',
                style: muted.copyWith(color: theme.colors.error),
              ),
            ],
            SizedBox(height: theme.space.sm),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: theme.space.tight,
              runSpacing: theme.space.tight,
              children: [
                forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  size: forui.FButtonSizeVariant.sm,
                  onPress: _blocked ? null : () => _purge(entry),
                  child: const Text('提前清理'),
                ),
                forui.FButton(
                  size: forui.FButtonSizeVariant.sm,
                  onPress: _blocked || entry.missingAttachments.isNotEmpty
                      ? null
                      : () => _restore(entry),
                  child: const Text('还原'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
