import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 页面栈落位与显隐的边角：被打断的跨栏切换、补位、控制器接管与回顶。
///
/// 这些分支平时靠手势竞技场与调用方的换页时序才走得到，用例直接构造那一段时序：
/// 先点选跨栏，动画没播完就用手指接手或反向点选；换页由外层的 setState 模拟。
Widget _host(Widget child, {bool reduce = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: Scaffold(body: child),
  ),
);

/// 一栏相对原位的水平位移；切栏途中用它判断从哪一侧进来。
double _dx(WidgetTester tester, String text) => tester
    .widget<Transform>(
      find
          .ancestor(
            of: find.text(text, skipOffstage: false),
            matching: find.byType(Transform, skipOffstage: false),
          )
          .first,
    )
    .transform
    .getTranslation()
    .x;

/// 一栏是否参与当前显示；没参与切换的栏目仍在树上，只是不布局、不绘制。
bool _shown(WidgetTester tester, String text) =>
    find.text(text).evaluate().isNotEmpty;

/// 三栏页面栈的宿主：换页由这里改 index，划动结果也回到这里。
Widget _hostStack({
  required int index,
  required ValueChanged<int> onSwipe,
  bool reduce = false,
  List<Widget>? children,
}) => _host(
  TabSlideStack(
    index: index,
    onSwipe: onSwipe,
    children: children ?? const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
  ),
  reduce: reduce,
);

void main() {
  test('一栏显隐读得到自身状态与外层显隐，外层收起时跟着收起', () {
    final outer = TabVisibility();
    final inner = TabVisibility(parent: outer);
    expect(inner.shown, isTrue);
    expect(inner.parent, same(outer));

    final changes = <bool>[];
    inner.addListener(() => changes.add(inner.value));

    // 外层切走：里层跟着收起并通知一次。
    outer.shown = false;
    expect(inner.value, isFalse);
    expect(changes, [false]);

    // 里层自己再切一次不改变合成结果，不重复通知。
    inner.shown = false;
    expect(changes, [false]);
    inner.shown = true;
    expect(inner.value, isFalse, reason: '外层还收着，里层单独放出来也不算可见');
    expect(changes, [false]);

    // 断开外层之后只按本栏自己的显隐算。
    inner.parent = null;
    expect(inner.parent, isNull);
    expect(inner.value, isTrue);
    expect(changes, [false, true]);

    outer.dispose();
    inner.dispose();
  });

  testWidgets('正好划过一整页再松手时直接落定，不再补一段回位动画', (tester) async {
    var index = 0;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            return _hostStack(
              index: index,
              onSwipe: (next) => setState(() => index = next),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 划过整幅页宽：页位置正好落在下一页上，落位没有距离可补。
    await tester.drag(find.byType(TabSlideStack), const Offset(-800, 0));
    await tester.pump();

    expect(index, 1);
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_dx(tester, '第二栏'), 0);
    // 没有回位弹簧继续推：再过几帧位置仍是 0，不会先滑出一点再弹回来。
    await tester.pump(const Duration(milliseconds: 32));
    expect(_dx(tester, '第二栏'), 0);
  });

  testWidgets('减少动态效果时跨栏切换直接到目标栏，配对的两页不留在屏上', (tester) async {
    await tester.pumpWidget(
      _hostStack(index: 0, onSwipe: (_) {}, reduce: true),
    );
    await tester.pumpAndSettle();
    expect(_shown(tester, '第一栏'), isTrue);

    // 跨过中间一栏直接点第三栏：没有动画，一次重建就到终态。
    await tester.pumpWidget(
      _hostStack(index: 2, onSwipe: (_) {}, reduce: true),
    );
    await tester.pump();

    expect(_shown(tester, '第三栏'), isTrue);
    expect(_dx(tester, '第三栏'), 0);
    expect(_shown(tester, '第一栏'), isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '没有排入任何动画');
  });

  testWidgets('跨栏切换途中反向点选时从当前位移接回，不跳回起点', (tester) async {
    var index = 0;
    late StateSetter setHost;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return _hostStack(
              index: index,
              onSwipe: (next) => setState(() => index = next),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    setHost(() => index = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final halfway = _dx(tester, '第三栏');
    expect(halfway, greaterThan(0), reason: '第三栏正从右侧进来');

    // 动画没播完就点回第一栏：反向打断，从当前画面接着拉回去。
    setHost(() => index = 0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(_dx(tester, '第一栏'), lessThan(0), reason: '第一栏从左侧接回画面');
    expect(_dx(tester, '第三栏'), greaterThan(0), reason: '第三栏还在屏上，没有硬跳回起点');

    await tester.pumpAndSettle();
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_dx(tester, '第一栏'), 0);
    expect(_shown(tester, '第三栏'), isFalse);
    expect(index, 0);
  });

  testWidgets('跨栏切换途中往回拉、调用方没接住时仍落到原来那一栏', (tester) async {
    var index = 0;
    late StateSetter setHost;
    var swipeCalls = 0;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return _hostStack(
              index: index,
              // 这里故意不换 index：调用方没接住划动，页面自己退回原来的那一栏。
              onSwipe: (_) => swipeCalls++,
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    setHost(() => index = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    // 往回拉：这一趟的进度退到三成五以下，松手退回原栏。
    final back = await tester.startGesture(const Offset(400, 300));
    await back.moveBy(const Offset(-40, 0));
    await tester.pump();
    await back.moveBy(const Offset(240, 0));
    await tester.pump(const Duration(milliseconds: 60));
    await back.up();
    await tester.pumpAndSettle();

    expect(swipeCalls, greaterThanOrEqualTo(1), reason: '退回时报告了要去的那一栏');
    expect(index, 2, reason: '调用方没有换页');
    expect(_shown(tester, '第三栏'), isTrue);
    expect(_dx(tester, '第三栏'), 0, reason: '落定之后回到调用方给出的那一栏');
    expect(_shown(tester, '第一栏'), isFalse);
  });

  testWidgets('拖动中途被打断时按划动速度判断方向，页面回到原位', (tester) async {
    await tester.pumpWidget(_hostStack(index: 0, onSwipe: (_) {}));
    await tester.pumpAndSettle();
    final resting = tester.getTopLeft(find.text('第一栏'));

    // 先往左划出起划阈值，再原路退回：累计位移为零，方向只剩松手速度可判。
    final gesture = await tester.startGesture(const Offset(400, 300));
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump(const Duration(milliseconds: 40));
    await gesture.up();
    await tester.pumpAndSettle();

    expect(tester.getTopLeft(find.text('第一栏')), resting, reason: '退回原位');
    expect(_shown(tester, '第一栏'), isTrue);
  });

  testWidgets('跨栏往回拉被调用方接住之后，落位途中再顺势推回就停在进入的那一栏', (tester) async {
    var index = 0;
    late StateSetter setHost;
    final swipes = <int>[];
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return _hostStack(
              index: index,
              onSwipe: (next) {
                swipes.add(next);
                setState(() => index = next);
              },
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    setHost(() => index = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));

    // 先往回拉：进度退到三成五以下，松手退回原栏，调用方接住把 index 换回 0。
    final back = await tester.startGesture(const Offset(400, 300));
    await back.moveBy(const Offset(-40, 0));
    await tester.pump();
    await back.moveBy(const Offset(240, 0));
    await tester.pump(const Duration(milliseconds: 40));
    await back.up();
    await tester.pump();
    expect(index, 0);
    expect(swipes.last, 0);

    // 回位还没走完就顺势推回去：这一趟的进度过三成五，落位走完停在第二栏。
    final forward = await tester.startGesture(const Offset(400, 300));
    await forward.moveBy(const Offset(-40, 0));
    await tester.pump();
    await forward.moveBy(const Offset(-360, 0));
    await tester.pump(const Duration(milliseconds: 40));
    await forward.up();
    await tester.pumpAndSettle();

    expect(swipes.last, 2);
    expect(index, 2);
    expect(_shown(tester, '第三栏'), isTrue);
    expect(_dx(tester, '第三栏'), 0);
    expect(_shown(tester, '第一栏'), isFalse);
  });

  testWidgets('栏目变少时上一层缓存的滑动层跟着收掉，切栏仍从当前位置滑动', (tester) async {
    Widget stack(int index, int count) => _host(
      TabSlideStack(
        index: index,
        children: [for (var i = 0; i < count; i++) Text('第 $i 栏')],
      ),
    );

    await tester.pumpWidget(stack(0, 3));
    await tester.pumpAndSettle();
    expect(_shown(tester, '第 2 栏'), isFalse);

    await tester.pumpWidget(stack(0, 2));
    await tester.pump();
    expect(
      find.text('第 2 栏', skipOffstage: false),
      findsNothing,
      reason: '少掉的那一栏连同它的层一起移除',
    );

    await tester.pumpWidget(stack(1, 2));
    await tester.pump(const Duration(milliseconds: 80));
    expect(_shown(tester, '第 1 栏'), isTrue);
    await tester.pumpAndSettle();
    expect(_dx(tester, '第 1 栏'), 0);
  });

  testWidgets('里层页面栈挪到另一栏下面时，显隐接到新外层的这一份', (tester) async {
    final innerKey = GlobalKey();

    // 全局键让内层页面栈在两个外层栏目之间原样搬家，状态跟着走。
    Widget inner() => TabSlideStack(
      key: innerKey,
      index: 0,
      children: const [Text('里层甲'), Text('里层乙')],
    );
    Widget outer({required int index, required bool innerInFirst}) => _host(
      TabSlideStack(
        index: index,
        children: innerInFirst
            ? [inner(), const Text('外层乙')]
            : [const Text('外层甲'), inner()],
      ),
    );

    await tester.pumpWidget(outer(index: 0, innerInFirst: true));
    await tester.pumpAndSettle();
    expect(find.text('里层甲'), findsOneWidget);

    // 内层搬到第二栏下面；外层还停在第 0 栏，内层跟着不可见。
    await tester.pumpWidget(outer(index: 0, innerInFirst: false));
    await tester.pumpAndSettle();
    expect(
      find.text('里层甲', skipOffstage: false),
      findsOneWidget,
      reason: '搬家不重建内层页面栈',
    );
    expect(find.text('里层甲'), findsNothing, reason: '外层没选中这一栏，内层不可见');

    // 外层换到第二栏：内层重新可见。
    await tester.pumpWidget(outer(index: 1, innerInFirst: false));
    await tester.pumpAndSettle();
    expect(find.text('里层甲'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('外层接管滚动控制器后释放自建的控制器，减少动态效果时回顶直接跳到位', (tester) async {
    final external = ScrollController();
    addTearDown(external.dispose);
    final toTop = ScrollToTopController();

    Widget tree({ScrollController? controller}) => MaterialApp(
      home: MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Scaffold(
          body: ScrollToTopScope(
            controller: toTop,
            child: PrimaryScrollScope(
              controller: controller,
              child: ListView.builder(
                itemCount: 60,
                itemBuilder: (_, i) =>
                    SizedBox(height: 60, child: Text('第 $i 行')),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.pumpWidget(tree());
    await tester.drag(find.byType(ListView), const Offset(0, -600));
    await tester.pump();
    final scrolled = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position
        .pixels;
    expect(scrolled, greaterThan(0));

    // 减少动态效果：回顶不播动画，直接跳回零位。
    expect(toTop.scrollActiveToTop(), isTrue);
    await tester.pump();
    expect(
      tester.state<ScrollableState>(find.byType(Scrollable)).position.pixels,
      0,
    );

    // 换由外部传入的控制器：自建的那一个应当被释放，列表挂到外部的这一个上。
    await tester.pumpWidget(tree(controller: external));
    await tester.pump();
    expect(external.hasClients, isTrue);
    expect(external.offset, 0);

    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pump();
    expect(external.offset, greaterThan(0), reason: '列表跟着外部控制器走');
    expect(toTop.scrollActiveToTop(), isTrue);
    await tester.pump();
    expect(external.offset, 0);
  });

  testWidgets('拖动期间离散状态不变时不重建外层 Stack 与各栏内容', (tester) async {
    var firstBuilds = 0;
    var secondBuilds = 0;
    final children = [
      Builder(
        builder: (_) {
          firstBuilds++;
          return const Text('第一栏');
        },
      ),
      Builder(
        builder: (_) {
          secondBuilds++;
          return const Text('第二栏');
        },
      ),
    ];
    await tester.pumpWidget(
      _hostStack(index: 0, onSwipe: (_) {}, children: children),
    );
    await tester.pumpAndSettle();
    expect(firstBuilds, 1);

    final gesture = await tester.startGesture(const Offset(600, 300));
    await gesture.moveBy(const Offset(-40, 0));
    await tester.pump();
    final stackFinder = find.descendant(
      of: find.byType(TabSlideStack),
      matching: find.byType(Stack),
    );
    final stackAfterStart = tester.widget<Stack>(stackFinder);
    final buildsAfterStart = (firstBuilds, secondBuilds);

    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(
      identical(tester.widget<Stack>(stackFinder), stackAfterStart),
      isTrue,
      reason: '滑动中离散状态未变化时复用外层 Stack',
    );
    expect(_dx(tester, '第一栏'), closeTo(-120, 0.5));
    expect((firstBuilds, secondBuilds), buildsAfterStart);

    await gesture.up();
    await tester.pumpAndSettle();
  });
}
