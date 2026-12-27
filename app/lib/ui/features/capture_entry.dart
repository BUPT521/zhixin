import 'dart:io';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app_scope.dart';
import '../../domain/rules/attachments.dart';
import '../shared/image_preview.dart';
import 'navigation.dart';
import 'question_crop_page.dart'
    show CropSubject, shrinkCaptureImage, resizeSharedPhoto;
export 'question_crop_page.dart' show CropSubject;
import '../design/theme.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_toast.dart';

/// 一次最多添加几张题目图片；讨论、首页提问与“贴一道题”共用这一个上限。
const int kCaptureLimit = 2;

/// 一次作答最多带几张图片（清单 B6）：手写多页时要比题图多留几张。
///
/// 作答图片随草稿一起保存，同样走框选与压缩；上限只限制一次作答，不限制整个
/// 题库保存过的图片总数。
const int kAnswerImageLimit = 4;

/// 首页提问、讨论页与“贴一道题”共用的图片录入：取图、框选、存图与缩略图。
///
/// 三个入口原来各写一遍，尺寸与压缩参数容易走偏；统一放在这里之后，
/// 换入口也不会换掉保存位置与文件命名。
Future<XFile?> pickCaptureImage(ImageSource source) {
  return ImagePicker().pickImage(
    source: source,
    maxWidth: 2048,
    maxHeight: 2048,
    imageQuality: 90,
  );
}

/// 题图默认框出一道题，作答默认保留整页。取消框选等于放弃这张图。
///
/// 取图尺寸放到 2048 是因为框选之后只留一小块，留出余量才不至于把小题目
/// 裁成模糊的图；真正写进记录的图片仍压到长边 1600 以内。
/// 相机拍糊了可以在框选页直接重拍，回到预览再按一次快门，换下来的旧图删掉。
Future<XFile?> pickQuestionImage(
  BuildContext context,
  ImageSource source, {
  CropSubject subject = CropSubject.question,
}) async {
  // 相机可能走应用内预览，也可能交给系统相机；设置只影响相机，相册不变。
  final systemCamera =
      source == ImageSource.camera && await _usesSystemCamera(context);
  if (!context.mounted) return null;
  final first = await captureQuestionShot(
    context,
    source,
    useSystemCamera: systemCamera,
  );
  if (first == null) return null;
  var picked = first;
  try {
    while (true) {
      final tempDir = await getTemporaryDirectory();
      if (!context.mounted) return null;
      final result = await openQuestionCrop(
        context,
        sourcePath: picked.path,
        outputDir: tempDir.path,
        allowRetake: source == ImageSource.camera,
        subject: subject,
      );
      if (result == null) return null;
      if (!result.retake) return XFile(result.path!);
      if (!context.mounted) return null;
      final next = await captureQuestionShot(
        context,
        source,
        useSystemCamera: systemCamera,
      );
      // 重拍时退出相机，回到原来那张继续框选，不再多问一次。
      if (next == null) continue;
      await deleteTemporaryCapture(picked.path);
      picked = next;
    }
  } finally {
    // 原图是取图组件写进缓存的全尺寸副本，框选之后不再需要。
    await deleteTemporaryCapture(picked.path);
  }
}

/// 录题入口共用的取图动作：先查上限，再取图并框选，失败直接给出说明。
///
/// 讨论页与“贴一道题”原先各写一遍“最多两张”的提示与 `captureErrorText`
/// 的收尾；这里只留一处，调用方只在拿到图片时更新自己的列表。返回 null 表示
/// 用户取消或已经达到上限。
Future<XFile?> pickCaptureWithinLimit(
  BuildContext context,
  ImageSource source, {
  required int current,
  int limit = kCaptureLimit,
  CropSubject subject = CropSubject.question,
}) async {
  if (current >= limit) {
    showToast(context, '最多添加 $limit 张图片，请先移除一张');
    return null;
  }
  try {
    return await pickQuestionImage(context, source, subject: subject);
  } catch (error) {
    if (context.mounted) showToast(context, captureErrorText(error));
    return null;
  }
}

/// 写入失败时清掉已经存进图片目录、但没有被记录引用的图片。
///
/// 图片先于记录写进目录，记录没有写成时它们没有引用；删不掉也不替代原来的
/// 失败说明，后续启动仍会回收失去引用的图片。
Future<void> discardCapturedImages(
  AppScopeState scope,
  Iterable<String> storedNames,
) async {
  if (storedNames.isEmpty) return;
  final filesDir = scope.paths.filesDir;
  for (final name in storedNames) {
    final path = resolveAttachment(filesDir, name);
    if (path.isEmpty) continue;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 清理失败只多占一点空间，发送或保存的错误说明照常给出。
    }
  }
}

/// 设置里选了系统相机就交给取图组件，否则用应用内预览。
Future<bool> _usesSystemCamera(BuildContext context) async {
  try {
    return await AppScope.of(context).settings.edit.useSystemCamera();
  } catch (_) {
    // 设置读不出来就按应用内相机走，取图本身不受影响。
    return false;
  }
}

const _cameraChannel = MethodChannel('com.zhixin.app/study');

/// Android 从应用详情进入权限设置，其他平台尝试系统设置链接。
Future<bool> openCameraSettings() async {
  if (defaultTargetPlatform == TargetPlatform.android) {
    return await _cameraChannel.invokeMethod<bool>('cameraSettings') ?? false;
  }
  return launchUrl(Uri.parse('app-settings:'));
}

/// 主动拍照时可改选相册，恢复预览时只检查现有授权。
Future<ImageSource?> prepareCamera({bool checkOnly = false}) async {
  if (defaultTargetPlatform != TargetPlatform.android) {
    return ImageSource.camera;
  }
  final choice = await _cameraChannel.invokeMethod<String>(
    'prepareCamera',
    checkOnly,
  );
  return switch (choice) {
    'camera' => ImageSource.camera,
    'gallery' => ImageSource.gallery,
    _ => null,
  };
}

/// 应用内相机给的是传感器最高分辨率的原图，先压到取图上限再交给框选页，
/// 否则一张 1200 万像素的照片光是预览就要几十 MB 内存。系统相机由设置决定，
/// 它已经把图压到 2048 以内，不用再压一次。
Future<XFile?> captureQuestionShot(
  BuildContext context,
  ImageSource source, {
  bool useSystemCamera = false,
}) async {
  if (source != ImageSource.camera) return pickCaptureImage(source);
  final choice = await prepareCamera();
  if (!context.mounted || choice == null) return null;
  if (choice == ImageSource.gallery || useSystemCamera) {
    return pickCaptureImage(choice);
  }
  final shot = await openCameraCapture(context);
  if (shot == null) return null;
  try {
    final shrunk = await shrinkCaptureImage(await shot.readAsBytes());
    final tempDir = await getTemporaryDirectory();
    final target = File(
      p.join(tempDir.path, 'shot-${DateTime.now().millisecondsSinceEpoch}.jpg'),
    );
    await target.writeAsBytes(shrunk, flush: true);
    await deleteTemporaryCapture(shot.path);
    return XFile(target.path);
  } catch (_) {
    // 压不小就直接用原图，框选与保存照常进行。
    return shot;
  }
}

/// 仅处理宿主复制的分享文件。材料仍保存分享原图，对话将发送副本用作附件。
Future<String> sharedUploadPath(String path) async {
  try {
    final source = File(path);
    if (await source.length() > 32 * 1024 * 1024) return path;
    final bytes = await resizeSharedPhoto(await source.readAsBytes());
    if (bytes == null) return path;
    final dir = await getTemporaryDirectory();
    final target = File(
      p.join(dir.path, 'shared-${DateTime.now().microsecondsSinceEpoch}.jpg'),
    );
    await target.writeAsBytes(bytes, flush: true);
    return target.path;
  } catch (_) {
    return path;
  }
}

/// 删除缓存目录里的取图副本；不在缓存目录的路径一律不动。
///
/// 取图组件把相机与相册的图片复制进缓存，框选页也把裁剪结果写在这里；
/// 存进记录之后这些副本不再有用，留着会让缓存目录随拍照次数增长。
Future<void> deleteTemporaryCapture(String path) async {
  try {
    final temp = p.canonicalize((await getTemporaryDirectory()).path);
    final target = p.canonicalize(path);
    if (!p.isWithin(temp, target)) return;
    final file = File(target);
    if (!await file.exists()) return;
    try {
      await file.delete();
    } on FileSystemException catch (error) {
      // Windows 上缩略图可能仍在读取副本，遇到共享冲突或拒绝访问时短暂重试一次。
      final code = error.osError?.errorCode;
      if (!Platform.isWindows || (code != 32 && code != 5)) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await file.delete();
    }
  } catch (_) {
    // 删不掉只多占一点缓存，不影响已经保存的记录。
  }
}

/// 取图失败时给用户看的说明。
///
/// 平台异常里的错误码是英文，直接显示等于没说；相机与相册的失败大多来自
/// 权限与硬件，用户能做的只有去系统设置放行，或者改从相册选一张。其余错误
/// 不显示平台原文，只说可以换一张再试。
String captureErrorText(Object error) {
  if (error is! PlatformException) {
    return '这张图片没有读取成功，可以换一张再试。';
  }
  return switch (error.code) {
    'camera_access_denied' => '没有相机权限，可以从相册选择图片，或在系统设置中允许知新拍照。',
    'photo_access_denied' => '没有相册权限，可以改用拍照，或在系统设置中允许知新读取图片。',
    'no_available_camera' => '这台设备没有可用的相机，可以从相册选择图片。',
    'already_active' => '相机或相册还没有关闭，请先完成当前这一步。',
    'invalid_image' => '这张图片读不出来，换一张再试。',
    _ => '这张图片没有读取成功，可以换一张再试。',
  };
}

/// 把选好的图片存进应用图片目录，返回可以写进记录的文件名。
///
/// 单张存不进去时跳过，其余图片与文字仍然继续；调用方按返回的数量决定提示。
Future<List<String>> persistCaptureImages(
  List<XFile> photos,
  String imagesDir, {
  String prefix = 'q',
}) async {
  if (photos.isEmpty) return const [];
  final dir = Directory(imagesDir);
  await dir.create(recursive: true);
  final names = <String>[];
  for (var index = 0; index < photos.length; index++) {
    final name = '$prefix-${DateTime.now().millisecondsSinceEpoch}-$index.jpg';
    final target = '${dir.path}/$name';
    try {
      await photos[index].saveTo(target);
      names.add(name);
    } catch (_) {
      // 这张存不进去就不带上，剩下的照常保存。
      try {
        final partial = File(target);
        if (await partial.exists()) await partial.delete();
      } catch (_) {
        // 启动时还会回收没有记录引用的图片。
      }
    }
  }
  return names;
}

/// 记录写成功之后，删掉还在缓存里的取图副本。
///
/// 保存失败时调用方要留着这些文件重试，所以不放进 [persistCaptureImages]。
Future<void> deleteTemporaryCaptures(Iterable<XFile> photos) async {
  for (final photo in photos) {
    await deleteTemporaryCapture(photo.path);
  }
}

/// 拍照和相册直接并列，避免先点一次“添加图片”。
class CaptureButtons extends StatelessWidget {
  const CaptureButtons({
    super.key,
    required this.onPick,
    this.keyPrefix = 'capture',
    this.compact = false,
  });

  final ValueChanged<ImageSource>? onPick;
  final String keyPrefix;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    Widget button(ImageSource source, IconData icon, String label, String id) {
      final key = ValueKey('$keyPrefix-$id');
      final pick = onPick == null ? null : () => onPick!(source);
      if (compact) {
        return ZhixinIconButton(
          key: key,
          icon: icon,
          tooltip: label,
          onPressed: pick,
          variant: forui.FButtonVariant.secondary,
        );
      }
      return Expanded(
        child: forui.FButton(
          key: key,
          variant: source == ImageSource.camera
              ? forui.FButtonVariant.primary
              : forui.FButtonVariant.secondary,
          mainAxisSize: MainAxisSize.max,
          onPress: pick,
          prefix: Icon(icon),
          child: Text(label),
        ),
      );
    }

    return Row(
      mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
      spacing: context.zhixin.space.sm,
      children: [
        button(ImageSource.camera, FLucideIcons.camera, '拍照', 'take-photo'),
        button(ImageSource.gallery, FLucideIcons.images, '相册', 'pick-gallery'),
      ],
    );
  }
}

/// 录入区里的图片缩略图；点叉号移除一张。
class CapturePhotoStrip extends StatelessWidget {
  const CapturePhotoStrip({
    super.key,
    required this.photos,
    required this.onRemove,
    this.size = 56,
    this.keyPrefix = 'capture',
    this.label,
    this.actions = const [],
  });

  final List<XFile> photos;
  final ValueChanged<int>? onRemove;
  final double size;
  final String keyPrefix;
  final String? label;
  final List<Widget> actions;

  /// 44 点的移除热区最多盖住 26 点，不覆盖最小 56 点缩略图的中心。
  static const double _overhang = 18;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: theme.space.sm,
      runSpacing: theme.space.sm,
      children: [
        for (var index = 0; index < photos.length; index++)
          SizedBox(
            width: size + _overhang,
            height: size + _overhang,
            child: Stack(
              children: [
                Positioned(
                  left: 0,
                  top: _overhang,
                  child: Semantics(
                    key: ValueKey('$keyPrefix-image-$index'),
                    image: true,
                    label: label == null ? '已选图片 ${index + 1}' : '查看$label',
                    button: true,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () =>
                          showImagePreview(context, photos[index].path),
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          color: theme.colors.surfaceContainerHigh,
                          shape: RoundedSuperellipseBorder(
                            borderRadius: theme.radius.control,
                          ),
                        ),
                        child: ImageThumbnail(
                          path: photos[index].path,
                          width: size,
                          height: size,
                        ),
                      ),
                    ),
                  ),
                ),
                if (onRemove case final remove?)
                  Positioned(
                    top: 0,
                    right: 0,
                    child: ThumbnailRemoveButton(
                      key: ValueKey('$keyPrefix-image-remove-$index'),
                      label: label == null ? '移除图片' : '移除$label',
                      onPressed: () => remove(index),
                    ),
                  ),
              ],
            ),
          ),
        for (final action in actions)
          Padding(
            padding: const EdgeInsets.only(top: _overhang / 2),
            child: action,
          ),
      ],
    );
  }
}
