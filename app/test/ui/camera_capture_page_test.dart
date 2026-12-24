// 应用内拍照页：相机打不开时的说明与两条退路，拍到的照片怎样交回上一页，
// 以及补光灯、前后切换、对焦与退到后台再回来的处理。
//
// 相机走 `plugins.flutter.io/camera` 方法通道，初始化完成事件由假通道按
// `flutter.io/cameraPlugin/camera<编号>` 推回；相册走
// `plugins.flutter.io/image_picker`。主机测试里用假通道模拟权限被拒、没有相机
// 与设备内部错误，不依赖真实摄像头。

import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/camera_capture_page.dart';

const _cameraChannel = MethodChannel('plugins.flutter.io/camera');
const _imagePickerChannel = MethodChannel('plugins.flutter.io/image_picker');
const _studyChannel = MethodChannel('com.zhixin.app/study');

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// 相机通道的替身：给出相机列表、建相机、初始化事件、快门与补光灯，
/// 并按用例需要让其中某一步失败或停在途中。
class _FakeCamera {
  /// 设备上认到的摄像头；用例按需要加前置或第二台同向相机。
  final cameras = <Map<String, Object>>[
    {'name': 'back', 'lensFacing': 'back', 'sensorOrientation': 90},
  ];

  /// 给出异常时 `availableCameras` 直接失败。
  Object? availableError;

  /// 给“相机还在打开时又收到一次打开请求”的用例把列表读取停在途中。
  Completer<void>? availableGate;
  Completer<void>? initializeGate;
  Completer<void>? disposeGate;

  /// 给“按下快门时又点了一次”的用例把快门停在途中。
  Completer<void>? shutterGate;

  bool failTakePicture = false;
  bool failFlash = false;
  bool failInitialize = false;

  /// 建出来的相机编号起点；初始化故意失败时换个区间，免得收尾后仍挂着的
  /// 初始化事件串到下一个用例。
  int cameraIdSeed = 0;

  /// 这些名字的相机在 `create` 时失败，用来走“换不过去退回原来那台”。
  final failCreateFor = <String>{};

  final calls = <MethodCall>[];

  int count(String method) =>
      calls.where((call) => call.method == method).length;

  List<MethodCall> named(String method) =>
      calls.where((call) => call.method == method).toList();

  void install() =>
      _messenger.setMockMethodCallHandler(_cameraChannel, _handle);

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'availableCameras':
        if (availableGate case final gate?) await gate.future;
        if (availableError case final error?) throw error;
        return List<Map<String, Object>>.of(cameras);
      case 'create':
        final name = (call.arguments as Map)['cameraName'] as String;
        if (failCreateFor.contains(name)) {
          throw PlatformException(
            code: 'CameraNotFound',
            message: 'camera $name is unavailable',
          );
        }
        return {'cameraId': cameraIdSeed + count('create')};
      case 'initialize':
        if (initializeGate case final gate?) await gate.future;
        if (failInitialize) {
          throw PlatformException(
            code: 'CameraFatalError',
            message: 'initialization failed',
          );
        }
        final cameraId = (call.arguments as Map)['cameraId'] as int;
        scheduleMicrotask(() => _emitInitialized(cameraId));
        return null;
      case 'buildPreview':
        return 1;
      case 'dispose':
        if (disposeGate case final gate?) await gate.future;
        return null;
      case 'takePicture':
        if (shutterGate case final gate?) await gate.future;
        if (failTakePicture) {
          throw PlatformException(
            code: 'CameraAccessDenied',
            message: 'camera access denied',
          );
        }
        return '/tmp/shot.jpg';
      case 'setFlashMode':
        if (failFlash) {
          throw PlatformException(
            code: 'CameraNotAvailable',
            message: 'no flash unit',
          );
        }
        return null;
      default:
        return null;
    }
  }

  void _emitInitialized(int cameraId) {
    _messenger.handlePlatformMessage(
      'flutter.io/cameraPlugin/camera$cameraId',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('initialized', {
          'previewWidth': 640.0,
          'previewHeight': 480.0,
          'exposureMode': 'auto',
          'exposurePointSupported': true,
          'focusMode': 'auto',
          'focusPointSupported': true,
        }),
      ),
      null,
    );
  }
}

Future<void> _pumpCameraPage(WidgetTester tester) async {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    forui.FTheme(
      data: zhixinForuiTheme,
      child: MaterialApp(
        theme: zhixinTheme,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          forui.FLocalizations.delegate,
        ],
        builder: (context, child) => forui.FToaster(child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  cameraResult = await Navigator.of(context).push<XFile>(
                    MaterialPageRoute(
                      fullscreenDialog: true,
                      builder: (_) => const CameraCapturePage(),
                    ),
                  );
                },
                child: const Text('打开相机'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开相机'));
  await tester.pump();
  // 全屏对话框的转场走完之后点按坐标才与页面坐标一致。
  await tester.pump(const Duration(milliseconds: 600));
}

/// 打开相机页并等预览就绪；快门可点说明初始化完成。
Future<void> _pumpReadyCamera(WidgetTester tester, _FakeCamera camera) async {
  camera.install();
  await _pumpCameraPage(tester);
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
  expect(
    tester
        .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
        .onTap,
    isNotNull,
    reason: '相机初始化完成后快门才可点',
  );
}

Finder _focusBox() => find.byWidgetPredicate(
  (widget) =>
      widget is Container &&
      widget.constraints?.maxWidth == 64 &&
      widget.constraints?.maxHeight == 64,
);

/// 气泡提示的位置在提示层，不在页面树里也能找到。
Finder _toast(String message) => find.text(message);

XFile? cameraResult;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    cameraResult = null;
    _messenger.setMockMethodCallHandler(_studyChannel, (call) async {
      if (call.method == 'prepareCamera') return 'camera';
      return false;
    });
  });

  tearDown(() {
    _messenger.setMockMethodCallHandler(_cameraChannel, null);
    _messenger.setMockMethodCallHandler(_imagePickerChannel, null);
    _messenger.setMockMethodCallHandler(_studyChannel, null);
  });

  test('相机打不开的说明按错误码给出下一步，其余错误只说明可以换一种取图方式', () {
    expect(
      cameraErrorText(CameraException('CameraAccessDenied', 'denied')),
      '没有相机权限，可以从相册选择图片，或在系统设置中允许知新拍照。',
    );
    expect(
      cameraErrorText(CameraException('CameraAccessDeniedWithoutPrompt', '')),
      contains('没有相机权限'),
    );
    // 部分平台把权限错误报成 cameraPermission。
    expect(
      cameraErrorText(CameraException('cameraPermission', '')),
      contains('相机权限'),
    );
    expect(
      cameraErrorText(CameraException('CameraAccessRestricted', '')),
      contains('系统限制了相机使用'),
    );
    expect(
      cameraErrorText(CameraException('cameraNotFound', '')),
      contains('没有可用的相机'),
    );
    // 认不出的错误不把平台原文摆到界面上。
    final unknown = cameraErrorText(
      CameraException('CameraFatalError', 'device busy at /dev/video0'),
    );
    expect(unknown, '相机没有打开，可以改用系统相机或从相册选择图片。');
    expect(unknown, isNot(contains('/dev/video0')));
    expect(cameraErrorText(StateError('初始化失败')), contains('从相册选择'));
  });

  testWidgets('相机权限被拒时写清去系统设置放行，并留下相册与返回两条路', (tester) async {
    final camera = _FakeCamera()
      ..availableError = PlatformException(
        code: 'CameraAccessDenied',
        message: 'Camera permission denied',
      );
    camera.install();

    await _pumpCameraPage(tester);

    expect(find.text('没有相机权限，可以从相册选择图片，或在系统设置中允许知新拍照。'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    expect(find.text('打开系统设置'), findsOneWidget);
    expect(find.text('返回'), findsOneWidget);
    // 预览没打开时快门仍在原位，但点按是空的；平台原文也不显示。
    expect(
      tester
          .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
          .onTap,
      isNull,
    );
    expect(find.textContaining('Camera permission denied'), findsNothing);

    await tester.tap(find.text('返回'));
    await tester.pumpAndSettle();
    expect(cameraResult, isNull);
    expect(find.byType(CameraCapturePage), findsNothing);
  });

  testWidgets('设备没有可用相机时说明可以从相册选，仍可关掉相机页', (tester) async {
    final camera = _FakeCamera()..cameras.clear();
    camera.install();

    await _pumpCameraPage(tester);

    expect(find.text('这台设备没有可用的相机，可以从相册选择图片。'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('camera-close')));
    await tester.pumpAndSettle();
    expect(cameraResult, isNull);
  });

  testWidgets('横屏相机失败时可在顶栏与快门之间滚动到恢复操作', (tester) async {
    final camera = _FakeCamera()..cameras.clear();
    camera.install();
    await _pumpCameraPage(tester);
    tester.view.physicalSize = const Size(520, 225);
    await tester.pumpAndSettle();
    final settings = find.byKey(const ValueKey('camera-open-settings'));
    await tester.ensureVisible(settings);
    await tester.pumpAndSettle();
    final close = find.byKey(const ValueKey('camera-close'));
    final shutter = find.byKey(const ValueKey('camera-shutter'));
    expect(
      tester.getTopLeft(settings).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(close).dy),
    );
    expect(
      tester.getBottomLeft(settings).dy,
      lessThanOrEqualTo(tester.getTopLeft(shutter).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开应用详情后返回只检查权限，仍被拒时保留相册，获准后恢复预览', (tester) async {
    final camera = _FakeCamera()
      ..availableError = PlatformException(code: 'CameraAccessDenied');
    camera.install();
    final calls = <MethodCall>[];
    _messenger.setMockMethodCallHandler(_studyChannel, (call) async {
      calls.add(call);
      if (call.method == 'cameraSettings') return true;
      return camera.availableError == null ? 'camera' : null;
    });
    await _pumpCameraPage(tester);
    for (final allowed in [false, true]) {
      await tester.tap(find.text('打开系统设置'));
      await tester.pump();
      expect(calls.last.method, 'cameraSettings');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      if (allowed) camera.availableError = null;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(calls.last.method, 'prepareCamera');
      expect(calls.last.arguments, isTrue);
      expect(camera.count('create'), allowed ? 1 : 0);
      expect(find.text('从相册选择'), allowed ? findsNothing : findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('拍照')),
        isSemantics(
          isButton: true,
          hasEnabledState: true,
          isEnabled: allowed,
          label: '拍照',
          hasTapAction: allowed,
        ),
      );
    }
    expect(calls, hasLength(4));
  });

  testWidgets('系统设置打不开时改为就地写清允许相机的路径', (tester) async {
    final camera = _FakeCamera()..cameras.clear();
    camera.install();
    await _pumpCameraPage(tester);
    await tester.tap(find.text('打开系统设置'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(_toast('在系统设置 → 应用 → 知新 里允许相机使用，再回到这一页'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('相册读取失败只给中文说明，不显示平台错误码', (tester) async {
    final camera = _FakeCamera()..cameras.clear();
    camera.install();
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      throw PlatformException(
        code: 'photo_access_denied',
        message: 'Photo access denied by user',
      );
    });

    await _pumpCameraPage(tester);
    await tester.tap(find.byKey(const ValueKey('camera-pick-gallery')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(_toast('没有相册权限，可以改用拍照，或在系统设置中允许知新读取图片。'), findsOneWidget);
    expect(find.textContaining('Photo access denied'), findsNothing);
    // 选图失败留在相机页，错误说明与两条退路都还在。
    expect(find.text('从相册选择'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('相册取到图就带着这张图离开相机页', (tester) async {
    final camera = _FakeCamera()..cameras.clear();
    camera.install();
    _messenger.setMockMethodCallHandler(
      _imagePickerChannel,
      (call) async => '/tmp/picked-question.jpg',
    );

    await _pumpCameraPage(tester);
    await tester.tap(find.byKey(const ValueKey('camera-pick-gallery')));
    await tester.pumpAndSettle();

    expect(cameraResult?.path, '/tmp/picked-question.jpg');
    expect(find.byType(CameraCapturePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('退出相机后才收到相册结果，只清理缓存副本并保留原图', (tester) async {
    final root = Directory.systemTemp.createTempSync('camera-late-pick-');
    addTearDown(() => root.deleteSync(recursive: true));
    final cache = Directory(p.join(root.path, 'cache'))..createSync();
    final original = File(p.join(root.path, 'original.jpg'))
      ..writeAsBytesSync([1, 2, 3]);
    final copy = original.copySync(p.join(cache.path, 'picked.jpg'));
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    _messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
    addTearDown(() => _messenger.setMockMethodCallHandler(paths, null));

    final camera = _FakeCamera()..cameras.clear();
    camera.install();
    final picked = Completer<String>();
    _messenger.setMockMethodCallHandler(
      _imagePickerChannel,
      (_) async => picked.future,
    );
    await _pumpCameraPage(tester);
    await tester.tap(find.byKey(const ValueKey('camera-pick-gallery')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('camera-close')));
    await tester.pumpAndSettle();
    expect(find.byType(CameraCapturePage), findsNothing);
    picked.complete(copy.path);
    await tester.pump();
    for (var i = 0; i < 100 && copy.existsSync(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect(copy.existsSync(), isFalse);
    expect(original.readAsBytesSync(), [1, 2, 3]);
    expect(cameraResult, isNull);
    expect(find.text('打开相机'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册选择还没回来时再点一次不会再开一个选择器', (tester) async {
    final camera = _FakeCamera()..cameras.clear();
    camera.install();
    final picked = Completer<Object?>();
    var pickCalls = 0;
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      if (call.method != 'pickImage') return null;
      pickCalls++;
      return picked.future;
    });

    await _pumpCameraPage(tester);
    await tester.tap(find.byKey(const ValueKey('camera-pick-gallery')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('camera-pick-gallery')));
    await tester.pump();
    expect(pickCalls, 1);

    // 取消选择：留在相机页，并顺手再试一次打开相机（这里仍是没有相机）。
    picked.complete(null);
    await tester.pumpAndSettle();
    expect(find.byType(CameraCapturePage), findsOneWidget);
    expect(find.text('这台设备没有可用的相机，可以从相册选择图片。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相机打开后按下快门把拍到的照片交回上一页', (tester) async {
    final camera = _FakeCamera();
    await _pumpReadyCamera(tester, camera);

    expect(camera.count('create'), 1);
    expect(camera.count('initialize'), 1);

    await tester.tap(find.byKey(const ValueKey('camera-shutter')));
    await tester.pumpAndSettle();

    expect(cameraResult?.path, '/tmp/shot.jpg');
    expect(find.byType(CameraCapturePage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('快门还没回来时再点一次不会拍第二张', (tester) async {
    final camera = _FakeCamera()..shutterGate = Completer<void>();
    await _pumpReadyCamera(tester, camera);

    await tester.tap(find.byKey(const ValueKey('camera-shutter')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('camera-shutter')));
    await tester.pump();
    expect(camera.count('takePicture'), 1);

    camera.shutterGate!.complete();
    await tester.pumpAndSettle();
    expect(cameraResult?.path, '/tmp/shot.jpg');
  });

  testWidgets('拍照失败时给出说明并留在相机页，快门可以再按', (tester) async {
    final camera = _FakeCamera()..failTakePicture = true;
    await _pumpReadyCamera(tester, camera);

    await tester.tap(find.byKey(const ValueKey('camera-shutter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(_toast('没有相机权限，可以从相册选择图片，或在系统设置中允许知新拍照。'), findsOneWidget);
    expect(find.byType(CameraCapturePage), findsOneWidget);
    expect(
      tester
          .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
          .onTap,
      isNotNull,
    );
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('补光灯打开后按钮换成关闭，打不开时说明这台设备用不了', (tester) async {
    final camera = _FakeCamera();
    await _pumpReadyCamera(tester, camera);

    await tester.tap(find.byKey(const ValueKey('camera-torch')));
    await tester.pump();
    expect(
      camera.named('setFlashMode').last.arguments,
      containsPair('mode', 'torch'),
    );
    final torch = tester.widget<ZhixinIconButton>(
      find.byKey(const ValueKey('camera-torch')),
    );
    expect(torch.tooltip, '关闭补光灯');

    camera.failFlash = true;
    await tester.tap(find.byKey(const ValueKey('camera-torch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(_toast('这台设备的补光灯用不了'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('只有一台相机时不显示切换按钮', (tester) async {
    final camera = _FakeCamera();
    await _pumpReadyCamera(tester, camera);
    expect(find.byKey(const ValueKey('camera-switch')), findsNothing);
  });

  testWidgets('有两台相机时切过去重新打开另一台', (tester) async {
    final camera = _FakeCamera();
    camera.cameras.add({
      'name': 'front',
      'lensFacing': 'front',
      'sensorOrientation': 270,
    });
    await _pumpReadyCamera(tester, camera);
    expect(find.byKey(const ValueKey('camera-switch')), findsOneWidget);
    expect(camera.count('create'), 1);

    await tester.tap(find.byKey(const ValueKey('camera-switch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(camera.count('create'), 2);
    expect(camera.count('initialize'), 2);
    // 换过去之后旧的那台已经放掉，预览停在新的一台上。
    expect(camera.count('dispose'), 1);
    expect(
      tester
          .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
          .onTap,
      isNotNull,
    );
  });

  testWidgets('只有前置摄像头时也直接打开，不必先找后置', (tester) async {
    final camera = _FakeCamera();
    camera.cameras
      ..clear()
      ..add({'name': 'front', 'lensFacing': 'front', 'sensorOrientation': 270});

    await _pumpReadyCamera(tester, camera);

    expect(camera.count('create'), 1);
    expect(
      (camera.named('create').single.arguments as Map)['cameraName'],
      'front',
    );
    // 只有一台相机，没有切换入口。
    expect(find.byKey(const ValueKey('camera-switch')), findsNothing);
  });

  testWidgets('相机初始化失败时说明打不开，并留下相册这条路', (tester) async {
    final camera = _FakeCamera()
      ..failInitialize = true
      ..cameraIdSeed = 100;
    camera.install();

    await _pumpCameraPage(tester);

    expect(find.text('相机没有打开，可以改用系统相机或从相册选择图片。'), findsOneWidget);
    expect(find.text('从相册选择'), findsOneWidget);
    // 初始化失败的那台控制器要放掉，不把 Camerax 资源挂在半途。
    expect(camera.count('dispose'), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('两台相机朝向相同时切换不换设备', (tester) async {
    final camera = _FakeCamera();
    camera.cameras.add({
      'name': 'back-wide',
      'lensFacing': 'back',
      'sensorOrientation': 90,
    });
    await _pumpReadyCamera(tester, camera);
    expect(find.byKey(const ValueKey('camera-switch')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('camera-switch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 没有另一台可换的相机，保持原来那台，也不再建一台。
    expect(camera.count('create'), 1);
    expect(camera.count('dispose'), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('换到另一台失败时退回原来那台并说明', (tester) async {
    final camera = _FakeCamera();
    camera.cameras.add({
      'name': 'front',
      'lensFacing': 'front',
      'sensorOrientation': 270,
    });
    camera.failCreateFor.add('front');
    await _pumpReadyCamera(tester, camera);

    await tester.tap(find.byKey(const ValueKey('camera-switch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 先试前置失败，再按后置重新打开：一共三次建相机、两次放掉旧控制器。
    expect(camera.count('create'), 3);
    expect(_toast('相机没有打开，可以改用系统相机或从相册选择图片。'), findsOneWidget);
    expect(
      tester
          .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
          .onTap,
      isNotNull,
    );
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('点按预览出现对焦框，坐标按画面比例换算，稍后自动消失', (tester) async {
    final camera = _FakeCamera();
    await _pumpReadyCamera(tester, camera);
    expect(_focusBox(), findsNothing);

    await tester.tapAt(const Offset(195, 422));
    await tester.pump();
    expect(_focusBox(), findsOneWidget);

    final focusPoint = camera.named('setFocusPoint').single.arguments as Map;
    expect(focusPoint['reset'], isFalse);
    expect(focusPoint['x'], closeTo(0.5, 0.01));
    expect(focusPoint['y'], closeTo(0.5, 0.01));
    expect(camera.count('setExposurePoint'), 1);

    await tester.pump(const Duration(milliseconds: 800));
    expect(_focusBox(), findsNothing);
  });

  testWidgets('读取相机列表时退到后台，返回前不启动摄像头', (tester) async {
    final camera = _FakeCamera()..availableGate = Completer<void>();
    camera.install();
    await _pumpCameraPage(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    camera.availableGate!.complete();
    await tester.pump();
    expect(camera.count('create'), 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.count('create'), 1);
  });

  testWidgets('初始化在后台完成时释放相机，返回后重新打开', (tester) async {
    final camera = _FakeCamera()..initializeGate = Completer<void>();
    camera.install();
    await _pumpCameraPage(tester);
    expect(camera.count('initialize'), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    camera.initializeGate!.complete();
    await tester.pump();
    expect(camera.count('dispose'), 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.count('initialize'), 2);
  });

  testWidgets('切到后台又立即返回时等原预览释放，再按现有授权恢复', (tester) async {
    final camera = _FakeCamera()..initializeGate = Completer<void>();
    camera.install();
    await _pumpCameraPage(tester);
    _messenger.setMockMethodCallHandler(_studyChannel, (call) async => null);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.count('initialize'), 1);
    camera.initializeGate!.complete();
    await tester.pump();
    expect(camera.count('dispose'), 1);
    expect(camera.count('create'), 1);
    expect(find.text('从相册选择'), findsOneWidget);
  });

  testWidgets('退到后台先放掉相机，回到前台重新打开并重置补光灯', (tester) async {
    final camera = _FakeCamera()..disposeGate = Completer<void>();
    await _pumpReadyCamera(tester, camera);
    expect(camera.count('create'), 1);

    final torch = find.byKey(const ValueKey('camera-torch'));
    await tester.tap(torch);
    await tester.pump();
    expect(tester.widget<ZhixinIconButton>(torch).tooltip, '关闭补光灯');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(camera.count('dispose'), 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.count('create'), 1);
    camera.disposeGate!.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(camera.count('create'), 2);
    expect(tester.widget<ZhixinIconButton>(torch).tooltip, '打开补光灯');
    await tester.tap(torch);
    await tester.pumpAndSettle();
    expect(
      camera.named('setFlashMode').last.arguments,
      containsPair('mode', 'torch'),
    );
    expect(
      tester
          .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
          .onTap,
      isNotNull,
    );
  });

  testWidgets('相机还在打开时回到前台不会同时开第二台', (tester) async {
    final camera = _FakeCamera()..availableGate = Completer<void>();
    camera.install();
    await _pumpCameraPage(tester);
    expect(camera.count('availableCameras'), 1);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(camera.count('availableCameras'), 1);

    await tester.runAsync(() async {
      camera.availableGate!.complete();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // 回到前台那次“再打开”被空转挡掉：相机只建了一台，也没有第二份预览。
    expect(camera.count('availableCameras'), 1);
    expect(camera.count('create'), 1);
    expect(
      tester
          .widget<GestureDetector>(find.byKey(const ValueKey('camera-shutter')))
          .onTap,
      isNotNull,
    );
  });
}
