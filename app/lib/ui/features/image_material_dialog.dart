import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/rules/text.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/voice_input.dart';
import '../shared/goal_picker.dart';
import '../shared/workspace_widgets.dart' show InlineNotice;
import 'capture_entry.dart';

Future<XFile?> pickMaterialPhoto(
  BuildContext context,
  ImageSource source,
) async {
  try {
    return await pickQuestionImage(
      context,
      source,
      subject: CropSubject.material,
    );
  } catch (error) {
    if (context.mounted) showToast(context, captureErrorText(error));
    return null;
  }
}

/// 初始图片由分享或取图入口释放，后加的图片由这一页释放。
class MaterialPhotoDraft {
  MaterialPhotoDraft({this.photo, String text = ''})
    : input = TextEditingController(text: text);

  XFile? photo;
  final inputOcr = RecognizedText();
  final TextEditingController input;
  bool _owned = false;

  void attach(XFile image) {
    photo = image;
    _owned = true;
  }

  Future<void> read(BuildContext context, {bool shared = false}) async {
    final path = photo?.path;
    if (path != null) {
      await inputOcr.fill(context, input, path, path, shared: shared);
    }
  }

  void remove() {
    final path = photo?.path;
    if (path == null) return;
    inputOcr.remove(input, path);
    if (_owned) unawaited(deleteTemporaryCapture(path));
    photo = null;
    _owned = false;
  }

  void dispose() {
    inputOcr.clear();
    if (_owned && photo != null) unawaited(deleteTemporaryCapture(photo!.path));
    input.dispose();
  }
}

class ImageMaterialDialog extends StatefulWidget {
  const ImageMaterialDialog({
    super.key,
    required this.goals,
    required this.expectedEpoch,
    this.note = false,
    this.initialPhotos = const [],
    this.initialGoalId,
    this.initialText = '',
    this.initialTitle = '',
    this.sourceRef,
  });
  final List<({String id, String title, bool active})> goals;
  final int expectedEpoch;
  final bool note;
  final List<XFile> initialPhotos;
  final String? initialGoalId;
  final String initialText;
  final String initialTitle;
  final String? sourceRef;

  @override
  State<ImageMaterialDialog> createState() => _ImageMaterialDialogState();
}

class _ImageMaterialDialogState extends State<ImageMaterialDialog> {
  bool _saving = false;
  bool _picking = false;
  bool _started = false;
  bool _reading = false;
  String? _failure;
  late final _title = TextEditingController(text: widget.initialTitle);
  GoalChoice _goal = GoalChoice.unassigned;
  final _pages = <MaterialPhotoDraft>[];

  @override
  void initState() {
    super.initState();
    final initial = widget.initialGoalId;
    if (initial != null &&
        widget.goals.any((goal) => goal.id == initial && goal.active)) {
      _goal = GoalChoice(initial);
    }
    if (widget.initialPhotos.isEmpty) {
      _pages.add(MaterialPhotoDraft(text: widget.initialText));
    } else {
      for (final (index, image) in widget.initialPhotos.indexed) {
        _pages.add(
          MaterialPhotoDraft(
            photo: image,
            text: index == 0 ? widget.initialText : '',
          ),
        );
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.initialPhotos.isNotEmpty) unawaited(_read(List.of(_pages)));
  }

  bool get _current =>
      mounted &&
      AppScope.of(context).library.material.dataEpoch == widget.expectedEpoch;
  bool get _busy => _saving || _reading || _picking;

  Future<void> _read(List<MaterialPhotoDraft> batch) async {
    _reading = true;
    try {
      for (final page in batch) {
        if (!_current || !_reading) break;
        if (!_pages.contains(page)) continue;
        await page.read(
          context,
          shared: widget.sourceRef != null && !page._owned,
        );
      }
    } finally {
      if (mounted) setState(() => _reading = false);
    }
  }

  void _retry(MaterialPhotoDraft page) {
    if (_busy || !_current || !_pages.contains(page)) return;
    setState(() => _reading = true);
    unawaited(_read([page]));
  }

  void _skip() {
    _reading = false;
    for (final page in _pages) {
      page.inputOcr.stop();
    }
  }

  Future<void> _pick(ImageSource source) async {
    if (_busy || !_current) return;
    setState(() => _picking = true);
    final photo = await pickMaterialPhoto(context, source);
    if (mounted) setState(() => _picking = false);
    if (photo == null) return;
    if (!_current) {
      await deleteTemporaryCapture(photo.path);
      return;
    }
    final page = _pages.last.photo == null ? _pages.last : MaterialPhotoDraft();
    setState(() {
      if (page != _pages.last) _pages.add(page);
      page.attach(photo);
      _failure = null;
    });
    await _read([page]);
  }

  void _remove(MaterialPhotoDraft page) {
    if (_saving) return;
    setState(() {
      page.remove();
      if (_pages.length > 1 && page.input.text.trim().isEmpty) {
        _pages.remove(page);
        page.dispose();
      }
    });
  }

  @override
  void dispose() {
    for (final page in _pages) {
      page.dispose();
    }
    _title.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy || !_current) return;
    final pages = [
      for (final page in _pages)
        (path: page.photo?.path, content: page.input.text.trim()),
    ];
    final first = pages.where((p) => p.content.isNotEmpty).firstOrNull;
    if (first == null && pages.every((p) => p.path == null)) {
      setState(() => _failure = '请添加图片或填写正文。');
      return;
    }
    final fallback = first == null
        ? '${widget.note ? '图片笔记' : '图片材料'} ${DateTime.now().toString().substring(0, 16)}'
        : truncateCodePoints(first.content.split('\n').first, 32);
    final title = nullableText(_title.text) ?? fallback;
    setState(() {
      _failure = null;
      _saving = true;
    });
    try {
      final service = AppScope.of(context).library.material;
      final id = await service.importImagePages(
        pages: pages,
        expectedEpoch: widget.expectedEpoch,
        title: title,
        note: widget.note,
        goalId: _goal.goalId,
        sourceRef: widget.sourceRef,
      );
      if (mounted) Navigator.of(context).pop(id);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: widget.note ? '保存这条笔记' : '保存材料',
        kind: widget.note ? 'material_note_save' : 'material_images_save',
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
    final enabled = !_saving && _current;
    final gap = SizedBox(height: theme.space.gap);
    return PopScope<String>(
      canPop: !_saving,
      child: ZhixinDialogLayout(
        title: Text(widget.note ? '新建笔记' : '导入图片'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CaptureButtons(
              keyPrefix: 'material-page',
              onPick: _busy || !enabled ? null : _pick,
            ),
            if (_reading) ReadingImage(onSkip: _skip),
            gap,
            forui.FTextField(
              key: const ValueKey('note-title-field'),
              enabled: enabled,
              control: .managed(controller: _title),
              label: ZhixinFieldLabel(widget.note ? '笔记标题' : '材料名称'),
              hint: '留空时取正文首行或保存时间',
            ),
            for (final (index, page) in _pages.indexed)
              KeyedSubtree(
                key: ObjectKey(page),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (page.photo case final image?)
                      CapturePhotoStrip(
                        photos: [image],
                        preview: true,
                        size: 90,
                        onRemove: (_) => _remove(page),
                      ),
                    if (!_reading)
                      ?page.inputOcr.retryButton(
                        _busy || !enabled ? null : (_) => _retry(page),
                      ),
                    gap,
                    forui.FTextField(
                      key: ValueKey(
                        index == 0
                            ? 'note-content-field'
                            : 'material-page-content-$index',
                      ),
                      enabled: enabled,
                      suffixBuilder: voiceSuffix(
                        page.input,
                        enabled: enabled && !_reading,
                      ),
                      control: .managed(controller: page.input),
                      minLines: 3,
                      maxLines: 9,
                      label: ZhixinFieldLabel(
                        _pages.length > 1
                            ? '第 ${index + 1} 页'
                            : widget.note
                            ? '笔记正文'
                            : '页面原文',
                      ),
                      hint: page.photo == null
                          ? '也可以直接输入或粘贴正文'
                          : '可补充或更正文字，也可只存图片',
                    ),
                  ],
                ),
              ),
            if (widget.goals.isNotEmpty) ...[
              gap,
              ZhixinSelect<GoalChoice>(
                value: _goal,
                label: goalSelectLabel,
                options: goalChoiceOptionsFrom(widget.goals),
                onChange: !enabled
                    ? null
                    : (value) => setState(
                        () => _goal = value ?? GoalChoice.unassigned,
                      ),
              ),
            ],
            if (!_current)
              const InlineNotice(message: '数据已切换，请重新导入。')
            else if (_failure != null)
              InlineNotice(message: _failure!),
          ],
        ),
        actions: [
          cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _busy || !enabled ? null : _save,
            child: Text(
              _saving
                  ? '保存中…'
                  : _failure != null
                  ? '重试保存'
                  : '保存',
            ),
          ),
        ],
      ),
    );
  }
}
