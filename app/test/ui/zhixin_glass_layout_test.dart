import 'dart:async';
import 'dart:ui'
    as ui
    show
        Canvas,
        Color,
        FragmentProgram,
        ImageFilter,
        ImageByteFormat,
        Paint,
        PictureRecorder,
        Rect,
        Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

/// 在给定画布上画一次并取回 RGBA。
Future<List<int>> _render(
  int width,
  int height,
  void Function(ui.Canvas canvas) paint,
) async {
  final recorder = ui.PictureRecorder();
  paint(ui.Canvas(recorder));
  final image = await recorder.endRecording().toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return data!.buffer.asUint8List().toList(growable: false);
}

double _luma(List<int> rgba, int width, int x, int y) {
  final index = (y * width + x) * 4;
  return 0.2126 * rgba[index] +
      0.7152 * rgba[index + 1] +
      0.0722 * rgba[index + 2];
}

Widget _wrap(Widget child) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) => MediaQuery(
    data: MediaQuery.of(context),
    child: forui.FTheme(data: zhixinForuiTheme, child: home!),
  ),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  setUp(() {
    ZhixinGlassSurface.resetProgramForTest();
  });

  tearDown(() {
    ZhixinGlassSurface.resetProgramForTest();
  });

  testWidgets('同一 48 dp 玻璃在宽松与紧约束下取同一档模糊', (tester) async {
    ui.ImageFilter? filterOf() => tester
        .widget<BackdropFilter>(
          find.descendant(
            of: find.byType(ZhixinLiquidGlass),
            matching: find.byType(BackdropFilter),
          ),
        )
        .filter;

    // 紧约束：父级直接把 48×48 压在玻璃上。
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 48,
          height: 48,
          child: ZhixinLiquidGlass(child: const SizedBox.expand()),
        ),
      ),
    );
    final tight = filterOf();

    // 宽松约束：父级只给上限，玻璃按内容自己收到 48×48。
    await tester.pumpWidget(
      _wrap(ZhixinLiquidGlass(child: const SizedBox(width: 48, height: 48))),
    );
    final loose = filterOf();

    expect(loose, same(tight), reason: '同一块 48 dp 玻璃在两种约束下应按同一实际短边取模糊档');
    expect(
      tight,
      same(ZhixinGlass.filterFor(light: true, shortSide: 48)),
      reason: '模糊档应取自玻璃的实际短边，而不是父级给出的上限',
    );
  });

  test('并发预热等待同一个加载任务', () async {
    var calls = 0;
    final gate = Completer<void>();
    ZhixinGlassSurface.programLoader = (asset) async {
      calls++;
      await gate.future;
      return ui.FragmentProgram.fromAsset(asset);
    };

    final first = ZhixinGlassSurface.load();
    final second = ZhixinGlassSurface.load();
    var secondDone = false;
    unawaited(second.then((_) => secondDone = true));
    await Future<void>.delayed(Duration.zero);

    expect(calls, 1, reason: '同一时刻只应发起一次着色器加载');
    expect(secondDone, isFalse, reason: '后到的预热应等待同一个加载任务，而不是先返回');
    expect(ZhixinGlassSurface.available, isFalse);

    gate.complete();
    await first;
    await second;
    expect(calls, 1);
    expect(ZhixinGlassSurface.available, isTrue);
  });

  test('着色器加载失败后仍可重试', () async {
    var calls = 0;
    ZhixinGlassSurface.programLoader = (asset) {
      calls++;
      if (calls == 1) throw StateError('模拟着色器加载失败');
      return ui.FragmentProgram.fromAsset(asset);
    };

    await ZhixinGlassSurface.load();
    expect(calls, 1);
    expect(ZhixinGlassSurface.available, isFalse);

    await ZhixinGlassSurface.load();
    expect(calls, 2);
    expect(ZhixinGlassSurface.available, isTrue);
  });

  test('内阴影按非零偏移压在上缘，底壁只留一半', () async {
    const width = 120;
    const height = 120;
    const face = ui.Color(0xFF808080);
    const origin = 28.0;
    const size = ui.Size(64, 64);
    final rgba = await _render(width, height, (canvas) {
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 120, 120),
        ui.Paint()..color = face,
      );
      canvas.save();
      canvas.translate(origin, origin);
      const border = BorderRadius.all(Radius.circular(16));
      canvas.drawRSuperellipse(
        border.toRSuperellipse(const ui.Rect.fromLTWH(0, 0, 64, 64)),
        ui.Paint()..color = face,
      );
      const ZhixinGlassBevelPainter(
        borderRadius: border,
        textDirection: TextDirection.ltr,
      ).paint(canvas, size);
      canvas.restore();
    });

    final centerX = width ~/ 2;
    final top = _luma(rgba, width, centerX, origin.toInt() + 9);
    final bottom = _luma(
      rgba,
      width,
      centerX,
      (origin + size.height).toInt() - 9,
    );
    expect(
      top,
      lessThan(bottom - 1),
      reason: '光从上方来：内阴影峰值落在上缘，底壁按 0.5 方向性只留一半',
    );
  });

  test('外投影按非零偏移落在下缘，左右对称', () async {
    const width = 160;
    const height = 160;
    const face = ui.Color(0xFFFFFFFF);
    const background = ui.Color(0xFFF0F0F0);
    const origin = 48.0;
    const size = ui.Size(64, 64);
    final rgba = await _render(width, height, (canvas) {
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 160, 160),
        ui.Paint()..color = background,
      );
      canvas.save();
      canvas.translate(origin, origin);
      const border = BorderRadius.all(Radius.circular(16));
      canvas.drawRSuperellipse(
        border.toRSuperellipse(const ui.Rect.fromLTWH(0, 0, 64, 64)),
        ui.Paint()..color = face,
      );
      const ZhixinGlassShadowPainter(
        borderRadius: border,
        textDirection: TextDirection.ltr,
        light: true,
        reduceTransparency: false,
      ).paint(canvas, size);
      canvas.restore();
    });

    final centerX = width ~/ 2;
    final above = _luma(rgba, width, centerX, origin.toInt() - 6);
    final below = _luma(
      rgba,
      width,
      centerX,
      (origin + size.height).toInt() + 8,
    );
    final left = _luma(rgba, width, origin.toInt() - 6, height ~/ 2);
    final right = _luma(
      rgba,
      width,
      (origin + size.width).toInt() + 6,
      height ~/ 2,
    );
    expect(below, lessThan(above - 4), reason: '投影偏移向下，下缘应比上缘暗');
    expect((left - right).abs(), lessThan(2), reason: '投影只有纵向偏移，左右应一致');
  });

  test('降低透明度时实色描边仍与卡片底色分开', () async {
    const width = 120;
    const height = 120;
    const card = ui.Color(0xFFFDFCFD);
    const borderColor = ui.Color(0xFF8E8E93);
    const origin = 28.0;
    const size = ui.Size(64, 64);
    final rgba = await _render(width, height, (canvas) {
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 120, 120),
        ui.Paint()..color = card,
      );
      canvas.save();
      canvas.translate(origin, origin);
      const ZhixinGlassChromePainter(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        textDirection: TextDirection.ltr,
        light: true,
        reduceTransparency: true,
        solidBorderColor: borderColor,
      ).paint(canvas, size);
      canvas.restore();
    });

    final centerX = width ~/ 2;
    final edge = _luma(rgba, width, centerX, origin.toInt());
    final inside = _luma(rgba, width, centerX, height ~/ 2);
    expect(edge, lessThan(inside - 30), reason: '减少透明度时边框退回实色描边，仍要把玻璃边界画出来');
  });
}
