import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/sync_conflict.dart';
import '../design/theme.dart';
import 'navigation.dart';
import '../design/zhixin_sheet.dart';
import '../shared/format.dart';
import '../shared/workspace_widgets.dart';

/// 冲突面板选定的处理方式；只关闭面板时为空。
enum SyncConflictsAction { retry, ignore }

/// 列出本机隔离的同步冲突行，并给出重试与忽略两个动作。
Future<SyncConflictsAction?> showSyncConflictsSheet(
  BuildContext context, {
  required SyncConflictSummary summary,
}) => showTaskPage<SyncConflictsAction>(
  context: context,
  title: '同步冲突',
  subtitle: '以下云端记录已跳过，其他记录正常同步。',
  builder: (sheetContext) => _SyncConflictsBody(summary: summary),
);

String _reasonText(String reason) => switch (reason) {
  '唯一键与本机已有记录重复' => '与本机记录重复',
  '缺少本机表要求的字段' || '本机缺少必填字段' => '缺少必填信息',
  '取值不符合本机表的检查约束' => '内容格式或范围不符',
  '关联的记录在本机不存在' || '引用的记录已不存在' => '关联内容不存在',
  _ => '本机暂时无法保存',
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
            message: '仅保留最近 $syncConflictLimit 条。',
          ),
        ],
        GroupCard(
          children: [
            for (final conflict in summary.items)
              GroupRow(
                icon: FLucideIcons.circleAlert,
                title: syncTableLabels[conflict.tableName] ?? '其他记录',
                subtitleWidget: Tooltip(
                  message: conflict.rowId,
                  child: Text(
                    '${_reasonText(conflict.reason)} · '
                    '${_recordedAt(conflict.recordedAt)}',
                  ),
                ),
                onPress: null,
                chevron: false,
              ),
          ],
        ),
        SizedBox(height: theme.space.md),
        Text(
          '重试会从最早的冲突开始重新下载。忽略只清空列表，不修改本机记录。',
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
