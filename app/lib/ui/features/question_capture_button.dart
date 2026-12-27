import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../shared/voice_input.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';

import 'package:image_picker/image_picker.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart';
import 'material_picker.dart';
import 'question_picker.dart';
import 'capture_entry.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart' show InlineNotice;
import '../design/zhixin_dialog.dart';
import '../design/zhixin_toast.dart';

/// 拍照、选图或输入题干。保存成功后打开学习页。
///
/// 记录页和事项详情共用这个入口，题目表单与写入只有这一份流程。
Future<void> captureQuestion(
  BuildContext context, {
  required Future<void> Function(String questionId) onOpenLearning,
  String? planItemId,
}) async {
  final scope = AppScope.of(context);
  final saved = await showZhixinDialog<_SavedQuestion>(
    context: context,
    builder: (_) => const _CaptureSheet(),
  );
  if (saved == null) return;
  final (:id, :sourceUnavailable) = saved;
  // 题目写入已经提交，待办关联失败不能再清理图片或要求用户重复录入。
  if (sourceUnavailable && context.mounted) {
    showToast(context, '题目已保存，所选材料页已失效，可重选出处');
  }
  if (planItemId != null) {
    try {
      await scope.study.plan.linkTarget(planItemId, questionId: id);
    } catch (error, stack) {
      if (!context.mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '关联待办',
          kind: 'question_capture_link',
          kept: '题目已保存',
          next: '可以从学习库打开这道题',
        ),
      );
      return;
    }
  }
  if (!context.mounted) return;
  await onOpenLearning(id);
}

typedef _SavedQuestion = ({String id, bool sourceUnavailable});

class _CaptureSheet extends StatefulWidget {
  const _CaptureSheet();

  @override
  State<_CaptureSheet> createState() => _CaptureSheetState();
}

class _CaptureSheetState extends State<_CaptureSheet> {
  final _title = TextEditingController();
  final _stem = TextEditingController();
  MaterialSelection? _source;
  final _solution = TextEditingController();
  final List<XFile> _photos = [];
  bool _submitted = false;
  bool _details = false;
  final _ocr = RecognizedText();
  late final _version = AppScope.of(context).dataVersion.value;

  /// 取图与框选是一段异步流程，期间再点一次会同时开两个相机。
  bool _picking = false;

  /// 既没有文字也没有图片就点保存：问题写在题目内容的字段标题旁。
  String? _stemError;
  String? _saveError;

  @override
  void initState() {
    super.initState();
    // 语音输入直接写 controller，不经过 onChanged；统一在这里刷新“有没有文字”。
    _stem.addListener(_onStemChanged);
  }

  void _onStemChanged() {
    if (mounted) setState(() => _stemError = null);
  }

  @override
  void dispose() {
    _ocr.clear();
    unawaited(deleteTemporaryCaptures(_photos));
    _stem.removeListener(_onStemChanged);
    _title.dispose();
    _stem.dispose();
    _solution.dispose();
    super.dispose();
  }

  Future<void> _pickSource() async {
    if (_picking || _submitted) return;
    setState(() => _picking = true);
    try {
      final selection = await showMaterialPicker(
        context,
        initialMaterialId: _source?.materialId,
        initialPageNo: _source?.pageNo,
      );
      if (mounted && selection != null) _source = selection;
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _pick(ImageSource source) async {
    if (_picking || _submitted) return;
    setState(() => _picking = true);
    try {
      final picked = await pickCaptureWithinLimit(
        context,
        source,
        current: _photos.length,
      );
      if (picked != null &&
          (!mounted ||
              _submitted ||
              _version != AppScope.of(context).dataVersion.value)) {
        await deleteTemporaryCapture(picked.path);
      } else if (picked != null) {
        setState(() {
          _photos.add(picked);
          _stemError = null;
        });
        await _ocr.fill(context, _stem, picked.path, picked.path);
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _retryImage(String path) async {
    if (_picking ||
        _submitted ||
        !_photos.any((photo) => photo.path == path) ||
        _version != AppScope.of(context).dataVersion.value) {
      return;
    }
    setState(() => _picking = true);
    try {
      await _ocr.fill(context, _stem, path, path);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  bool get _hasText => _stem.text.trim().isNotEmpty;

  /// 保存按钮保持可点，点按之后统一校验；问题写在字段标题旁，对话框不关闭。
  Future<void> _save() async {
    if (_submitted || _picking) return;
    if (!_hasText && _photos.isEmpty) {
      setState(() => _stemError = '填写题目文字或添加图片后保存。');
      return;
    }
    final scope = AppScope.of(context);
    if (_version != scope.dataVersion.value) {
      showToast(context, '学习空间已变化，请重新录题');
      return;
    }
    setState(() {
      _submitted = true;
      _saveError = null;
    });
    final stem = _stem.text.trim();
    var sourceUnavailable = false;
    try {
      final id = await scope.chat.learning.capture(
        title: _title.text.trim(),
        stem: stem,
        materialId: _source?.materialId,
        pageNo: _source?.pageNo,
        expectedPageId: _source?.pageId,
        onSourceUnavailable: () => sourceUnavailable = true,
        referenceSolution: _solution.text.trim(),
        imagePaths: [for (final photo in _photos) photo.path],
        chooseDuplicate: (matches) =>
            chooseDuplicateQuestion(context, matches, stem),
      );
      if (mounted) {
        Navigator.of(context)
            .pop((id: id, sourceUnavailable: sourceUnavailable));
      }
    } on CaptureCancelled {
      // 查重页返回后继续编辑。只有退出录题框时才清理本次所选图片。
      if (mounted) setState(() => _submitted = false);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '保存这道题',
        kind: 'question_capture',
        kept: '已保留录入内容',
      );
      setState(() {
        _submitted = false;
        _saveError = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final changed = _version != AppScope.of(context).dataVersion.value;
    final busy = _picking || _submitted;
    return PopScope<_SavedQuestion>(
      canPop: !_submitted,
      child: ZhixinDialogLayout(
        title: const Text('贴一道题'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            CaptureButtons(onPick: busy || changed ? null : _pick),
            if (_photos.isNotEmpty) ...[
              SizedBox(height: theme.space.sm),
              CapturePhotoStrip(
                photos: _photos,
                size: 84,
                preview: true,
                onRemove: (index) {
                  if (_submitted) return;
                  final removed = _photos[index];
                  _ocr.remove(_stem, removed.path);
                  setState(() => _photos.removeAt(index));
                  unawaited(deleteTemporaryCapture(removed.path));
                },
              ),
              Text(
                '已添加 ${_photos.length}/$kCaptureLimit 张图片',
                style: theme.text.bodySmall,
              ),
              if (_ocr.reading) ReadingImage(onSkip: _ocr.stop),
              ?_ocr.retryButton(busy || changed ? null : _retryImage),
            ],
            SizedBox(height: theme.space.sm),
            forui.FTextField(
              suffixBuilder: voiceSuffix(
                _stem,
                enabled: !_submitted && !_picking,
              ),
              control: .managed(controller: _stem),
              enabled: !_submitted,
              minLines: _hasText ? 2 : 1,
              maxLines: 8,
              label: ZhixinFieldLabel('题目内容（文字或图片）', error: _stemError),
              hint: _photos.isEmpty ? '输入或粘贴题干' : '补充题干（可选）',
              error: fieldErrorMarker(_stemError),
            ),
            if (_hasText || _photos.isNotEmpty || _details)
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                prefix: Icon(
                  _details ? FLucideIcons.chevronUp : FLucideIcons.chevronDown,
                ),
                onPress: _submitted
                    ? null
                    : () => setState(() => _details = !_details),
                child: const Text('标题、出处和参考解法'),
              ),
            ExpandReveal(
              visible: _details,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(height: theme.space.gap),
                  const ZhixinFieldLabel('出处（可选）'),
                  SizedBox(height: theme.space.sm),
                  if (_source != null) Text(_source!.label),
                  Wrap(
                    spacing: theme.space.sm,
                    children: [
                      forui.FButton(
                        variant: forui.FButtonVariant.secondary,
                        onPress: busy ? null : _pickSource,
                        child: Text(_source == null ? '选择材料页' : '更换材料页'),
                      ),
                      if (_source != null)
                        forui.FButton(
                          variant: forui.FButtonVariant.ghost,
                          onPress: busy
                              ? null
                              : () => setState(() => _source = null),
                          child: const Text('移除出处'),
                        ),
                    ],
                  ),
                  SizedBox(height: theme.space.gap),
                  forui.FTextField(
                    enabled: !_submitted,
                    control: .managed(controller: _title),
                    label: const Text('题目标题（可选）'),
                  ),
                  const SizedBox(height: 12),
                  forui.FTextField(
                    enabled: !_submitted,
                    suffixBuilder: voiceSuffix(_solution, enabled: !_submitted),
                    control: .managed(controller: _solution),
                    label: const Text('参考解法（可选）'),
                  ),
                ],
              ),
            ),
            if (_saveError != null) InlineNotice(message: _saveError!),
          ],
        ),
        actions: [
          cancelZhixinButton(context, enabled: !_submitted),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: busy || changed ? null : _save,
            child: Text(
              _submitted
                  ? '保存中…'
                  : _saveError == null
                  ? '保存'
                  : '重试保存',
            ),
          ),
        ],
      ),
    );
  }
}
