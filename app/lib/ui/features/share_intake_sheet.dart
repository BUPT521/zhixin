import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../domain/models/user_format_exception.dart';
import '../../app_scope.dart';
import '../../application/docx_import.dart';
import '../../application/pdf_import.dart';
import '../../application/pptx_import.dart';
import '../../application/text_import.dart';
import '../../application/user_failure.dart';
import '../../domain/models/material.dart' show MaterialSourceKind;
import '../../domain/rules/byte_size.dart';
import '../../domain/rules/text.dart';
import '../../platform/share_intake_channel.dart';
import 'capture_entry.dart' show kCaptureLimit, sharedUploadPath;
import 'docx_review_dialog.dart';
import 'image_material_dialog.dart';
import '../shared/copy.dart' show materialFileImportNotice;
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import '../shared/image_preview.dart';
import 'navigation.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_dialog.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_toast.dart';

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

/// 接收一次系统分享或分屏拖拽内容并在主界面展示确认页。
///
/// Word 与 PDF 文档复用材料页的解析、预览与确认后经 `MaterialService.importDocx`
/// 或 `MaterialService.importPdf` 写入；TXT 与 Markdown 先按纯文本预览并区分文件流
/// 与分享正文。返回值为是否真正发起了讨论带入或材料导入，供调用方防止重复投递。
Future<bool> handleIncomingShare(
  BuildContext context,
  SharePayload payload, {
  Future<void> Function()? beforeFileReview,
}) async {
  if (payload.isEmpty || !context.mounted) return false;
  final scope = AppScope.of(context);

  if (payload.error case final err?) {
    await cleanupSharePayloadFiles(payload);
    if (context.mounted) {
      showToast(context, err.message);
    }
    return false;
  }

  if (payload.file case final doc?) {
    if (isPptxFile(doc.name)) {
      return _handlePptxShare(context, scope, doc, beforeFileReview);
    }
    if (isDocxFile(doc.name)) {
      return _handleDocxShare(context, scope, doc, beforeFileReview);
    }
    if (_isPdfDocument(doc)) {
      return _handlePdfShare(context, scope, doc, beforeFileReview);
    }
    if (isTextFile(doc.name)) {
      return _handleTextFileShare(
        context,
        scope,
        payload,
        doc,
        beforeFileReview,
      );
    }
    await cleanupSharePayloadFiles(payload);
    if (context.mounted) {
      showActionToast(
        context,
        '暂不支持此格式',
        label: '查看格式',
        onPressed: () {
          if (!context.mounted) return;
          showZhixinAlert<void>(
            context: context,
            title: '支持的文件格式',
            content: const Text(
              '可以分享图片或以下格式的文件。\n.pdf、.docx、.pptx、.txt、.md、.markdown',
            ),
            cancelLabel: '关闭',
            actions: const [],
          );
        },
      );
    }
    return false;
  }

  final expectedEpoch = scope.library.material.dataEpoch;
  final outcome = await showTaskPage<_ShareIntakeOutcome>(
    context: context,
    title: '分享到知新',
    builder: (sheetContext) => SingleChildScrollView(
      child: _ShareIntakeBody(payload: payload, expectedEpoch: expectedEpoch),
    ),
  );
  if (outcome == null || !context.mounted) {
    await cleanupSharePayloadFiles(payload);
    return false;
  }
  switch (outcome) {
    case _ShareToDiscussion(:final text, :final imagePaths):
      final uploads = <XFile>[];
      for (final path in imagePaths) {
        uploads.add(XFile(await sharedUploadPath(path)));
      }
      final kept = uploads.map((image) => image.path).toSet();
      for (final path in payload.imagePaths) {
        if (!kept.contains(path)) await _deleteTempFile(path);
      }
      if (!context.mounted ||
          scope.library.material.dataEpoch != expectedEpoch) {
        for (final path in kept) {
          await _deleteTempFile(path);
        }
        return false;
      }
      // 打开新讨论页之后立即结束本次接收，不能等用户从新页面返回才释放占用；
      // 否则停留在分享打开的材料或讨论页时，下一次分享会被一直排队。
      unawaited(
        openNewDiscussion(
          context,
          initialText: text,
          initialImages: uploads,
          autoSend: false,
        ),
      );
      return true;
    case _ShareToMaterial(:final materialId):
      await cleanupSharePayloadFiles(payload);
      if (!context.mounted) return true;
      showToast(context, '已保存为材料');
      // 与带入新讨论相同：材料页的返回时机不属于分享接收过程。
      unawaited(openMaterial(context, materialId));
      return true;
  }
}

Future<bool> _handlePptxShare(
  BuildContext context,
  AppScopeState scope,
  ShareDocument doc,
  Future<void> Function()? beforeReview,
) async {
  final service = scope.library.material;
  final epoch = service.dataEpoch;
  try {
    final document = await PptxImport.read(
      doc.name,
      File(doc.path).openRead().map(Uint8List.fromList),
    );
    if (!context.mounted) return false;
    final goals = await scope.study.plan.allTags();
    await beforeReview?.call();
    if (!context.mounted) return false;
    final choice = await showFileImportSheet(
      context,
      goals: goals,
      title: '导入 PPT 演示文稿',
      fileName: doc.name,
      summary: '共 ${document.pages.length} 页，逐页提取文字与备注。',
    );
    if (choice == null || !context.mounted) return false;
    final title = p.basenameWithoutExtension(doc.name).trim();
    final id = await service.importPptx(
      document: document,
      title: title.isEmpty ? 'PPT 演示文稿' : title,
      goalId: choice.goalId,
      expectedEpoch: epoch,
    );
    if (context.mounted) unawaited(openMaterial(context, id));
    return true;
  } catch (error, stack) {
    if (context.mounted) {
      showToast(
        context,
        error is UserFormatException
            ? error.message
            : describeFailure(
                context,
                error,
                stack,
                action: '导入 PPT',
                kind: 'share_pptx',
                next: '请检查文件后重试',
              ),
      );
    }
    return false;
  } finally {
    await _deleteTempFile(doc.path);
  }
}

Future<bool> _handleDocxShare(
  BuildContext context,
  AppScopeState scope,
  ShareDocument doc,
  Future<void> Function()? beforeReview,
) async {
  final materialService = scope.library.material;
  final expectedEpoch = materialService.dataEpoch;
  try {
    final file = File(doc.path);
    if (!await file.exists()) {
      throw const UserFormatException('无法读取分享的文件，原文件可能已被移走');
    }
    final document = await DocxImport.read(
      doc.name,
      file.openRead().map(Uint8List.fromList),
    );
    await _deleteTempFile(doc.path);
    if (!context.mounted) return false;
    final goals = await loadMaterialGoalChoices(context);
    await beforeReview?.call();
    if (goals == null || !context.mounted) return false;
    final selection = await showDocxReview(
      context,
      document: document,
      goals: goals,
    );
    if (selection == null || !context.mounted) return false;
    final materialId = await materialService.importDocx(
      title: selection.title,
      document: document,
      goalId: selection.goalId,
      expectedEpoch: expectedEpoch,
    );
    if (!context.mounted) return true;
    showToast(context, '已保存为材料');
    // 与普通文本分享相同：保存并打开材料后立即结束接收，不等待用户退出页面。
    unawaited(openMaterial(context, materialId));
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
            next: '请重新分享或拖入文件后重试',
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
  Future<void> Function()? beforeReview,
) async {
  final expectedEpoch = scope.library.material.dataEpoch;
  final TextImport textDocument;
  try {
    final file = File(doc.path);
    if (!await file.exists()) {
      throw const UserFormatException('无法读取分享的文件，原文件可能已被移走');
    }
    textDocument = await TextImport.read(
      doc.name,
      file.openRead().map(Uint8List.fromList),
    );
  } catch (error, stack) {
    await _deleteTempFile(doc.path);
    if (!context.mounted) return false;
    final message = error is UserFormatException
        ? error.message
        : describeFailure(
            context,
            error,
            stack,
            action: '读取文本文件',
            kind: 'share_text_file_read',
            next: '请检查文件编码与大小后重试',
          );
    showToast(context, message);
    return false;
  } finally {
    await _deleteTempFile(doc.path);
  }
  if (!context.mounted) return false;
  final goals = await loadMaterialGoalChoices(context);
  await beforeReview?.call();
  if (goals == null || !context.mounted) return false;
  final outcome = await showTaskPage<_ShareIntakeOutcome>(
    context: context,
    title: '分享到知新',
    builder: (sheetContext) => SingleChildScrollView(
      child: _ShareIntakeBody(
        payload: payload,
        textDocument: textDocument,
        goals: goals,
        expectedEpoch: expectedEpoch,
      ),
    ),
  );
  if (outcome == null || !context.mounted) return false;
  switch (outcome) {
    case _ShareToDiscussion(:final text, :final imagePaths):
      // 文件分享与普通文本共用确认页，打开讨论页后也必须立即释放接收流程。
      unawaited(
        openNewDiscussion(
          context,
          initialText: text,
          initialImages: [for (final path in imagePaths) XFile(path)],
          autoSend: false,
        ),
      );
      return true;
    case _ShareToMaterial(:final materialId):
      showToast(context, '已保存为材料');
      unawaited(openMaterial(context, materialId));
      return true;
  }
}

/// PDF 可能只带 MIME 而没有扩展名：原生接收已补齐扩展名，这里按同一口径兜底。
bool _isPdfDocument(ShareDocument doc) =>
    isPdfFile(doc.name) || doc.mimeType?.toLowerCase() == 'application/pdf';

String _pdfImportName(ShareDocument doc) {
  final name = doc.name.trim();
  return isPdfFile(name) ? name : '$name.pdf';
}

/// PDF 分享的确认页与端侧导入。
///
/// 与 Word 相同，读完分享缓存后先清理临时副本再让用户确认；确认之后才用
/// [PdfImportTask] 驱动 PDFium 逐页读取文字层，解析取消或失败时不写材料。
Future<bool> _handlePdfShare(
  BuildContext context,
  AppScopeState scope,
  ShareDocument doc,
  Future<void> Function()? beforeReview,
) async {
  final materialService = scope.library.material;
  final expectedEpoch = materialService.dataEpoch;
  final importName = _pdfImportName(doc);
  try {
    final int sizeBytes;
    try {
      final file = File(doc.path);
      if (!await file.exists()) {
        throw const UserFormatException('无法读取分享的文件，原文件可能已被移走');
      }
      sizeBytes = await file.length();
      if (sizeBytes > maxPdfBytes) {
        throw const UserFormatException('PDF 文件超过 512 MB 上限');
      }
    } catch (error, stack) {
      if (!context.mounted) return false;
      final message = error is UserFormatException
          ? error.message
          : describeFailure(
              context,
              error,
              stack,
              action: '读取分享的 PDF',
              kind: 'share_pdf_read',
              next: '请重新分享或拖入文件后重试',
            );
      showToast(context, message);
      return false;
    }

    if (!context.mounted) return false;
    final goals = await loadMaterialGoalChoices(context);
    await beforeReview?.call();
    if (goals == null || !context.mounted) return false;
    final selection = await showZhixinDialog<({String title, String? goalId})>(
      context: context,
      builder: (context) => _PdfReviewDialog(
        fileName: doc.name,
        sizeBytes: sizeBytes,
        goals: goals,
      ),
    );
    if (selection == null || !context.mounted) return false;
    final task = PdfImportTask();
    showActionToast(
      context,
      '正在本机解析 PDF…',
      label: '取消',
      onPressed: task.cancel,
    );
    try {
      final imported = await materialService.importPdf(
        fileName: importName,
        stream: File(doc.path).openRead(),
        title: selection.title,
        goalId: selection.goalId,
        expectedEpoch: expectedEpoch,
        task: task,
      );
      if (!context.mounted) return true;
      showToast(context, '已导入 ${imported.pageCount} 页 PDF');
      // 与 Word 相同：打开材料页后立即结束本次接收，不等用户从新页面返回。
      unawaited(openMaterial(context, imported.materialId));
      return true;
    } on PdfImportCancelled {
      if (!context.mounted) return false;
      showToast(context, '已取消 PDF 导入');
      return false;
    } catch (error, stack) {
      if (!context.mounted) return false;
      final message = switch (error) {
        UserFailure() => error.message,
        UserFormatException() => error.message,
        _ => describeFailure(
          context,
          error,
          stack,
          action: '导入 PDF 材料',
          kind: 'share_pdf_import',
          next: '请重新分享或拖入文件后重试',
        ),
      };
      showToast(context, message);
      return false;
    }
  } finally {
    await _deleteTempFile(doc.path);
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
    return truncateCodePoints(trimmed, 32, ellipsis: '');
  }
  return '分享的材料';
}

String _suggestFileTitle(String fileName) {
  final base = p.basenameWithoutExtension(fileName).trim();
  return base.isEmpty ? '分享的材料' : truncateCodePoints(base, 60, ellipsis: '');
}

class _ShareIntakeBody extends StatefulWidget {
  const _ShareIntakeBody({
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
  State<_ShareIntakeBody> createState() => _ShareIntakeBodyState();
}

class _ShareIntakeBodyState extends State<_ShareIntakeBody> {
  late final TextEditingController _title = TextEditingController(
    text: widget.textDocument != null
        ? _suggestFileTitle(widget.textDocument!.fileName)
        : widget.payload.hasText
        ? _suggestShareTitle(widget.payload.trimmedText)
        : '',
  );
  GoalChoice _goal = GoalChoice.unassigned;
  bool _saving = false;
  bool _editDetails = false;
  String? _error;
  String? _titleError;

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
    if (_saving) return;
    Navigator.of(context)
        .pop(_ShareToDiscussion(text: _fullText, imagePaths: _usableImages));
  }

  Future<void> _saveMaterial() async {
    if (_saving) return;
    if (widget.payload.imagePaths.isNotEmpty) {
      final id = await showZhixinDialog<String>(
        context: context,
        builder: (_) => ImageMaterialDialog(
          goals: widget.goals,
          initialPhotos: widget.payload.imagePaths.map(XFile.new).toList(),
          initialText: _fullText,
          initialTitle: _title.text,
          expectedEpoch: widget.expectedEpoch,
          sourceRef: widget.payload.isDrag ? '分屏拖拽' : '系统分享',
        ),
      );
      if (id != null && mounted) {
        Navigator.of(context).pop(_ShareToMaterial(id));
      }
      return;
    }
    if (!_hasTextContent) return;
    final title = _title.text.trim();
    if (title.isEmpty) {
      setState(() {
        _error = null;
        _titleError = '请填写材料名称。';
      });
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final materialService = AppScope.of(context).library.material;
      final textDoc = widget.textDocument;
      final id = textDoc != null
          ? await materialService.importTextFile(
              document: textDoc,
              title: title,
              goalId: _goal.goalId,
              expectedEpoch: widget.expectedEpoch,
            )
          : await materialService.importMaterial(
              title: title,
              pages: [
                (
                  pageNo: 1,
                  content: widget.payload.trimmedText,
                  label: null,
                  imageHash: null,
                  semanticBlocks: null,
                ),
              ],
              kind: MaterialSourceKind.text,
              sourceRef: widget.payload.isDrag ? '分屏拖拽' : '系统分享',
              goalId: _goal.goalId,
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
                next: '请重试，或带入新讨论',
              );
      });
    }
  }

  @override
  Widget build(BuildContext context) => PopScope<_ShareIntakeOutcome>(
    canPop: !_saving,
    child: _buildContent(context),
  );

  Widget _buildContent(BuildContext context) {
    final theme = context.zhixin;
    final payload = widget.payload;
    final textDoc = widget.textDocument;
    final images = payload.imagePaths;
    final fullText = _fullText;
    final previewText = truncateCodePoints(
      fullText,
      _maxTextPreviewRunes,
      ellipsis: '\n…',
    );
    final previewTruncated = previewText != fullText;
    final isMarkdown = textDoc?.sourceKind == MaterialSourceKind.markdown;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (textDoc != null) ...[
          TagRow(
            children: [
              StatusTag(textDoc.fileName, icon: FLucideIcons.fileText),
              StatusTag('${textDoc.pages.length} ${isMarkdown ? '个片段' : '页'}'),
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
              '仅预览前 $_maxTextPreviewRunes 字，导入时保存全文。',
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
                  child: ImageThumbnail(path: path, width: 64, height: 64),
                ),
            ],
          ),
          if (payload.droppedImageCount > 0 ||
              images.length > kCaptureLimit) ...[
            SizedBox(height: theme.space.xs),
            Text(
              [
                if (payload.droppedImageCount > 0)
                  '另有 ${payload.droppedImageCount} 张图片未收到，请分次分享。',
                if (images.length > kCaptureLimit) '讨论只带入前 $kCaptureLimit 张图片。',
              ].join(),
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
          SizedBox(height: theme.space.md),
        ],
        if (_hasTextContent && images.isEmpty) ...[
          if (textDoc != null) ...[
            Text(
              '带入讨论只预填正文。导入材料时，$materialFileImportNotice',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: theme.space.sm),
          ],
          if (!_editDetails)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              onPress: _saving
                  ? null
                  : () => setState(() => _editDetails = true),
              child: Text(widget.goals.isEmpty ? '修改材料名称' : '修改材料名称和标签'),
            )
          else
            forui.FTextField(
              control: .managed(
                controller: _title,
                onChange: (_) {
                  if (_titleError != null) setState(() => _titleError = null);
                },
              ),
              enabled: !_saving,
              label: ZhixinFieldLabel('材料名称', error: _titleError),
              error: fieldErrorMarker(_titleError),
            ),
          if (_editDetails && widget.goals.isNotEmpty) ...[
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
        forui.FButton(
          mainAxisSize: MainAxisSize.max,
          onPress: _saving ? null : _openDiscussion,
          prefix: const Icon(FLucideIcons.messageSquarePlus),
          child: const Text('带入新讨论'),
        ),
        if (_hasTextContent || images.isNotEmpty) ...[
          SizedBox(height: theme.space.sm),
          forui.FButton(
            variant: forui.FButtonVariant.secondary,
            mainAxisSize: MainAxisSize.max,
            onPress: _saving ? null : _saveMaterial,
            prefix: _saving
                ? const forui.FCircularProgress(
                    size: forui.FCircularProgressSizeVariant.sm,
                  )
                : const Icon(FLucideIcons.bookPlus),
            child: AnimatedLabel(_saving ? '正在保存材料' : '导入为材料'),
          ),
          InlineNotice(
            message: _error,
            margin: EdgeInsets.only(top: theme.space.sm),
          ),
        ],
      ],
    );
  }
}

/// 导入 PDF 前的确认：文件名、大小、名称、可选标签与端侧解析说明。
///
/// 只展示元数据，不预先解析：解析在用户点“导入为材料”之后进行，取消或失败
/// 都不写入材料，也不产生云端请求与积分。
class _PdfReviewDialog extends StatefulWidget {
  const _PdfReviewDialog({
    required this.fileName,
    required this.sizeBytes,
    required this.goals,
  });

  final String fileName;
  final int sizeBytes;
  final List<({String id, String title, bool active})> goals;

  @override
  State<_PdfReviewDialog> createState() => _PdfReviewDialogState();
}

class _PdfReviewDialogState extends State<_PdfReviewDialog> {
  late final TextEditingController _title = TextEditingController(
    text: _suggestFileTitle(widget.fileName),
  );
  GoalChoice _goal = GoalChoice.unassigned;
  String? _titleError;

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  void _confirm() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '请填写材料名称。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop((title: title, goalId: _goal.goalId));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('导入 PDF 材料'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(widget.fileName, style: theme.text.labelLarge),
          SizedBox(height: theme.space.xs),
          Text(
            '大小 ${formatBytes(widget.sizeBytes)}',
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
          Text(
            materialFileImportNotice,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '导入为材料', onPress: _confirm),
      ],
    );
  }
}
