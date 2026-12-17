import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ui/shared/image_preview.dart';
import 'package:zhixin/ui/design/theme.dart';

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

    expect(find.text('这张原图在本机已经找不到'), findsOneWidget);
    expect(find.byType(InteractiveViewer), findsNothing);
  });
}
