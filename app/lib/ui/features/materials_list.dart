import 'dart:async';

import 'package:image_picker/image_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../shared/voice_input.dart';
import '../../app_scope.dart';
import '../../application/material_service.dart' show MaterialService;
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
import '../shared/workspace_widgets.dart' show InlineNotice;
import 'capture_entry.dart';
import 'image_material_dialog.dart';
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
Future<void> addMaterialPage(
  BuildContext context,
  Material material, {
  int? initialPageNo,
}) async {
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
  final pageNumbers = {for (final page in pages) page.pageNo};
  final next = pages.isEmpty ? 1 : pages.last.pageNo + 1;
  final suggested =
      initialPageNo != null && !pageNumbers.contains(initialPageNo)
      ? initialPageNo
      : next;
  await showZhixinDialog<ImportedMaterial>(
    context: context,
    builder: (_) => ImportMaterialDialog._addPage(
      material: material,
      pageNumbers: pageNumbers,
      initialPageNo: suggested,
    ),
  );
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

/// 粘贴原文成功后，列表按实际保存的材料类型调整筛选并打开详情。
typedef ImportedMaterial = ({String id, MaterialSourceKind kind});

/// 新建材料与补页共用同一份页码校验，写入成功之后才关闭表单。
class ImportMaterialDialog extends StatefulWidget {
  const ImportMaterialDialog({
    super.key,
    required this.goals,
    this.initialGoalId,
    this.voiceText,
  }) : material = null,
       pageNumbers = const {},
       initialPageNo = 1;

  const ImportMaterialDialog._addPage({
    required this.material,
    required this.pageNumbers,
    required this.initialPageNo,
  }) : voiceText = null,
       goals = const [],
       initialGoalId = null;

  final List<({String id, String title, bool active})> goals;
  final String? initialGoalId;
  final Material? material;
  final String? voiceText;
  final Set<int> pageNumbers;
  final int initialPageNo;

  @override
  State<ImportMaterialDialog> createState() => _ImportMaterialDialogState();
}

class _ImportMaterialDialogState extends State<ImportMaterialDialog> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  final _pageNo = TextEditingController();
  final _label = TextEditingController();
  final _draft = MaterialPhotoDraft();
  TextEditingController get _content => _draft.input;
  bool _picking = false;
  late final _epoch = AppScope.of(context).library.material.dataEpoch;

  Future<void> _pick(ImageSource source) async {
    if (_saving || _picking) return;
    setState(() => _picking = true);
    try {
      final image = await pickMaterialPhoto(context, source);
      if (image == null) return;
      if (!mounted ||
          AppScope.of(context).library.material.dataEpoch != _epoch) {
        await deleteTemporaryCapture(image.path);
        return;
      }
      setState(() {
        _draft.attach(image);
        _contentError = null;
      });
      await _draft.read(context);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _retryImage(String path) async {
    if (_saving ||
        _picking ||
        path != _draft.photo?.path ||
        AppScope.of(context).library.material.dataEpoch != _epoch) {
      return;
    }
    setState(() => _picking = true);
    try {
      await _draft.read(context);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  late final _pageNumbers = {...widget.pageNumbers};
  MaterialSourceKind _kind = MaterialSourceKind.text;
  GoalChoice _goal = GoalChoice.unassigned;
  bool _showOptions = false;
  String? _pageNoError;
  String? _contentError;
  String? _failure;
  bool _saving = false;
  bool _recording = false;
  bool get _voice => widget.voiceText != null;

  // 追加讨论消息时写入笔记第 1 页。切回普通材料时保留原来输入的页码。
  bool get _noteFirstPage =>
      (widget.material?.sourceKind ?? _kind) == MaterialSourceKind.manual &&
      !_pageNumbers.contains(1);

  @override
  void initState() {
    super.initState();
    _pageNo.text = '${widget.initialPageNo}';
    if (widget.voiceText case final text?) {
      _kind = MaterialSourceKind.manual;
      _content.text = text;
      final first = text.split(RegExp(r'[。！？!?\n]')).first.trim();
      _title.text = MaterialService.trimOriginTitle(
        first.isEmpty ? text : first,
      );
    }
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
    _draft.dispose();
    super.dispose();
  }

  String _taken(int pageNo) => '第 $pageNo 页已有原文。请换个页码，或在原页选择“更正这一页”。';

  Future<void> _appendVoice() async {
    if (_saving || _recording) return;
    _recording = true;
    try {
      final next = await recordVoiceParagraph(context);
      if (!mounted ||
          next == null ||
          next.isEmpty ||
          AppScope.of(context).library.material.dataEpoch != _epoch) {
        return;
      }
      final before = _content.text.trimRight();
      final combined = before.isEmpty ? next : '$before\n\n$next';
      _content.value = TextEditingValue(
        text: combined,
        selection: TextSelection.collapsed(offset: combined.length),
      );
    } finally {
      _recording = false;
    }
  }

  Future<void> _discard() async {
    if (_saving || _recording) return;
    final discard = await confirmZhixin(
      context: context,
      title: '放弃这次语音记录？',
      content: const Text('文字尚未保存，关闭后无法恢复。'),
      confirmLabel: '放弃记录',
      destructive: true,
    );
    if (discard && mounted) Navigator.of(context).pop();
  }

  Future<void> _save() async {
    if (_saving) return;
    final material = widget.material;
    final content = _content.text.trim();
    final pageNo = _noteFirstPage
        ? 1
        : int.tryParse(_pageNo.text.trim(), radix: 10);
    setState(() {
      _failure = null;
      _contentError = content.isNotEmpty || _draft.photo != null
          ? null
          : _voice
          ? '请录音或输入正文。'
          : material == null
          ? '请粘贴页面原文。'
          : '请填写正文或添加图片。';
      _pageNoError = switch (pageNo) {
        null => '请输入从 1 开始的整数页码。',
        < 1 => '页码从 1 开始。',
        final number when _pageNumbers.contains(number) => _taken(number),
        _ => null,
      };
      _saving = _pageNoError == null && _contentError == null;
    });
    if (!_saving || pageNo == null) return;
    final service = AppScope.of(context).library.material;
    final label = nullableText(_label.text);
    try {
      if (material != null) {
        await service.addPage(
          materialId: material.id,
          imagePath: _draft.photo?.path,
          expectedEpoch: _epoch,
          pageNo: pageNo,
          content: content,
          label: label,
        );
        if (mounted) Navigator.of(context).pop();
        return;
      }
      final id = await service.importMaterial(
        title:
            nullableText(_title.text) ??
            truncateCodePoints(
              content,
              32,
              ellipsis: '',
            ).split('\n').first.trim(),
        expectedEpoch: _epoch,
        kind: _kind,
        sourceRef: nullableText(_source.text),
        goalId: _goal.goalId,
        pages: [
          (
            pageNo: pageNo,
            content: content,
            label: label,
            imageHash: null,
            semanticBlocks: null,
          ),
        ],
      );
      if (mounted) Navigator.of(context).pop((id: id, kind: _kind));
    } on PageNumberTaken catch (error) {
      // 对话框打开后，另一台设备也可能补上同一页。
      if (!mounted) return;
      setState(() {
        _saving = false;
        _pageNumbers.add(error.pageNo);
        _pageNoError = _taken(error.pageNo);
      });
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: material == null ? '导入材料' : '保存这一页',
        kind: material == null ? 'materials_import' : 'material_page_save',
        kept: '已保留输入内容',
        next: retryInline,
      );
      setState(() {
        _saving = false;
        _failure = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final material = widget.material;
    final changed = AppScope.of(context).library.material.dataEpoch != _epoch;
    final contentField = forui.FTextField(
      suffixBuilder: _voice
          ? null
          : voiceSuffix(_content, enabled: !_saving && !_picking && !changed),
      enabled: !_saving,
      control: .managed(
        controller: _content,
        onChange: (_) {
          if (_contentError != null) setState(() => _contentError = null);
        },
      ),
      minLines: 4,
      maxLines: 10,
      label: ZhixinFieldLabel(_voice ? '正文' : '页面原文', error: _contentError),
      hint: _draft.photo == null ? null : '可补充或更正文字，也可只存图片',
      error: fieldErrorMarker(_contentError),
    );
    return PopScope<ImportedMaterial>(
      canPop: !_saving && !_voice,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _voice) _discard();
      },
      child: ZhixinDialogLayout(
        title: Text(
          _voice
              ? '语音记录'
              : material == null
              ? '粘贴原文'
              : '给《${material.title}》加一页',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (changed) const InlineNotice(message: '数据已切换，请重新导入。'),
            if (material != null) ...[
              if (_draft.photo case final image?)
                CapturePhotoStrip(
                  photos: [image],
                  size: 90,
                  preview: true,
                  onRemove: (_) {
                    if (!_saving) setState(_draft.remove);
                  },
                )
              else
                CaptureButtons(
                  keyPrefix: 'add-page',
                  onPick: _picking || _saving || changed ? null : _pick,
                ),
              if (_draft.inputOcr.reading)
                ReadingImage(onSkip: _draft.inputOcr.stop),
              ?_draft.inputOcr.retryButton(
                _picking || _saving || changed ? null : _retryImage,
              ),
              SizedBox(height: theme.space.gap),
            ],
            if (material == null) ...[
              contentField,
              if (_voice)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    mainAxisSize: MainAxisSize.min,
                    onPress: _saving || changed ? null : _appendVoice,
                    child: const Text('再录一段'),
                  ),
                ),
              SizedBox(height: theme.space.gap),
              forui.FTextField(
                enabled: !_saving,
                control: .managed(controller: _title),
                label: Text(_voice ? '标题' : '材料名称'),
                hint: '选填，默认使用原文首行',
              ),
              if (widget.goals.isNotEmpty) ...[
                SizedBox(height: theme.space.gap),
                ZhixinSelect<GoalChoice>(
                  value: _goal,
                  label: goalSelectLabel,
                  options: goalChoiceOptionsFrom(widget.goals),
                  onChange: _saving
                      ? null
                      : (value) => setState(
                          () => _goal = value ?? GoalChoice.unassigned,
                        ),
                ),
              ],
              SizedBox(height: theme.space.gap),
              if (_voice)
                ZhixinSelect<MaterialSourceKind>(
                  value: _kind,
                  label: '保存为',
                  options: const {
                    MaterialSourceKind.manual: '笔记',
                    MaterialSourceKind.text: '材料',
                  },
                  onChange: _saving
                      ? null
                      : (value) => setState(
                          () => _kind = value ?? MaterialSourceKind.manual,
                        ),
                )
              else if (!_showOptions)
                forui.FButton(
                  key: const ValueKey('paste-options'),
                  variant: forui.FButtonVariant.ghost,
                  onPress: _saving
                      ? null
                      : () => setState(() => _showOptions = true),
                  child: const Text('设置格式、出处和页码'),
                ),
            ],
            if (material == null && _showOptions) ...[
              ZhixinSelect<MaterialSourceKind>(
                value: _kind,
                label: '类型',
                options: const {
                  MaterialSourceKind.text: '纯文本',
                  MaterialSourceKind.markdown: 'Markdown',
                  MaterialSourceKind.manual: '笔记',
                },
                onChange: _saving
                    ? null
                    : (value) => setState(() {
                        _kind = value ?? MaterialSourceKind.text;
                        _pageNoError = null;
                      }),
              ),
              SizedBox(height: theme.space.gap),
              forui.FTextField(
                enabled: !_saving,
                control: .managed(controller: _source),
                label: const Text('出处（可选）'),
                hint: '教材第 8 章，或文件与页码说明',
              ),
              SizedBox(height: theme.space.gap),
            ],
            if (material != null || _showOptions)
              Row(
                children: [
                  if (_noteFirstPage)
                    const Text('第 1 页')
                  else
                    SizedBox(
                      width: 104,
                      child: forui.FTextField(
                        enabled: !_saving,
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
                        error: fieldErrorMarker(_pageNoError),
                      ),
                    ),
                  SizedBox(width: theme.space.sm),
                  Expanded(
                    child: forui.FTextField(
                      enabled: !_saving,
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
            if (material != null) ...[
              SizedBox(height: theme.space.gap),
              contentField,
            ],
            if (_failure != null) InlineNotice(message: _failure),
          ],
        ),
        actions: [
          if (_voice)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: _saving ? null : _discard,
              child: const Text('取消'),
            )
          else
            cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving || _picking || changed ? null : _save,
            child: Text(
              _saving
                  ? '保存中…'
                  : _failure == null
                  ? '保存'
                  : '重试保存',
            ),
          ),
        ],
      ),
    );
  }
}
