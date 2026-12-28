import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/source_excerpt.dart';
import '../design/theme.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';
import '../shared/workspace_widgets.dart' show GroupCard;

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
    this.compactCount,
  });
  final String text;
  final VoidCallback? onReview;

  /// 单行输入条太窄时，先省掉装饰图标，保留来源和数量。
  final int? compactCount;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final count = compactCount;
    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(FLucideIcons.listChecks, size: 16, color: theme.colors.primary),
        SizedBox(width: theme.space.xs),
        Flexible(
          child: Text(
            text,
            style: theme.text.bodySmall,
            maxLines: count == null ? null : 1,
            overflow: count == null ? null : TextOverflow.ellipsis,
          ),
        ),
        if (onReview != null)
          Icon(
            FLucideIcons.chevronRight,
            size: 15,
            color: theme.colors.primary,
          ),
      ],
    );
    return Semantics(
      label: '查看已选来源',
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onReview,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: count == null ? 40 : 44),
            child: count == null
                ? content
                : LayoutBuilder(
                    builder: (context, box) {
                      final unit = MediaQuery.textScalerOf(context)
                          .scale(theme.text.bodySmall.fontSize!);
                      if (box.maxWidth >= 36 + unit * text.length) {
                        return content;
                      }
                      return Align(
                        widthFactor: 1,
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            '来源 $count',
                            style: theme.text.bodySmall.copyWith(
                              color: theme.colors.primary,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

/// 首页与材料页接回附件、标签或指定材料后，都能继续编辑或单独移除选择。
class DraftSelectionLabel extends StatelessWidget {
  const DraftSelectionLabel({
    super.key,
    required this.text,
    required this.onOpen,
    required this.onClear,
    required this.clearTooltip,
    this.openKey,
    this.clearKey,
  });

  final String text;
  final VoidCallback? onOpen;
  final VoidCallback? onClear;
  final String clearTooltip;
  final Key? openKey;
  final Key? clearKey;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      children: [
        Expanded(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: openKey,
              onTap: onOpen,
              borderRadius: BorderRadius.circular(22),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: 4),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.primary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        ZhixinIconButton(
          key: clearKey,
          tooltip: clearTooltip,
          onPressed: onClear,
          icon: FLucideIcons.x,
        ),
      ],
    );
  }
}

/// 在新讨论里直接核对摘录和文件。选择不变时，键盘伸缩、修改文字和
/// 图片预览都沿用同一条订阅。换选后先撤下旧原文，再等新记录读完。
class DraftSourcesPreview extends StatefulWidget {
  const DraftSourcesPreview({
    super.key,
    required this.selected,
    required this.documents,
    required this.removeDocument,
  });

  final SelectedSources selected;
  final Set<String> documents;
  final ValueChanged<String> removeDocument;

  @override
  State<DraftSourcesPreview> createState() => _DraftSourcesPreviewState();
}

class _DraftSourcesPreviewState extends State<DraftSourcesPreview> {
  Stream<List<SourcePreview>>? _watch;

  @override
  void didUpdateWidget(DraftSourcesPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!mapEquals(oldWidget.selected, widget.selected) ||
        !setEquals(oldWidget.documents, widget.documents)) {
      _watch = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final scope = AppScope.of(context);
    final theme = context.zhixin;
    final watch = _watch ??= scope.chat.context.watchSelectedSources(
      widget.selected,
      widget.documents,
    );
    return StreamBuilder<List<SourcePreview>>(
      key: ObjectKey(watch),
      stream: watch,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('暂时无法读取来源，请点输入框上方的来源重新查看。'));
        }
        final rows = snapshot.data;
        if (rows == null || rows.isEmpty) return const SizedBox.shrink();
        return LayoutBuilder(
          builder: (context, size) {
            final compact =
                size.maxHeight < MediaQuery.textScalerOf(context).scale(160);
            return ListView(
              primary: false,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: EdgeInsets.symmetric(
                horizontal: theme.space.page,
                vertical: compact ? theme.space.xs : theme.space.page,
              ),
              children: [
                if (!compact) ...[
                  Text('本次提问的来源', style: theme.text.rowTitle),
                  SizedBox(height: theme.space.sm),
                ],
                GroupCard(
                  dividerIndent: theme.space.md,
                  children: [
                    for (final row in rows)
                      Padding(
                        padding: EdgeInsets.all(theme.space.md),
                        child: _SourceRow(
                          row: row,
                          // 只剩一项时，输入区的“不带入”已经可以移除并撤销。
                          onRemove: rows.length == 1
                              ? null
                              : () {
                                  if (row.document) {
                                    widget.removeDocument(row.id);
                                  } else {
                                    scope.broughtSources.remove(row.id);
                                  }
                                },
                        ),
                      ),
                  ],
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _SourceRow extends StatelessWidget {
  const _SourceRow({required this.row, required this.onRemove});

  final SourcePreview row;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final quote = !row.document && row.excerpt != null;
    final detail = quote ? row.label : row.excerpt;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                quote ? row.excerpt! : row.label,
                style: theme.text.rowTitle,
              ),
              if (detail != null) ...[
                SizedBox(height: theme.space.xs),
                Text(
                  detail,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (onRemove != null)
          forui.FButton(
            key: ValueKey('selected-remove-${row.id}'),
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: onRemove,
            child: const Text('移除'),
          ),
      ],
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
                  child: _SourceRow(
                    row: row,
                    onRemove: () => Navigator.of(context).pop(row),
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
