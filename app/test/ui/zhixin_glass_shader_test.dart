import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

/// 切面着色器：加载、绘制与逐像素结果。
///
/// 其余界面测试不加载着色器，走的是渐变近似的退回路径；这里专门覆盖着色器路径，
/// 免得两条路只测到一条。
void main() {
  testWidgets('切面着色器可加载，深色胶囊顶缘比面亮', (tester) async {
    await ZhixinGlassSurface.load();
    expect(
      ZhixinGlassSurface.available,
      isTrue,
      reason:
          'shaders/zhixin_glass_surface.frag 应在 pubspec 的 flutter.shaders 里',
    );

    tester.view.physicalSize = const Size(480, 480);
    tester.view.devicePixelRatio = 4;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const radius = BorderRadius.all(Radius.circular(999));
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: ColoredBox(
            color: const Color(0xFF121212),
            child: Center(
              child: SizedBox(
                width: 44,
                height: 44,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ClipRSuperellipse(
                        borderRadius: radius,
                        child: Stack(
                          children: [
                            Positioned.fill(
                              child: CustomPaint(
                                painter: const ZhixinGlassBevelPainter(
                                  borderRadius: radius,
                                  textDirection: TextDirection.ltr,
                                  pixelRatio: 4,
                                ),
                              ),
                            ),
                            Positioned.fill(
                              child: BackdropFilter(
                                filter: ZhixinGlass.filterFor(
                                  light: false,
                                  shortSide: 44,
                                ),
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Positioned.fill(
                      child: CustomPaint(
                        painter: const ZhixinGlassChromePainter(
                          borderRadius: radius,
                          textDirection: TextDirection.ltr,
                          light: false,
                          reduceTransparency: false,
                          solidBorderColor: Color(0xFFE5E5EA),
                          pixelRatio: 4,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final result = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 4);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!;
    });

    // 480 见方、4 倍：胶囊在正中，顶缘在 38 逻辑点、即 152 像素处。
    final px = result!.buffer.asUint8List();
    final width = 480;
    int red(int x, int y) => px[(y * width + x) * 4];
    // 高光最亮的一两像素贴着轮廓，取顶缘往里三像素里的最大值。
    var insideTop = 0;
    for (var y = 152; y <= 156; y++) {
      final value = red(240, y);
      if (value > insideTop) insideTop = value;
    }
    final center = red(240, 240);
    final outside = red(240, 60);

    expect(outside, lessThan(40), reason: '胶囊之外应是页面底色');
    // 轮廓压在外缘：紧贴胶囊外侧的那一像素应比页面底色暗。
    final rim = red(150, 240);
    expect(rim, lessThan(outside - 2), reason: '外缘应有一圈暗色轮廓');
    expect(insideTop, greaterThan(center + 8), reason: '加色高光应让顶缘明显比面亮');
  });

  test('切面着色器按影响画面的每一项分键缓存', () async {
    await ZhixinGlassSurface.load();
    expect(ZhixinGlassSurface.available, isTrue);

    ui.FragmentShader? build({
      Size size = const Size(44, 44),
      double radius = 22,
      double pixelRatio = 3,
      int pass = 1,
      Offset? origin,
      double glint = 1.2,
      double contour = 0,
      double bevel = 0,
    }) => ZhixinGlassSurface.shader(
      size: size,
      radius: radius,
      pixelRatio: pixelRatio,
      pass: pass,
      origin: origin,
      glint: glint,
      contour: contour,
      bevel: bevel,
    );

    final base = build();
    expect(base, isNotNull);
    expect(
      identical(build(), base),
      isTrue,
      reason: '同一组尺寸、圆角、像素比、档位与中心点应复用同一个实例，不再写 uniform',
    );
    // 每一项都在键里：少一项，同一份实例就会被画到别的位置上，高光也跟着移位。
    expect(identical(build(size: const Size(48, 44)), base), isFalse);
    expect(identical(build(radius: 20), base), isFalse);
    expect(identical(build(pixelRatio: 2), base), isFalse);
    expect(identical(build(pass: 0), base), isFalse);
    expect(identical(build(origin: const Offset(10, 10)), base), isFalse);
    expect(identical(build(glint: 1.3), base), isFalse);
    expect(identical(build(contour: 0.4), base), isFalse);
    expect(identical(build(bevel: 0.04), base), isFalse);
  });

  test('同一档内的强度落在同一个键上', () async {
    await ZhixinGlassSurface.load();

    ui.FragmentShader? build(double glint) => ZhixinGlassSurface.shader(
      size: const Size(44, 44),
      radius: 22,
      pixelRatio: 3,
      pass: 1,
      glint: glint,
    );

    // 高光按 0.01 取整：分段滑块一次拖动每帧换一个强度，不分档就会每帧造一个新
    // 实例，缓存只多一次查表，还会把别的表面挤出去。
    expect(
      identical(build(1.200), build(1.204)),
      isTrue,
      reason: '同一档（0.01）内的强度应复用同一个实例',
    );
    expect(identical(build(1.200), build(1.212)), isFalse, reason: '跨档要换实例');
  });

  test('不同表面交替绘制时像素不串，缓存装满后仍然画得一样', () async {
    await ZhixinGlassSurface.load();

    const width = 60;
    const height = 40;

    Future<List<int>> paint({
      required double radius,
      required double strength,
    }) async {
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      final rect = Offset.zero & const Size(width * 1.0, height * 1.0);
      // 深色底：加色高光只有在深底上才看得出来，配色错了这里就会露出来。
      canvas.drawRect(rect, Paint()..color = const Color(0xFF101010));
      ZhixinGlassChromePainter(
        borderRadius: BorderRadius.circular(radius),
        textDirection: TextDirection.ltr,
        light: false,
        reduceTransparency: false,
        solidBorderColor: const Color(0xFFE5E5EA),
        strength: strength,
        pixelRatio: 1,
      ).paint(canvas, rect.size);
      final image = await recorder.endRecording().toImage(width, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List().toList();
    }

    final first = await paint(radius: 18, strength: 1.0);
    final other = await paint(radius: 4, strength: 1.3);
    final again = await paint(radius: 18, strength: 1.0);

    expect(first, isNot(equals(other)), reason: '圆角与强度都不同的两个表面必须画出不同的结果');
    expect(again, equals(first), reason: '中间画过另一个表面之后，回到第一个表面必须还是同一张图');

    // 把缓存灌满并挤出最早的几项，再回到第一个表面：重建出来的实例要一模一样。
    for (var i = 0; i < 300; i++) {
      ZhixinGlassSurface.shader(
        size: const Size(44, 44),
        radius: 22,
        pixelRatio: 3,
        pass: 1,
        glint: 0.5 + i * 0.02,
      );
    }
    final afterEviction = await paint(radius: 18, strength: 1.0);
    expect(afterEviction, equals(first), reason: '被淘汰之后按同一组参数重建，画出来应与第一次完全一致');
  });

  testWidgets('切面高光共用参考强度着色器，清空与淘汰延后到帧末释放', (tester) async {
    await ZhixinGlassSurface.load();
    ZhixinGlassSurface.clearShaderCache();
    await tester.pump();

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    for (final light in const [true, false]) {
      for (final strength in const [0.4, 1.0, 1.3]) {
        ZhixinGlassChromePainter(
          borderRadius: const BorderRadius.all(Radius.circular(999)),
          textDirection: TextDirection.ltr,
          light: light,
          reduceTransparency: false,
          solidBorderColor: const Color(0xFFE5E5EA),
          strength: strength,
          pixelRatio: 3,
        ).paint(canvas, const Size(44, 44));
      }
    }
    recorder.endRecording().dispose();

    expect(
      ZhixinGlassSurface.cachedShaderCount,
      1,
      reason: '浅色、深色与各档强度应共用同一份参考强度着色器',
    );

    ZhixinGlassSurface.clearShaderCache();
    expect(ZhixinGlassSurface.cachedShaderCount, 0);
    expect(ZhixinGlassSurface.pendingDisposeShaderCount, 1);
    await tester.pump();
    expect(ZhixinGlassSurface.pendingDisposeShaderCount, 0);
  });
}
