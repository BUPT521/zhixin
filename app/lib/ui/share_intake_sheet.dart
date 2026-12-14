import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../app_scope.dart';
import '../application/docx_import.dart';
import '../application/text_import.dart';
import '../application/user_failure.dart';
import '../domain/models/material.dart' show isDocxFile;
import '../domain/rules/text.dart';
import '../plugins/share/share_intake_plugin.dart';
import 'capture_entry.dart' show kCaptureLimit;
import 'docx_review_dialog.dart';
import 'failure_feedback.dart';
import 'goal_picker.dart';
import 'navigation.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_select.dart';
import 'zhixin_sheet.dart';
import 'zhixin_toast.dart';

const int _maxTextPreviewRunes = 20000;

/// 清除一次外部投递产生的临时副本；路径不存在或删除失败时不打断后续交互。
Future<void> cleanupSharePayloadFiles(
  SharePayload payload, {
  bool keepImages = false,
}) async {
  final filePath = payload.file?.path;
  if (filePath != null) {
    await _deleteTempFile(filePath);
  }
  if (!keepImages) {
    for (final path in payload.imagePaths) {
      await _deleteTempFile(path);
    }
  }
}

Future<void> _deleteTempFile(String path) async {
  try {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {
    // 缓存清理失败只占少量临时空间，启动时的过期清理会继续兜底。
  }
}

/// 接收一次系统分享或分屏拖拽内容并在主界面展示确认面板。
///
/// Word 文档复用材料页的解析、片段预览与确认后经 `PluginAccess.submitDraft` 写入；
/// TXT 与 Markdown 先按纯文本预览并区分文件流与分享正文。返回值为是否真正发起了
/// 讨论带入或材料导入，供调用方防止重复投递。
Future<bool> handleIncomingShare(
  BuildContext context,
  SharePayload payload,
) async {
  if (payload.isEmpty || !context.mounted) return false;
  final scope = AppScope.of(context);
  final runtime = scope.services.plugins.runtime;
  if (!runtime.isEnabled(shareIntakeManifest.id)) {
    await cleanupSharePayloadFiles(payload);
    if (!context.mounted) return false;
    showToast(
      context,
      payload.isDrag
          ? '「分享到知新」插件已停用，可以在“我的 → 插件”中启用后再接收拖拽内容'
          : '「分享到知新」插件已停用，可以在“我的 → 插件”中启用后再接收系统分享',
    );
    return false;
  }

  if (payload.error case final err?) {
    await cleanupSharePayloadFiles(payload);
    if (context.mounted) {
      showToast(context, err.message);
    }
    return false;
  }

  if (payload.file case final doc?) {
    if (isDocxFile(doc.name)) {
      return _handleDocxShare(context, scope, doc);
    }
    if (isTextFile(doc.name)) {
      return _handleTextFileShare(context, scope, payload, doc);
    }
    await cleanupSharePayloadFiles(payload);
    if (context.mounted) {
      showToast(context, '暂不支持这种文件格式，目前支持 .docx、.txt、.md 文档和常见图片');
    }
    return false;
  }

  final expectedEpoch = scope.library.material.dataEpoch;
  final outcome = await showZhixinSheet<_ShareIntakeOutcome>(
    context: context,
    title: '分享到知新',
    detents: const [0.58, 0.90],
    builder: (sheetContext) =>
        _ShareIntakeSheetBody(payload: payload, expectedEpoch: expectedEpoch),
  );
  if (outcome == null || !context.mounted) {
    await cleanupSharePayloadFiles(payload);
    return false;
  }
  switch (outcome) {
    case _ShareToDiscussion(:final text, :final imagePaths):
      await cleanupSharePayloadFiles(payload, keepImages: true);
      if (!context.mounted) return false;
      await openNewDiscussion(
        context,
        initialText: text,
        initialImages: [for (final path in imagePaths) XFile(path)],
        autoSend: false,
      );
      return true;
    case _ShareToMaterial(:final materialId):
      await cleanupSharePayloadFiles(payload);
      if (!context.mounted) return true;
      showToast(context, '已保存为材料');
      await openMaterial(context, materialId);
      return true;
  }
}

Future<bool> _handleDocxShare(
  BuildContext context,
  AppScopeState scope,
  ShareDocument doc,
) async {
  final materialService = scope.library.material;
  final expectedEpoch = materialService.dataEpoch;
  try {
    final file = File(doc.path);
    if (!await file.exists()) {
      throw const FormatException('无法读取分享的文件，原文件可能已被移走');
    }
    final document = await DocxImport.read(
      doc.name,
      file.openRead().map(Uint8List.fromList),
    );
    await _deleteTempFile(doc.path);
    if (!context.mounted) return false;
    final goals = await loadMaterialGoalChoices(context);
    if (goals == null || !context.mounted) return false;
    final selection = await showDocxReview(
      context,
      document: document,
      goals: goals,
    );
    if (selection == null || !context.mounted) return false;
    if (!scope.services.plugins.runtime.isEnabled(shareIntakeManifest.id)) {
      showToast(context, '「分享到知新」插件已停用，本次未保存材料');
      return false;
    }
    final materialId = await scope.services.plugins.shareIntake
        .importDocxAsMaterial(
          title: selection.title,
          document: document,
          goalId: selection.goalId,
          expectedEpoch: expectedEpoch,
        );
    if (!context.mounted) return true;
    showToast(context, '已保存为材料');
    await openMaterial(context, materialId);
    return true;
  } catch (error, stack) {
    await _deleteTempFile(doc.path);
    if (!context.mounted) return false;
    final message = error is UserFailure
        ? error.message
        : describeDocxImportFailure(
            context,
            error,
            stack,
            kept: '原有草稿与已有材料均未受影响',
            next: '可以重新分享或拖入文件再试',
          );
    showToast(context, message);
    return false;
  }
}

Future<bool> _handleTextFileShare(
  BuildContext context,
  AppScopeState scope,
  SharePayload payload,
  ShareDocument doc,
) async {
  final expectedEpoch = scope.library.material.dataEpoch;
  final TextImport textDocument;
  try {
    final file = File(doc.path);
    if (!await file.exists()) {
      throw const FormatException('无法读取分享的文件，原文件可能已被移走');
    }
    textDocument = await TextImport.read(
      doc.name,
      file.openRead().map(Uint8List.fromList),
    );
  } catch (error, stack) {
    await _deleteTempFile(doc.path);
    if (!context.mounted) return false;
    final message = error is FormatException
        ? error.message
        : describeFailure(
            context,
            error,
            stack,
            action: '读取文本文件',
            kind: 'share_text_file_read',
            kept: '原有草稿与已有材料均未受影响',
            next: '可以检查文件编码与大小后重试',
          );
    showToast(context, message);
    return false;
  } finally {
    await _deleteTempFile(doc.path);
  }
  if (!context.mounted) return false;
  final goals = await loadMaterialGoalChoices(context);
  if (goals == null || !context.mounted) return false;
  final outcome = await showZhixinSheet<_ShareIntakeOutcome>(
    context: context,
    title: '分享到知新',
    detents: const [0.72, 0.92],
    builder: (sheetContext) => _ShareIntakeSheetBody(
      payload: payload,
      textDocument: textDocument,
      goals: goals,
      expectedEpoch: expectedEpoch,
    ),
  );
  if (outcome == null || !context.mounted) return false;
  switch (outcome) {
    case _ShareToDiscussion(:final text, :final imagePaths):
      await openNewDiscussion(
        context,
        initialText: text,
        initialImages: [for (final path in imagePaths) XFile(path)],
        autoSend: false,
      );
      return true;
    case _ShareToMaterial(:final materialId):
      showToast(context, '已保存为材料');
      await openMaterial(context, materialId);
      return true;
  }
}

sealed class _ShareIntakeOutcome {
  const _ShareIntakeOutcome();
}

final class _ShareToDiscussion extends _ShareIntakeOutcome {
  const _ShareToDiscussion({required this.text, required this.imagePaths});

  final String text;
  final List<String> imagePaths;
}

final class _ShareToMaterial extends _ShareIntakeOutcome {
  const _ShareToMaterial(this.materialId);

  final String materialId;
}

String _suggestShareTitle(String text) {
  for (final line in text.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final runes = trimmed.runes;
    if (runes.length <= 32) return trimmed;
    return String.fromCharCodes(runes.take(32));
  }
  return '分享的材料';
}

String _suggestFileTitle(String fileName) {
  final base = p.basenameWithoutExtension(fileName).trim();
  return base.isEmpty ? '分享的材料' : truncateCodePoints(base, 60, ellipsis: '');
}

class _ShareIntakeSheetBody extends StatefulWidget {
  const _ShareIntakeSheetBody({
    required this.payload,
    required this.expectedEpoch,
    this.textDocument,
    this.goals = const [],
  });

  final SharePayload payload;
  final int expectedEpoch;
  final TextImport? textDocument;
  final List<({String id, String title, bool active})> goals;

  @override
  State<_ShareIntakeSheetBody> createState() => _ShareIntakeSheetBodyState();
}

class _ShareIntakeSheetBodyState extends State<_ShareIntakeSheetBody> {
  late final TextEditingController _title = TextEditingController(
    text: widget.textDocument != null
        ? _suggestFileTitle(widget.textDocument!.fileName)
        : widget.payload.hasText
        ? _suggestShareTitle(widget.payload.trimmedText)
        : '',
  );
  GoalChoice _goal = GoalChoice.unassigned;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  bool get _hasTextContent =>
      widget.textDocument != null || widget.payload.hasText;

  String get _fullText =>
      widget.textDocument?.plainText ?? widget.payload.trimmedText;

  List<String> get _usableImages =>
      widget.payload.imagePaths.take(kCaptureLimit).toList(growable: false);

  void _openDiscussion() {
    Navigator.of(context)
        .pop(_ShareToDiscussion(text: _fullText, imagePaths: _usableImages));
  }

  Future<void> _saveMaterial() async {
    if (_saving || !_hasTextContent) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() => _error = '先填一个材料标题再保存。');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final shareIntake = AppScope.of(context).services.plugins.shareIntake;
      final textDoc = widget.textDocument;
      final id = textDoc != null
          ? await shareIntake.importPagesAsMaterial(
              title: title,
              pages: textDoc.pages,
              sourceRef: textDoc.fileName,
              goalId: _goal.goalId,
              expectedEpoch: widget.expectedEpoch,
            )
          : await shareIntake.importAsMaterial(
              title: title,
              content: widget.payload.trimmedText,
              sourceRef: widget.payload.isDrag ? '分屏拖拽' : '系统分享',
              expectedEpoch: widget.expectedEpoch,
            );
      if (!mounted) return;
      Navigator.of(context).pop(_ShareToMaterial(id));
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _error = error is UserFailure
            ? error.message
            : describeFailure(
                context,
                error,
                stack,
                action: '保存分享内容为材料',
                kind: 'share_import_material',
                kept: '分享的内容还在面板里，还没有写入材料库',
                next: '可以检查标题后重试，或直接带入新讨论',
              );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final payload = widget.payload;
    final textDoc = widget.textDocument;
    final images = _usableImages;
    final droppedCount =
        payload.droppedImageCount + (payload.imagePaths.length - images.length);
    final previewText = textDoc == null
        ? payload.trimmedText
        : truncateCodePoints(
            textDoc.plainText,
            _maxTextPreviewRunes,
            ellipsis: '\n…',
          );
    final previewTruncated =
        textDoc != null &&
        textDoc.plainText.runes.length > _maxTextPreviewRunes;
    final isMarkdown =
        textDoc != null &&
        (textDoc.fileName.toLowerCase().endsWith('.md') ||
            textDoc.fileName.toLowerCase().endsWith('.markdown'));

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (textDoc != null) ...[
          TagRow(
            children: [
              StatusTag(
                payload.isDrag ? '拖入文本文件' : '分享文本文件',
                tone: TagTone.accent,
                icon: FLucideIcons.fileText,
              ),
              StatusTag(textDoc.fileName),
              StatusTag('${textDoc.pages.length} ${isMarkdown ? '个片段' : '页'}'),
            ],
          ),
          SizedBox(height: theme.space.sm),
        ] else if (payload.isDrag) ...[
          TagRow(
            children: [
              StatusTag(
                payload.hasImages && !payload.hasText ? '分屏拖入图片' : '分屏拖入正文',
                tone: TagTone.accent,
                icon: payload.hasImages && !payload.hasText
                    ? FLucideIcons.image
                    : FLucideIcons.textCursorInput,
              ),
            ],
          ),
          SizedBox(height: theme.space.sm),
        ],
        if (_hasTextContent) ...[
          Container(
            constraints: const BoxConstraints(maxHeight: 160),
            padding: EdgeInsets.all(theme.space.md),
            decoration: ShapeDecoration(
              color: theme.colors.card,
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.radius.card,
                side: BorderSide(color: theme.colors.outlineVariant),
              ),
            ),
            child: SingleChildScrollView(
              child: SelectableText(previewText, style: theme.text.bodyMedium),
            ),
          ),
          if (previewTruncated) ...[
            SizedBox(height: theme.space.xs),
            Text(
              '预览前 $_maxTextPreviewRunes 字，保存为材料时将按 ${textDoc.pages.length} ${isMarkdown ? '个片段' : '页'}完整导入。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
          SizedBox(height: theme.space.md),
        ],
        if (images.isNotEmpty) ...[
          Wrap(
            spacing: theme.space.sm,
            runSpacing: theme.space.sm,
            children: [
              for (final path in images)
                Semantics(
                  image: true,
                  label: '待带入的图片',
                  child: ClipRSuperellipse(
                    borderRadius: theme.radius.tag,
                    child: Image.file(
                      File(path),
                      width: 64,
                      height: 64,
                      // 缩略图按显示尺寸解码：分享进来的是相机原图，全尺寸解码
                      // 一张就要几十兆，四张图一列就够把内存顶上去。
                      cacheWidth: (64 * MediaQuery.devicePixelRatioOf(context))
                          .round(),
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Container(
                        width: 64,
                        height: 64,
                        color: theme.colors.card,
                        alignment: Alignment.center,
                        child: const Icon(FLucideIcons.image, size: 22),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (droppedCount > 0) ...[
            SizedBox(height: theme.space.xs),
            Text(
              '单次讨论最多带入 $kCaptureLimit 张图片，已保留前 $kCaptureLimit 张。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
          SizedBox(height: theme.space.md),
        ],
        if (_hasTextContent) ...[
          forui.FTextField(
            control: .managed(controller: _title),
            enabled: !_saving,
            label: const Text('保存为材料时的标题'),
            hint: '输入材料标题',
          ),
          if (textDoc != null && widget.goals.isNotEmpty) ...[
            SizedBox(height: theme.space.gap),
            ZhixinSelect<GoalChoice>(
              value: _goal,
              label: goalSelectLabel,
              options: goalChoiceOptionsFrom(widget.goals),
              onChange: _saving
                  ? null
                  : (value) =>
                        setState(() => _goal = value ?? GoalChoice.unassigned),
            ),
          ],
          SizedBox(height: theme.space.md),
        ],
        if (_error != null) ...[
          InlineNotice(message: _error!),
          SizedBox(height: theme.space.sm),
        ],
        forui.FButton(
          mainAxisSize: MainAxisSize.max,
          onPress: _saving ? null : _openDiscussion,
          prefix: const Icon(FLucideIcons.messageSquarePlus),
          child: const Text('带入新讨论'),
        ),
        if (_hasTextContent) ...[
          SizedBox(height: theme.space.sm),
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.max,
            onPress: _saving ? null : _saveMaterial,
            prefix: _saving
                ? const forui.FCircularProgress(
                    size: forui.FCircularProgressSizeVariant.sm,
                  )
                : const Icon(FLucideIcons.bookPlus),
            child: AnimatedLabel(_saving ? '正在保存材料' : '导入为材料'),
          ),
        ],
      ],
    );
  }
}
