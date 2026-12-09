// 同一个背景分别按“矩阵在外、模糊在内”和“模糊在外、矩阵在内”合成，
// 逐像素比较，确认换顺序不改变结果。
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

Widget _glass({required bool newOrder}) {
  final matrix = ui.ColorFilter.matrix(<double>[
    1.169,
    0,
    0,
    0,
    103,
    0,
    1.169,
    0,
    0,
    102,
    0,
    0,
    1.169,
    0,
    103,
    0,
    0,
    0,
    1,
    0,
  ]);
  final blur = ui.ImageFilter.blur(
    sigmaX: 4.5,
    sigmaY: 4.5,
    tileMode: ui.TileMode.clamp,
  );
  final filter = newOrder
      ? ui.ImageFilter.compose(outer: blur, inner: matrix)
      : ui.ImageFilter.compose(outer: matrix, inner: blur);
  return Stack(
    children: [
      const Positioned.fill(
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF2E5AAC), Color(0xFFD9485F)],
            ),
          ),
        ),
      ),
      Center(
        child: SizedBox(
          width: 120,
          height: 60,
          child: ClipRSuperellipse(
            borderRadius: const BorderRadius.all(Radius.circular(20)),
            child: BackdropFilter(
              filter: filter,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    ],
  );
}

void main() {
  testWidgets('合成顺序对调后逐像素一致', (tester) async {
    tester.view.physicalSize = const Size(480, 320);
    tester.view.devicePixelRatio = 4;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    Future<List<int>> render(bool newOrder) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: RepaintBoundary(
            key: key,
            child: _glass(newOrder: newOrder),
          ),
        ),
      );
      await tester.pump();
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final data = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 2);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        image.dispose();
        return bytes;
      });
      return data!.buffer.asUint8List().toList();
    }

    final before = await render(false);
    final after = await render(true);
    var maxDelta = 0;
    for (var i = 0; i < before.length; i++) {
      final d = (before[i] - after[i]).abs();
      if (d > maxDelta) maxDelta = d;
    }
    // ignore: avoid_print
    print('max channel delta = $maxDelta');
    expect(maxDelta, lessThanOrEqualTo(4), reason: '两种合成顺序应逐像素一致');
  });
}
