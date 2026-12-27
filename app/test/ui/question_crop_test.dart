import 'dart:io';

import 'package:crop_your_image/crop_your_image.dart';
import 'package:flutter/services.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/features/question_crop_page.dart';
import 'package:zhixin/ui/design/theme.dart';

void main() {
  testWidgets('分享的小截图保留 PNG，其他可解码格式转为可上传的 JPEG', (tester) async {
    final image = img.Image(width: 40, height: 20);
    final png = img.encodePng(image);
    final bmp = img.encodeBmp(image);
    await tester.runAsync(() async {
      expect(await resizeSharedPhoto(png), isNull);
      final copy = await resizeSharedPhoto(bmp);
      expect(img.decodeJpg(copy!)?.width, 40);
      expect(img.decodeBmp(bmp)?.height, 20);
    });
  });

  test('相机原图压到取图上限，没超过时保持原尺寸', () async {
    final source = img.Image(width: 1200, height: 800);
    final jpeg = Uint8List.fromList(img.encodeJpg(source, quality: 100));

    final shrunk = img.decodeJpg(await shrinkCaptureImage(jpeg, maxSide: 600))!;
    expect(shrunk.width, 600);
    expect(shrunk.height, 400);

    final kept = img.decodeJpg(await shrinkCaptureImage(jpeg, maxSide: 1600))!;
    expect(kept.width, 1200);
    expect(kept.height, 800);
  });

  test('目标尺寸保持原图比例，长边落在上限以内', () {
    expect(captureTargetSize(1200, 800, 600), (width: 600, height: 400));
    expect(captureTargetSize(800, 1200, 300), (width: 200, height: 300));
    // 没有超过上限的图不放大。
    expect(captureTargetSize(1200, 800, 1600), (width: 1200, height: 800));
    // 极端长条压到一像素宽也要给出正数尺寸。
    expect(captureTargetSize(10000, 3, 1000), (width: 1000, height: 1));
  });

  test('平台压缩把按原图比例算出的目标尺寸与质量交给插件', () async {
    final compressor = _RecordingCompressor();
    final previous = FlutterImageCompressPlatform.instance;
    FlutterImageCompressPlatform.instance = compressor;
    addTearDown(() => FlutterImageCompressPlatform.instance = previous);

    final jpeg = Uint8List.fromList(
      img.encodeJpg(img.Image(width: 1200, height: 800), quality: 100),
    );

    final shrunk = await shrinkCaptureImage(jpeg, maxSide: 600, quality: 80);

    expect(compressor.minWidth, 600);
    expect(compressor.minHeight, 400);
    expect(compressor.quality, 80);
    expect(compressor.format, CompressFormat.jpeg);
    expect(shrunk, jpeg);
  });

  test('带 EXIF 旋转的原图按旋转后的宽高算目标尺寸', () async {
    final compressor = _RecordingCompressor();
    final previous = FlutterImageCompressPlatform.instance;
    FlutterImageCompressPlatform.instance = compressor;
    addTearDown(() => FlutterImageCompressPlatform.instance = previous);

    final source = img.Image(width: 40, height: 20);
    source.exif.imageIfd.orientation = 6;
    final jpeg = Uint8List.fromList(img.encodeJpg(source));

    await shrinkCaptureImage(jpeg, maxSide: 20);

    // 竖过来显示时是 20×40，压到长边 20 之后短边是 10。
    expect(compressor.minWidth, 10);
    expect(compressor.minHeight, 20);
  });

  testWidgets('从相机进来时底栏给出重拍与使用这张图，放弃只留标题栏的 X', (tester) async {
    await _pumpCrop(tester, allowRetake: true);

    expect(find.byKey(const ValueKey('question-crop-footer')), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重拍'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '使用这张图'), findsOneWidget);
    // 放弃只留在标题栏的 X 上，底栏不再有一个“取消”。
    expect(find.widgetWithText(forui.FButton, '取消'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从相册进来时没有重拍，底栏只确认这张图', (tester) async {
    await _pumpCrop(tester, allowRetake: false);

    expect(find.widgetWithText(forui.FButton, '重拍'), findsNothing);
    expect(find.widgetWithText(forui.FButton, '使用这张图'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横拍题图保持自然比例并完整呈现，拖动后可还原框选范围', (tester) async {
    await _pumpCrop(tester, allowRetake: true, width: 160, height: 100);
    // 等待 Crop 完成图片解析。
    for (
      var i = 0;
      i < 60 && find.byType(forui.FCircularProgress).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(forui.FCircularProgress), findsNothing);
    expect(find.byKey(const ValueKey('question-crop-stage')), findsOneWidget);

    final resetFinder = find.byKey(const ValueKey('question-crop-reset'));
    expect(resetFinder, findsOneWidget);
    expect(
      tester
          .widget<forui.FHeaderAction>(
            find.descendant(
              of: resetFinder,
              matching: find.byType(forui.FHeaderAction),
            ),
          )
          .onPress,
      isNull,
    );

    final stageRect = tester.getRect(
      find.byKey(const ValueKey('question-crop-stage')),
    );
    // 框选框按横图宽大于高的比例初始化，不强制裁成正方形。
    final cropImageRect = tester.getRect(find.byType(Image));
    expect(cropImageRect.width, greaterThan(cropImageRect.height));
    expect(cropImageRect.left, greaterThanOrEqualTo(stageRect.left));
    expect(cropImageRect.right, lessThanOrEqualTo(stageRect.right));

    // 从图片内部向右下方拖动，触发框选调整并启用还原按钮。
    await tester.dragFrom(cropImageRect.center, const Offset(20, 12));
    await tester.pump(const Duration(milliseconds: 180));
    expect(
      tester
          .widget<forui.FHeaderAction>(
            find.descendant(
              of: resetFinder,
              matching: find.byType(forui.FHeaderAction),
            ),
          )
          .onPress,
      isNotNull,
    );

    await tester.tap(resetFinder);
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      tester
          .widget<forui.FHeaderAction>(
            find.descendant(
              of: resetFinder,
              matching: find.byType(forui.FHeaderAction),
            ),
          )
          .onPress,
      isNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('按住与松开框选画布时只驱动三分线淡入淡出，不重建 Crop', (tester) async {
    await _pumpCrop(tester, allowRetake: true, width: 160, height: 100);
    for (
      var i = 0;
      i < 60 && find.byType(forui.FCircularProgress).evaluate().isNotEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.byType(forui.FCircularProgress), findsNothing);
    final stage = find.byKey(const ValueKey('question-crop-stage'));
    expect(
      find.descendant(of: stage, matching: find.byType(AnimatedOpacity)),
      findsNothing,
    );
    final cropFinder = find.byType(Crop);
    final initialCrop = tester.widget<Crop>(cropFinder);
    final cropImageRect = tester.getRect(find.byType(Image));

    final gesture = await tester.startGesture(cropImageRect.center);
    await tester.pump(const Duration(milliseconds: 100));
    expect(identical(tester.widget<Crop>(cropFinder), initialCrop), isTrue);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 100));
    expect(identical(tester.widget<Crop>(cropFinder), initialCrop), isTrue);
    expect(tester.takeException(), isNull);
  });
}

/// 起一个框选页：原图用临时目录里真实的小图，读完再断言，测试结束时文件已经
/// 释放，删除临时目录不会因为读取还没结束而失败。
Future<void> _pumpCrop(
  WidgetTester tester, {
  required bool allowRetake,
  int width = 8,
  int height = 8,
}) async {
  final dir = Directory.systemTemp.createTempSync('crop-footer-test');
  addTearDown(() async {
    try {
      if (dir.existsSync()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上删不掉时把临时目录交给系统清理，不影响用例结果。
    }
  });
  final file = File(p.join(dir.path, 'shot.jpg'))
    ..writeAsBytesSync(
      Uint8List.fromList(
        img.encodeJpg(img.Image(width: width, height: height)),
      ),
    );
  await tester.runAsync(() async {
    await tester.pumpWidget(
      _host(
        QuestionCropPage(
          sourcePath: file.path,
          outputDir: dir.path,
          allowRetake: allowRetake,
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 50));
  });
  await tester.pump();
}

Widget _host(Widget child) => forui.FTheme(
  data: zhixinForuiTheme,
  child: MaterialApp(
    theme: zhixinTheme,
    localizationsDelegates: const [
      ...GlobalMaterialLocalizations.delegates,
      forui.FLocalizations.delegate,
    ],
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN')],
    home: child,
  ),
);

/// 记下插件收到的参数，并把原图原样返回：真机上的压缩由平台完成，主机测试只
/// 核对传进去的尺寸、质量与格式。
class _RecordingCompressor extends FlutterImageCompressPlatform {
  int? minWidth;
  int? minHeight;
  int? quality;
  CompressFormat? format;

  @override
  FlutterImageCompressValidator get validator =>
      FlutterImageCompressValidator(const MethodChannel('test.compress'));

  @override
  Future<void> showNativeLog(bool value) async {}

  @override
  Future<Uint8List> compressWithList(
    Uint8List image, {
    int minWidth = 1920,
    int minHeight = 1080,
    int quality = 95,
    int rotate = 0,
    int inSampleSize = 1,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
  }) async {
    this.minWidth = minWidth;
    this.minHeight = minHeight;
    this.quality = quality;
    this.format = format;
    return image;
  }

  @override
  Future<Uint8List?> compressWithFile(
    String path, {
    int minWidth = 1920,
    int minHeight = 1080,
    int inSampleSize = 1,
    int quality = 95,
    int rotate = 0,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
    int numberOfRetries = 5,
  }) => throw UnimplementedError();

  @override
  Future<XFile?> compressAndGetFile(
    String path,
    String targetPath, {
    int minWidth = 1920,
    int minHeight = 1080,
    int inSampleSize = 1,
    int quality = 95,
    int rotate = 0,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
    int numberOfRetries = 5,
  }) => throw UnimplementedError();

  @override
  Future<Uint8List?> compressAssetImage(
    String assetName, {
    int minWidth = 1920,
    int minHeight = 1080,
    int quality = 95,
    int rotate = 0,
    bool autoCorrectionAngle = true,
    CompressFormat format = CompressFormat.jpeg,
    bool keepExif = false,
  }) => throw UnimplementedError();

  @override
  void ignoreCheckSupportPlatform(bool value) {}
}
