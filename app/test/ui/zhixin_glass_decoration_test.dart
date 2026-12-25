import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_glass.dart';

/// 浮层容器的液态玻璃装饰：两层之间的插值、相等判定与裁剪轮廓，以及装饰盒
/// 画笔在实底纱、减少透明度与缺少像素比这三种情况下的绘制。
void main() {
  ZhixinGlassDecoration decoration({
    Color cardColor = const Color(0xFFFFFFFF),
    Color solidBorderColor = const Color(0xFFE5E5EA),
    bool light = true,
    bool reduceTransparency = false,
    double radius = 16,
    bool subtleShadow = false,
    bool frosted = false,
    double solidity = 0.80,
  }) => ZhixinGlassDecoration(
    cardColor: cardColor,
    solidBorderColor: solidBorderColor,
    light: light,
    reduceTransparency: reduceTransparency,
    borderRadius: BorderRadius.circular(radius),
    subtleShadow: subtleShadow,
    frosted: frosted,
    solidity: solidity,
  );

  /// 画一次并取回整幅 RGBA；画布与装饰盒都不经过界面，只量画笔本身。
  Future<List<int>> render(
    WidgetTester tester,
    ZhixinGlassDecoration decoration, {
    int width = 160,
    int height = 160,
    double boxSize = 120,
    Color background = const Color(0xFF101010),
    Offset offset = const Offset(20, 20),
  }) async {
    tester.view.physicalSize = Size(width.toDouble(), height.toDouble());
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      Paint()..color = background,
    );
    decoration.createBoxPainter().paint(
      canvas,
      offset,
      ImageConfiguration(
        size: Size(boxSize, boxSize),
        textDirection: TextDirection.ltr,
      ),
    );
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

  double brightest(List<int> rgba, int width, int x, int fromY, int toY) {
    var value = 0.0;
    for (var y = fromY; y <= toY; y++) {
      final current = luma(rgba, width, x, y);
      if (current > value) value = current;
    }
    return value;
  }

  test('两层装饰之间按进度插值，0.5 之后取后一层的外观', () {
    final a = decoration();
    final b = decoration(
      cardColor: const Color(0xFF000000),
      solidBorderColor: const Color(0xFFFF0000),
      light: false,
      reduceTransparency: true,
      radius: 24,
      subtleShadow: true,
      frosted: true,
      solidity: 0.60,
    );

    final mid = b.lerpFrom(a, 0.5)! as ZhixinGlassDecoration;
    expect(mid.cardColor, Color.lerp(a.cardColor, b.cardColor, 0.5));
    expect(
      mid.solidBorderColor,
      Color.lerp(a.solidBorderColor, b.solidBorderColor, 0.5),
    );
    expect(
      mid.borderRadius,
      BorderRadius.lerp(a.borderRadius, b.borderRadius, 0.5),
    );
    expect(mid.solidity, closeTo(0.70, 1e-9));
    expect(mid.light, isFalse, reason: '进度过半之后取后一层的外观');
    expect(mid.reduceTransparency, isTrue);
    expect(mid.subtleShadow, isTrue);
    expect(mid.frosted, isTrue);

    final early = b.lerpFrom(a, 0.4)! as ZhixinGlassDecoration;
    expect(early.light, isTrue, reason: '进度未过半时仍是前一层的外观');
    expect(early.reduceTransparency, isFalse);
    expect(early.subtleShadow, isFalse);
    expect(early.frosted, isFalse);
    expect(early.solidity, closeTo(0.72, 1e-9));
  });

  test('两种插值写法结果一致，与非玻璃装饰之间退回默认插值', () {
    final a = decoration();
    final b = decoration(
      cardColor: const Color(0xFF000000),
      light: false,
      radius: 8,
      solidity: 0.60,
    );

    expect(a.lerpTo(b, 0.5), b.lerpFrom(a, 0.5));

    // 基类的 lerpFrom / lerpTo 对不认识的装饰返回空，由 [Decoration.lerp] 走到
    // 中点换层。
    const box = BoxDecoration(color: Color(0xFF00FF00));
    expect(a.lerpFrom(box, 0.6), isNull, reason: '对方不是玻璃装饰时交给默认规则');
    expect(a.lerpTo(box, 0.6), isNull);
    expect(a.lerpTo(null, 0.2), isNull);
  });

  test('相等与哈希只由这几项决定，任一项不同即不相等', () {
    final base = decoration();
    expect(base, decoration(), reason: '同样的参数得到相等的装饰');
    expect(base.hashCode, decoration().hashCode);

    final variants = <String, ZhixinGlassDecoration>{
      '卡片色': decoration(cardColor: const Color(0xFFF2F2F7)),
      '描边色': decoration(solidBorderColor: const Color(0xFF000000)),
      '外观': decoration(light: false),
      '减少透明度': decoration(reduceTransparency: true),
      '圆角': decoration(radius: 12),
      '轻量投影': decoration(subtleShadow: true),
      '磨砂': decoration(frosted: true),
      '实底不透明度': decoration(solidity: 0.7),
    };
    for (final entry in variants.entries) {
      expect(entry.value == base, isFalse, reason: '${entry.key}不同应当不相等');
    }
  });

  test('裁剪路径按超椭圆收四个角，四边中部仍贴外框', () {
    final path = decoration().getClipPath(
      const Rect.fromLTWH(0, 0, 120, 80),
      TextDirection.ltr,
    );
    expect(path.contains(const Offset(60, 40)), isTrue);
    expect(path.contains(const Offset(60, 1)), isTrue, reason: '顶边中部不收角');
    expect(path.contains(const Offset(60, 79)), isTrue);
    expect(path.contains(const Offset(1, 1)), isFalse, reason: '左上角被圆角切掉');
    expect(path.contains(const Offset(118, 78)), isFalse);
  });

  testWidgets('卡片色纱几乎不透，外缘另画高光与描边', (tester) async {
    const size = 160;
    final rgba = await render(tester, decoration());

    final inside = luma(rgba, size, 80, 80);
    expect(inside, greaterThan(200), reason: '默认实底 0.8：面上压一层几乎不透明的卡片色');
    final edge = brightest(rgba, size, 80, 19, 21);
    expect(edge, greaterThan(inside + 10), reason: '外缘的加色高光比面亮，玻璃边界不会只剩一条描边');
    expect(
      luma(rgba, size, 80, 110),
      lessThan(luma(rgba, size, 80, 30)),
      reason: '色纱自上而下略微变薄，底缘比顶缘淡一档',
    );
  });

  testWidgets('实底纱低于 0.7 时在非零偏移处补回顶壁内阴影', (tester) async {
    const size = 400;
    const offset = Offset(20, 20);
    Future<List<int>> paint(double solidity) => render(
      tester,
      decoration(solidity: solidity),
      width: size,
      height: size,
      boxSize: 240,
      background: const Color(0xFFFFFFFF),
      offset: offset,
    );

    final translucent = await paint(0.60);
    final solid = await paint(0.80);

    // 内阴影跟随装饰盒偏移到 offset.dy = 20，带高 28、峰值约在第 29 行。
    expect(
      brightest(translucent, size, 200, 25, 32),
      lessThan(luma(translucent, size, 200, 80) - 3),
      reason: '纱薄到能看见底色时，顶缘要压一层内阴影，否则面板上缘是一条平白边',
    );
    expect(
      brightest(solid, size, 200, 25, 32),
      closeTo(luma(solid, size, 200, 80), 0.5),
      reason: '默认实底 0.8 不补内阴影，整块面是平的',
    );
    expect(
      luma(translucent, size, 200, 9),
      closeTo(255, 0.5),
      reason: '内阴影应跟随 offset 绘制，不能留在画布左上角',
    );
  });

  testWidgets('磨砂底面自上而下从 0.86 淡到 0.78', (tester) async {
    const size = 160;
    final rgba = await render(tester, decoration(frosted: true));

    final top = luma(rgba, size, 80, 30);
    final bottom = luma(rgba, size, 80, 110);
    expect(top, greaterThan(215), reason: '磨砂底面比普通色纱更实，压在模糊遮罩上仍读得清文字');
    expect(bottom, lessThan(top - 8), reason: '下缘比上缘多透一档');
  });

  testWidgets('减少透明度时只画实底卡片色，不铺渐变也不画切面', (tester) async {
    const size = 160;
    final rgba = await render(tester, decoration(reduceTransparency: true));

    final center = luma(rgba, size, 80, 80);
    expect(center, closeTo(255, 1), reason: '减少透明度时退回实色卡片');
    expect(
      luma(rgba, size, 80, 30),
      closeTo(center, 1),
      reason: '没有渐变与内阴影，整块卡片是同一个颜色',
    );
  });

  test('面层颜色按自发光、透射与色度增益换算', () {
    const black = Color(0xFF000000);
    const white = Color(0xFFFFFFFF);
    const gray = Color(0xFF808080);
    const red = Color(0xFFFF0000);

    // 浅色：自发光 #FDFCFD 按 0.30 叠上去，透射 0.70，色度增益 1.20。
    final lightOnBlack = ZhixinGlass.faceOn(black, light: true);
    expect(lightOnBlack.a, 1.0);
    expect(lightOnBlack.r * 255, closeTo(76, 1));
    expect(lightOnBlack.g * 255, closeTo(76, 1));

    final lightOnWhite = ZhixinGlass.faceOn(white, light: true);
    expect(lightOnWhite.r * 255, closeTo(254, 1), reason: '纯白内容上到接近纯白');

    // 深色：自发光 #202020 按 0.80 叠上去，透射 0.60。
    final darkOnWhite = ZhixinGlass.faceOn(white, light: false);
    expect(darkOnWhite.r * 255, closeTo(179, 2));
    final darkOnBlack = ZhixinGlass.faceOn(black, light: false);
    expect(darkOnBlack.r * 255, closeTo(26, 1));

    // 灰底三通道一致；带色相的底按色度增益拉开。
    final lightOnGray = ZhixinGlass.faceOn(gray, light: true);
    expect(lightOnGray.r, closeTo(lightOnGray.g, 0.002));
    expect(lightOnGray.g, closeTo(lightOnGray.b, 0.002));
    final lightOnRed = ZhixinGlass.faceOn(red, light: true);
    expect(
      lightOnRed.r,
      greaterThan(lightOnRed.g + 0.15),
      reason: '色度增益把底色相拉回来一部分，不是单纯提亮',
    );
  });

  testWidgets('没有给滤镜时按当前外观取背景模糊', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        home: Center(
          child: SizedBox(
            width: 48,
            height: 48,
            child: Builder(
              builder: (context) =>
                  ZhixinGlass.backdropFilter(context, child: const SizedBox()),
            ),
          ),
        ),
      ),
    );

    final filter = tester
        .widget<BackdropFilter>(find.byType(BackdropFilter))
        .filter;
    expect(
      filter,
      same(ZhixinGlass.filterFor(light: true)),
      reason: '不给滤镜时按浅色外观与短边默认档取面层滤镜',
    );
  });
}
