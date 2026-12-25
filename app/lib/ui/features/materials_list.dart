import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../../app_scope.dart';
import '../../domain/models/material.dart';
import '../../domain/rules/text.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import '../shared/undo_feedback.dart';
import 'tag_picker.dart';

/// 删除材料：材料与页码一起进入回收站，提示条提供撤销。
Future<bool> deleteLibraryMaterial(
  BuildContext context,
  Material material,
) async {
  final confirmed = await confirmZhixin(
    context: context,
    title: '删除「${material.title}」',
    content: const Text('将移入回收站保留 14 天，可在“我的 → 回收站”还原。'),
    confirmLabel: '删除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return false;
  try {
    final result = await AppScope.of(context).library.material
        .delete(material.id);
    if (!context.mounted) return false;
    final receiptId = result.receiptId;
    if (receiptId != null) {
      showUndoToast(context, '已把材料移入回收站', receiptId);
    } else {
      showToast(context, result.skippedReason ?? '这份材料已经删除');
    }
    return true;
  } catch (error, stack) {
    if (!context.mounted) return false;
    showFailureToast(
      context,
      error,
      stack,
      action: '删除这份材料',
      kind: 'material_delete',
    );
    return false;
  }
}

/// 给一份材料补一页：先读已有页码，再打开加页对话框，保存之后由订阅重读。
///
/// 材料列表行尾的按钮与材料详情的空态都用这一个入口，两处不再各写一遍加页
/// 流程；页码已存在时不覆盖，提示到详情用「更正这一页」。
Future<void> addMaterialPage(BuildContext context, Material material) async {
  final scope = AppScope.of(context);
  final List<MaterialPage> pages;
  try {
    pages = await scope.library.material.pages(material.id);
  } catch (error, stack) {
    if (!context.mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取这份材料的页码',
      kind: 'material_pages_read',
      next: retryNext,
    );
    showToast(context, message);
    return;
  }
  if (!context.mounted) return;
  final draft = await showZhixinDialog<_PageDraft>(
    context: context,
    builder: (_) => _PageDialog(
      material: material,
      pageNumbers: {for (final page in pages) page.pageNo},
    ),
  );
  if (draft == null || !context.mounted) return;
  try {
    await scope.library.material.addPage(
      materialId: material.id,
      pageNo: draft.pageNo,
      content: draft.content,
      label: draft.label,
    );
  } on PageNumberTaken catch (error) {
    if (!context.mounted) return;
    final message = '$error。要改这一页，请打开材料详情点「更正这一页」。';
    showToast(context, message);
  } catch (error, stack) {
    if (!context.mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '保存这一页',
      kind: 'material_page_save',
      next: retryNext,
    );
    showToast(context, message);
  }
}

/// 改一份材料的标签：多选、写入并留回执；列表行与详情页共用这一条。
///
/// 两处原先各写一遍同样的读取、选择与写入，诊断分类和保留说明已经分叉；现在只
/// 留一处，失败时两处给同一句说明，标签保持修改前的选择。
Future<void> changeMaterialGoal(
  BuildContext context,
  Material material, {
  VoidCallback? onChanged,
}) async {
  final scope = AppScope.of(context);
  final picked = await showTagPickerFor(
    context,
    selected: material.tags,
    title: '这份材料的标签',
  );
  if (picked == null || !context.mounted) return;
  final before = {for (final tag in material.tags) tag.id};
  final after = {for (final tag in picked) tag.id};
  if (before.length == after.length && before.containsAll(after)) return;
  try {
    final result = await scope.library.material.setTags(material.id, picked);
    if (!context.mounted) return;
    if (!result.changed) {
      showToast(context, result.skippedReason ?? '标签没有变化');
      return;
    }
    final receiptId = result.receiptId;
    if (receiptId == null) {
      showToast(context, '已更新材料标签');
    } else {
      showUndoToast(context, '已更新材料标签', receiptId, onUndone: onChanged);
    }
    onChanged?.call();
  } catch (error, stack) {
    if (!context.mounted) return;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '调整这份材料的标签',
        kind: 'material_set_tags',
        next: retryNext,
      ),
    );
  }
}

/// 粘贴原文时填的一份材料草稿。
class MaterialDraft {
  const MaterialDraft({
    required this.title,
    required this.kind,
    required this.pageNo,
    required this.content,
    this.sourceRef,
    this.label,
    this.goalId,
  });

  final String title;
  final MaterialSourceKind kind;
  final int pageNo;
  final String content;
  final String? sourceRef;
  final String? label;
  final String? goalId;
}

class _PageDraft {
  const _PageDraft({required this.pageNo, required this.content, this.label});

  final int pageNo;
  final String content;
  final String? label;
}

/// 导入一份材料：标题、类型、出处、标签与第一页；归属默认选中 [initialGoalId]。
class ImportMaterialDialog extends StatefulWidget {
  const ImportMaterialDialog({
    super.key,
    required this.goals,
    this.initialGoalId,
  });

  final List<({String id, String title, bool active})> goals;
  final String? initialGoalId;

  @override
  State<ImportMaterialDialog> createState() => _ImportMaterialDialogState();
}

class _ImportMaterialDialogState extends State<ImportMaterialDialog> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  final _pageNo = TextEditingController(text: '1');
  final _label = TextEditingController();
  final _content = TextEditingController();
  MaterialSourceKind _kind = MaterialSourceKind.text;
  GoalChoice _goal = GoalChoice.unassigned;
  String? _titleError;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialGoalId;
    if (initial != null &&
        widget.goals.any((goal) => goal.id == initial && goal.active)) {
      _goal = GoalChoice(initial);
    }
  }

  @override
  void dispose() {
    _title.dispose();
    _source.dispose();
    _pageNo.dispose();
    _label.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    final content = _content.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '请填写材料名称。' : null;
      _contentError = content.isEmpty ? '请粘贴页面原文。' : null;
    });
    if (_titleError != null || _contentError != null) return;
    final pageNo = int.tryParse(_pageNo.text.trim()) ?? 1;
    Navigator.of(context).pop([
      MaterialDraft(
        title: title,
        kind: _kind,
        pageNo: pageNo <= 0 ? 1 : pageNo,
        content: content,
        sourceRef: nullableText(_source.text),
        label: nullableText(_label.text),
        goalId: _goal.goalId,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('导入材料'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            label: ZhixinFieldLabel('材料名称', error: _titleError),
            hint: '概率论第 12 讲课件',
            error: fieldErrorMarker(_titleError),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<MaterialSourceKind>(
            value: _kind,
            label: '类型',
            options: const {
              MaterialSourceKind.text: '纯文本',
              MaterialSourceKind.markdown: 'Markdown',
              MaterialSourceKind.manual: '笔记',
            },
            onChange: (value) =>
                setState(() => _kind = value ?? MaterialSourceKind.text),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _source),
            label: const Text('出处（可选）'),
            hint: '教材第 8 章，或文件与页码说明',
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<GoalChoice>(
            value: _goal,
            label: goalSelectLabel,
            options: goalChoiceOptionsFrom(widget.goals),
            onChange: (value) =>
                setState(() => _goal = value ?? GoalChoice.unassigned),
          ),
          SizedBox(height: theme.space.gap),
          Row(
            children: [
              SizedBox(
                width: 104,
                child: forui.FTextField(
                  control: .managed(controller: _pageNo),
                  keyboardType: TextInputType.number,
                  label: const Text('页码'),
                ),
              ),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: forui.FTextField(
                  control: .managed(controller: _label),
                  label: const Text('章节或标题（可选）'),
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _content,
              onChange: (_) {
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
              },
            ),
            minLines: 4,
            maxLines: 10,
            label: ZhixinFieldLabel('页面原文', error: _contentError),
            hint: '粘贴当前页原文',
            error: fieldErrorMarker(_contentError),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}

class _PageDialog extends StatefulWidget {
  const _PageDialog({required this.material, required this.pageNumbers});

  final Material material;

  /// 这份材料已有的页码；添加时遇到它们就停在这里，不改写原文。
  final Set<int> pageNumbers;

  @override
  State<_PageDialog> createState() => _PageDialogState();
}

class _PageDialogState extends State<_PageDialog> {
  final _pageNo = TextEditingController();
  final _label = TextEditingController();
  final _content = TextEditingController();
  String? _pageNoError;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    _pageNo.text = '${widget.material.pageCount + 1}';
  }

  @override
  void dispose() {
    _pageNo.dispose();
    _label.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    final content = _content.text.trim();
    final pageNo = int.tryParse(_pageNo.text.trim()) ?? 0;
    setState(() {
      _contentError = content.isEmpty ? '粘贴这一页的原文再保存。' : null;
      if (pageNo <= 0) {
        _pageNoError = '页码从 1 开始。';
      } else if (widget.pageNumbers.contains(pageNo)) {
        _pageNoError = '第 $pageNo 页已有原文。要改这一页，请取消后到材料详情点「更正这一页」。';
      } else {
        _pageNoError = null;
      }
    });
    if (_pageNoError != null || _contentError != null) return;
    Navigator.of(context).pop(
      _PageDraft(
        pageNo: pageNo,
        content: content,
        label: nullableText(_label.text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text('给《${widget.material.title}》加一页'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              SizedBox(
                width: 104,
                child: forui.FTextField(
                  control: .managed(
                    controller: _pageNo,
                    onChange: (_) {
                      if (_pageNoError != null) {
                        setState(() => _pageNoError = null);
                      }
                    },
                  ),
                  keyboardType: TextInputType.number,
                  label: const Text('页码'),
                  // 错误描边留在页码框上，说明放在整行下面，避免窄列里挤成竖排。
                  error: fieldErrorMarker(_pageNoError),
                ),
              ),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: forui.FTextField(
                  control: .managed(controller: _label),
                  label: const Text('章节或标题（可选）'),
                ),
              ),
            ],
          ),
          if (_pageNoError != null) ...[
            SizedBox(height: theme.space.xs),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FormMessage(error: _pageNoError),
            ),
          ],
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _content,
              onChange: (_) {
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
              },
            ),
            minLines: 4,
            maxLines: 10,
            label: ZhixinFieldLabel('页面原文', error: _contentError),
            error: fieldErrorMarker(_contentError),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}
