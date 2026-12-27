import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crop_your_image/crop_your_image.dart';
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../domain/rules/attachments.dart';
import 'capture_entry.dart' show deleteTemporaryCapture;
import '../shared/failure_feedback.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

enum CropSubject { question, answer, material }

/// 题图默认框出一道题，作答和材料默认保留整页。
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
    this.subject = CropSubject.question,
  });

  /// 系统选择器返回的原图路径。
  final String sourcePath;

  /// 裁剪结果写在这个目录里；它属于系统缓存，由系统按需清理。
  final String outputDir;

  /// 是否给出重拍入口；从相册选的图片没有可重拍的相机，传 false。
  final bool allowRetake;

  /// 作答过程可能写满纸面，默认保留四边，调整后才裁剪。
  final CropSubject subject;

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
  static const double _stagePadding = 18;
  static const Color _lightStageColor = Color(0xFF1A1B1E);
  static const Color _darkStageColor = Color(0xFF141518);
  static const Color _maskColor = Color(0x99000000);

  final CropController _controller = CropController();
  final ValueNotifier<bool> _adjusting = ValueNotifier<bool>(false);

  Uint8List? _bytes;
  String? _error;
  bool _saving = false;
  bool _cropReady = false;
  bool _hasAdjusted = false;
  Size _stageSize = Size.zero;
  Rect? _lastImageRect;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _adjusting.dispose();
    super.dispose();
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
          next: '可以重新拍一张或换一张',
        ),
      );
    }
  }

  /// 初始框选范围保留原图自然比例并内缩一小圈，避免像包默认那样强行切成
  /// 1:1 正方形或让四角拖拽柄紧贴画布边缘。
  Rect _initialCropRect(Rect viewportRect, Rect imageRect) {
    if (widget.subject != CropSubject.question) return imageRect;
    final dx = (imageRect.width * 0.06).clamp(
      0.0,
      math.min(20.0, imageRect.width * 0.15),
    );
    final dy = (imageRect.height * 0.06).clamp(
      0.0,
      math.min(20.0, imageRect.height * 0.15),
    );
    final rect = Rect.fromLTRB(
      imageRect.left + dx,
      imageRect.top + dy,
      imageRect.right - dx,
      imageRect.bottom - dy,
    );
    // 极端长条图或极小图低于最小可拖尺寸时回退为整张图，避免负宽或无法拖动。
    if (rect.width < 40 || rect.height < 40) return imageRect;
    return rect;
  }

  void _onStatusChanged(CropStatus status) {
    if (!mounted) return;
    if (status == CropStatus.ready && !_cropReady) {
      setState(() => _cropReady = true);
    }
  }

  void _onImageMoved(Rect imageRect) {
    _lastImageRect = imageRect;
  }

  void _onMoved(Rect cropRect, Rect _) {
    final imageRect = _lastImageRect;
    if (!mounted || imageRect == null || _stageSize.isEmpty) return;
    final initial = _initialCropRect(Offset.zero & _stageSize, imageRect);
    final adjusted =
        (cropRect.left - initial.left).abs() > 1.0 ||
        (cropRect.top - initial.top).abs() > 1.0 ||
        (cropRect.right - initial.right).abs() > 1.0 ||
        (cropRect.bottom - initial.bottom).abs() > 1.0;
    if (adjusted != _hasAdjusted) {
      setState(() => _hasAdjusted = adjusted);
    }
  }

  void _setAdjusting(bool value) {
    if (_adjusting.value == value || !mounted) return;
    _adjusting.value = value;
  }

  void _resetCrop() {
    final bytes = _bytes;
    if (bytes == null || !_cropReady || _saving || !_hasAdjusted) return;
    ZhixinHaptics.light();
    _controller.image = bytes;
    if (_hasAdjusted) setState(() => _hasAdjusted = false);
  }

  Future<void> _confirm() async {
    final bytes = _bytes;
    if (bytes == null || _saving) return;
    ZhixinHaptics.light();
    setState(() => _saving = true);
    if (widget.subject != CropSubject.question && !_hasAdjusted) {
      await _saveImage(bytes);
      return;
    }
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
        await _saveImage(croppedImage);
      case CropFailure(:final cause):
        if (!mounted) return;
        setState(() => _saving = false);
        debugPrint('题目图片裁剪失败：$cause');
        showToast(context, '裁剪失败，可以再试一次或者取消');
    }
  }

  Future<void> _saveImage(Uint8List source) async {
    try {
      final bytes = await _finalize(source);
      if (bytes.isEmpty) throw const FormatException('图片处理结果为空');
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
      debugPrint('图片保存失败：$error');
      showToast(
        context,
        widget.subject != CropSubject.question
            ? '图片保存失败，可以再试一次或者取消'
            : '裁剪失败，可以再试一次或者取消',
      );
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
    final light = context.isLight;
    final stageColor = light ? _lightStageColor : _darkStageColor;
    final hasError = _error != null;

    return DetailScaffold(
      safeBottom: false,
      header: ZhixinHeader(
        title: Text(switch (widget.subject) {
          CropSubject.question => '框选题目',
          CropSubject.answer => '框选作答',
          CropSubject.material => '框选材料',
        }),
        prefixes: [
          ZhixinHeaderAction(
            key: const ValueKey('question-crop-cancel'),
            tooltip: '放弃这张图',
            icon: FLucideIcons.x,
            onPressed: _saving ? null : () => Navigator.of(context).pop(),
          ),
        ],
        actions: [
          ZhixinHeaderAction(
            key: const ValueKey('question-crop-reset'),
            tooltip: '还原框选范围',
            icon: FLucideIcons.rotateCcw,
            onPressed: !_saving && _cropReady && _hasAdjusted
                ? _resetCrop
                : null,
          ),
        ],
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _hintStrip(theme),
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
                  child: hasError
                      ? _errorStage(theme)
                      : _darkroomStage(theme, stageColor, light: light),
                ),
              ),
            ),
            _footer(),
          ],
        ),
      ),
    );
  }

  Widget _hintStrip(ZhixinTheme theme) {
    final label = widget.subject == CropSubject.material
        ? '默认保留整页，拖动四角可裁剪。'
        : widget.subject == CropSubject.answer
        ? '默认保留整页，拖动四角可只保留作答部分。'
        : widget.allowRetake
        ? '拖动四角框住一道题，拍糊了可点重拍。'
        : '拖动四角框住一道题，也可拖动框内移动。';
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        theme.space.xs,
        theme.space.page,
        theme.space.sm + 2,
      ),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              FLucideIcons.scan,
              size: 14,
              color: theme.colors.onSurfaceVariant,
            ),
            SizedBox(width: theme.space.xs + 2),
            Flexible(
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: theme.text.caption.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorStage(ZhixinTheme theme) => Center(
    child: SingleChildScrollView(
      padding: EdgeInsets.symmetric(horizontal: theme.space.sm),
      child: InlineNotice(
        message: _error!,
        onRetry: () => Navigator.of(context).pop(),
        retryLabel: '返回',
      ),
    ),
  );

  /// 暗房衬底画布：外框衬底色取蒙层与画布色的混合结果，消除内边距一圈的
  /// 明暗接缝；浅色主题下用哑光深灰托出试卷纸面，深色主题下加极细轮廓线与
  /// 纯黑背景分层。内部留出半个手柄宽度的内边距，四角括号拖到图片边缘时不会
  /// 被圆角裁切。
  Widget _darkroomStage(
    ZhixinTheme theme,
    Color stageColor, {
    required bool light,
  }) {
    final outerColor = Color.alphaBlend(_maskColor, stageColor);
    return ClipRSuperellipse(
      key: const ValueKey('question-crop-stage'),
      borderRadius: theme.radius.feature,
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: theme.radius.feature,
            side: light
                ? BorderSide.none
                : BorderSide(
                    color: theme.colors.outlineVariant.withValues(alpha: 0.65),
                    width: 0.75,
                  ),
          ),
        ),
        child: RepaintBoundary(
          child: ColoredBox(
            color: outerColor,
            child: _stageContent(theme, stageColor),
          ),
        ),
      ),
    );
  }

  Widget _stageContent(ZhixinTheme theme, Color stageColor) {
    final bytes = _bytes;
    if (bytes == null) {
      return const PageLoading();
    }
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setAdjusting(true),
      onPointerUp: (_) => _setAdjusting(false),
      onPointerCancel: (_) => _setAdjusting(false),
      child: Padding(
        padding: const EdgeInsets.all(_stagePadding),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final size = Size(
              constraints.maxWidth.roundToDouble(),
              constraints.maxHeight.roundToDouble(),
            );
            _stageSize = size;
            return Crop(
              // `crop_your_image` 2.0.1 的 `_CropEditorState` 没有在尺寸变化时重算
              // `viewportSize`、`imageRect` 和 `cropRect`，保留尺寸键以确保旋转或
              // 改窗后重建编辑器。
              key: ValueKey(size),
              image: bytes,
              controller: _controller,
              onCropped: _onCropped,
              onStatusChanged: _onStatusChanged,
              onImageMoved: _onImageMoved,
              onMoved: _onMoved,
              // 使用 false 以完整呈现整张原图并允许拖动框内平移；
              // `crop_your_image` 开启 interactive 时会在首帧强制 scaleToCover，
              // 裁掉横拍题图的左右两侧并禁用整框拖动。
              interactive: false,
              initialRectBuilder: InitialRectBuilder.withBuilder(
                _initialCropRect,
              ),
              baseColor: stageColor,
              maskColor: _maskColor,
              radius: 0,
              clipBehavior: Clip.none,
              cornerDotBuilder: (_, alignment) =>
                  _CropCornerHandle(alignment: alignment),
              overlayBuilder: (_, _) => _CropFrameOverlay(showGrid: _adjusting),
              progressIndicator: const forui.FCircularProgress(
                style: .delta(
                  iconStyle: .delta(
                    size: PageLoading.diameter,
                    color: Colors.white,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  forui.FButtonStyleDelta _footerButtonStyle(ZhixinTheme theme) =>
      forui.FButtonStyleDelta.delta(
        decoration: .delta([
          .all(
            .shapeDelta(
              shape: const RoundedSuperellipseBorder(
                borderRadius: kCapsuleRadius,
              ),
            ),
          ),
        ]),
        contentStyle: .delta(
          constraints: const BoxConstraints(
            minWidth: ZhixinSpace.controlHeight,
            minHeight: ZhixinSpace.controlHeight,
          ),
          padding: .value(
            EdgeInsets.symmetric(horizontal: theme.space.lg, vertical: 12),
          ),
        ),
      );

  /// 底栏：重拍与确认是这一页唯一的两个动作，放弃只留标题栏的 X。
  ///
  /// 底部包一层 [SafeArea]：手势条或 Home 条不能压住“使用这张图”。字号放大或
  /// 宽度偏窄时改为纵向排列，避免“使用这张图”被截断或横向溢出。
  Widget _footer() {
    final theme = context.zhixin;
    final buttonStyle = _footerButtonStyle(theme);
    final disabled = _saving || _bytes == null;

    final retakeButton = forui.FButton(
      key: const ValueKey('question-crop-retake'),
      variant: forui.FButtonVariant.secondary,
      style: buttonStyle,
      mainAxisSize: MainAxisSize.min,
      onPress: disabled ? null : _retake,
      prefix: const Icon(FLucideIcons.camera),
      child: const Text('重拍', maxLines: 1, overflow: TextOverflow.ellipsis),
    );
    final confirmButton = forui.FButton(
      key: const ValueKey('question-crop-confirm'),
      style: buttonStyle,
      mainAxisSize: MainAxisSize.min,
      onPress: disabled ? null : _confirm,
      prefix: _saving
          ? const forui.FCircularProgress(
              size: forui.FCircularProgressSizeVariant.sm,
            )
          : const Icon(FLucideIcons.check),
      child: const Text('使用这张图', maxLines: 1, overflow: TextOverflow.ellipsis),
    );

    final scaled = MediaQuery.textScalerOf(context).scale(14) > 19;

    return ZhixinToastClearance(
      child: SafeArea(
        key: const ValueKey('question-crop-footer'),
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            theme.space.page,
            theme.space.xs,
            theme.space.page,
            theme.space.md,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stackButtons =
                  widget.allowRetake && (scaled || constraints.maxWidth < 300);
              if (stackButtons) {
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    retakeButton,
                    SizedBox(height: theme.space.sm),
                    confirmButton,
                  ],
                );
              }
              return Row(
                children: [
                  if (widget.allowRetake) ...[
                    Expanded(child: retakeButton),
                    SizedBox(width: theme.space.md),
                  ],
                  Expanded(child: confirmButton),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// 框选框四角的 L 形手柄：底层叠一层半透明深色描边，亮纸面和深桌面下都清晰。
class _CropCornerHandle extends StatelessWidget {
  const _CropCornerHandle({required this.alignment});

  final EdgeAlignment alignment;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: 32,
    child: RepaintBoundary(
      child: CustomPaint(painter: _CropCornerPainter(alignment)),
    ),
  );
}

class _CropCornerPainter extends CustomPainter {
  const _CropCornerPainter(this.alignment);

  final EdgeAlignment alignment;

  static final Path _path = Path()
    ..moveTo(-1.5, 12.5)
    ..lineTo(-1.5, -1.5)
    ..lineTo(12.5, -1.5);
  static final Paint _haloPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 5.5
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = Colors.black.withValues(alpha: 0.36);
  static final Paint _strokePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3.5
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = Colors.white;

  @override
  void paint(Canvas canvas, Size size) {
    final (sx, sy) = switch (alignment) {
      EdgeAlignment.topLeft => (1.0, 1.0),
      EdgeAlignment.topRight => (-1.0, 1.0),
      EdgeAlignment.bottomLeft => (1.0, -1.0),
      EdgeAlignment.bottomRight => (-1.0, -1.0),
    };
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.scale(sx, sy);

    canvas.drawPath(_path, _haloPaint);
    canvas.drawPath(_path, _strokePaint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CropCornerPainter oldDelegate) =>
      oldDelegate.alignment != alignment;
}

/// 框选框内部覆层：静止时只画清晰的白色边框与四边中点短杠，拖动时淡入三分线
/// 辅助对齐题干与横线，不遮挡静止阅读。
class _CropFrameOverlay extends StatefulWidget {
  const _CropFrameOverlay({required this.showGrid});

  final ValueListenable<bool> showGrid;

  @override
  State<_CropFrameOverlay> createState() => _CropFrameOverlayState();
}

class _CropFrameOverlayState extends State<_CropFrameOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _gridOpacity = AnimationController(
    vsync: this,
    value: widget.showGrid.value ? 1.0 : 0.0,
  );
  late final _CropGridPainter _gridPainter = _CropGridPainter(_gridOpacity);
  Duration _duration = Duration.zero;
  Curve _curve = Curves.linear;

  @override
  void initState() {
    super.initState();
    widget.showGrid.addListener(_syncGrid);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final theme = context.zhixin;
    _duration = context.motionOf(theme.motion.fast);
    _curve = theme.motion.move;
    if (_duration == Duration.zero) {
      _gridOpacity
        ..stop()
        ..value = widget.showGrid.value ? 1.0 : 0.0;
    }
  }

  @override
  void didUpdateWidget(covariant _CropFrameOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showGrid != widget.showGrid) {
      oldWidget.showGrid.removeListener(_syncGrid);
      widget.showGrid.addListener(_syncGrid);
      _syncGrid();
    }
  }

  void _syncGrid() {
    final target = widget.showGrid.value ? 1.0 : 0.0;
    if (_duration == Duration.zero) {
      _gridOpacity
        ..stop()
        ..value = target;
      return;
    }
    _gridOpacity.animateTo(target, duration: _duration, curve: _curve);
  }

  @override
  void dispose() {
    widget.showGrid.removeListener(_syncGrid);
    _gridOpacity.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      const RepaintBoundary(child: CustomPaint(painter: _CropBorderPainter())),
      RepaintBoundary(child: CustomPaint(painter: _gridPainter)),
    ],
  );
}

class _CropBorderPainter extends CustomPainter {
  const _CropBorderPainter();

  static final Paint _borderPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5
    ..color = Colors.white.withValues(alpha: 0.94);
  static final Paint _tickHalo = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 4.5
    ..strokeCap = StrokeCap.round
    ..color = Colors.black.withValues(alpha: 0.28);
  static final Paint _tickPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 2.5
    ..strokeCap = StrokeCap.round
    ..color = Colors.white;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Rect.fromLTWH(0.75, 0.75, size.width - 1.5, size.height - 1.5);
    canvas.drawRect(rect, _borderPaint);

    const tickLength = 18.0;
    const minSpan = 88.0;

    void drawTick(Offset start, Offset end) {
      canvas.drawLine(start, end, _tickHalo);
      canvas.drawLine(start, end, _tickPaint);
    }

    if (size.width >= minSpan) {
      final cx = size.width / 2;
      drawTick(
        const Offset(0, 1.25).translate(cx - tickLength / 2, 0),
        const Offset(0, 1.25).translate(cx + tickLength / 2, 0),
      );
      drawTick(
        Offset(cx - tickLength / 2, size.height - 1.25),
        Offset(cx + tickLength / 2, size.height - 1.25),
      );
    }
    if (size.height >= minSpan) {
      final cy = size.height / 2;
      drawTick(
        Offset(1.25, cy - tickLength / 2),
        Offset(1.25, cy + tickLength / 2),
      );
      drawTick(
        Offset(size.width - 1.25, cy - tickLength / 2),
        Offset(size.width - 1.25, cy + tickLength / 2),
      );
    }
  }

  @override
  bool shouldRepaint(covariant _CropBorderPainter oldDelegate) => false;
}

class _CropGridPainter extends CustomPainter {
  _CropGridPainter(this.opacity) : super(repaint: opacity);

  final Animation<double> opacity;

  final Paint _haloPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 1.5;
  final Paint _linePaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.75;

  @override
  void paint(Canvas canvas, Size size) {
    final alpha = opacity.value.clamp(0.0, 1.0);
    if (size.isEmpty || alpha <= 0.0) return;
    _haloPaint.color = Colors.black.withValues(alpha: 0.16 * alpha);
    _linePaint.color = Colors.white.withValues(alpha: 0.52 * alpha);

    void drawGuide(Offset start, Offset end) {
      canvas.drawLine(start, end, _haloPaint);
      canvas.drawLine(start, end, _linePaint);
    }

    for (final factor in const [1 / 3, 2 / 3]) {
      final x = size.width * factor;
      final y = size.height * factor;
      drawGuide(Offset(x, 0), Offset(x, size.height));
      drawGuide(Offset(0, y), Offset(size.width, y));
    }
  }

  @override
  bool shouldRepaint(covariant _CropGridPainter oldDelegate) =>
      oldDelegate.opacity != opacity;
}

/// 系统分享的图片没有经过框选。可直接上传的小图保留原字节，过大或格式不支持时只转换发送副本。
Future<Uint8List?> resizeSharedPhoto(Uint8List source) async {
  final size = await _encodedSize(source);
  if (size.width <= 2048 &&
      size.height <= 2048 &&
      source.length <= maxUploadImageBytes &&
      uploadImageMime(source) != null) {
    return null;
  }
  return shrinkCaptureImage(source, maxSide: 1600, quality: 88);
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
