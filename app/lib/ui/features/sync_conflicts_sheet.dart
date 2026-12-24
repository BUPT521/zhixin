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
  subtitle: '同步已跳过以下云端记录，其他记录继续同步。本机学习数据没有被改写。',
  detents: standardSheetDetents,
  builder: (sheetContext) => _SyncConflictsBody(summary: summary),
);

String _reasonText(String reason) => switch (reason) {
  '唯一键与本机已有记录重复' => '这条记录与本机已有记录重复',
  '缺少本机表要求的字段' || '本机缺少必填字段' => '这条记录缺少必填信息',
  '取值不符合本机表的检查约束' => '部分内容超出允许的范围或格式不正确',
  '关联的记录在本机不存在' || '引用的记录已不存在' => '本机找不到这条记录关联的内容',
  _ => '本机暂时无法保存这条记录',
};

class _SyncConflictsBody extends StatelessWidget {
  const _SyncConflictsBody({required this.summary});

  final SyncConflictSummary summary;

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
                title:
                    syncTableLabels[conflict.tableName] ?? conflict.tableName,
                subtitleWidget: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('行 ${conflict.rowId}'),
                    Text(
                      '${_reasonText(conflict.reason)} · '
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
          '重试全部会清空列表，同步时会从最早的冲突开始重新下载，包括之后已同步的记录。\n'
          '忽略全部只清空列表，不会重新下载这些记录。两种操作都不会删除本机或云端的学习数据。',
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
              variant: forui.FButtonVariant.secondary,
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
