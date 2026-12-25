import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/image_preview.dart';

import '../support/counting_animation.dart';

Widget _host(Widget child, {bool toast = false}) => forui.FTheme(
  data: zhixinForuiTheme,
  child: MaterialApp(
    theme: zhixinTheme,
    builder: (context, child) => toast ? forui.FToaster(child: child!) : child!,
    home: Scaffold(body: child),
  ),
);

void main() {
  testWidgets('缩略图按显示宽度解码并以裁切方式填满', (tester) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    final dir = Directory.systemTemp.createTempSync('zhixin-thumb-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'shot.png'))
      ..writeAsBytesSync(img.encodePng(img.Image(width: 8, height: 8)));

    await tester.pumpWidget(
      _host(ImageThumbnail(path: file.path, width: 160, height: 120)),
    );

    final image = tester.widget<Image>(find.byType(Image));
    expect(image.width, 160);
    expect(image.height, 120);
    expect(image.fit, BoxFit.cover);
    expect(
      (image.image as ResizeImage).width,
      320,
      reason: '160 逻辑像素在 2 倍屏上按 320 像素解码',
    );
  });

  testWidgets('图片读不到时显示统一占位，说明文字与图片图标都看得见', (tester) async {
    final dir = Directory.systemTemp.createTempSync('zhixin-missing-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final missing = p.join(dir.path, 'missing.jpg');

    await tester.pumpWidget(
      _host(
        ImageThumbnail(
          path: missing,
          width: 150,
          height: 120,
          errorLabel: '本机没有这张原图',
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();

    expect(find.byType(ImagePlaceholder), findsOneWidget);
    expect(find.text('本机没有这张原图'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.image), findsOneWidget);
  });

  testWidgets('紧凑占位不写说明时只画图片图标', (tester) async {
    await tester.pumpWidget(
      _host(const ImagePlaceholder(width: 64, height: 64)),
    );
    expect(find.byIcon(FLucideIcons.image), findsOneWidget);
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('预览的原图已经找不到时给短提示，不打开空预览', (tester) async {
    final dir = Directory.systemTemp.createTempSync('zhixin-preview-missing-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final missing = p.join(dir.path, 'missing.jpg');

    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showImagePreview(context, missing),
            child: const Text('预览'),
          ),
        ),
        toast: true,
      ),
    );
    await tester.tap(find.text('预览'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('找不到这张原图'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('放大横图后旋转屏幕，预览按新宽度解码并重新居中', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final dir = Directory.systemTemp.createTempSync('zhixin-preview-rotate-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'wide.png'))
      ..writeAsBytesSync(img.encodePng(img.Image(width: 1440, height: 480)));
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showImagePreview(context, file.path),
            child: const Text('预览'),
          ),
        ),
      ),
    );
    final context = tester.element(find.text('预览'));
    await tester.runAsync(() async {
      for (final width in [720, 1440]) {
        await precacheImage(
          ResizeImage(FileImage(file), width: width),
          context,
        );
      }
    });
    await tester.tap(find.text('预览'));
    final viewer = find.byType(InteractiveViewer);
    for (var i = 0; i < 50 && viewer.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    final image = find
        .descendant(of: viewer, matching: find.byType(Image))
        .first;
    expect(tester.getSize(image).width, 336);
    final transform = tester
        .widget<InteractiveViewer>(viewer)
        .transformationController!;
    transform.value = Matrix4.diagonal3Values(2.5, 2.5, 1)
      ..setTranslationRaw(-200, -100, 0);
    await tester.pump();
    expect(tester.widget<InteractiveViewer>(viewer).panEnabled, isTrue);

    tester.view.physicalSize = const Size(720, 360);
    await tester.pumpAndSettle();
    final rotated = tester.widget<InteractiveViewer>(viewer);
    expect(rotated.transformationController!.value, Matrix4.identity());
    expect(rotated.panEnabled, isFalse);
    expect((tester.widget<Image>(image).image as ResizeImage).width, 1440);
    expect(tester.getSize(image).width, 696);
    expect(tester.getCenter(image), const Offset(360, 180));
    expect(tester.takeException(), isNull);
  });

  test('双击放大的动画经 CurveTween 现推，反复双击不向控制器登记监听', () {
    final parent = CountingAnimation();
    final begin = Matrix4.identity();
    final end = Matrix4.diagonal3Values(2.5, 2.5, 1);
    for (var i = 0; i < 100; i++) {
      zoomAnimation(parent, begin: begin, end: end);
    }
    expect(parent.statusListenerAdds, 0, reason: '派生动画不向控制器挂状态监听');
    expect(parent.listenerAdds, 0, reason: '派生动画不向控制器挂值监听');
    // 计数替身本身有效：挂一个监听就该记一次，上面的零才不是空断言。
    parent.addStatusListener((_) {});
    expect(parent.statusListenerAdds, 1, reason: '计数替身本身生效');
  });

  test('双击放大的矩阵按 springSnappy 逐点推得，落定在 2.5 倍', () {
    final parent = CountingAnimation();
    final begin = Matrix4.identity();
    final end = Matrix4.diagonal3Values(2.5, 2.5, 1);
    final animation = zoomAnimation(parent, begin: begin, end: end);
    final tween = Matrix4Tween(begin: begin, end: end);
    final curve = const ZhixinMotion().springSnappy;
    for (final t in [0.0, 0.2, 0.5, 0.8, 1.0]) {
      parent.value = t;
      expect(
        animation.value.storage,
        tween.transform(curve.transform(t)).storage,
        reason: '行程 $t 处的缩放矩阵应与弹簧曲线一致',
      );
    }
    expect(
      animation.value.getMaxScaleOnAxis(),
      closeTo(2.5, 1e-9),
      reason: '双击放大停在 2.5 倍，与改动前的终点一致',
    );
  });

  testWidgets('缩略图重载前清除对应解码尺寸的缓存', (tester) async {
    final images = StreamController<String>.broadcast(sync: true);
    addTearDown(images.close);
    final file = File('thumbnail.png');
    final thumbnail = ResizeImage(FileImage(file), width: 80);
    final key = await thumbnail.obtainKey(ImageConfiguration.empty);
    final cache = PaintingBinding.instance.imageCache;
    cache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Completer<ImageInfo>().future),
    );
    addTearDown(() => cache.evict(key));
    expect(cache.containsKey(key), isTrue);
    await tester.pumpWidget(
      _host(
        CachedImageFile(
          path: file.path,
          images: images.stream,
          cacheWidth: 80,
          builder: (_, revision) => Text('第 $revision 次刷新'),
        ),
      ),
    );
    images.add(file.path);
    await tester.pumpAndSettle();
    expect(cache.containsKey(key), isFalse);
    expect(find.text('第 1 次刷新'), findsOneWidget);
  });

  testWidgets('缓存写入事件到达后只重新加载匹配路径的图片', (tester) async {
    final dir = Directory.systemTemp.createTempSync('zhixin-cached-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final target = p.join(dir.path, 'late.png');
    final other = p.join(dir.path, 'other.png');
    final images = StreamController<String>.broadcast(sync: true);
    addTearDown(images.close);
    final revisions = <int>[];
    final loaded = Completer<void>();

    await tester.pumpWidget(
      _host(
        CachedImageFile(
          path: target,
          images: images.stream,
          builder: (context, revision) {
            revisions.add(revision);
            return Image.file(
              File(target),
              key: ValueKey('$target#$revision'),
              width: 120,
              height: 90,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if ((frame != null || wasSynchronouslyLoaded) &&
                    !loaded.isCompleted) {
                  loaded.complete();
                }
                return child;
              },
              errorBuilder: (_, _, _) => const ImagePlaceholder(
                width: 120,
                height: 90,
                label: '本机没有这张原图',
              ),
            );
          },
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(find.byType(ImagePlaceholder), findsOneWidget);
    expect(revisions, [0]);

    // 无关路径的缓存事件不触发本图重建或换键。
    images.add(other);
    await tester.pump();
    expect(revisions, [0]);

    // 文件落盘后收到匹配路径事件，重新解析并完成首帧解码。
    File(target).writeAsBytesSync(
      img.encodePng(img.Image(width: 8, height: 8)),
      flush: true,
    );
    images.add(target);
    await tester.pump();
    for (var i = 0; i < 40 && !loaded.isCompleted; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump();
    }
    expect(loaded.isCompleted, isTrue, reason: '缓存写入事件后应完成图片解码并渲染首帧');
    expect(revisions, [0, 1]);
    expect(tester.widget<Image>(find.byType(Image)).key, ValueKey('$target#1'));
    expect(find.byType(ImagePlaceholder), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    PaintingBinding.instance.imageCache.clear();
  });

  testWidgets('拖拽关闭与回弹期间只更新背景与位移，不重建 InteractiveViewer 与原图', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    final dir = Directory.systemTemp.createTempSync('zhixin-preview-drag-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'wide.png'))
      ..writeAsBytesSync(img.encodePng(img.Image(width: 720, height: 240)));
    await tester.pumpWidget(
      _host(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showImagePreview(context, file.path),
            child: const Text('预览'),
          ),
        ),
      ),
    );
    final context = tester.element(find.text('预览'));
    await tester.runAsync(() async {
      await precacheImage(ResizeImage(FileImage(file), width: 720), context);
    });
    await tester.tap(find.text('预览'));
    final viewer = find.byType(InteractiveViewer);
    for (var i = 0; i < 50 && viewer.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();

    final image = find
        .descendant(of: viewer, matching: find.byType(Image))
        .first;
    final backdrop = find
        .ancestor(of: viewer, matching: find.byType(ColoredBox))
        .first;
    final viewerWidget = tester.widget<InteractiveViewer>(viewer);
    final imageWidget = tester.widget<Image>(image);
    expect(
      find.ancestor(
        of: find.descendant(of: viewer, matching: find.byType(Material)).first,
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
    expect(tester.widget<ColoredBox>(backdrop).color.a, closeTo(0.72, 1e-6));

    final gesture = await tester.startGesture(tester.getCenter(viewer));
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 36));
    await tester.pump();

    expect(tester.widget<ColoredBox>(backdrop).color.a, lessThan(0.72));
    expect(
      find
          .ancestor(of: image, matching: find.byType(Transform))
          .evaluate()
          .any((e) => (e.widget as Transform).transform.getTranslation().y > 0),
      isTrue,
    );
    expect(
      identical(tester.widget<InteractiveViewer>(viewer), viewerWidget),
      isTrue,
    );
    expect(identical(tester.widget<Image>(image), imageWidget), isTrue);

    await gesture.up();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      identical(tester.widget<InteractiveViewer>(viewer), viewerWidget),
      isTrue,
    );
    expect(identical(tester.widget<Image>(image), imageWidget), isTrue);

    await tester.pumpAndSettle();
    expect(tester.widget<ColoredBox>(backdrop).color.a, closeTo(0.72, 1e-6));
    expect(
      find
          .ancestor(of: image, matching: find.byType(Transform))
          .evaluate()
          .every(
            (e) => (e.widget as Transform).transform.getTranslation().y == 0,
          ),
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });
}
