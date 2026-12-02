/// 第一方能力插件「分享到知新」：接收系统分享来的纯文本或图片路径，通过
/// [PluginAccess.submitDraft] 提交材料草稿，或交给讨论页带入新讨论。
library;

import '../runtime/plugin.dart';
import '../runtime/plugin_access.dart';
import '../runtime/plugin_manifest.dart';

/// 一次系统分享带来的内容：纯文本或本地图片路径列表。
class SharePayload {
  const SharePayload({this.text, this.imagePaths = const []});

  final String? text;
  final List<String> imagePaths;

  String get trimmedText => text?.trim() ?? '';
  bool get hasText => trimmedText.isNotEmpty;
  bool get hasImages => imagePaths.isNotEmpty;
  bool get isEmpty => !hasText && !hasImages;
}

/// 分享插件通过草稿门面提交材料时的写入类型。
const shareMaterialDraftWriteType = 'material_draft';

/// 「分享到知新」插件清单；声明提交材料草稿的权限。
const shareIntakeManifest = PluginManifest(
  id: 'share-intake',
  name: '分享到知新',
  version: '1.0.0',
  description: '接收其他应用分享的文字或题目图片，带入新讨论或保存为学习材料。',
  kind: PluginKind.capability,
  permissions: PluginPermissions(writeTypes: [shareMaterialDraftWriteType]),
);

/// 第一方能力插件：系统分享入口。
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

  /// 通过提交草稿门面把分享正文保存为材料，返回新建材料编号。
  Future<String> importAsMaterial({
    required String title,
    required String content,
    String? sourceRef,
    String? goalId,
  }) {
    final access = _access;
    if (access == null) {
      throw StateError('插件「${manifest.name}」尚未启动');
    }
    return access.submitDraft.submit(
      writeType: shareMaterialDraftWriteType,
      draft: {
        'title': title,
        'content': content,
        'sourceRef': ?sourceRef,
        'goalId': ?goalId,
      },
    );
  }
}
