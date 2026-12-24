// 取图入口的边界：一次题图的上限、取图失败的中文说明、写进图片目录的顺序，
// 以及缓存副本的清理范围。相机页与框选页本身在各自用例里测。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/capture_entry.dart';

const _imagePickerChannel = MethodChannel('plugins.flutter.io/image_picker');
const _pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');
const _studyChannel = MethodChannel('com.zhixin.app/study');

TestDefaultBinaryMessenger get _messenger =>
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

/// 一排可以看到取图结果的操作台；短提示层要有，失败说明才落得下来。
Future<void> _pumpLauncher(
  WidgetTester tester,
  Future<XFile?> Function(BuildContext context) action,
) async {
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
                onPressed: () async => picked = await action(context),
                child: const Text('取图'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

XFile? picked;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => picked = null);

  tearDown(() {
    _messenger.setMockMethodCallHandler(_imagePickerChannel, null);
    _messenger.setMockMethodCallHandler(_pathProviderChannel, null);
    _messenger.setMockMethodCallHandler(_studyChannel, null);
  });

  test('取图按 2048 的长边与 90 的质量交给系统选择器', () async {
    MethodCall? request;
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      request = call;
      return '/tmp/from-gallery.jpg';
    });

    final file = await pickCaptureImage(ImageSource.gallery);

    expect(file?.path, '/tmp/from-gallery.jpg');
    expect(request?.method, 'pickImage');
    final arguments = request!.arguments as Map;
    expect(arguments['source'], ImageSource.gallery.index);
    expect(arguments['maxWidth'], 2048);
    expect(arguments['maxHeight'], 2048);
    expect(arguments['imageQuality'], 90);
  });

  testWidgets('已经有两张题图时不再打开选择器，先提示移除一张', (tester) async {
    var pickCalls = 0;
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      pickCalls++;
      return '/tmp/unexpected.jpg';
    });
    await _pumpLauncher(
      tester,
      (context) => pickCaptureWithinLimit(
        context,
        ImageSource.gallery,
        current: kCaptureLimit,
      ),
    );

    await tester.tap(find.text('取图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(pickCalls, 0);
    expect(picked, isNull);
    expect(find.text('最多添加 2 张图片，请先移除一张'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('作答图片的上限是四张，提示里的数字跟着上限走', (tester) async {
    var pickCalls = 0;
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      pickCalls++;
      return '/tmp/unexpected.jpg';
    });
    await _pumpLauncher(
      tester,
      (context) => pickCaptureWithinLimit(
        context,
        ImageSource.gallery,
        current: 4,
        limit: kAnswerImageLimit,
      ),
    );

    await tester.tap(find.text('取图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(pickCalls, 0);
    expect(find.text('最多添加 4 张图片，请先移除一张'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('取图失败换成中文说明，不把平台错误原文摆出来', (tester) async {
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      throw PlatformException(
        code: 'invalid_image',
        message: 'Cannot decode image buffer',
      );
    });
    await _pumpLauncher(
      tester,
      (context) =>
          pickCaptureWithinLimit(context, ImageSource.gallery, current: 0),
    );

    await tester.tap(find.text('取图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(picked, isNull);
    expect(find.text('这张图片读不出来，换一张再试。'), findsOneWidget);
    expect(find.textContaining('Cannot decode image buffer'), findsNothing);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('设置里选了系统相机时，相机取图仍交给取图组件', (tester) async {
    MethodCall? request;
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      request = call;
      return '/tmp/system-camera.jpg';
    });
    _messenger.setMockMethodCallHandler(
      _studyChannel,
      (call) async => 'camera',
    );
    await _pumpLauncher(
      tester,
      (context) => captureQuestionShot(
        context,
        ImageSource.camera,
        useSystemCamera: true,
      ),
    );

    await tester.tap(find.text('取图'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(picked?.path, '/tmp/system-camera.jpg');
    expect((request!.arguments as Map)['source'], ImageSource.camera.index);
  });

  testWidgets('相机授权说明取消时不取图，改选相册时只打开相册', (tester) async {
    String? choice;
    final requests = <MethodCall>[];
    final sources = <int>[];
    _messenger.setMockMethodCallHandler(_studyChannel, (call) async {
      requests.add(call);
      return choice;
    });
    _messenger.setMockMethodCallHandler(_imagePickerChannel, (call) async {
      sources.add((call.arguments as Map)['source'] as int);
      return '/tmp/gallery.jpg';
    });
    for (final system in [false, true]) {
      await _pumpLauncher(
        tester,
        (context) => captureQuestionShot(
          context,
          ImageSource.camera,
          useSystemCamera: system,
        ),
      );
      choice = null;
      await tester.tap(find.text('取图'));
      await tester.pump();
      expect(picked, isNull);
      expect(sources, isEmpty);
      choice = 'gallery';
      await tester.tap(find.text('取图'));
      await tester.pump();
      expect(picked?.path, '/tmp/gallery.jpg');
      expect(sources, [ImageSource.gallery.index]);
      sources.clear();
    }
    expect(requests, hasLength(4));
    expect(requests.map((r) => r.method), everyElement('prepareCamera'));
    expect(requests.map((r) => r.arguments), everyElement(isFalse));
  });

  test('图片按顺序写进图片目录，单张存不进去不影响其余', () async {
    final root = Directory.systemTemp.createTempSync('capture-persist-test');
    addTearDown(() => root.deleteSync(recursive: true));
    final imagesDir = p.join(root.path, 'images');
    XFile image(String name) {
      final file = File(p.join(root.path, name))
        ..writeAsBytesSync(
          Uint8List.fromList(img.encodeJpg(img.Image(width: 4, height: 4))),
        );
      return XFile(file.path);
    }

    final names = await persistCaptureImages(
      [
        image('one.jpg'),
        XFile(p.join(root.path, 'missing.jpg')),
        image('three.jpg'),
      ],
      imagesDir,
      prefix: 'ans',
    );

    // 第三张是第二张失败之后继续存下的，序号保留原位置。
    expect(names, hasLength(2));
    expect(names[0], matches(RegExp(r'^ans-\d+-0\.jpg$')));
    expect(names[1], matches(RegExp(r'^ans-\d+-2\.jpg$')));
    final stored = Directory(imagesDir)
        .listSync()
        .map((entity) => p.basename(entity.path))
        .toSet();
    expect(stored, names.toSet());
    expect(await persistCaptureImages(const [], imagesDir), isEmpty);
  });

  test('没有要存的图片时不建图片目录', () async {
    final root = Directory.systemTemp.createTempSync('capture-empty-test');
    addTearDown(() => root.deleteSync(recursive: true));
    final imagesDir = p.join(root.path, 'not-created');

    expect(await persistCaptureImages(const [], imagesDir), isEmpty);
    expect(Directory(imagesDir).existsSync(), isFalse);
  });

  test('缓存副本只在缓存目录里删除，别处的文件不动', () async {
    final tempRoot = Directory.systemTemp.createTempSync('capture-cache-test');
    final outsideRoot = Directory.systemTemp.createTempSync(
      'capture-other-test',
    );
    addTearDown(() {
      for (final dir in [tempRoot, outsideRoot]) {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });
    _messenger.setMockMethodCallHandler(
      _pathProviderChannel,
      (call) async => tempRoot.path,
    );
    final cached = File(p.join(tempRoot.path, 'shot.jpg'))
      ..writeAsBytesSync(const [1, 2, 3]);
    final outside = File(p.join(outsideRoot.path, 'keep.jpg'))
      ..writeAsBytesSync(const [1, 2, 3]);

    await deleteTemporaryCapture(cached.path);
    await deleteTemporaryCapture(outside.path);
    // 已经不存在的缓存文件再删一次也不报错。
    await deleteTemporaryCapture(p.join(tempRoot.path, 'gone.jpg'));

    expect(cached.existsSync(), isFalse);
    expect(outside.existsSync(), isTrue);
  });

  test('记录写成功之后把还在缓存目录里的取图副本都删掉', () async {
    final tempRoot = Directory.systemTemp.createTempSync('capture-clean-test');
    addTearDown(() {
      if (tempRoot.existsSync()) tempRoot.deleteSync(recursive: true);
    });
    _messenger.setMockMethodCallHandler(
      _pathProviderChannel,
      (call) async => tempRoot.path,
    );
    final first = File(p.join(tempRoot.path, 'pick-1.jpg'))
      ..writeAsBytesSync(const [1]);
    final second = File(p.join(tempRoot.path, 'pick-2.jpg'))
      ..writeAsBytesSync(const [2]);

    await deleteTemporaryCaptures([XFile(first.path), XFile(second.path)]);

    expect(first.existsSync(), isFalse);
    expect(second.existsSync(), isFalse);
  });

  testWidgets('已选的两张图各自带移除按钮，点第二张的移除交回下标 1', (tester) async {
    final handle = tester.ensureSemantics();
    final root = Directory.systemTemp.createTempSync('capture-strip-two-test');
    addTearDown(() => root.deleteSync(recursive: true));
    final file = File(p.join(root.path, 'shot.jpg'))
      ..writeAsBytesSync(
        Uint8List.fromList(img.encodeJpg(img.Image(width: 8, height: 8))),
      );
    final removed = <int>[];
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: MaterialApp(
          theme: zhixinTheme,
          home: Scaffold(
            body: Center(
              child: CapturePhotoStrip(
                photos: [XFile(file.path), XFile(file.path)],
                onRemove: removed.add,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.bySemanticsLabel('已选图片 1'), findsOneWidget);
    expect(find.bySemanticsLabel('已选图片 2'), findsOneWidget);
    final removes = find.bySemanticsLabel('移除图片');
    expect(removes, findsNWidgets(2));

    await tester.tap(removes.at(1));
    await tester.pumpAndSettle();
    expect(removed, [1]);
    expect(tester.takeException(), isNull);
    handle.dispose();
  });
}
