import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';

/// 多段吸附面板：顶部拖拽条把纵拖转给同一个 [DraggableScrollableController]，
/// 面板在几档高度之间跟手移动并吸附；拖过最低档时面板跟着手指下沉，松手按阈值
/// 收起或回弹。这里只操作拖拽条，面板内容与底层页面都不参与。
void main() {
  /// 测试画布 800×600：0.4 档面板高 240 停在 360，0.8 档高 480 停在 120。
  Widget host({
    required List<double> detents,
    double? initialDetent,
    bool reduceMotion = false,
  }) => forui.FTheme(
    data: zhixinForuiTheme,
    child: MaterialApp(
      theme: zhixinTheme,
      builder: (context, home) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: home!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: TextButton(
              onPressed: () => showZhixinSheet<void>(
                context: context,
                title: '多段面板',
                detents: detents,
                initialDetent: initialDetent,
                // 内容比最高档还高，滚动交给面板里的 SingleChildScrollView。
                builder: (_) => const SizedBox(height: 900),
              ),
              child: const Text('打开面板'),
            ),
          ),
        ),
      ),
    ),
  );

  /// 拖拽条在面板顶缘下方 10 到 22 之间，取中点按下。
  Offset handleOf(WidgetTester tester) =>
      tester.getRect(find.byType(ZhixinSheet)).topCenter + const Offset(0, 12);

  double sheetHeight(WidgetTester tester) =>
      tester.getSize(find.byType(ZhixinSheet)).height;

  double sheetTop(WidgetTester tester) =>
      tester.getRect(find.byType(ZhixinSheet)).top;

  bool sheetOpen() => find.text('多段面板').evaluate().isNotEmpty;

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('打开面板'));
    await tester.pumpAndSettle();
  }

  /// 从拖拽条起手，先向下走 20 点越过手势阈值。
  ///
  /// 识别的起始行为是 DragStartBehavior.start，越过阈值之前的位移不计入拖拽，
  /// 所以后面量到的面板位移就是各次 [moveBy] 的总和。每段之间推进 16 毫秒，
  /// 让速度估计拿到真实时间跨度。
  Future<TestGesture> pressHandle(WidgetTester tester) async {
    final gesture = await tester.startGesture(handleOf(tester));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump(const Duration(milliseconds: 16));
    return gesture;
  }

  /// 停住一小会儿再松手：速度估计落回零，松手不会被判成甩动。
  Future<void> releaseSlowly(WidgetTester tester, TestGesture gesture) async {
    await tester.pump(const Duration(milliseconds: 160));
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('吸附高度先限幅再排序去重，初始高度不能超过最高档', (tester) async {
    await tester.pumpWidget(
      host(detents: const [1.2, 0.6, 0.6, 0.1, 1], initialDetent: 1),
    );
    await open(tester);
    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    expect(sheet.snapSizes, [0.2, 0.6, 0.98]);
    expect(sheet.initialChildSize, sheet.maxChildSize);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从最低档拖到上一档，松手吸附在上一档', (tester) async {
    await tester.pumpWidget(host(detents: const [0.4, 0.8]));
    await open(tester);

    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    expect(sheet.initialChildSize, closeTo(0.4, 0.001));
    expect(sheet.snapSizes, [0.4, 0.8], reason: '几档高度原样交给吸附尺寸');
    expect(sheetHeight(tester), closeTo(240, 1));

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, -240));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetHeight(tester), closeTo(480, 2), reason: '跟手拖动时面板随手指长高');

    await releaseSlowly(tester, gesture);
    expect(
      sheetHeight(tester),
      closeTo(480, 1),
      reason: '拖满 240 点正好到 0.8 档，松手停在那里而不是退回最低档',
    );
    expect(sheetOpen(), isTrue);
  });

  testWidgets('拖过最低档超过阈值时松手收起面板', (tester) async {
    await tester.pumpWidget(host(detents: const [0.4, 0.8]));
    await open(tester);

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump(const Duration(milliseconds: 16));

    expect(
      sheetTop(tester),
      closeTo(460, 2),
      reason: '到最低档后再往下拖，面板跟着手指位移，高度不再变小',
    );
    expect(sheetHeight(tester), closeTo(240, 1));

    await releaseSlowly(tester, gesture);
    expect(sheetOpen(), isFalse, reason: '拖出最低档超过 72 点，松手直接收起，不弹回去');
  });

  testWidgets('拖过最低档不足阈值时松手弹回最低档', (tester) async {
    await tester.pumpWidget(host(detents: const [0.4, 0.8]));
    await open(tester);

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 16));
    final pulledTop = sheetTop(tester);
    expect(pulledTop, closeTo(420, 2));

    await tester.pump(const Duration(milliseconds: 160));
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final midTop = sheetTop(tester);

    expect(
      midTop,
      allOf(greaterThan(360.0), lessThan(pulledTop)),
      reason: '未过阈值时按弹簧回位，这一帧应当还在半路',
    );

    await tester.pumpAndSettle();
    expect(sheetOpen(), isTrue);
    expect(sheetTop(tester), closeTo(360, 1));
  });

  testWidgets('速度够快时上甩跨到相邻一档', (tester) async {
    await tester.pumpWidget(host(detents: const [0.4, 0.8]));
    await open(tester);

    // 只甩了 60 点，按位移只到 0.5，离两档都远；速度超过 450 点每秒时按方向跨档。
    await tester.flingFrom(handleOf(tester), const Offset(0, -60), 1200);
    await tester.pumpAndSettle();

    expect(sheetHeight(tester), closeTo(480, 1), reason: '上甩应该跨到上一档，而不是停在两档之间');
  });

  testWidgets('从最高档往下甩一档，停在中间的档', (tester) async {
    await tester.pumpWidget(
      host(detents: const [0.3, 0.6, 0.9], initialDetent: 0.9),
    );
    await open(tester);
    expect(
      sheetHeight(tester),
      closeTo(540, 1),
      reason: '按 initialDetent 停在最高档',
    );

    // 向下甩：位移只到 0.8，离最高档 0.9 更近，但速度够快时按方向退一档。
    await tester.flingFrom(handleOf(tester), const Offset(0, 60), 1200);
    await tester.pumpAndSettle();

    expect(
      sheetHeight(tester),
      closeTo(360, 1),
      reason: '下甩退到 0.6 那一档，不直接回到最低档',
    );
  });

  testWidgets('减少动态效果时跨档直接落位，拖过最低档立即归位', (tester) async {
    await tester.pumpWidget(
      host(detents: const [0.4, 0.8], reduceMotion: true),
    );
    await open(tester);

    var gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(400, 2));

    await tester.pump(const Duration(milliseconds: 160));
    await gesture.up();
    await tester.pump();
    expect(sheetTop(tester), closeTo(360, 1), reason: '没有动画时松手当帧归位，不留在位移途中');

    gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, -240));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 160));
    await gesture.up();
    await tester.pump();
    expect(sheetHeight(tester), closeTo(480, 1), reason: '跨档没有过渡动画，一帧直接跳到目标档');
  });

  testWidgets('拖过最低档后往回拖，先抵消下沉量再抬升面板', (tester) async {
    await tester.pumpWidget(host(detents: const [0.4, 0.8]));
    await open(tester);

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(420, 2));

    // 往回拖 40 点只抵消了一部分下沉量：面板仍挂在最低档下面 20 点。
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(380, 2));
    expect(sheetHeight(tester), closeTo(240, 1));

    // 再往回拖 100 点：抵消完剩下的 20 点，多出的 80 点转成面板高度。
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(280, 2));
    expect(sheetHeight(tester), closeTo(320, 2));

    // 继续往上拖到两档之间靠近高档的位置，松手吸附到高档。
    await gesture.moveBy(const Offset(0, -160));
    await tester.pump(const Duration(milliseconds: 16));
    await releaseSlowly(tester, gesture);
    expect(sheetHeight(tester), closeTo(480, 1));
  });

  testWidgets('横向抖动会收回拖过最低档的下沉量', (tester) async {
    await tester.pumpWidget(host(detents: const [0.4, 0.8]));
    await open(tester);

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(420, 2));

    // 纵拖识别器只取纵向分量，横向移动送来的位移为零：下沉量按零处理，面板回位。
    await gesture.moveBy(const Offset(40, 0));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(360, 1), reason: '横向抖动不该把面板留在最低档之外');
    expect(sheetHeight(tester), closeTo(240, 1));

    await releaseSlowly(tester, gesture);
    expect(sheetOpen(), isTrue);
    expect(sheetHeight(tester), closeTo(240, 1));
  });

  testWidgets('只有一档时面板按该档显示，上拖不改高度', (tester) async {
    await tester.pumpWidget(host(detents: const [0.6]));
    await open(tester);

    final sheet = tester.widget<DraggableScrollableSheet>(
      find.byType(DraggableScrollableSheet),
    );
    expect(sheet.minChildSize, closeTo(0.6, 0.001));
    expect(sheet.maxChildSize, closeTo(0.6, 0.001));
    expect(sheet.snapSizes, isNull, reason: '只有一档时不必另给吸附尺寸，按上下限自己建档');
    expect(sheetHeight(tester), closeTo(360, 1));

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, -80));
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      sheetHeight(tester),
      closeTo(360, 1),
      reason: '没有更高的一档可去，向上拖动不改面板高度',
    );

    await releaseSlowly(tester, gesture);
    expect(sheetOpen(), isTrue);
  });

  testWidgets('拖过最低档下沉与回弹不重建面板正文', (tester) async {
    var bodyBuilds = 0;
    await tester.pumpWidget(
      forui.FTheme(
        data: zhixinForuiTheme,
        child: MaterialApp(
          theme: zhixinTheme,
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showZhixinSheet<void>(
                  context: context,
                  title: '多段面板',
                  detents: const [0.4, 0.8],
                  builder: (_) {
                    bodyBuilds++;
                    return const SizedBox(height: 900);
                  },
                ),
                child: const Text('打开面板'),
              ),
            ),
          ),
        ),
      ),
    );
    await open(tester);
    final buildsAfterOpen = bodyBuilds;

    final gesture = await pressHandle(tester);
    await gesture.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 16));
    expect(sheetTop(tester), closeTo(420, 2));

    await tester.pump(const Duration(milliseconds: 160));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(sheetTop(tester), closeTo(360, 1));
    expect(bodyBuilds, buildsAfterOpen);
  });
}
