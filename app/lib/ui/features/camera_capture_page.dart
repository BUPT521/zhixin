import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;

import 'dart:async';

import 'package:camera/camera.dart';
import 'package:image_picker/image_picker.dart' show ImageSource;
import 'package:material_ui/material_ui.dart';

import 'capture_entry.dart'
    show
        captureErrorText,
        deleteTemporaryCapture,
        openCameraSettings,
        pickCaptureImage,
        prepareCamera;
import '../design/haptics.dart';
import '../design/theme.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_toast.dart';
import '../shared/workspace_widgets.dart';

/// 应用内拍照：按下快门直接回到框选页，不再经过系统相机的确认界面。
///
/// 系统相机由相机应用自己决定界面，拍完之后那次确认去不掉；只有把相机换成
/// 应用内预览，才能做到与从相册选择一样，取到图就进入框选。框选页的重拍也
/// 回到这里，预览一直开着，不必重新拉起系统相机。打开入口见
/// [openCameraCapture]。
class CameraCapturePage extends StatefulWidget {
  const CameraCapturePage({super.key});

  @override
  State<CameraCapturePage> createState() => _CameraCapturePageState();
}

/// 相机打不开时给用户看的说明。
///
/// 权限被拒是最常见的一种，其次是设备没有相机；其余错误只说明可以换一种
/// 取图方式，错误码留给诊断记录，不把设备内部说法直接摆到界面上。
String cameraErrorText(Object error) {
  if (error is! CameraException) {
    return '无法打开相机，请从相册选择或检查权限';
  }
  return switch (error.code) {
    'CameraAccessDenied' ||
    'CameraAccessDeniedWithoutPrompt' ||
    'cameraPermission' => '没有相机权限，可以从相册选择图片，或在系统设置中允许知新拍照。',
    'CameraAccessRestricted' => '系统限制了相机使用，请在系统设置中检查权限。',
    'cameraNotFound' => '这台设备没有可用的相机，可以从相册选择图片。',
    _ => '无法打开相机，请从相册选择或检查权限',
  };
}

enum _Opening { idle, pending, interrupted }

class _CameraCapturePageState extends State<CameraCapturePage>
    with WidgetsBindingObserver {
  CameraController? _controller;
  List<CameraDescription> _cameras = const [];
  CameraDescription? _camera;
  _Opening _opening = _Opening.idle;
  bool _foreground = true;
  bool _capturing = false;
  bool get _torch => _controller?.value.flashMode == FlashMode.torch;
  String? _error;

  /// 相册选择期间不算“回到前台”：用户可能正在相册里，回来时要带着选好的图
  /// 离开这一页，不能顺手把相机再打开一次。
  bool _pickingFromGallery = false;

  /// 点按对焦的方框位置，短暂显示之后清除。
  Offset? _focusAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    if (_foreground) {
      // 权限被拒时控制器为空，用户多半是去系统设置放行再回来；控制器为空或
      // 还挂着错误时都重新打开一次，能打开就把错误提示换回预览。
      if (_pickingFromGallery) return;
      if (_controller == null || _error != null) {
        unawaited(_open(checkOnly: true));
      }
      return;
    }
    // 设备列表或初始化结果可能在退到后台之后才返回。
    if (_opening == _Opening.pending) _opening = _Opening.interrupted;
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    // 释放旧相机期间即使已经返回前台，也要等释放完成再重新打开。
    _controller = null;
    _opening = _Opening.interrupted;
    unawaited(controller.dispose().whenComplete(_finishOpening));
    if (mounted) setState(() {});
  }

  bool get _canAttach => mounted && _opening == _Opening.pending;

  void _finishOpening() {
    if (!mounted) return;
    final interrupted = _opening == _Opening.interrupted;
    setState(() => _opening = _Opening.idle);
    // 若旧控制器释放前已经回到前台，补做一次授权检查和预览恢复。
    if (interrupted && _foreground) unawaited(_open(checkOnly: true));
  }

  Future<void> _open({bool checkOnly = false}) async {
    if (!_foreground || _opening != _Opening.idle || _controller != null) {
      return;
    }
    setState(() {
      _opening = _Opening.pending;
      _error = null;
    });
    try {
      if (checkOnly && await prepareCamera(checkOnly: true) == null) {
        throw CameraException('CameraAccessDenied', null);
      }
      if (!_canAttach) return;
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        throw CameraException('cameraNotFound', '没有可用的相机');
      }
      // 默认后置：拍题目用后置更清楚，也不会把字拍成镜像；退到后台再回来时
      // 沿用上次选的那台，不把用户切过去的前置又换回来。
      final preferred = _camera;
      final camera =
          preferred != null &&
              cameras.any((item) => item.name == preferred.name)
          ? cameras.firstWhere((item) => item.name == preferred.name)
          : cameras.firstWhere(
              (item) => item.lensDirection == CameraLensDirection.back,
              orElse: () => cameras.first,
            );
      await _attach(cameras, camera);
    } catch (error) {
      if (_canAttach) _error = cameraErrorText(error);
    } finally {
      _finishOpening();
    }
  }

  /// 换成指定的那台相机；旧相机先放掉，避免两台同时占用摄像头。
  Future<void> _attach(
    List<CameraDescription> cameras,
    CameraDescription camera,
  ) async {
    if (!_canAttach) return;
    final controller = CameraController(
      camera,
      ResolutionPreset.max,
      enableAudio: false,
      imageFormatGroup: ImageFormatGroup.jpeg,
    );
    try {
      await controller.initialize();
    } catch (_) {
      // 打不开就把这次的控制器放掉，别让两台相机同时挂着。
      await controller.dispose();
      rethrow;
    }
    if (!_canAttach) {
      await controller.dispose();
      return;
    }
    _cameras = cameras;
    _camera = camera;
    _controller = controller;
  }

  /// 前置与后置互换；只有一台相机时按钮不出现，这里也不会有动作。
  Future<void> _switchCamera() async {
    final current = _camera;
    final controller = _controller;
    if (current == null ||
        controller == null ||
        _opening != _Opening.idle ||
        _capturing) {
      return;
    }
    final next = _cameras.firstWhere(
      (camera) => camera.lensDirection != current.lensDirection,
      orElse: () => current,
    );
    if (identical(next, current)) return;

    setState(() {
      _opening = _Opening.pending;
      _controller = null;
    });
    try {
      await controller.dispose();
      await _attach(_cameras, next);
    } catch (error) {
      if (!_canAttach) return;
      // 换不过去就退回原来那台，不把页面停在黑屏上。
      try {
        await _attach(_cameras, current);
      } catch (_) {
        // 原相机也打不开时交给下面的错误提示。
      }
      if (!mounted || _opening != _Opening.pending) return;
      _error = _controller == null ? cameraErrorText(error) : null;
      if (_controller != null) showToast(context, '切换失败，已恢复原相机');
    } finally {
      _finishOpening();
    }
  }

  Future<void> _returnPhoto(XFile photo) async {
    // 系统返回或关闭相机后，快门和相册仍可能交回文件。退场动画期间页面仍挂载，
    // 再次 pop 会退出上一页，此时只清理取图组件留在缓存里的副本。
    if (!mounted || ModalRoute.of(context)?.isCurrent == false) {
      if (mounted && _capturing) setState(() => _capturing = false);
      await deleteTemporaryCapture(photo.path);
      return;
    }
    Navigator.of(context).pop(photo);
  }

  Future<void> _capture() async {
    final controller = _controller;
    if (controller == null || _capturing || !controller.value.isInitialized) {
      return;
    }
    setState(() => _capturing = true);
    try {
      ZhixinHaptics.light();
      final shot = await controller.takePicture();
      await _returnPhoto(shot);
    } catch (error) {
      if (!mounted) return;
      setState(() => _capturing = false);
      showToast(context, switch (error) {
        CameraException(
          code: 'CameraAccessDenied' ||
              'CameraAccessDeniedWithoutPrompt' ||
              'cameraPermission',
        ) =>
          '无相机权限，请从相册选择',
        CameraException(code: 'CameraAccessRestricted') => '相机受限，请检查系统设置',
        _ => '拍照失败，请重试',
      });
    }
  }

  Future<void> _pickFromGallery() async {
    if (_pickingFromGallery) return;
    _pickingFromGallery = true;
    try {
      final picked = await pickCaptureImage(ImageSource.gallery);
      if (picked != null) {
        await _returnPhoto(picked);
      } else if (mounted && _error != null) {
        // 取消相册选择时留在这一页，顺手再试一次相机：用户可能刚在系统设置里
        // 放行了权限。
        unawaited(_open(checkOnly: true));
      }
    } catch (error) {
      if (!mounted) return;
      showToast(context, captureErrorText(error));
    } finally {
      _pickingFromGallery = false;
    }
  }

  Future<void> _openSystemSettings() async {
    try {
      if (await openCameraSettings()) return;
    } catch (_) {
      // 设备无法打开应用详情时仍提供手动路径。
    }
    if (!mounted) return;
    showToast(context, '请在系统设置中允许知新使用相机');
  }

  Future<void> _toggleTorch() async {
    final controller = _controller;
    if (controller == null) return;
    final next = !_torch;
    try {
      await controller.setFlashMode(next ? FlashMode.torch : FlashMode.off);
      if (mounted && controller == _controller) setState(() {});
    } catch (_) {
      // 有些设备没有补光灯，或者相机正在切换，这一次点了不生效。
      if (!mounted || controller != _controller) return;
      showToast(context, '这台设备的补光灯用不了');
    }
  }

  Future<void> _focus(Offset point, Size size) async {
    final controller = _controller;
    if (controller == null || size.isEmpty) return;
    setState(() => _focusAt = point);
    try {
      final target = Offset(
        (point.dx / size.width).clamp(0.0, 1.0),
        (point.dy / size.height).clamp(0.0, 1.0),
      );
      await controller.setFocusPoint(target);
      await controller.setExposurePoint(target);
    } catch (_) {
      // 对焦失败不影响按快门。
    }
    await Future<void>.delayed(const Duration(milliseconds: 700));
    if (mounted) setState(() => _focusAt = null);
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return forui.FScaffold(
      scaffoldStyle: forui.FScaffoldStyleDelta.delta(
        backgroundColor: Colors.black,
        systemOverlayStyle: zhixinSystemOverlayStyle(Brightness.dark),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_error == null)
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapDown: (details) => _focus(details.localPosition, size),
              child: _stage(),
            ),
          const IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.black54, Colors.transparent, Colors.black54],
                  stops: [0, 0.5, 1],
                ),
              ),
            ),
          ),
          if (_focusAt != null)
            Positioned(
              left: _focusAt!.dx - 32,
              top: _focusAt!.dy - 32,
              child: IgnorePointer(
                child: Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white70, width: 1.5),
                    borderRadius: context.zhixin.radius.tag,
                  ),
                ),
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                _topBar(),
                if (_error case final error?)
                  Expanded(child: Center(child: _failurePanel(error)))
                else
                  const Spacer(),
                ZhixinToastClearance(child: _bottomBar()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _failurePanel(String error) {
    return SingleChildScrollView(
      padding: EdgeInsets.symmetric(horizontal: context.zhixin.space.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InlineNotice(message: error),
          SizedBox(height: context.zhixin.space.sm),
          // 相机打不开时用户仍有两条路：换相册选一张，或去系统设置放行
          // 权限后回来。回到这一页会自动重新打开相机。
          Wrap(
            spacing: context.zhixin.space.sm,
            runSpacing: context.zhixin.space.sm,
            alignment: WrapAlignment.center,
            children: [
              forui.FButton(
                key: const ValueKey('camera-pick-gallery'),
                mainAxisSize: MainAxisSize.min,
                onPress: _pickFromGallery,
                prefix: const Icon(FLucideIcons.images),
                child: const Text('从相册选择'),
              ),
              forui.FButton(
                key: const ValueKey('camera-open-settings'),
                variant: forui.FButtonVariant.secondary,
                mainAxisSize: MainAxisSize.min,
                onPress: _openSystemSettings,
                child: const Text('打开系统设置'),
              ),
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: () => Navigator.of(context).pop(),
                child: const Text('返回'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stage() {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const PageLoading();
    }
    // 预览按比例铺满整屏：相机给的比例与屏幕比例通常不同，缩放之后才不留黑边。
    var scale =
        1 /
        (MediaQuery.sizeOf(context).aspectRatio * controller.value.aspectRatio);
    if (scale < 1) scale = 1 / scale;
    return Transform.scale(
      scale: scale,
      child: Center(child: CameraPreview(controller)),
    );
  }

  Widget _topBar() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          ZhixinIconButton(
            key: const ValueKey('camera-close'),
            tooltip: '关闭相机',
            onPressed: () => Navigator.of(context).pop(),
            icon: FLucideIcons.x,
            iconColor: Colors.white,
          ),
          const Spacer(),
          if (_cameras.length > 1)
            ZhixinIconButton(
              key: const ValueKey('camera-switch'),
              tooltip: '切换前后摄像头',
              onPressed: _controller == null ? null : _switchCamera,
              icon: FLucideIcons.switchCamera,
              iconColor: Colors.white,
            ),
          ZhixinIconButton(
            key: const ValueKey('camera-torch'),
            tooltip: _torch ? '关闭补光灯' : '打开补光灯',
            onPressed: _controller == null ? null : _toggleTorch,
            icon: _torch ? FLucideIcons.flashlight : FLucideIcons.flashlightOff,
            iconColor: _torch ? Colors.amber : Colors.white,
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    final ready = _controller?.value.isInitialized ?? false;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Semantics(
            button: true,
            enabled: ready && !_capturing,
            label: '拍照',
            child: PressFeedback.scale(
              enabled: ready && !_capturing,
              child: GestureDetector(
                key: const ValueKey('camera-shutter'),
                onTap: ready && !_capturing ? _capture : null,
                child: Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: ready ? Colors.white : Colors.white38,
                      width: 4,
                    ),
                  ),
                  child: Container(
                    margin: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ready ? Colors.white : Colors.white24,
                    ),
                    child: _capturing
                        ? const Center(
                            child: forui.FCircularProgress(
                              style: .delta(
                                iconStyle: .delta(color: Colors.black54),
                              ),
                            ),
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
