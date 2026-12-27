import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/source_excerpt.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// “全部”和单个范围共用一处选择反馈，切换范围后仍能查看或移除。
class SearchSourcesBanner extends StatelessWidget {
  const SearchSourcesBanner({super.key, this.onStartQuestion});

  final VoidCallback? onStartQuestion;

  @override
  Widget build(BuildContext context) {
    final sources = AppScope.of(context).broughtSources;
    final theme = context.zhixin;
    return ListenableBuilder(
      listenable: sources,
      builder: (context, _) {
        if (sources.length == 0) return const SizedBox.shrink();
        final review = SelectedSourcesLabel(
          '已加入 ${sources.length} 条来源\n仅用于下一次回答',
          onReview: () => reviewSelectedSources(context),
        );
        final actions = Wrap(
          alignment: WrapAlignment.end,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: () => clearSelectedSources(context),
              child: const Text('清除'),
            ),
            if (onStartQuestion != null)
              forui.FButton(
                variant: forui.FButtonVariant.secondary,
                mainAxisSize: MainAxisSize.min,
                onPress: onStartQuestion,
                child: const Text('去提问'),
              ),
          ],
        );
        return Padding(
          padding: EdgeInsets.symmetric(horizontal: theme.space.page),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (onStartQuestion != null &&
                  constraints.maxWidth <
                      MediaQuery.textScalerOf(context).scale(290)) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Align(alignment: Alignment.centerLeft, child: review),
                    actions,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: review),
                  actions,
                ],
              );
            },
          ),
        );
      },
    );
  }
}

/// 清除本次选择后可撤销。再次提问、换库或另选文件时保留新的状态。
void clearSelectedSources(
  BuildContext context, {
  Set<String>? documents,
  VoidCallback? onDocumentsChanged,
}) {
  final scope = AppScope.of(context);
  final navigator = Navigator.of(context);
  final files = documents?.toSet() ?? const <String>{};
  final taken = scope.broughtSources.clearWithUndo();
  if (files.isNotEmpty) {
    documents!.clear();
    onDocumentsChanged?.call();
  }
  final count = files.length + taken.sources.length;
  if (count == 0) return;
  showActionToast(
    context,
    '已移除 $count 条来源',
    label: '撤销',
    onPressed: () {
      if (!scope.mounted || !navigator.mounted) return;
      // 摘录在同一空间内共享，离开查找后仍能撤销。文件只属于当时的讨论。
      if ((files.isNotEmpty && !context.mounted) ||
          (documents?.isNotEmpty ?? false) ||
          !taken.undo()) {
        showToast(navigator.context, '这次选择已失效，请重新选择来源');
        return;
      }
      if (files.isNotEmpty) {
        documents!.addAll(files);
        onDocumentsChanged?.call();
      }
    },
  );
}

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
