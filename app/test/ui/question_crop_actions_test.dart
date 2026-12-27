// 框选页的结局：确认之后写出一张压过的 JPEG，放弃与重拍分别交出什么，
// 以及原图读不出来时的说明与返回。

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/features/capture_entry.dart';
import 'package:zhixin/ui/features/question_crop_page.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  const imagePickerChannel = MethodChannel('plugins.flutter.io/image_picker');
  TestDefaultBinaryMessenger messenger() =>
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory workDir;
  QuestionCropResult? cropResult;
  XFile? pickedImage;
  var popped = false;

  setUp(() async {
    useFakeSecureStorage();
    workDir = Directory.systemTemp.createTempSync('crop-actions-test');
    cropResult = null;
    pickedImage = null;
    popped = false;
    addTearDown(() {
      try {
        if (workDir.existsSync()) workDir.deleteSync(recursive: true);
      } on FileSystemException {
        // Windows 上文件句柄还没释放时交给系统清理，不影响用例结果。
      }
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(imagePickerChannel, null),
    );
  });

  /// 原图用临时目录里的小 JPEG；框选页读完才能断言，测试结束时文件已释放。
  String writeSource([String name = 'shot.jpg']) {
    final file = File(p.join(workDir.path, name))
      ..writeAsBytesSync(
        img.encodeJpg(img.Image(width: 64, height: 48), quality: 95),
      );
    return file.path;
  }

  /// 起一个应用根，再从按钮推进框选页；页面用 Navigator.pop 结束，结果在这里接住。
  Future<void> openCrop(
    WidgetTester tester, {
    required String sourcePath,
    bool allowRetake = false,
    bool forAnswer = false,
    String? outputDir,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 844),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async {
                final result = await Navigator.of(context)
                    .push<QuestionCropResult>(
                      MaterialPageRoute(
                        fullscreenDialog: true,
                        builder: (_) => QuestionCropPage(
                          sourcePath: sourcePath,
                          outputDir: outputDir ?? workDir.path,
                          allowRetake: allowRetake,
                          subject: forAnswer
                              ? CropSubject.answer
                              : CropSubject.question,
                        ),
                      ),
                    );
                cropResult = result;
                popped = true;
              },
              child: const Text('打开框选'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开框选'));
    await tester.pump();
    // 页面读原图与解析要等真实异步，逐轮放行一小段。
    await waitFor(tester, find.text(forAnswer ? '框选作答' : '框选题目'));
    // 原图读完之前底栏按钮是空的，先等读图落定（读失败时这里换成说明）。
    await waitForGone(tester, find.byType(PageLoading));
    // 转场走完再点按；Crop 的解析指示一直在转，不能等全局 settle。
    await tester.pump(const Duration(milliseconds: 500));
  }

  /// 等到框选页交出结果；裁剪与压缩各跑一次 isolate，需要真实时间。
  Future<void> waitPopped(WidgetTester tester) async {
    for (var round = 0; round < 300 && !popped; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(popped, isTrue, reason: '框选页应当已经交回结果');
    // 退场动画走完再核对页面确实离开了。
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
  }

  /// 走题图入口从相册取一张：取到之后自动进框选，结果交回 [pickedImage]。
  Future<void> openGalleryPick(
    WidgetTester tester, {
    bool forAnswer = false,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 844),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () async {
                pickedImage = await pickCaptureWithinLimit(
                  context,
                  ImageSource.gallery,
                  current: 0,
                  subject: forAnswer
                      ? CropSubject.answer
                      : CropSubject.question,
                );
                popped = true;
              },
              child: const Text('从相册取图'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('从相册取图'));
    await tester.pump();
    await waitFor(tester, find.text(forAnswer ? '框选作答' : '框选题目'));
    await waitForGone(tester, find.byType(PageLoading));
    await tester.pump(const Duration(milliseconds: 500));
  }

  testWidgets('点标题栏的叉号等于放弃这张图，不留下裁剪文件', (tester) async {
    await openCrop(tester, sourcePath: writeSource());

    await tester.tap(find.byKey(const ValueKey('question-crop-cancel')));
    await waitPopped(tester);

    expect(cropResult, isNull);
    expect(find.byType(QuestionCropPage), findsNothing);
    expect(
      Directory(workDir.path)
          .listSync()
          .where((entity) => p.basename(entity.path).startsWith('crop-')),
      isEmpty,
    );
    expect(tester.takeException(), isNull);
  });

  test('竖图按长边压缩时缩的是高', () async {
    final tall = img.encodeJpg(img.Image(width: 40, height: 80));
    final shrunk = img.decodeJpg(
      await shrinkCaptureImage(tall, maxSide: 20, quality: 90),
    )!;
    expect(shrunk.width, 10);
    expect(shrunk.height, 20);
  });

  for (final forAnswer in [false, true]) {
    testWidgets('拍摄${forAnswer ? '作答' : '题目'}时点重拍要求再拍一张，不带裁剪结果', (
      tester,
    ) async {
      await openCrop(
        tester,
        sourcePath: writeSource(),
        allowRetake: true,
        forAnswer: forAnswer,
      );

      await tester.tap(find.byKey(const ValueKey('question-crop-retake')));
      await waitPopped(tester);

      expect(cropResult, isNotNull);
      expect(cropResult!.retake, isTrue);
      expect(cropResult!.path, isNull);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('作答从相册取图默认保留整页，和题图用相同上限也不会缩进四边', (tester) async {
    final source = File(p.join(directory.path, 'answer.jpg'))
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 96, height: 128)));
    messenger().setMockMethodCallHandler(
      imagePickerChannel,
      (call) async => source.path,
    );
    await openGalleryPick(tester, forAnswer: true);
    await waitForGone(tester, find.byType(forui.FCircularProgress));
    expect(find.textContaining('默认保留整页'), findsOneWidget);
    expect(find.textContaining('框住一道题'), findsNothing);
    expect(find.byKey(const ValueKey('question-crop-retake')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitPopped(tester);
    final output = img.decodeJpg(File(pickedImage!.path).readAsBytesSync())!;
    expect((output.width, output.height), (96, 128));
    expect(source.existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('拍作答时主动拖动四角后只保存框内内容', (tester) async {
    await openCrop(
      tester,
      sourcePath: writeSource(),
      allowRetake: true,
      forAnswer: true,
    );
    await waitForGone(tester, find.byType(forui.FCircularProgress));
    final image = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('question-crop-stage')),
        matching: find.byType(Image),
      ),
    );
    await tester.dragFrom(
      image.topLeft + const Offset(4, 4),
      const Offset(72, 54),
    );
    await tester.pump(const Duration(milliseconds: 180));
    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitPopped(tester);
    final output = img.decodeJpg(File(cropResult!.path!).readAsBytesSync())!;
    expect(output.width, lessThan(64));
    expect(output.height, lessThan(48));
    expect(tester.takeException(), isNull);
  });

  testWidgets('原图读不出来时说明原图还在并可以返回', (tester) async {
    await openCrop(
      tester,
      sourcePath: p.join(workDir.path, 'not-a-real-shot.jpg'),
    );

    expect(find.text('读取这张图片没有完成，可以重新拍一张或换一张。'), findsOneWidget);
    await tester.tap(find.text('返回'));
    await waitPopped(tester);
    expect(cropResult, isNull);
    expect(tester.takeException(), isNull);
  });

  test('文件写完时框选页已退出，只清理未交付的裁剪副本', () async {
    final source = File(writeSource());
    final original = source.readAsBytesSync();
    late File output;
    await saveQuestionCrop(
      directory.path,
      original,
      deliver: (path) {
        output = File(path);
        expect(output.readAsBytesSync(), original);
        return false;
      },
    );
    expect(output.existsSync(), isFalse);
    expect(source.readAsBytesSync(), original);
  });

  testWidgets('裁剪结果写不进去时给出说明并留在框选页', (tester) async {
    // 输出目录的位置上先放一个同名文件：裁剪算完也建不出目录。
    final blocker = File(p.join(workDir.path, 'not-a-directory'))
      ..writeAsBytesSync(const [1, 2, 3]);
    await openCrop(tester, sourcePath: writeSource(), outputDir: blocker.path);
    await waitForGone(tester, find.byType(forui.FCircularProgress));

    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitFor(tester, find.text('裁剪失败，可以再试一次或者取消'));
    expect(popped, isFalse);
    expect(find.byType(QuestionCropPage), findsOneWidget);

    // 说明只提示再试或取消，不等于放弃；叉号仍然可以离开这一页。
    await tester.tap(find.byKey(const ValueKey('question-crop-cancel')));
    await waitPopped(tester);
    expect(cropResult, isNull);
    await tester.pump(const Duration(seconds: 6));
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认之后写出一张 JPEG 并带着路径返回', (tester) async {
    await openCrop(tester, sourcePath: writeSource());

    // 等 Crop 把原图解析完，确认按钮这时候才裁得动。
    await waitForGone(tester, find.byType(forui.FCircularProgress));
    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitPopped(tester);

    expect(cropResult, isNotNull);
    expect(cropResult!.retake, isFalse);
    final path = cropResult!.path;
    expect(path, isNotNull);
    expect(p.basename(path!), startsWith('crop-'));
    expect(p.extension(path), '.jpg');
    final bytes = File(path).readAsBytesSync();
    final decoded = img.decodeJpg(bytes);
    expect(decoded, isNotNull);
    expect(bytes, isNotEmpty);
    // 长边压到 1600 以内：这张 64×48 的小图不会被放大或超出上限。
    expect(decoded!.width, lessThanOrEqualTo(1600));
    expect(decoded.height, lessThanOrEqualTo(1600));
    expect(
      Directory(workDir.path)
          .listSync()
          .where((entity) => p.basename(entity.path).startsWith('crop-')),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册取图后取消框选，缓存里的原图副本被清掉', (tester) async {
    final source = File(p.join(directory.path, 'gallery-pick.jpg'))
      ..writeAsBytesSync(
        img.encodeJpg(img.Image(width: 64, height: 48), quality: 95),
      );
    messenger().setMockMethodCallHandler(
      imagePickerChannel,
      (call) async => source.path,
    );
    await openGalleryPick(tester);
    expect(find.byType(QuestionCropPage), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('question-crop-cancel')));
    await waitPopped(tester);

    // 取消框选等于放弃这张图，取图组件写进缓存的副本不再需要。
    expect(pickedImage, isNull);
    expect(source.existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('相册取图确认框选后交出裁剪结果，原图副本被清掉', (tester) async {
    final source = File(p.join(directory.path, 'gallery-pick-confirm.jpg'))
      ..writeAsBytesSync(
        img.encodeJpg(img.Image(width: 64, height: 48), quality: 95),
      );
    messenger().setMockMethodCallHandler(
      imagePickerChannel,
      (call) async => source.path,
    );
    await openGalleryPick(tester);

    await waitForGone(tester, find.byType(forui.FCircularProgress));
    await tester.tap(find.byKey(const ValueKey('question-crop-confirm')));
    await waitPopped(tester);

    expect(pickedImage, isNotNull);
    final path = pickedImage!.path;
    expect(p.basename(path), startsWith('crop-'));
    expect(File(path).existsSync(), isTrue);
    expect(source.existsSync(), isFalse);
    expect(tester.takeException(), isNull);
  });
}
