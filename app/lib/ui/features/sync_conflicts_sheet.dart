import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/sync_conflict.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';
import '../shared/format.dart';
import '../shared/workspace_widgets.dart';

/// 冲突面板选定的处理方式；只关闭面板时为空。
enum SyncConflictsAction { retry, ignore }

/// 列出本机隔离的同步冲突行，并给出重试与忽略两个动作。
Future<SyncConflictsAction?> showSyncConflictsSheet(
  BuildContext context, {
  required SyncConflictSummary summary,
}) => showZhixinSheet<SyncConflictsAction>(
  context: context,
  title: '同步冲突',
  subtitle: '这些远端记录不符合本机约束，同步已经跳过它们继续。本机学习数据没有被改写。',
  detents: const [0.6, 0.92],
  builder: (sheetContext) => _SyncConflictsBody(summary: summary),
);

class _SyncConflictsBody extends StatelessWidget {
  const _SyncConflictsBody({required this.summary});

  final SyncConflictSummary summary;

  static const Map<String, String> _tableLabels = {
    'tag': '标签',
    'setting': '设置',
    'material': '材料',
    'material_page': '材料页',
    'question': '题目',
    'attempt': '作答',
    'conversation': '讨论',
    'message': '消息',
    'plan_item': '待办',
    'memory': '记忆',
    'link': '关联',
  };

  String _tableLabel(String table) => _tableLabels[table] ?? table;

  String _recordedAt(String value) {
    final time = DateTime.tryParse(value);
    return time == null ? value : shortTime(time);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinSheetList(
      children: [
        if (summary.truncated) ...[
          InlineNotice(
            tone: NoticeTone.info,
            message: '本机只保留最近 $syncConflictLimit 条，更早的记录已经丢弃。',
          ),
        ],
        GroupCard(
          children: [
            for (final conflict in summary.items)
              GroupRow(
                icon: FLucideIcons.circleAlert,
                title: _tableLabel(conflict.tableName),
                subtitleWidget: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('行 ${conflict.rowId}'),
                    Text(
                      '${conflict.reason} · '
                      '${_recordedAt(conflict.recordedAt)}',
                    ),
                  ],
                ),
                onPress: null,
                chevron: false,
              ),
          ],
        ),
        SizedBox(height: theme.space.md),
        Text(
          '重试会清空这些记录，并把同步位置回退到最早一条冲突之前；已经同步过的后续记录会重新拉取。'
          '忽略只清空记录，不改变本机与云端数据。两种操作都不会改写本机学习记录。',
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.lg),
        Wrap(
          spacing: theme.space.sm,
          runSpacing: theme.space.sm,
          children: [
            forui.FButton(
              key: const ValueKey('sync-conflicts-retry'),
              mainAxisSize: MainAxisSize.min,
              onPress: () =>
                  Navigator.of(context).pop(SyncConflictsAction.retry),
              child: const Text('重试全部'),
            ),
            forui.FButton(
              key: const ValueKey('sync-conflicts-ignore'),
              mainAxisSize: MainAxisSize.min,
              variant: forui.FButtonVariant.outline,
              onPress: () =>
                  Navigator.of(context).pop(SyncConflictsAction.ignore),
              child: const Text('忽略全部'),
            ),
          ],
        ),
      ],
    );
  }
}
