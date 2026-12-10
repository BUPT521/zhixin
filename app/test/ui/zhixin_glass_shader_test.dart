import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/zhixin_glass.dart';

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
}
