import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_scope.dart';
import 'attachment_entry.dart';
import 'capture_entry.dart';

/// 讨论页输入区待发送的内容：图片、正在取图的状态与存图，文件则存成材料带入。
///
/// 页面原来把“最多两张”、取图失败说明、存图之后的部分失败提示都写在 State 里；
/// 现在收进一个普通控制器，取图上限与失败说明走 `capture_entry.dart` 的同一入口，
/// 文件走 `attachment_entry.dart`，页面只把列表画成缩略图。
class DiscussionAttachments {
  DiscussionAttachments({required this.onChanged});

  /// 列表或取图状态变了让页面重建。
  final VoidCallback onChanged;

  List<XFile> picked = const [];
  bool picking = false;

  /// 输入区主动选择的整份文件与从查找结果带入的单页分开保存。
  final documents = <String>{};
  void addSource(String materialId) {
    if (materialId.trim().isNotEmpty) documents.add(materialId);
  }

  void removeSource(String materialId) {
    if (documents.remove(materialId)) onChanged();
  }

  /// 正在选文件、存材料；与取图分开，两个入口不能同时开。
  bool pickingDocument = false;

  bool get busy => picking || pickingDocument;

  /// 进页面时首页已经取好的图片：只摆进输入区，等用户确认后再发。
  void adopt(List<XFile> images) => picked = [...images];

  void removeAt(int index) {
    picked = [
      for (var i = 0; i < picked.length; i++)
        if (i != index) picked[i],
    ];
    onChanged();
  }

  void clear() => picked = const [];

  /// 选来源：图片取一张放进待发列表，文件存成材料并带入这一次提问。
  Future<void> choose(BuildContext context) async {
    if (busy) return;
    final choice = await chooseAttachment(context);
    if (choice == null || !context.mounted) return;
    switch (choice) {
      case PhotoAttachment(:final source):
        await pick(context, source);
      case DocumentAttachment():
        await addDocument(context);
    }
  }

  Future<void> pick(BuildContext context, ImageSource source) async {
    if (picking) return;
    picking = true;
    onChanged();
    try {
      final image = await pickCaptureWithinLimit(
        context,
        source,
        current: picked.length,
      );
      if (image != null && context.mounted) picked = [...picked, image];
    } finally {
      picking = false;
      if (context.mounted) onChanged();
    }
  }

  /// 选一个文档存成材料，并带入这条讨论的这一次提问。
  ///
  /// 文件不随问题整份发送，问题写入后清除本轮来源；顶部的“已加入来源”
  /// 由当前讨论的输入区重画，因此这里只通知页面重建一次。
  Future<void> addDocument(BuildContext context) async {
    if (pickingDocument) return;
    pickingDocument = true;
    onChanged();
    try {
      final id = await importDocumentAttachment(context);
      if (id != null && context.mounted) addSource(id);
    } finally {
      pickingDocument = false;
      if (context.mounted) onChanged();
    }
  }

  /// 把选好的图片存进应用图片目录，返回可以写进记录的文件名。
  ///
  /// 调用方核对数量，缺图时清理已写入的副本并保留原图供重试。
  Future<List<String>> persist(AppScopeState scope) async {
    if (picked.isEmpty) return const [];
    final paths = await persistCaptureImages(
      picked,
      scope.paths.imagesDir,
      prefix: 'm',
    );
    return paths;
  }
}
