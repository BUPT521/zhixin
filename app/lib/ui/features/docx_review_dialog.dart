import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/user_format_exception.dart';
import '../../app_scope.dart';
import '../../application/docx_import.dart';
import '../../domain/models/material.dart';
import '../shared/copy.dart' show materialFileImportNotice;
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_toast.dart';

/// 导入材料前读取可选标签列表；失败时就地提示并返回空，避免材料页与分享导入各写一遍。
Future<List<({String id, String title, bool active})>?> loadMaterialGoalChoices(
  BuildContext context, {
  String? kept,
  bool pinnedOnly = false,
}) async {
  try {
    final plan = AppScope.of(context).study.plan;
    final goals = pinnedOnly ? await plan.goals() : await plan.allTags();
    return [
      for (final goal in goals)
        (id: goal.id, title: goal.title, active: goal.active),
    ];
  } catch (error, stack) {
    if (!context.mounted) return null;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取标签列表',
      kind: 'materials_goals',
      kept: kept,
      next: retryNext,
    );
    showToast(context, message);
    return null;
  }
}

/// 统一格式化 Word 导入解析与写入失败说明；[UserFormatException] 直接展示解析原因。
String describeDocxImportFailure(
  BuildContext context,
  Object error,
  StackTrace stack, {
  String? kept,
  String next = '可以重新选择文件后再试',
}) {
  if (error is UserFormatException) return error.message;
  return describeFailure(
    context,
    error,
    stack,
    action: '导入 Word 材料',
    kind: 'docx_import',
    kept: kept,
    next: next,
  );
}

/// 导入 .docx 前的确认：名称、归属标签与片段预览。
///
/// 整框与 [ZhixinDialogLayout] 共用标题、正文与按钮排法，名称与归属用 Forui
/// 控件，归属选择与材料、事项用的是同一个 [goalChoiceOptionsFrom]。
Future<({String title, String? goalId})?> showDocxReview(
  BuildContext context, {
  required DocxImport document,
  required List<({String id, String title, bool active})> goals,
}) => showZhixinDialog<({String title, String? goalId})>(
  context: context,
  builder: (context) => _DocxReviewDialog(document: document, goals: goals),
);

class _DocxReviewDialog extends StatefulWidget {
  const _DocxReviewDialog({required this.document, required this.goals});

  final DocxImport document;
  final List<({String id, String title, bool active})> goals;

  @override
  State<_DocxReviewDialog> createState() => _DocxReviewDialogState();
}

class _DocxReviewDialogState extends State<_DocxReviewDialog> {
  late final _title = TextEditingController(
    text: p.basenameWithoutExtension(widget.document.fileName),
  );
  GoalChoice _goal = GoalChoice.unassigned;
  String? _titleError;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段标题旁，
  /// 对话框不关闭。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '先写一个材料名称再保存。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop((title: title, goalId: _goal.goalId));
  }

  @override
  Widget build(BuildContext context) {
    final sections = widget.document.sections;
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('预览 Word 材料'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.document.fileName),
          SizedBox(height: theme.space.sm),
          Text(
            materialFileImportNotice,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) => setState(() => _titleError = null),
            ),
            label: ZhixinFieldLabel('材料名称', error: _titleError),
            error: fieldErrorMarker(_titleError),
          ),
          if (widget.goals.isNotEmpty) ...[
            SizedBox(height: theme.space.gap),
            ZhixinSelect<GoalChoice>(
              value: _goal,
              label: goalSelectLabel,
              options: goalChoiceOptionsFrom(widget.goals),
              onChange: (value) =>
                  setState(() => _goal = value ?? GoalChoice.unassigned),
            ),
          ],
          SizedBox(height: theme.space.gap),
          Text('${sections.length} 个正文片段', style: theme.text.labelLarge),
          SizedBox(
            height: 180,
            child: ListView.builder(
              primary: false,
              itemCount: sections.length,
              itemBuilder: (context, index) {
                final section = sections[index];
                // 片段预览默认展开，导入前能直接看到每一段的正文；页内折叠区
                // 与学习页、嵌入设置页共用 forui.FAccordion。
                return forui.FAccordion(
                  style: const .delta(
                    titlePadding: .value(EdgeInsets.symmetric(vertical: 4)),
                    childPadding: .value(EdgeInsets.only(bottom: 4)),
                    dividerStyle: .delta(color: Colors.transparent),
                  ),
                  children: [
                    forui.FAccordionItem(
                      initiallyExpanded: true,
                      title: Text(
                        '${materialPosition(section.pageNo)}'
                        '${section.label == null ? '' : ' · ${section.label}'}',
                      ),
                      child: SelectableText(
                        section.content,
                        key: const PageStorageKey('word-preview-text'),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存材料', onPress: _save),
      ],
    );
  }
}
