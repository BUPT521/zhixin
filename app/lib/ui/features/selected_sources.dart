import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/source_excerpt.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';

/// 保持输入区只占一行说明，用户需要核对其中一条时才展开。
class SelectedSourcesLabel extends StatelessWidget {
  const SelectedSourcesLabel(
    this.text, {
    super.key,
    required this.onReview,
    this.compact = false,
  });
  final String text;
  final VoidCallback? onReview;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      label: '查看已选来源',
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onReview,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 40),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  FLucideIcons.listChecks,
                  size: 16,
                  color: theme.colors.primary,
                ),
                SizedBox(width: theme.space.xs),
                Flexible(
                  child: Text(
                    text,
                    style: theme.text.bodySmall,
                    maxLines: compact ? 1 : null,
                    overflow: compact ? TextOverflow.ellipsis : null,
                  ),
                ),
                if (onReview != null)
                  Icon(
                    FLucideIcons.chevronRight,
                    size: 15,
                    color: theme.colors.primary,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> reviewSelectedSources(
  BuildContext context, {
  Set<String> documents = const {},
  ValueChanged<String>? removeDocument,
}) async {
  final scope = AppScope.of(context);
  final version = scope.dataVersion.value;
  final sources = scope.broughtSources;
  final selected = sources.selection;
  final stream = scope.chat.context.watchSelectedSources(
    selected,
    Set.unmodifiable(documents),
  );
  final removed = await showZhixinSheet<SourcePreview>(
    context: context,
    title: '已选来源',
    subtitle: '移除只取消本次带入，原记录仍然保留。',
    builder: (_) => ValueListenableBuilder<int>(
      valueListenable: scope.dataVersion,
      builder: (context, now, child) =>
          now == version ? child! : const Text('学习数据已更换，请重新选择。'),
      child: StreamBuilder<List<SourcePreview>>(
        stream: stream,
        builder: (context, snapshot) {
          if (snapshot.hasError) return const Text('暂时无法读取来源，请稍后重新查看。');
          final rows = snapshot.data;
          if (rows == null) {
            return const Center(child: CircularProgressIndicator.adaptive());
          }
          return ZhixinSheetList(
            children: [
              for (final row in rows)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              row.label,
                              style: context.zhixin.text.labelLarge,
                            ),
                            if (row.excerpt case final excerpt?) ...[
                              const SizedBox(height: 4),
                              Text(excerpt),
                            ],
                          ],
                        ),
                      ),
                      forui.FButton(
                        key: ValueKey('selected-remove-${row.id}'),
                        variant: forui.FButtonVariant.ghost,
                        mainAxisSize: MainAxisSize.min,
                        onPress: () => Navigator.of(context).pop(row),
                        child: const Text('移除'),
                      ),
                    ],
                  ),
                ),
            ],
          );
        },
      ),
    ),
  );
  if (!context.mounted ||
      removed == null ||
      scope.dataVersion.value != version) {
    return;
  }
  if (removed.document) {
    removeDocument?.call(removed.id);
  } else if (identical(selected[removed.id], sources.selection[removed.id])) {
    sources.remove(removed.id);
  }
}
