import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

/// 切面着色器在圆角处的连续性。
///
/// 页签选中滑块的圆角 12 小于短边一半，走的是超椭圆距离场：圆弧段与超椭圆弧段
/// 在 45 度处接缝，两套八分之一参数又各在 45 度上切换。接缝上的距离只要有一点
/// 台阶，1.2 宽的高光走到那里就会先亮一下再消失，四个圆角各留下一个白点。这里
/// 逐像素核对两件事：圆角上不许有孤立的亮点，顶缘的高光仍然比面亮。
void main() {
  /// 找孤立亮点：一个像素明显亮于它周围一圈，而周围那一圈本身并不亮。
  ///
  /// 切面沿边的渐变每像素只有两三个亮度单位，差到 12 就不是渐变而是台阶了；
  /// 差到 25 才报会漏掉圆角上那个十几个单位的小白点，所以门槛取 12。
  List<(int, int)> isolatedBrightPixels(List<int> rgba, int width, int height) {
    double lum(int x, int y) {
      final index = (y * width + x) * 4;
      return 0.2126 * rgba[index] +
          0.7152 * rgba[index + 1] +
          0.0722 * rgba[index + 2];
    }

    final hits = <(int, int)>[];
    for (var y = 1; y < height - 1; y++) {
      for (var x = 1; x < width - 1; x++) {
        final value = lum(x, y);
        if (value < 80) continue;
        final ring = <double>[];
        for (var dy = -1; dy <= 1; dy++) {
          for (var dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            ring.add(lum(x + dx, y + dy));
          }
        }
        ring.sort();
        if (value - ring[4] > 12 && ring.last < value - 6) {
          hits.add((x, y));
        }
      }
    }
    return hits;
  }

  /// 画一块玻璃并取回像素；[radius] 决定走超椭圆还是圆角矩形的精确解。
  Future<({List<int> rgba, int width, int height, double face})> render(
    WidgetTester tester, {
    required double radius,
    required bool light,
    double width = 153,
    double height = 38,
    double dpr = 3.5,
  }) async {
    final background = light
        ? const Color(0xFFF2F2F7)
        : const Color(0xFF1C1C1E);
    final face = light ? const Color(0xFFFAFAFC) : const Color(0xFF3C3C3E);
    final physicalWidth = (200 * dpr).round();
    final physicalHeight = (90 * dpr).round();
    tester.view.physicalSize = Size(
      physicalWidth.toDouble(),
      physicalHeight.toDouble(),
    );
    tester.view.devicePixelRatio = dpr;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final borderRadius = BorderRadius.all(Radius.circular(radius));
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: ColoredBox(
            color: background,
            child: Center(
              child: SizedBox(
                width: width,
                height: height,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ClipRSuperellipse(
                        borderRadius: borderRadius,
                        child: ColoredBox(color: face),
                      ),
                    ),
                    Positioned.fill(
                      child: CustomPaint(
                        painter: ZhixinGlassChromePainter(
                          borderRadius: borderRadius,
                          textDirection: TextDirection.ltr,
                          light: light,
                          reduceTransparency: false,
                          solidBorderColor: const Color(0xFF3A3A3C),
                          pixelRatio: dpr,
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
    final rgba = await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: dpr);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    return (
      rgba: rgba!.toList(growable: false),
      width: physicalWidth,
      height: physicalHeight,
      face:
          0.2126 * (face.r * 255) +
          0.7152 * (face.g * 255) +
          0.0722 * (face.b * 255),
    );
  }

  testWidgets('超椭圆圆角上没有孤立的高光点', (tester) async {
    await ZhixinGlassSurface.load();
    expect(ZhixinGlassSurface.available, isTrue);

    for (final light in [false, true]) {
      final painted = await render(tester, radius: 12, light: light);
      final hits = isolatedBrightPixels(
        painted.rgba,
        painted.width,
        painted.height,
      );
      expect(
        hits,
        isEmpty,
        reason: '圆角处的法线应在接缝上连续；${light ? '浅色' : '深色'}下在 $hits 处出现孤立亮点',
      );
    }
  });

  testWidgets('顶缘高光仍然比玻璃面亮', (tester) async {
    await ZhixinGlassSurface.load();
    expect(ZhixinGlassSurface.available, isTrue);

    final painted = await render(tester, radius: 12, light: false);
    final width = painted.width;
    final height = painted.height;
    final centerX = width ~/ 2;
    final top = ((height - 38 * 3.5) / 2).round();

    double lum(int x, int y) {
      final index = (y * width + x) * 4;
      return 0.2126 * painted.rgba[index] +
          0.7152 * painted.rgba[index + 1] +
          0.0722 * painted.rgba[index + 2];
    }

    var topEdge = 0.0;
    for (var y = top; y <= top + 6; y++) {
      final value = lum(centerX, y);
      if (value > topEdge) topEdge = value;
    }
    expect(topEdge, greaterThan(painted.face + 20), reason: '顶缘应有一道加色高光');
  });

  testWidgets('胶囊走圆角矩形的精确解，也不留孤立亮点', (tester) async {
    await ZhixinGlassSurface.load();
    expect(ZhixinGlassSurface.available, isTrue);

    final painted = await render(tester, radius: 999, light: false);
    final hits = isolatedBrightPixels(
      painted.rgba,
      painted.width,
      painted.height,
    );
    expect(hits, isEmpty, reason: '胶囊边上出现孤立亮点：$hits');
  });

  test('圆角超过短边一半时按短边折半，底栏取 999 画出来就是胶囊', () async {
    // 底栏净高 62：取控件圆角 24 时两侧各留一段直边，左侧仍是实心的圆角矩形；
    // 取 999 时绘制按短边折半，与直接取半高 31 画出同一条轮廓。
    const width = 120;
    const height = 62;
    Future<int Function(int, int)> paint(double radius) async {
      final recorder = ui.PictureRecorder();
      Canvas(recorder).drawRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          const Rect.fromLTWH(0, 0, 120, 62),
          Radius.circular(radius),
        ),
        Paint()..color = const Color(0xFF000000),
      );
      final image = await recorder.endRecording().toImage(width, height);
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final alpha = data!.buffer.asUint8List();
      image.dispose();
      return (int x, int y) => alpha[(y * width + x) * 4 + 3];
    }

    final control = await paint(24);
    final halfHeight = await paint(31);
    final huge = await paint(999);

    expect(control(8, 8), greaterThan(0), reason: '取 24 的圆角时左上角是实心的');
    expect(halfHeight(8, 8), 0, reason: '取半高时左侧收成半圆');
    expect(huge(8, 8), 0, reason: '取 999 时同样收成半圆');
    expect(huge(2, 23), greaterThan(0), reason: '半圆里面仍然是实心的');
    expect(huge(60, 1), greaterThan(0), reason: '上下边缘中部仍然贴着外框');
  });
}
