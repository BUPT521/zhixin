/// 第一方能力插件「分享到知新」：接收系统分享或分屏拖拽来的文字、文档或图片路径，
/// 通过 [PluginAccess.submitDraft] 提交材料草稿，或交给讨论页带入编辑框。
library;

import '../../application/docx_import.dart';
import '../../domain/models/material.dart';
import '../runtime/plugin.dart';
import '../runtime/plugin_access.dart';
import '../runtime/plugin_manifest.dart';

/// 一次外部内容投递的来源：系统分享面板或分屏、浮窗拖拽。
enum ShareIntakeSource { share, drag }

/// 一次投递附带的单个文档文件副本。
class ShareDocument {
  const ShareDocument({required this.path, required this.name, this.mimeType});

  final String path;
  final String name;
  final String? mimeType;
}

/// 原生端在解析或读取外部投递时发现的失败原因（例如超限、格式不符或无权读取）。
class ShareIntakeError {
  const ShareIntakeError({required this.code, required this.message});

  final String code;
  final String message;
}

/// 一次系统分享或分屏拖拽带来的内容：纯文本、本地图片路径列表、单个文档或失败说明。
class SharePayload {
  const SharePayload({
    this.text,
    this.imagePaths = const [],
    this.file,
    this.source = ShareIntakeSource.share,
    this.deliveryId,
    this.droppedImageCount = 0,
    this.error,
  });

  final String? text;
  final List<String> imagePaths;
  final ShareDocument? file;
  final ShareIntakeSource source;
  final String? deliveryId;
  final int droppedImageCount;
  final ShareIntakeError? error;

  String get trimmedText => text?.trim() ?? '';
  bool get hasText => trimmedText.isNotEmpty;
  bool get hasImages => imagePaths.isNotEmpty;
  bool get hasFile => file != null;
  bool get hasError => error != null;
  bool get isDrag => source == ShareIntakeSource.drag;
  bool get isEmpty => !hasText && !hasImages && !hasFile && !hasError;

  /// 用于识别重复投递的稳定指纹；只比对实际携带的内容与错误，不把随机编号算进去。
  String get contentFingerprint {
    final doc = file;
    final err = error;
    return [
      source.name,
      trimmedText,
      imagePaths.join('|'),
      if (doc != null) '${doc.name}:${doc.path}:${doc.mimeType ?? ''}',
      if (err != null) '${err.code}:${err.message}',
    ].join('\u0000');
  }
}

/// 分享插件通过草稿门面提交材料时的写入类型。
const shareMaterialDraftWriteType = 'material_draft';

/// 「分享到知新」插件清单；声明提交材料草稿的权限。
const shareIntakeManifest = PluginManifest(
  id: 'share-intake',
  name: '分享到知新',
  version: '1.0.0',
  description: '接收其他应用分享或拖入的文字、文档与题目图片，带入新讨论或保存为学习材料。',
  kind: PluginKind.capability,
  permissions: PluginPermissions(writeTypes: [shareMaterialDraftWriteType]),
);

/// 第一方能力插件：系统分享与分屏拖拽入口。
///
/// 插件本身保持纯 Dart，不直接接触平台通道、界面与数据库；启动后持有运行时
/// 授予的 [PluginAccess]，导入材料时只通过 `submitDraft` 门面走应用服务写入。
class ShareIntakePlugin implements FirstPartyPlugin {
  PluginAccess? _access;

  @override
  PluginManifest get manifest => shareIntakeManifest;

  @override
  Future<void> start(PluginAccess access) async {
    _access = access;
  }

  PluginAccess _requireAccess() {
    final access = _access;
    if (access == null) {
      throw StateError('插件「${manifest.name}」尚未启动');
    }
    return access;
  }

  /// 通过提交草稿门面把分享正文保存为单页材料，返回新建材料编号。
  Future<String> importAsMaterial({
    required String title,
    required String content,
    String? sourceRef,
    String? goalId,
    int? expectedEpoch,
  }) {
    return _requireAccess().submitDraft.submit(
      writeType: shareMaterialDraftWriteType,
      draft: {
        'title': title,
        'content': content,
        'sourceRef': ?sourceRef,
        'goalId': ?goalId,
        'expectedEpoch': ?expectedEpoch,
      },
    );
  }

  /// 通过提交草稿门面把按页切分好的纯文本或 Markdown 文档保存为材料。
  Future<String> importPagesAsMaterial({
    required String title,
    required List<MaterialPageDraft> pages,
    String? sourceRef,
    String? goalId,
    int? expectedEpoch,
  }) {
    return _requireAccess().submitDraft.submit(
      writeType: shareMaterialDraftWriteType,
      draft: {
        'title': title,
        'pages': pages,
        'sourceRef': ?sourceRef,
        'goalId': ?goalId,
        'expectedEpoch': ?expectedEpoch,
      },
    );
  }

  /// 通过提交草稿门面把解析后的 Word 文档保存为材料（含原文件与片段）。
  Future<String> importDocxAsMaterial({
    required String title,
    required DocxImport document,
    String? goalId,
    int? expectedEpoch,
  }) {
    return _requireAccess().submitDraft.submit(
      writeType: shareMaterialDraftWriteType,
      draft: {
        'title': title,
        'docx': document,
        'goalId': ?goalId,
        'expectedEpoch': ?expectedEpoch,
      },
    );
  }
}
