import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_your_image/crop_your_image.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'capture_entry.dart' show deleteTemporaryCapture;
import '../shared/failure_feedback.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

/// 取图之后让用户框住一道题，只保存框内的区域。
///
/// 系统图片选择器只提供预览，不能往里加框选；这一步放在取图之后、存图之前，
/// 首页提问、讨论页与「贴一道题」共用同一个页面。框选交互使用
/// `crop_your_image` 的 [Crop]，裁剪与编码在它自己的 compute 里完成；相机拍糊
/// 时不必退出重来，点底栏的重拍回到相机换一张。
class QuestionCropPage extends StatefulWidget {
  const QuestionCropPage({
    super.key,
    required this.sourcePath,
    required this.outputDir,
    this.allowRetake = false,
  });

  /// 系统选择器返回的原图路径。
  final String sourcePath;

  /// 裁剪结果写在这个目录里；它属于系统缓存，由系统按需清理。
  final String outputDir;

  /// 是否给出重拍入口；从相册选的图片没有可重拍的相机，传 false。
  final bool allowRetake;

  @override
  State<QuestionCropPage> createState() => _QuestionCropPageState();
}

/// 框选页的结束方式：确认裁剪后给出文件路径，点重拍时要求再拍一张，放弃时为 null。
class QuestionCropResult {
  const QuestionCropResult.confirmed(this.path) : retake = false;

  const QuestionCropResult.retake() : path = null, retake = true;

  /// 裁剪结果文件的路径，只在 [retake] 为 false 时存在。
  final String? path;

  final bool retake;
}

/// 裁剪页接收结果后才移交文件；写入失败或页面已退出时只清理这次新建的缓存副本。
Future<void> saveQuestionCrop(
  String outputDir,
  Uint8List bytes, {
  required bool Function(String path) deliver,
}) async {
  final name = 'crop-${DateTime.now().microsecondsSinceEpoch}.jpg';
  final target = File(p.join(outputDir, name));
  await target.create(recursive: true, exclusive: true);
  var delivered = false;
  try {
    await target.writeAsBytes(bytes, flush: true);
    delivered = deliver(target.path);
  } finally {
    if (!delivered) await deleteTemporaryCapture(target.path);
  }
}

class _QuestionCropPageState extends State<QuestionCropPage> {
  final CropController _controller = CropController();

  Uint8List? _bytes;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final bytes = await File(widget.sourcePath).readAsBytes();
      if (!mounted) return;
      setState(() => _bytes = bytes);
    } catch (error, stack) {
      if (!mounted) return;
      setState(
        () => _error = describeFailure(
          context,
          error,
          stack,
          action: '读取这张图片',
          kind: 'question_crop_read',
          kept: '原图还在',
          next: '可以重新拍一张或换一张',
        ),
      );
    }
  }

  Future<void> _confirm() async {
    if (_bytes == null || _saving) return;
    ZhixinHaptics.light();
    setState(() => _saving = true);
    _controller.crop();
  }

  bool _canFinishCrop() {
    if (!mounted) return false;
    if (ModalRoute.of(context)?.isCurrent != false) return true;
    // 页面被另一层覆盖时不退出上层，返回框选页后仍能重新保存。
    if (_saving) setState(() => _saving = false);
    return false;
  }

  Future<void> _onCropped(CropResult result) async {
    if (!_canFinishCrop()) return;
    switch (result) {
      case CropSuccess(:final croppedImage):
        try {
          final bytes = await _finalize(croppedImage);
          if (bytes.isEmpty) throw const FormatException('裁剪结果为空');
          if (!_canFinishCrop()) return;
          await saveQuestionCrop(
            widget.outputDir,
            bytes,
            deliver: (path) {
              if (!_canFinishCrop()) return false;
              Navigator.of(context).pop(QuestionCropResult.confirmed(path));
              return true;
            },
          );
        } catch (error) {
          if (!mounted || !_canFinishCrop()) return;
          setState(() => _saving = false);
          debugPrint('题目图片裁剪失败：$error');
          showToast(context, '裁剪失败，可以再试一次或者取消');
        }
      case CropFailure(:final cause):
        if (!mounted) return;
        setState(() => _saving = false);
        debugPrint('题目图片裁剪失败：$cause');
        showToast(context, '裁剪失败，可以再试一次或者取消');
    }
  }

  /// 统一裁剪结果的格式：JPEG、长边不超过 1600，写进记录的文件大小可控。
  static Future<Uint8List> _finalize(Uint8List source) =>
      shrinkCaptureImage(source, maxSide: 1600, quality: 88);

  /// 退出框选页回到相机；取图与再次进入框选由调用方接着完成。
  void _retake() {
    Navigator.of(context).pop(const QuestionCropResult.retake());
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      safeBottom: false,
      header: ZhixinHeader(
        title: const Text('框选题目'),
        prefixes: [
          ZhixinHeaderAction(
            key: const ValueKey('question-crop-cancel'),
            tooltip: '放弃这张图',
            icon: FLucideIcons.x,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(
                theme.space.page,
                theme.space.xs,
                theme.space.page,
                theme.space.sm,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  widget.allowRetake
                      ? '拖动四角框住一道题，框外的部分不会保存；拍糊了点底栏的重拍。'
                      : '拖动四角框住一道题，框外的部分不会保存。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.page,
                  0,
                  theme.space.page,
                  theme.space.md,
                ),
                child: ZhixinHero(
                  tag: ZhixinHeroTags.image(widget.sourcePath),
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: theme.colors.card,
                      borderRadius: theme.radius.card,
                      border: Border.all(color: theme.colors.outlineVariant),
                    ),
                    child: _stage(theme),
                  ),
                ),
              ),
            ),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _stage(ZhixinTheme theme) {
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: EdgeInsets.symmetric(horizontal: theme.space.xl),
          child: InlineNotice(
            message: _error!,
            onRetry: () => Navigator.of(context).pop(),
            retryLabel: '返回',
          ),
        ),
      );
    }
    final bytes = _bytes;
    if (bytes == null) {
      return const PageLoading();
    }
    return Crop(
      image: bytes,
      controller: _controller,
      onCropped: _onCropped,
      interactive: true,
      baseColor: theme.colors.card,
      maskColor: const Color(0x73000000),
      progressIndicator: const forui.FCircularProgress(),
    );
  }

  /// 底栏：重拍与确认是这一页唯一的两个动作，放弃只留标题栏的 X。
  ///
  /// 底部包一层 [SafeArea]：手势条或 Home 条不能压住“使用这张图”。
  Widget _footer() {
    final theme = context.zhixin;
    return ZhixinToastClearance(
      child: SafeArea(
        key: const ValueKey('question-crop-footer'),
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.page,
            0,
            theme.space.page,
            theme.space.md,
          ),
          child: Row(
            children: [
              if (widget.allowRetake) ...[
                Expanded(
                  child: forui.FButton(
                    key: const ValueKey('question-crop-retake'),
                    variant: forui.FButtonVariant.secondary,
                    mainAxisSize: MainAxisSize.min,
                    onPress: _saving || _bytes == null ? null : _retake,
                    prefix: const Icon(FLucideIcons.camera),
                    child: const Text('重拍'),
                  ),
                ),
                SizedBox(width: theme.space.md),
              ],
              Expanded(
                child: forui.FButton(
                  key: const ValueKey('question-crop-confirm'),
                  mainAxisSize: MainAxisSize.min,
                  onPress: _saving || _bytes == null ? null : _confirm,
                  prefix: _saving
                      ? const forui.FCircularProgress(
                          size: forui.FCircularProgressSizeVariant.sm,
                        )
                      : const Icon(FLucideIcons.check),
                  child: const Text('使用这张图'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 把相机原图压到长边 [maxSide] 以内，作为框选页的输入。
///
/// 应用内相机按传感器能给的最高分辨率出图，整张解码要几十 MB；框选只留一小块，
/// 先压到取图上限，后面的预览、裁剪与保存都不至于占满内存。Android 与 iOS 走
/// `flutter_image_compress` 的平台实现，解码、缩放与 JPEG 编码都在原生层完成
/// （ADR-0113）；桌面与测试进程没有平台实现，退回包内的纯 Dart 解码。
Future<Uint8List> shrinkCaptureImage(
  Uint8List source, {
  int maxSide = 2048,
  int quality = 90,
}) {
  if (!_usesPlatformCompressor) {
    return Isolate.run(
      () => _shrinkJpeg(source, maxSide: maxSide, quality: quality),
    );
  }
  return _shrinkOnPlatform(source, maxSide: maxSide, quality: quality);
}

/// 平台实现只在 Android 与 iOS 注册，其余平台拿到的是
/// [UnsupportedFlutterImageCompress]；没有注册时继续走纯 Dart 解码，测试与
/// 桌面调试图才跑得通。
bool get _usesPlatformCompressor =>
    FlutterImageCompressPlatform.instance is! UnsupportedFlutterImageCompress;

/// 平台压缩：读出编码尺寸算出目标尺寸，再让插件按目标尺寸缩放并编码为 JPEG。
///
/// 插件的 `minWidth`、`minHeight` 是输出尺寸的下界，只给一个下界时短边贴住
/// 下界、长边反而超出上限，所以两者都按原图比例算出来再传。EXIF 旋转由插件
/// 自动校正，读到的宽高与它旋转后的方向一致，传进去的下界正好落在成图上。
Future<Uint8List> _shrinkOnPlatform(
  Uint8List source, {
  required int maxSide,
  required int quality,
}) async {
  final size = await _encodedSize(source);
  final target = captureTargetSize(size.width, size.height, maxSide);
  final compressed = await FlutterImageCompress.compressWithList(
    source,
    minWidth: target.width,
    minHeight: target.height,
    quality: quality,
    format: CompressFormat.jpeg,
  );
  if (compressed.isEmpty) throw const FormatException('图片压缩结果为空');
  return compressed;
}

/// 按长边上限算输出尺寸：保持原图比例，长边落在 [maxSide]，长边不超上限时不放大。
({int width, int height}) captureTargetSize(
  int width,
  int height,
  int maxSide,
) {
  final longest = math.max(width, height);
  if (longest <= maxSide) return (width: width, height: height);
  final scale = maxSide / longest;
  return (
    width: math.max(1, (width * scale).round()),
    height: math.max(1, (height * scale).round()),
  );
}

/// 读编码后的宽高：只解析文件头，不把整张图解码成像素。
Future<({int width, int height})> _encodedSize(Uint8List source) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(source);
  try {
    final ui.ImageDescriptor descriptor;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
    } catch (_) {
      throw const FormatException('图片无法解码');
    }
    try {
      return (width: descriptor.width, height: descriptor.height);
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

Uint8List _shrinkJpeg(
  Uint8List source, {
  required int maxSide,
  required int quality,
}) {
  final decoded = img.decodeImage(source);
  if (decoded == null) throw const FormatException('图片无法解码');
  var shrunk = decoded;
  final longest = math.max(shrunk.width, shrunk.height);
  if (longest > maxSide) {
    shrunk = shrunk.width >= shrunk.height
        ? img.copyResize(shrunk, width: maxSide)
        : img.copyResize(shrunk, height: maxSide);
  }
  return img.encodeJpg(shrunk, quality: quality);
}
