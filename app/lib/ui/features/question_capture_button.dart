import 'dart:async';
import 'dart:io';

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
import '../design/zhixin_dialog.dart';
import '../design/zhixin_toast.dart';

/// 录入一道题：填写题目文字与出处，保存之后打开学习页。
///
/// 记录页和事项详情共用这个入口，题目表单与写入只有这一份流程。
Future<void> captureQuestion(
  BuildContext context, {
  required Future<void> Function(String questionId) onOpenLearning,
  String? planItemId,
}) async {
  final scope = AppScope.of(context);
  final draft = await showZhixinDialog<_CaptureDraft>(
    context: context,
    builder: (_) => const _CaptureSheet(),
  );
  if (draft == null) return;
  if (!context.mounted) {
    await deleteTemporaryCaptures(draft.photos);
    return;
  }

  var paths = const <String>[];
  try {
    paths = await persistCaptureImages(draft.photos, scope.paths.imagesDir);
  } on FileSystemException {
    // 图片目录无法创建时与单张写入失败一样，仍可保存题干。
  }
  // 图片已经复制进应用目录，缓存里的那张不用再留。
  await deleteTemporaryCaptures(draft.photos);
  // 图片没存进去时，题目仍可以只靠题目文字保存；回执要等文字写入
  // 成功之后再给，不能先一步说已经保存。
  final imagesFailed = draft.photos.isNotEmpty && paths.isEmpty;
  if (imagesFailed && draft.stem.isEmpty) {
    if (!context.mounted) return;
    showToast(context, '图片和题目未保存，请重选图片或输入题干');
    return;
  }

  final String id;
  var sourceUnavailable = false;
  try {
    var reused = false;
    id = await scope.chat.learning.capture(
      title: draft.title,
      stem: draft.stem,
      materialId: draft.source?.materialId,
      pageNo: draft.source?.pageNo,
      expectedPageId: draft.source?.pageId,
      onSourceUnavailable: () => sourceUnavailable = true,
      referenceSolution: draft.solution,
      imagePaths: paths,
      chooseDuplicate: (matches) async {
        final choice = await chooseDuplicateQuestion(
          context,
          matches,
          draft.stem,
        );
        reused = choice != null && choice.isNotEmpty;
        return choice;
      },
    );
    if (reused) await discardCapturedImages(scope, paths);
  } on CaptureCancelled {
    await discardCapturedImages(scope, paths);
    return;
  } catch (error, stack) {
    await discardCapturedImages(scope, paths);
    if (!context.mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '保存这道题',
      kind: 'question_capture',
      next: retryNext,
    );
    showToast(context, message);
    return;
  }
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
  if (imagesFailed) {
    showToast(context, '题干已保存，图片保存失败');
  } else if (paths.length < draft.photos.length) {
    showToast(context, '题目已保存，${draft.photos.length - paths.length} 张图未保存');
  }
  await onOpenLearning(id);
}

class _CaptureDraft {
  const _CaptureDraft({
    required this.title,
    required this.stem,
    this.source,
    required this.solution,
    this.photos = const [],
  });

  final String title;
  final String stem;
  final MaterialSelection? source;
  final String solution;
  final List<XFile> photos;
}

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

  /// 取图与框选是一段异步流程，期间再点一次会同时开两个相机。
  bool _picking = false;

  /// 既没有文字也没有图片就点保存：问题写在题目内容的字段标题旁。
  String? _stemError;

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
    if (!_submitted) unawaited(deleteTemporaryCaptures(_photos));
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
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final picked = await pickCaptureWithinLimit(
        context,
        source,
        current: _photos.length,
      );
      if (picked != null && (!mounted || _submitted)) {
        await deleteTemporaryCapture(picked.path);
      } else if (picked != null) {
        setState(() {
          _photos.add(picked);
          _stemError = null;
        });
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  bool get _hasText => _stem.text.trim().isNotEmpty;

  /// 保存按钮保持可点，点按之后统一校验；问题写在字段标题旁，对话框不关闭。
  void _save() {
    if (_submitted || _picking) return;
    if (!_hasText && _photos.isEmpty) {
      setState(() => _stemError = '填写题目文字或添加图片后保存。');
      return;
    }
    _submitted = true;
    Navigator.of(context).pop(
      _CaptureDraft(
        title: _title.text.trim(),
        stem: _stem.text.trim(),
        source: _source,
        solution: _solution.text.trim(),
        photos: List<XFile>.of(_photos),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('贴一道题'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 拍照与相册放在最上面：录入题目默认先点选，不必先展开“添加图片”
          // 再选来源，键盘输入排在后面。
          Row(
            children: [
              Expanded(
                child: forui.FButton(
                  key: const ValueKey('capture-take-photo'),
                  mainAxisSize: MainAxisSize.max,
                  onPress: _picking ? null : () => _pick(ImageSource.camera),
                  prefix: const Icon(FLucideIcons.camera),
                  child: const Text('拍照'),
                ),
              ),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: forui.FButton(
                  key: const ValueKey('capture-pick-gallery'),
                  variant: forui.FButtonVariant.secondary,
                  mainAxisSize: MainAxisSize.max,
                  onPress: _picking ? null : () => _pick(ImageSource.gallery),
                  prefix: const Icon(FLucideIcons.images),
                  child: const Text('相册'),
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            suffixBuilder: voiceSuffix(_stem),
            control: .managed(controller: _stem),
            minLines: 3,
            maxLines: 8,
            label: ZhixinFieldLabel('题目内容（文字或图片）', error: _stemError),
            hint: '填写关键条件和问题，也可注明书名和页码',
            error: fieldErrorMarker(_stemError),
          ),
          if (!_hasText && _photos.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: theme.space.sm),
              child: Text('保存后可以直接看图作答。', style: theme.text.bodySmall),
            ),
          // 填写文字或添加图片之后再展开出处与参考解法。
          ExpandReveal(
            visible: _hasText || _photos.isNotEmpty,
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
                      onPress: _picking ? null : _pickSource,
                      child: Text(_source == null ? '选择材料页' : '更换材料页'),
                    ),
                    if (_source != null)
                      forui.FButton(
                        variant: forui.FButtonVariant.ghost,
                        onPress: _picking
                            ? null
                            : () => setState(() => _source = null),
                        child: const Text('移除出处'),
                      ),
                  ],
                ),
                SizedBox(height: theme.space.gap),
                forui.FTextField(
                  control: .managed(controller: _title),
                  label: const Text('题目标题（可选）'),
                ),
                const SizedBox(height: 12),
                forui.FTextField(
                  suffixBuilder: voiceSuffix(_solution),
                  control: .managed(controller: _solution),
                  label: const Text('参考解法（可选）'),
                ),
              ],
            ),
          ),
          if (_photos.isNotEmpty) ...[
            SizedBox(height: theme.space.gap),
            CapturePhotoStrip(
              photos: _photos,
              onRemove: (index) {
                if (_submitted) return;
                final removed = _photos[index];
                setState(() => _photos.removeAt(index));
                unawaited(deleteTemporaryCapture(removed.path));
              },
            ),
            Padding(
              padding: EdgeInsets.only(top: theme.space.xs),
              child: Text(
                '已添加 ${_photos.length}/2 张图片',
                style: theme.text.bodySmall,
              ),
            ),
          ],
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}
