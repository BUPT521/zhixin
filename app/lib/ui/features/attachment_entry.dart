import 'package:file_picker/file_picker.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app_scope.dart';
import '../../application/docx_import.dart';
import '../../application/material_service.dart';
import '../../application/pdf_import.dart';
import '../../application/pptx_import.dart';
import '../../application/text_import.dart';
import '../../application/user_failure.dart';
import '../../domain/models/evidence_id.dart';
import '../../domain/models/material.dart';
import '../../domain/rules/text.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 抽屉里可以添加的内容来源：图片走原来的取图与框选，文件先存成材料。
sealed class AttachmentChoice {
  const AttachmentChoice();
}

/// 拍摄或从相册取一张图片。
final class PhotoAttachment extends AttachmentChoice {
  const PhotoAttachment(this.source);

  final ImageSource source;
}

/// 选一个文档，存成材料并带入这次提问。
final class DocumentAttachment extends AttachmentChoice {
  const DocumentAttachment();
}

/// 抽屉里能选的文件扩展名。
const documentExtensions = ['pdf', 'pptx', 'docx', 'txt', 'md'];

/// “添加内容”抽屉：图片与文件放在同一张卡片里，取消时返回 null。
///
/// 两个来源的差别写在面板说明里：图片随这次提问一起发送，文件先存成材料，
/// 回答时按页读到，之后还能在“记录 → 材料”里找到。来源的选择与具体读写
/// 由调用方处理，这里只交出选中的来源。
Future<AttachmentChoice?> chooseAttachment(BuildContext context) {
  return showZhixinSheet<AttachmentChoice>(
    context: context,
    title: '添加内容',
    subtitle: '图片随这次提问一起发送；文件先存成材料，回答时按页读到。',
    builder: (sheetContext) => GroupCard(
      children: [
        GroupRow(
          key: const ValueKey('attachment-camera'),
          icon: FLucideIcons.camera,
          title: '拍摄照片',
          onPress: () =>
              Navigator.of(sheetContext)
                  .pop(const PhotoAttachment(ImageSource.camera)),
        ),
        GroupRow(
          key: const ValueKey('attachment-gallery'),
          icon: FLucideIcons.images,
          title: '从相册选择',
          onPress: () =>
              Navigator.of(sheetContext)
                  .pop(const PhotoAttachment(ImageSource.gallery)),
        ),
        GroupRow(
          key: const ValueKey('attachment-file'),
          icon: FLucideIcons.fileText,
          title: '从文件选择',
          subtitle: 'PDF、PPT、Word 与纯文本',
          onPress: () =>
              Navigator.of(sheetContext).pop(const DocumentAttachment()),
        ),
      ],
    ),
  );
}

/// 选一个文档存成材料，并带入这次提问；返回新材料的编号。
///
/// 取消、文件读不出来或写入失败时返回 null，失败原因已经用短提示给出；材料存好
/// 之后把它第一处加入带入来源，发送这一条时回答按页读到全文，发送后自动清除。
Future<String?> importDocumentAttachment(BuildContext context) async {
  final scope = AppScope.of(context);
  final material = scope.library.material;
  final epoch = material.dataEpoch;
  final PlatformFile? file;
  try {
    file = await FilePicker.pickFile(
      dialogTitle: '选择文件',
      type: FileType.custom,
      allowedExtensions: documentExtensions,
    );
  } catch (error, stack) {
    if (!context.mounted) return null;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '打开文件选择器',
        kind: 'document_pick',
        kept: '这次提问没有变动',
        next: retryNext,
      ),
    );
    return null;
  }
  if (file == null || !context.mounted) return null;
  final title = _materialTitle(file.name);
  try {
    if (isPdfFile(file.name) && (await file.length() ?? 0) > maxPdfBytes) {
      throw const FormatException('PDF 文件超过 32 MB 限制');
    }
    if (isPptxFile(file.name) && (await file.length() ?? 0) > maxPptxBytes) {
      throw const FormatException('PPTX 文件超过 16 MB 上限');
    }
    final String id;
    if (isDocxFile(file.name)) {
      id = await material.importDocx(
        document: await DocxImport.read(file.name, file.readAsByteStream()),
        title: title,
        expectedEpoch: epoch,
      );
    } else if (isPdfFile(file.name)) {
      id = (await material.importPdf(
        fileName: file.name,
        bytes: await file.readAsBytes(),
        title: title,
        expectedEpoch: epoch,
      )).materialId;
    } else if (isPptxFile(file.name)) {
      id = await material.importPptx(
        document: await PptxImport.read(file.name, file.readAsByteStream()),
        title: title,
        expectedEpoch: epoch,
      );
    } else {
      id = await _importText(
        material: material,
        file: file,
        title: title,
        epoch: epoch,
      );
    }
    if (!context.mounted) return id;
    // 导入的材料第一页已经写入，按页主键带入本次回答的来源。
    scope.broughtSources.add(EvidenceId.materialPage(id, 1).value);
    showToast(context, '已存为材料《${truncateCodePoints(title, 16)}》，发送后会读到它');
    return id;
  } catch (error, stack) {
    if (!context.mounted) return null;
    final message = error is FormatException
        ? error.message
        : describeFailure(
            context,
            error,
            stack,
            action: '导入这个文件',
            kind: 'document_import',
            kept: '已有材料与这次提问都没有变动',
            next: '可以换一个文件再试',
          );
    showToast(context, message);
    return null;
  }
}

Future<String> _importText({
  required MaterialService material,
  required PlatformFile file,
  required String title,
  required int epoch,
}) async {
  final document = await TextImport.read(file.name, file.readAsByteStream());
  if (material.dataEpoch != epoch) {
    throw const UserFailure('数据版本已变更，请重新选择文件');
  }
  return material.importMaterial(
    title: title,
    kind: MaterialSourceKind.text,
    sourceRef: document.fileName,
    pages: document.pages,
  );
}

/// 材料名称取文件名去掉扩展名；文件名没有可用部分时给一个通用名称。
String _materialTitle(String fileName) {
  final base = p.basenameWithoutExtension(fileName).trim();
  return base.isEmpty ? '导入的文件' : truncateCodePoints(base, 60, ellipsis: '');
}
