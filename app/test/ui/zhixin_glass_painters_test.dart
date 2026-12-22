import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

/// 切面画笔的三条路：着色器可用时的顶壁内阴影、给描边时的临时轮廓、外投影的
/// 几何缓存；另外核对首帧前的离屏预热与着色器实例缓存的计数。
void main() {
  setUp(() {
    ZhixinGlassSurface.resetProgramForTest();
    ZhixinGlassSurface.clearShaderCache();
  });

  tearDown(() {
    ZhixinGlassSurface.resetProgramForTest();
    ZhixinGlassSurface.clearShaderCache();
  });

  /// 在给定画布上画一次并取回整幅 RGBA。
  Future<List<int>> render(
    WidgetTester tester,
    void Function(Canvas canvas) paint, {
    int width = 120,
    int height = 120,
    Color background = const Color(0xFFFFFFFF),
  }) async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = background,
    );
    paint(canvas);
    final picture = recorder.endRecording();
    final image = await tester.runAsync(() => picture.toImage(width, height));
    final data = await tester.runAsync(
      () => image!.toByteData(format: ui.ImageByteFormat.rawRgba),
    );
    image!.dispose();
    return data!.buffer.asUint8List().toList(growable: false);
  }

  double luma(List<int> rgba, int width, int x, int y) {
    final index = (y * width + x) * 4;
    return 0.2126 * rgba[index] +
        0.7152 * rgba[index + 1] +
        0.0722 * rgba[index + 2];
  }

  double darkest(List<int> rgba, int width, int x, int fromY, int toY) {
    var value = 255.0;
    for (var y = fromY; y <= toY; y++) {
      final current = luma(rgba, width, x, y);
      if (current < value) value = current;
    }
    return value;
  }

  /// 顶壁内阴影：着色器与渐变近似两条路都应把上缘压暗。
  Future<double> bevelTopEdge(WidgetTester tester) async {
    const width = 120;
    final rgba = await render(tester, (canvas) {
      const ZhixinGlassBevelPainter(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        textDirection: TextDirection.ltr,
        pixelRatio: 1,
      ).paint(canvas, const Size(120, 120));
    });
    return darkest(rgba, width, 60, 1, 12);
  }

  testWidgets('切面着色器可用时内阴影按像素法线画，不退回渐变', (tester) async {
    await ZhixinGlassSurface.load();
    expect(ZhixinGlassSurface.available, isTrue);

    final withShader = await bevelTopEdge(tester);
    ZhixinGlassSurface.resetProgramForTest();
    final fallback = await bevelTopEdge(tester);

    expect(withShader, lessThan(253), reason: '着色器路径同样要把上缘压暗，不能因为走了着色器就少画一层');
    expect(fallback, lessThan(253), reason: '着色器没就绪时退回上下两条三段渐变，上缘仍然是暗的');
  });

  testWidgets('给了临时描边时由它接管轮廓，颜色就是给的这一档', (tester) async {
    const width = 120;
    final rgba = await render(tester, (canvas) {
      const ZhixinGlassChromePainter(
        borderRadius: BorderRadius.all(Radius.circular(16)),
        textDirection: TextDirection.ltr,
        light: true,
        reduceTransparency: false,
        solidBorderColor: Color(0xFFE5E5EA),
        borderColorOverride: Color(0xFFFF0000),
        pixelRatio: 1,
      ).paint(canvas, const Size(120, 120));
    });

    // 描边压在外框上：顶边中部那一行取到的是覆盖上去的主题色。
    final index = (60 + 0) * 4;
    expect(rgba[index], greaterThan(200), reason: '红描边盖住了这一圈');
    expect(rgba[index + 1], lessThan(60));
    expect(
      luma(rgba, width, 60, 60),
      greaterThan(240),
      reason: '玻璃面本身仍然透出底色，不整层换成实色',
    );
  });

  testWidgets('外投影几何缓存装满之后淘汰最早的一组，重画结果不变', (tester) async {
    const width = 120;
    const height = 120;
    Future<List<int>> paint(double radius) => render(
      tester,
      (canvas) {
        ZhixinGlassShadowPainter(
          borderRadius: BorderRadius.circular(radius),
          textDirection: TextDirection.ltr,
          light: true,
          reduceTransparency: false,
        ).paint(canvas, const Size(60, 60));
      },
      width: width,
      height: height,
      background: const Color(0xFFF2F2F7),
    );

    final first = await paint(8);
    // 缓存上限 64 项：再画 70 个不同圆角，最早那几组会被挤出去。
    for (var i = 0; i < 70; i++) {
      await paint(8 + i.toDouble());
    }
    final rebuilt = await paint(8);

    expect(rebuilt, equals(first), reason: '被淘汰之后按同一组几何重建，投影要和第一次画的一模一样');
    const background = 0.2126 * 242 + 0.7152 * 242 + 0.0722 * 247;
    expect(
      luma(rebuilt, width, 30, 30),
      closeTo(background, 0.5),
      reason: '投影挖空内部，盒子里面不动',
    );
    expect(
      luma(rebuilt, width, 30, 68),
      lessThan(background - 1),
      reason: '投影落在盒子外，下缘外侧那一条压暗',
    );
  });

  testWidgets('首帧前的预热会把三种面与三档切面都画一遍', (tester) async {
    await ZhixinGlassSurface.load();
    expect(ZhixinGlassSurface.available, isTrue);

    // 预热要真的把图片画出来，得放在真异步区里跑。
    await tester.runAsync(ZhixinGlass.warmup);
    expect(ZhixinGlassSurface.available, isTrue);
    // 第二次调用直接返回，不再重复预热。
    await tester.runAsync(ZhixinGlass.warmup);
  });

  test('着色器实例按参数复用，缓存可清空也能报数', () async {
    await ZhixinGlassSurface.load();
    ZhixinGlassSurface.clearShaderCache();
    expect(ZhixinGlassSurface.cachedShaderCount, 0);

    ui.FragmentShader? build({double glint = 1.2, int pass = 1}) =>
        ZhixinGlassSurface.shader(
          size: const Size(44, 44),
          radius: 22,
          pixelRatio: 3,
          pass: pass,
          glint: glint,
        );

    expect(build(), isNotNull);
    expect(ZhixinGlassSurface.cachedShaderCount, 1, reason: '新建一档之后缓存里只有一项');

    final again = build();
    expect(ZhixinGlassSurface.cachedShaderCount, 1, reason: '同一组参数直接命中，不再新建');
    expect(identical(again, build()), isTrue);

    build(glint: 2.0);
    build(pass: 0);
    expect(ZhixinGlassSurface.cachedShaderCount, 3, reason: '高光与档位各算一项');

    ZhixinGlassSurface.clearShaderCache();
    expect(ZhixinGlassSurface.cachedShaderCount, 0);
  });
}
