import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/after_transition_build.dart';
import 'package:zhixin/ui/design/theme.dart';

Widget _host(Widget child, {bool reduce = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: Scaffold(body: child),
  ),
);

/// 安卓下推入二级页面的最小应用；[reduce] 为真时模拟系统打开的减少动态效果。
Widget _routeApp({bool reduce = false}) => MaterialApp(
  theme: zhixinTheme.copyWith(platform: TargetPlatform.android),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: reduce),
    child: child!,
  ),
  home: Scaffold(
    body: Builder(
      builder: (context) => Center(
        child: TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(body: Text('第二页')),
            ),
          ),
          child: const Text('打开'),
        ),
      ),
    ),
  ),
);

Future<void> _openSecondPage(WidgetTester tester) async {
  await tester.tap(find.text('打开'));
  await tester.pumpAndSettle();
  expect(find.text('第二页'), findsOneWidget);
}

/// 走系统返回手势的通道，把原生侧发出的手势进度交给框架。
Future<void> _sendBackGesture(
  WidgetTester tester,
  String method, [
  Map<String, Object?>? arguments,
]) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.backGesture.name,
    const StandardMethodCodec().encodeMethodCall(MethodCall(method, arguments)),
    (_) {},
  );
  await tester.pump();
}

double _opacityOf(WidgetTester tester, Finder finder) => tester
    .widget<FadeTransition>(
      find.ancestor(of: finder, matching: find.byType(FadeTransition)).first,
    )
    .opacity
    .value;

/// 一条内容所在那一栏的 TickerMode；非当前栏应当为假。
bool _tickerEnabled(WidgetTester tester, String text) => tester
    .widget<TickerMode>(
      find
          .ancestor(
            of: find.text(text, skipOffstage: false),
            matching: find.byType(TickerMode, skipOffstage: false),
          )
          .first,
    )
    .enabled;

/// 一栏相对原位的水平位移；切栏途中用它判断滑入方向。
double _dxOf(WidgetTester tester, String text) => tester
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

/// 一栏是否参与当前显示；没参与切换的栏目仍在树上，只是不布局、不绘制，
/// 控件查找也看不到它。
bool _shown(WidgetTester tester, String text) =>
    find.text(text).evaluate().isNotEmpty;

/// 按下反馈当前画到的放大倍数。
double _scaleOf(WidgetTester tester, Finder finder) => tester
    .widget<ScaleTransition>(
      find.ancestor(of: finder, matching: find.byType(ScaleTransition)).first,
    )
    .scale
    .value;

void main() {
  testWidgets('内容换掉时淡入，播完停在完全不透明', (tester) async {
    await tester.pumpWidget(
      _host(const FadeIn(trigger: 0, playOnInit: false, child: Text('甲'))),
    );
    expect(_opacityOf(tester, find.text('甲')), 1);

    await tester.pumpWidget(
      _host(const FadeIn(trigger: 1, playOnInit: false, child: Text('乙'))),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(_opacityOf(tester, find.text('乙')), lessThan(1));

    await tester.pumpAndSettle();
    expect(_opacityOf(tester, find.text('乙')), 1);
  });

  testWidgets('系统要求减少动态效果时直接到终态', (tester) async {
    await tester.pumpWidget(
      _host(const FadeIn(child: Text('甲')), reduce: true),
    );
    await tester.pump();
    expect(_opacityOf(tester, find.text('甲')), 1);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('淡入的内容在重绘边界里，位移不重画整块内容', (tester) async {
    await tester.pumpWidget(_host(const FadeIn(child: Text('甲'))));
    expect(
      find.descendant(
        of: find.byType(FadeIn),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
  });

  testWidgets('按钮换说法时旧文字立刻退场，新文字淡入，宽度跟着平顺变化', (tester) async {
    Widget label(String text) => _host(Center(child: AnimatedLabel(text)));

    await tester.pumpWidget(label('完成'));
    final narrow = tester.getSize(find.byType(AnimatedLabel)).width;

    await tester.pumpWidget(label('正在保存…'));
    await tester.pump(const Duration(milliseconds: 40));

    expect(find.text('完成'), findsNothing, reason: '旧的说法不留在布局里');
    expect(find.text('正在保存…'), findsOneWidget);
    expect(_opacityOf(tester, find.text('正在保存…')), lessThan(1));
    expect(
      tester.getSize(find.byType(AnimatedLabel)).width,
      greaterThan(narrow),
      reason: '宽度从旧文字的宽度过渡到新文字的宽度',
    );

    await tester.pumpAndSettle();
    expect(_opacityOf(tester, find.text('正在保存…')), 1);
  });

  testWidgets('减少动态效果时按钮直接换字，不做宽度过渡', (tester) async {
    Widget label(String text) =>
        _host(Center(child: AnimatedLabel(text)), reduce: true);

    await tester.pumpWidget(label('完成'));
    await tester.pumpWidget(label('正在保存…'));
    await tester.pump();

    expect(find.text('完成'), findsNothing);
    expect(find.text('正在保存…'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('收起之后内容移出树，再展开重新出现', (tester) async {
    Widget reveal(bool visible) =>
        _host(ExpandReveal(visible: visible, child: const Text('已完成')));

    await tester.pumpWidget(reveal(true));
    expect(find.text('已完成'), findsOneWidget);

    await tester.pumpWidget(reveal(false));
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('已完成'), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsNothing);

    await tester.pumpWidget(reveal(true));
    await tester.pumpAndSettle();
    expect(find.text('已完成'), findsOneWidget);
  });

  testWidgets('展开用 FadeTransition 与 SizeTransition 推进，不再逐帧重画内容', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const ExpandReveal(visible: false, child: Text('已完成'))),
    );
    await tester.pumpWidget(
      _host(const ExpandReveal(visible: true, child: Text('已完成'))),
    );
    await tester.pump(const Duration(milliseconds: 60));
    final content = find.text('已完成');
    expect(
      find.ancestor(of: content, matching: find.byType(FadeTransition)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: content, matching: find.byType(SizeTransition)),
      findsWidgets,
    );
    expect(
      find.ancestor(of: content, matching: find.byType(Opacity)),
      findsNothing,
    );
    expect(
      find.ancestor(of: content, matching: find.byType(RepaintBoundary)),
      findsWidgets,
    );
  });

  testWidgets('减少动态效果时展开直接到终态', (tester) async {
    await tester.pumpWidget(
      _host(
        const ExpandReveal(visible: false, child: Text('已完成')),
        reduce: true,
      ),
    );
    await tester.pumpWidget(
      _host(
        const ExpandReveal(visible: true, child: Text('已完成')),
        reduce: true,
      ),
    );
    await tester.pump();
    expect(find.text('已完成'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('展开列表按视口构建，收起后移除，减少动态效果时直接展开', (tester) async {
    final built = <int>{};
    Widget reveal(bool visible, {bool reduce = false}) => _host(
      CustomScrollView(
        slivers: [
          ExpandReveal.sliver(
            visible: visible,
            child: SliverList.builder(
              itemCount: 100,
              itemBuilder: (context, index) {
                built.add(index);
                return SizedBox(height: 80, child: Text('事项 $index'));
              },
            ),
          ),
        ],
      ),
      reduce: reduce,
    );

    await tester.pumpWidget(reveal(false));
    expect(built, isEmpty);
    await tester.pumpWidget(reveal(true));
    await tester.pump(const Duration(milliseconds: 70));
    final fade = find.byType(SliverFadeTransition);
    expect(
      tester.widget<SliverFadeTransition>(fade).opacity.value,
      lessThan(1),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<SliverFadeTransition>(fade).opacity.value, 1);
    expect(built, contains(0));
    expect(built, isNot(contains(99)));

    await tester.pumpWidget(reveal(false));
    await tester.pumpAndSettle();
    expect(find.text('事项 0'), findsNothing);

    await tester.pumpWidget(reveal(true, reduce: true));
    expect(tester.widget<SliverFadeTransition>(fade).opacity.value, 1);
  });

  testWidgets('切栏从切换方向滑入，旧栏反向滑出，播完回到原位', (tester) async {
    Widget stack(int index) => _host(
      TabSlideStack(
        index: index,
        children: const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
      ),
    );

    await tester.pumpWidget(stack(0));
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第一栏'), 0);
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);

    // 切到更靠右的一栏：新栏从右侧进来，旧栏向左出去，两幅栏首尾相接。
    await tester.pumpWidget(stack(1));
    await tester.pump(const Duration(milliseconds: 80));
    final entering = _dxOf(tester, '第二栏');
    final leaving = _dxOf(tester, '第一栏');
    expect(entering, greaterThan(0));
    expect(leaving, lessThan(0));
    expect(entering - leaving, closeTo(800, 0.5));
    // 滑出的那一栏还画在屏上，但已经不是当前页：控件查找只看得到新栏。
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_shown(tester, '第一栏'), isFalse);

    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第二栏'), 0);
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_shown(tester, '第一栏'), isFalse);

    // 切回左边：方向反过来。
    await tester.pumpWidget(stack(0));
    await tester.pump(const Duration(milliseconds: 80));
    expect(_dxOf(tester, '第一栏'), lessThan(0));
    expect(_dxOf(tester, '第二栏'), greaterThan(0));
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第一栏'), 0);
    expect(_shown(tester, '第二栏'), isFalse);
  });

  testWidgets('跨栏点选仍按一对页面滑入滑出，落位之后接着划从当前栏算起', (tester) async {
    var index = 0;
    late StateSetter setHost;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return TabSlideStack(
              index: index,
              onSwipe: (next) => setState(() => index = next),
              children: const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 直接换到第三栏，跨过中间一栏：两页仍然首尾相接，中间一栏不参与这一趟。
    setHost(() => index = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final entering = _dxOf(tester, '第三栏');
    final leaving = _dxOf(tester, '第一栏');
    expect(entering, greaterThan(0));
    expect(leaving, lessThan(0));
    expect(entering - leaving, closeTo(800, 0.5));
    expect(_shown(tester, '第二栏'), isFalse);
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第三栏'), 0);

    // 播完从第三栏接着划：落位之后页位置停在当前栏，不会从上一次的进度算起。
    await tester.fling(find.byType(TabSlideStack), const Offset(160, 0), 1200);
    await tester.pumpAndSettle();
    expect(_shown(tester, '第二栏'), isTrue);
  });

  testWidgets('跨栏切换途中接手，顺着推过去就走完', (tester) async {
    var index = 0;
    late StateSetter setHost;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return TabSlideStack(
              index: index,
              onSwipe: (next) => setState(() => index = next),
              children: const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    setHost(() => index = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // 不等它播完就接手：这一趟停在手指放下的位置，不再自己往前播。
    final gesture = await tester.startGesture(const Offset(700, 300));
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    final held = _dxOf(tester, '第三栏');
    expect(held, greaterThan(50), reason: '这一趟还没有走完');
    await tester.pump(const Duration(milliseconds: 300));
    expect(_dxOf(tester, '第三栏'), closeTo(held, 3), reason: '停在手指放下的位置');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(_shown(tester, '第三栏'), isTrue);
    expect(_dxOf(tester, '第三栏'), 0);
  });

  testWidgets('跨栏切换途中接手，拉回来退回原栏', (tester) async {
    var index = 0;
    late StateSetter setHost;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return TabSlideStack(
              index: index,
              onSwipe: (next) => setState(() => index = next),
              children: const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    setHost(() => index = 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    // 往回拉：这一趟退回原来那一栏，调用方把 index 也换回去。
    final back = await tester.startGesture(const Offset(100, 300));
    await back.moveBy(const Offset(560, 0));
    await tester.pump();
    await back.up();
    await tester.pumpAndSettle();
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第三栏'), isFalse);
    expect(_dxOf(tester, '第一栏'), 0);
  });

  testWidgets('调用方没接住划动目标时退回当前栏', (tester) async {
    var swipes = 0;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) => TabSlideStack(
            index: 0,
            onSwipe: (_) => swipes++,
            children: const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 第一下提交到第二栏，调用方没有换 index；落位途中再划一次，可到的范围按
    // 已经提交的那一栏算，因此这一下能够到第三栏。
    await tester.fling(find.byType(TabSlideStack), const Offset(-200, 0), 1500);
    await tester.pump(const Duration(milliseconds: 40));
    final second = await tester.startGesture(const Offset(780, 300));
    await second.moveBy(const Offset(-780, 0));
    await tester.pump();
    expect(_dxOf(tester, '第三栏'), lessThan(750), reason: '按提交的那一栏算，能够到再下一栏');
    await second.up();
    await tester.pumpAndSettle();

    // 两趟都没被接住：退回当前栏，不留在别的栏上。
    expect(swipes, greaterThanOrEqualTo(1));
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_dxOf(tester, '第一栏'), 0);
  });

  testWidgets('切栏滑入不重建其他栏目的状态', (tester) async {
    Widget stack(int index) => _host(
      TabSlideStack(
        index: index,
        children: const [
          _Counter(key: ValueKey('a')),
          Text('第二栏'),
        ],
      ),
    );

    await tester.pumpWidget(stack(0));
    await tester.tap(find.text('0'));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    await tester.pumpWidget(stack(1));
    await tester.pumpAndSettle();
    await tester.pumpWidget(stack(0));
    await tester.pumpAndSettle();
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('切栏时非当前栏停掉动画，当前栏照常推进', (tester) async {
    Widget stack(int index) => _host(
      TabSlideStack(index: index, children: const [Text('第一栏'), Text('第二栏')]),
    );

    await tester.pumpWidget(stack(0));
    expect(_tickerEnabled(tester, '第一栏'), isTrue);
    expect(_tickerEnabled(tester, '第二栏'), isFalse);

    await tester.pumpWidget(stack(1));
    await tester.pumpAndSettle();
    expect(_tickerEnabled(tester, '第一栏'), isFalse);
    expect(_tickerEnabled(tester, '第二栏'), isTrue);
  });

  testWidgets('切栏播完回到原位，减少动态效果时直接到终态', (tester) async {
    Widget stack(int index, {bool reduce = false}) => _host(
      TabSlideStack(index: index, children: const [Text('第一栏'), Text('第二栏')]),
      reduce: reduce,
    );

    await tester.pumpWidget(stack(0, reduce: true));
    await tester.pumpWidget(stack(1, reduce: true));
    await tester.pump();
    expect(_dxOf(tester, '第二栏'), 0);
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_shown(tester, '第一栏'), isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('左右划动切到相邻一栏，途中两栏跟着手指走', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第一栏'), 0);

    final gesture = await tester.startGesture(const Offset(600, 300));
    await gesture.moveBy(const Offset(-120, 0));
    await tester.pump();
    // 位移要逐帧跟着手指走：拖动不走动画控制器，只靠 setState 改页位置，
    // 位移如果不跟着这条通道刷新，第二帧之后就会停在第一次的位置上。
    expect(_dxOf(tester, '第一栏'), closeTo(-120, 0.5));
    await gesture.moveBy(const Offset(-160, 0));
    await tester.pump();
    // 手指左移：第一栏跟着往左走，第二栏从右侧压过来，两栏始终首尾相接。
    expect(_dxOf(tester, '第一栏'), closeTo(-280, 0.5));
    expect(_dxOf(tester, '第二栏') - _dxOf(tester, '第一栏'), closeTo(800, 0.5));
    // 还没松手，当前栏仍是第一栏，第二栏只是跟着手指露出来。
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第二栏'), 0);
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_shown(tester, '第一栏'), isFalse);
  });

  testWidgets('划动没到比例又没划出去，松手退回原栏', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    await tester.timedDrag(
      find.byType(TabSlideStack),
      const Offset(-80, 0),
      const Duration(milliseconds: 600),
    );
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第一栏'), 0);
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('划过的比例不够，同方向划得够快也切过去', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    await tester.fling(find.byType(TabSlideStack), const Offset(-120, 0), 1200);
    await tester.pumpAndSettle();
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_shown(tester, '第一栏'), isFalse);
  });

  testWidgets('到头的栏再往外划只跟一小段，松手弹回，也不换栏', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(const Offset(100, 300));
    await gesture.moveBy(const Offset(240, 0));
    await tester.pump();
    final dragged = _dxOf(tester, '第一栏');
    expect(dragged, greaterThan(0), reason: '到头的一侧仍要跟手');
    expect(dragged, lessThan(120), reason: '按比例折算之后不到手指位移的一半');

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第一栏'), 0, reason: '松手弹回原位');
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);

    // 往外甩同样不会绕到另一端。
    await tester.fling(find.byType(TabSlideStack), const Offset(200, 0), 1600);
    await tester.pumpAndSettle();
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第三栏'), isFalse);
  });

  testWidgets('调用方挡住的一页只跟一小段，放开之后可以划过去', (tester) async {
    var allowed = false;
    var index = 0;
    var swipes = 0;
    late StateSetter setHost;
    await tester.pumpWidget(
      _host(
        StatefulBuilder(
          builder: (context, setState) {
            setHost = setState;
            return TabSlideStack(
              index: index,
              canSwipeTo: (target) => allowed,
              onSwipe: (target) {
                swipes++;
                setState(() => index = target);
              },
              children: const [Text('第一栏'), Text('第二栏')],
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final blocked = await tester.startGesture(const Offset(300, 300));
    await blocked.moveBy(const Offset(-240, 0));
    await tester.pump();
    final dragged = _dxOf(tester, '第一栏');
    expect(dragged, lessThan(0), reason: '被挡住的方向仍然跟一小段');
    expect(dragged, greaterThan(-120), reason: '按比例折算之后不到手指位移的一半');
    expect(_shown(tester, '第二栏'), isFalse);
    await blocked.up();
    await tester.pumpAndSettle();
    expect(swipes, 0, reason: '松手也不当成切过去');
    expect(_dxOf(tester, '第一栏'), 0, reason: '松手弹回原位');
    expect(_shown(tester, '第一栏'), isTrue);

    // 快速划过同样不算：挡住的是这一侧能不能去，不是划得够不够远。
    await tester.fling(find.byType(TabSlideStack), const Offset(-160, 0), 1400);
    await tester.pumpAndSettle();
    expect(swipes, 0, reason: '被挡住的方向快速划过也不切');
    expect(_shown(tester, '第一栏'), isTrue);

    setHost(() => allowed = true);
    await tester.pump();
    final gesture = await tester.startGesture(const Offset(500, 300));
    await gesture.moveBy(const Offset(-400, 0));
    await tester.pump();
    expect(_dxOf(tester, '第一栏'), lessThan(-50), reason: '放开之后跟手');
    await gesture.up();
    await tester.pumpAndSettle();
    expect(swipes, 1);
    expect(_shown(tester, '第二栏'), isTrue);
  });

  testWidgets('减少动态效果时划过比例直接切过去，不留在中间', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost(), reduce: true));
    await tester.pumpAndSettle();

    await tester.timedDrag(
      find.byType(TabSlideStack),
      const Offset(-400, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pump();
    expect(_shown(tester, '第二栏'), isTrue);
    expect(_dxOf(tester, '第二栏'), 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('不传 onSwipe 的页面栈不接划动', (tester) async {
    await tester.pumpWidget(
      _host(
        const TabSlideStack(index: 0, children: [Text('第一栏'), Text('第二栏')]),
      ),
    );

    await tester.timedDrag(
      find.byType(TabSlideStack),
      const Offset(-400, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);
  });

  testWidgets('换周这类换内容按次序左右滑动，旧内容播完撤下', (tester) async {
    Widget swap(int order, String text) =>
        _host(SlideSwap(identity: text, order: order, child: Text(text)));

    await tester.pumpWidget(swap(0, '上一周'));
    expect(find.text('上一周'), findsOneWidget);

    // 往后换：新内容从右侧进来，旧内容同时向左出去，两块都在树上。
    await tester.pumpWidget(swap(1, '这一周'));
    await tester.pump(const Duration(milliseconds: 80));
    final entering = _dxOf(tester, '这一周');
    final leaving = _dxOf(tester, '上一周');
    expect(entering, greaterThan(0));
    expect(leaving, lessThan(0));
    expect(entering - leaving, closeTo(800, 0.5));
    // 旧内容还画着，但已经不是当前页：控件查找只看得到新内容。
    expect(_shown(tester, '上一周'), isFalse);

    await tester.pumpAndSettle();
    expect(_dxOf(tester, '这一周'), 0);
    expect(find.text('上一周', skipOffstage: false), findsNothing);

    // 往前换：方向反过来。
    await tester.pumpWidget(swap(0, '再上一周'));
    await tester.pump(const Duration(milliseconds: 80));
    expect(_dxOf(tester, '再上一周'), lessThan(0));
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '再上一周'), 0);
  });

  testWidgets('换内容减少动态效果时直接到终态', (tester) async {
    Widget swap(String text) => _host(
      SlideSwap(identity: text, order: text.length, child: Text(text)),
      reduce: true,
    );

    await tester.pumpWidget(swap('旧的'));
    await tester.pumpWidget(swap('新的'));
    await tester.pump();
    expect(_dxOf(tester, '新的'), 0);
    expect(_shown(tester, '新的'), isTrue);
    expect(find.text('旧的', skipOffstage: false), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  test('二级页面推入取 page、退回取 emphasized，进入比退回慢一档', () {
    final page = const ZhixinMotion().page;
    final back = const ZhixinMotion().emphasized;
    expect(page, greaterThan(back));
    // 安卓与桌面走同一套淡入右移，时长也要一起改，避免两端各写一套数字。
    for (final builder in const <PageTransitionsBuilder>[
      ZhixinPageTransitionsBuilder(),
      ZhixinAndroidPageTransitionsBuilder(),
    ]) {
      expect(builder.transitionDuration, page);
      expect(builder.reverseTransitionDuration, back);
    }
  });

  testWidgets('路由过渡推进时淡入右推，播完停在终态，减少动态效果时直接到终态', (tester) async {
    await tester.pumpWidget(_host(const _TransitionHarness()));
    await tester.pump(const Duration(milliseconds: 100));
    final during = _opacityOf(tester, find.text('新页'));
    expect(during, greaterThan(0));
    expect(during, lessThan(1));
    expect(
      find.ancestor(of: find.text('新页'), matching: find.byType(Transform)),
      findsWidgets,
    );

    await tester.pumpAndSettle();
    expect(_opacityOf(tester, find.text('新页')), 1);

    await tester.pumpWidget(_host(const _TransitionHarness(), reduce: true));
    await tester.pump();
    // 直接到终态：不再套淡入，也不推入。
    expect(_opacityOf(tester, find.text('新页')), 1);
    expect(
      find.ancestor(of: find.text('新页'), matching: find.byType(Transform)),
      findsNothing,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('安卓点击推入二级页用淡入右移，旧页保持不动', (tester) async {
    await tester.pumpWidget(_routeApp());
    final resting = tester.getTopLeft(find.text('打开'));
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // 推入途中新页淡入并右移；旧页不再跟着整页平移，也不再画边缘阴影。
    // 预测性返回那一层也带淡入包装，取全部淡入祖先里是否有一层在过渡中。
    List<double> fadeValues() => tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: find.text('第二页'),
            matching: find.byType(FadeTransition),
          ),
        )
        .map((fade) => fade.opacity.value)
        .toList();
    expect(tester.getTopLeft(find.text('第二页')).dx, greaterThan(0));
    expect(fadeValues().any((value) => value < 1), isTrue);
    expect(tester.getTopLeft(find.text('打开')), resting);

    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('第二页')).dx, 0);
    expect(fadeValues().every((value) => value == 1), isTrue);
  });

  testWidgets('安卓的预测性返回跟着手指预览，取消后回到原页', (tester) async {
    await tester.pumpWidget(_routeApp());
    await _openSecondPage(tester);
    final resting = tester.getTopLeft(find.text('第二页'));
    expect(_opacityOf(tester, find.text('第二页')), 1);

    await _sendBackGesture(tester, 'startBackGesture', {
      'touchOffset': <double>[5, 300],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _sendBackGesture(tester, 'updateBackGestureProgress', {
      'x': 100.0,
      'y': 300.0,
      'progress': 0.8,
      'swipeEdge': 0,
    });
    await tester.pump();
    expect(tester.getTopLeft(find.text('第二页')).dx, greaterThan(resting.dx));

    await _sendBackGesture(tester, 'cancelBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('第二页'), findsOneWidget);
    expect(tester.getTopLeft(find.text('第二页')), resting);
    expect(_opacityOf(tester, find.text('第二页')), 1);
  });

  testWidgets('安卓的预测性返回提交后回到上一页', (tester) async {
    await tester.pumpWidget(_routeApp());
    await _openSecondPage(tester);

    await _sendBackGesture(tester, 'startBackGesture', {
      'touchOffset': <double>[5, 300],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _sendBackGesture(tester, 'updateBackGestureProgress', {
      'x': 100.0,
      'y': 300.0,
      'progress': 0.9,
      'swipeEdge': 0,
    });
    await _sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();

    expect(find.text('第二页'), findsNothing);
    expect(find.text('打开'), findsOneWidget);
  });

  testWidgets('减少动态效果时安卓的返回手势不播放预览', (tester) async {
    await tester.pumpWidget(_routeApp(reduce: true));
    await _openSecondPage(tester);
    final resting = tester.getTopLeft(find.text('第二页'));

    await _sendBackGesture(tester, 'startBackGesture', {
      'touchOffset': <double>[5, 300],
      'progress': 0.0,
      'swipeEdge': 0,
    });
    await _sendBackGesture(tester, 'updateBackGestureProgress', {
      'x': 100.0,
      'y': 300.0,
      'progress': 0.9,
      'swipeEdge': 0,
    });
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.text('第二页')), resting);

    await _sendBackGesture(tester, 'commitBackGesture');
    await tester.pumpAndSettle();
    expect(find.text('第二页'), findsNothing);
  });

  testWidgets('切栏动画结束之后才回填内容', (tester) async {
    final settledAt = <AnimationStatus?>[];
    Widget stack(int index) => _host(
      TabSlideStack(
        index: index,
        children: [
          const SizedBox.shrink(),
          _SettleProbe(running: index == 1, onSettled: settledAt.add),
        ],
      ),
    );

    await tester.pumpWidget(stack(0));
    await tester.pumpAndSettle();
    expect(settledAt, isEmpty);

    await tester.pumpWidget(stack(1));
    await tester.pump(const Duration(milliseconds: 80));
    // 动画还在走时不回填。
    expect(settledAt, isEmpty);

    await tester.pumpAndSettle();
    expect(settledAt, [AnimationStatus.completed]);
  });

  testWidgets('二级页正文等推入过渡结束再建，过渡期间显示骨架', (tester) async {
    var builds = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme.copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Center(
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => Scaffold(
                      body: AfterTransitionBuild(
                        placeholder: (context) => const Text('骨架'),
                        builder: (context) {
                          builds++;
                          return const Text('正文');
                        },
                      ),
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    // 过渡还在走时不建正文。
    expect(find.text('正文'), findsNothing);
    expect(find.text('骨架'), findsOneWidget);
    expect(builds, 0);

    await tester.pumpAndSettle();
    expect(find.text('正文'), findsOneWidget);
    expect(find.text('骨架'), findsNothing);
    expect(builds, greaterThan(0));
  });

  testWidgets('玻璃按钮快速放大后居中缩回，不越过静息尺寸', (tester) async {
    await tester.pumpWidget(_host(const PressFeedback.glass(child: Text('甲'))));
    final label = find.text('甲');
    final center = tester.getCenter(label);
    final gesture = await tester.startGesture(center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    var previous = _scaleOf(tester, label);
    expect(previous, closeTo(1.06, 0.001));
    await gesture.up();
    await tester.pump();
    // 松手后走缓入缓出：32 毫秒（全程两成）只回落约 8% 的鼓起量，不会一松手
    // 就猛缩。
    await tester.pump(const Duration(milliseconds: 32));
    previous = _scaleOf(tester, label);
    expect(previous, greaterThan(1.05), reason: '回落前段保持缓入');
    const settleMs = 160;
    for (var elapsed = 32; elapsed < settleMs; elapsed += 16) {
      await tester.pump(const Duration(milliseconds: 16));
      final scale = _scaleOf(tester, label);
      expect(scale, inInclusiveRange(1.0, previous));
      expect((tester.getCenter(label) - center).distance, lessThan(0.01));
      previous = scale;
    }
    expect(previous, 1);
    expect(settleMs, const ZhixinMotion().glassSettle.inMilliseconds);
    expect(const ZhixinMotion().glassSettleCurve, Curves.easeInOut);
  });

  testWidgets('按下后先保持原尺寸，再收起并回弹', (tester) async {
    await tester.pumpWidget(_host(const PressFeedback.scale(child: Text('甲'))));

    final gesture = await tester.startGesture(tester.getCenter(find.text('甲')));
    await tester.pump();
    // 前 40% 的时长留给滚动与长按识别，这一段时间里尺寸不变。
    await tester.pump(const Duration(milliseconds: 40));
    expect(_scaleOf(tester, find.text('甲')), 1);
    await tester.pump(const Duration(milliseconds: 40));
    expect(_scaleOf(tester, find.text('甲')), lessThan(1));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.text('甲')), 1);
  });

  testWidgets('按下时收缩，松开与取消都回到原尺寸', (tester) async {
    await tester.pumpWidget(_host(const PressFeedback.scale(child: Text('甲'))));
    expect(_scaleOf(tester, find.text('甲')), 1);

    final gesture = await tester.startGesture(tester.getCenter(find.text('甲')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_scaleOf(tester, find.text('甲')), lessThan(1));
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('甲')), closeTo(0.95, 0.001));

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.text('甲')), 1);

    // 手指移出后由系统收回手势，同样回位，不留在收缩状态。
    final cancelled = await tester.startGesture(
      tester.getCenter(find.text('甲')),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('甲')), closeTo(0.95, 0.001));
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.text('甲')), 1);
  });

  testWidgets('拖动超过系统阈值后撤回收缩，滚动或划动不会留下收缩的一项', (tester) async {
    await tester.pumpWidget(_host(const PressFeedback.scale(child: Text('甲'))));

    final gesture = await tester.startGesture(tester.getCenter(find.text('甲')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 320));
    expect(_scaleOf(tester, find.text('甲')), closeTo(0.95, 0.001));

    // 移动超过系统阈值：这一下是滚动或者划动，按下的收缩立即撤回。
    await gesture.moveBy(const Offset(0, 30));
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.text('甲')), 1);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.text('甲')), 1);
  });

  testWidgets('当前项这类不能切换的位置按下不收缩', (tester) async {
    await tester.pumpWidget(
      _host(const PressFeedback.scale(enabled: false, child: Text('甲'))),
    );

    final gesture = await tester.startGesture(tester.getCenter(find.text('甲')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(_scaleOf(tester, find.text('甲')), 1);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(_scaleOf(tester, find.text('甲')), 1);
  });

  testWidgets('减少动态效果时按下与松开直接到终态', (tester) async {
    await tester.pumpWidget(
      _host(const PressFeedback.scale(child: Text('甲')), reduce: true),
    );

    final gesture = await tester.startGesture(tester.getCenter(find.text('甲')));
    await tester.pump();
    expect(_scaleOf(tester, find.text('甲')), closeTo(0.95, 0.001));
    expect(tester.binding.hasScheduledFrame, isFalse);

    await gesture.up();
    await tester.pump();
    expect(_scaleOf(tester, find.text('甲')), 1);
  });

  testWidgets('按下底色在落指第 0 帧出现，拖动超过阈值与抬起都撤回', (tester) async {
    await tester.pumpWidget(
      _host(
        const PressFeedback.tint(
          color: Color(0x22000000),
          child: SizedBox(width: 120, height: 48),
        ),
      ),
    );
    Color? tint() =>
        (tester
                    .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                    .decoration
                as BoxDecoration?)
            ?.color;
    expect(tint(), Colors.transparent);

    final gesture = await tester.startGesture(const Offset(60, 24));
    await tester.pump();
    expect(tint(), isNot(Colors.transparent));

    // 这一下是划动或者滚动：底色立即撤回，抬起之后也不再点亮。
    await gesture.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(tint(), Colors.transparent);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tint(), Colors.transparent);
  });

  testWidgets('按下行尾独立控件时整行不点亮', (tester) async {
    const suffixKey = ValueKey('suffix');
    await tester.pumpWidget(
      _host(
        PressFeedback.tint(
          suppressible: true,
          color: const Color(0x22000000),
          child: Row(
            children: [
              const Expanded(child: Text('整行')),
              SuppressRowHighlight(
                child: GestureDetector(
                  key: suffixKey,
                  onTap: () {},
                  child: const SizedBox(width: 80, height: 48),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    Color? rowTint() =>
        (tester
                    .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                    .decoration
                as BoxDecoration?)
            ?.color;

    // 按整行时点亮。
    final rowPress = await tester.startGesture(
      tester.getCenter(find.text('整行')),
    );
    await tester.pump();
    expect(rowTint(), isNot(Colors.transparent));
    await rowPress.up();
    await tester.pumpAndSettle();

    // 按行尾独立控件时整行保持透明，由子控件自己给反馈。
    final suffixPress = await tester.startGesture(
      tester.getCenter(find.byKey(suffixKey)),
    );
    await tester.pump();
    expect(rowTint(), Colors.transparent);
    await suffixPress.up();
    await tester.pumpAndSettle();
  });

  testWidgets('选中态的底色常驻，按下与选中只画同一层', (tester) async {
    const tintColor = Color(0x221A6BFF);
    await tester.pumpWidget(
      _host(
        const PressFeedback.tint(
          color: tintColor,
          selected: true,
          child: SizedBox(width: 48, height: 48),
        ),
      ),
    );
    Color? tint() =>
        (tester
                    .widget<AnimatedContainer>(find.byType(AnimatedContainer))
                    .decoration
                as BoxDecoration?)
            ?.color;
    expect(tint(), tintColor);

    // 已经选中时按下不另叠一层，抬起之后仍是同一档。
    final gesture = await tester.startGesture(const Offset(24, 24));
    await tester.pump();
    expect(tint(), tintColor);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(tint(), tintColor);
  });

  testWidgets('文字动作按下时压暗一档，抬起恢复', (tester) async {
    await tester.pumpWidget(
      _host(const PressFeedback.dim(child: Text('查看记录'))),
    );
    double opacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    expect(opacity(), 1);

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('查看记录')),
    );
    await tester.pump();
    expect(opacity(), 0.6);

    await gesture.up();
    await tester.pumpAndSettle();
    expect(opacity(), 1);
  });

  testWidgets('划动切栏松手瞬间从当前位置平滑继续，不发生曲线跳变', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    // 拖过约 40%（320 / 800）后松手提交。
    final commit = await tester.startGesture(const Offset(600, 300));
    await commit.moveBy(const Offset(-320, 0));
    await tester.pump();
    final dxBeforeRelease = _dxOf(tester, '第一栏');
    expect(dxBeforeRelease, lessThan(-250));

    await commit.up();
    await tester.pump();
    // 松手后首帧位移应与松手前连续，不应瞬间跳变。
    expect(_dxOf(tester, '第一栏'), closeTo(dxBeforeRelease, 1.0));
    await tester.pumpAndSettle();
    expect(_shown(tester, '第二栏'), isTrue);

    // 往回拖约 20% 后松手取消退回。
    final cancel = await tester.startGesture(const Offset(200, 300));
    await cancel.moveBy(const Offset(160, 0));
    await tester.pump();
    final dxBeforeCancel = _dxOf(tester, '第二栏');
    expect(dxBeforeCancel, greaterThan(100));

    await cancel.up();
    await tester.pump();
    expect(_dxOf(tester, '第二栏'), closeTo(dxBeforeCancel, 1.0));
    await tester.pump(const Duration(milliseconds: 16));
    // 退回途中应当持续向 0 靠近，不先往前跳。
    expect(_dxOf(tester, '第二栏'), lessThanOrEqualTo(dxBeforeCancel));
    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第二栏'), 0);
  });

  testWidgets('ExpandReveal 收起途中屏蔽点击，播完移出树', (tester) async {
    var tapped = 0;
    Widget buildReveal(bool visible) => _host(
      ExpandReveal(
        visible: visible,
        child: GestureDetector(
          onTap: () => tapped++,
          child: const SizedBox(width: 120, height: 60, child: Text('可点区域')),
        ),
      ),
    );

    await tester.pumpWidget(buildReveal(true));
    await tester.tap(find.text('可点区域'));
    expect(tapped, 1);

    await tester.pumpWidget(buildReveal(false));
    await tester.pump(const Duration(milliseconds: 50));
    await tester.tap(find.text('可点区域'), warnIfMissed: false);
    expect(tapped, 1);

    await tester.pumpAndSettle();
    expect(find.text('可点区域'), findsNothing);
  });

  testWidgets('桌面路由过渡把页面放进重绘边界', (tester) async {
    await tester.pumpWidget(_host(const _TransitionHarness()));
    expect(
      find.ancestor(
        of: find.text('新页'),
        matching: find.byType(RepaintBoundary),
      ),
      findsWidgets,
    );
    await tester.pumpAndSettle();
  });

  testWidgets('ExpandReveal 收起走减速曲线且透明度先落到 0', (tester) async {
    Widget buildReveal(bool visible) => _host(
      ExpandReveal(
        visible: visible,
        child: const SizedBox(width: 120, height: 60, child: Text('折叠内容')),
      ),
    );

    await tester.pumpWidget(buildReveal(true));
    await tester.pumpWidget(buildReveal(false));
    await tester.pump();
    // 走过一半时长（100ms / 200ms）：收起走减速曲线，高度已收起超过一半。
    await tester.pump(const Duration(milliseconds: 100));
    final size = tester
        .widget<SizeTransition>(
          find
              .ancestor(
                of: find.text('折叠内容'),
                matching: find.byType(SizeTransition),
              )
              .first,
        )
        .sizeFactor
        .value;
    expect(size, lessThan(0.35));

    // 收起过 75%（160ms / 200ms）：透明度已先落到 0，避免收尾阶段生硬裁剪文字。
    await tester.pump(const Duration(milliseconds: 60));
    expect(_opacityOf(tester, find.text('折叠内容')), 0);

    await tester.pumpAndSettle();
    expect(find.text('折叠内容'), findsNothing);
  });

  testWidgets('SlideSwap 切换时在边界内裁剪，不溢出到相邻区域', (tester) async {
    await tester.pumpWidget(
      _host(const SlideSwap(identity: 1, order: 1, child: Text('内容'))),
    );
    expect(
      find.descendant(
        of: find.byType(SlideSwap),
        matching: find.byType(ClipRect),
      ),
      findsOneWidget,
    );
  });

  testWidgets('快速甩动切栏比慢拖后松手更快落位', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    // 高速左甩：较短时间内就应落到目标位置。
    await tester.fling(find.byType(TabSlideStack), const Offset(-160, 0), 2200);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(_dxOf(tester, '第二栏'), closeTo(0, 1.0));
    await tester.pumpAndSettle();
    expect(_shown(tester, '第二栏'), isTrue);
  });

  testWidgets('落位途中接着划，同向连着划到再下一栏', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    // 第一下划过四成松手：落在第一栏与第二栏之间，还没停稳。
    final first = await tester.startGesture(const Offset(700, 300));
    await first.moveBy(const Offset(-320, 0));
    await tester.pump();
    await first.up();
    await tester.pump(const Duration(milliseconds: 40));
    final settling = _dxOf(tester, '第二栏');
    expect(settling, greaterThan(0), reason: '第二栏还在从右侧进入');

    // 不等停稳接着划：从当前位置继续往左走，落到第三栏。
    final second = await tester.startGesture(const Offset(790, 300));
    await second.moveBy(const Offset(-780, 0));
    await tester.pump();
    expect(_dxOf(tester, '第二栏'), lessThan(settling), reason: '接着落位的位移继续往左');
    await second.up();
    await tester.pumpAndSettle();
    expect(_shown(tester, '第三栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);
  });

  testWidgets('落位途中反向再划，从当前位置退回上一栏', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost()));
    await tester.pumpAndSettle();

    final first = await tester.startGesture(const Offset(700, 300));
    await first.moveBy(const Offset(-320, 0));
    await tester.pump();
    await first.up();
    await tester.pump(const Duration(milliseconds: 40));
    final settling = _dxOf(tester, '第二栏');
    expect(settling, greaterThan(0));

    // 落位途中往右划：接手的位置就是屏幕上此刻的位置，先跟着手指走这一小段。
    final back = await tester.startGesture(const Offset(100, 300));
    await back.moveBy(const Offset(60, 0));
    await tester.pump();
    final grabbed = _dxOf(tester, '第二栏');
    expect(grabbed, greaterThan(settling), reason: '从当前位置接着往右走');
    expect(grabbed, lessThan(settling + 200), reason: '没有一下跳回起点');

    await back.moveBy(const Offset(700, 0));
    await tester.pump();
    await back.up();
    await tester.pumpAndSettle();
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);
  });

  testWidgets('隐藏栏里的同名共享元素不参与转场', (tester) async {
    // 底栏几栏同时挂载，“继续上次”卡片与记录列表里的同一条记录会给出同名
    // Hero 标签；只有当前可见栏参与转场，隐藏栏的同名标签不能进入 Hero 查找，
    // 否则从底栏推入任何页面都会断言同名的 Hero 出现多次。
    Widget stack(int index) => _host(
      TabSlideStack(
        index: index,
        children: const [
          _HeroTab(label: '当前栏'),
          _HeroTab(label: '隐藏栏'),
        ],
      ),
    );

    await tester.pumpWidget(stack(0));
    await tester.pumpAndSettle();
    expect(find.text('当前栏'), findsOneWidget);
    expect(find.text('隐藏栏'), findsNothing);

    await tester.tap(find.text('打开第二页'));
    await tester.pumpAndSettle();
    expect(find.text('目标页'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 回到页面栈再换到另一栏，推入页面时由这一栏的共享元素参与配对。
    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await tester.pumpAndSettle();
    await tester.pumpWidget(stack(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开第二页'));
    await tester.pumpAndSettle();
    expect(find.text('目标页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切栏途中反向打断时从当前位移无缝拉回，不发生跳变', (tester) async {
    Widget stack(int index) => _host(
      TabSlideStack(index: index, children: const [Text('第一栏'), Text('第二栏')]),
    );

    await tester.pumpWidget(stack(0));
    await tester.pumpAndSettle();

    await tester.pumpWidget(stack(1));
    await tester.pump(const Duration(milliseconds: 60));
    final firstDxBeforeInterrupt = _dxOf(tester, '第一栏');
    final secondDxBeforeInterrupt = _dxOf(tester, '第二栏');
    expect(firstDxBeforeInterrupt, lessThan(-100));
    expect(secondDxBeforeInterrupt, greaterThan(100));

    // 切栏尚未结束就反向切回第一栏：首帧位置应与打断瞬间连续，不跳回 ±800。
    await tester.pumpWidget(stack(0));
    await tester.pump();
    expect(_dxOf(tester, '第一栏'), closeTo(firstDxBeforeInterrupt, 1.0));
    expect(_dxOf(tester, '第二栏'), closeTo(secondDxBeforeInterrupt, 1.0));

    await tester.pumpAndSettle();
    expect(_dxOf(tester, '第一栏'), 0);
    expect(_shown(tester, '第一栏'), isTrue);
    expect(_shown(tester, '第二栏'), isFalse);
  });
}

/// 划动切栏的宿主：页面栈自己不知道要切到哪一栏，由父层按 [TabSlideStack.onSwipe]
/// 换掉 index，和底栏的写法一致。
class _SwipeHost extends StatefulWidget {
  const _SwipeHost();

  @override
  State<_SwipeHost> createState() => _SwipeHostState();
}

class _SwipeHostState extends State<_SwipeHost> {
  int _index = 0;

  @override
  Widget build(BuildContext context) => TabSlideStack(
    index: _index,
    onSwipe: (index) => setState(() => _index = index),
    children: const [Text('第一栏'), Text('第二栏'), Text('第三栏')],
  );
}

/// 在当前栏动画走完之后才拿到结果的探针：切到这一栏时发起一次“读取”。
class _SettleProbe extends StatefulWidget {
  const _SettleProbe({required this.running, required this.onSettled});

  final bool running;
  final void Function(AnimationStatus?) onSettled;

  @override
  State<_SettleProbe> createState() => _SettleProbeState();
}

class _SettleProbeState extends State<_SettleProbe> {
  @override
  void didUpdateWidget(covariant _SettleProbe oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.running || !widget.running) return;
    final context = this.context;
    context.afterTransition().then((_) {
      if (!mounted) return;
      widget.onSettled(TabTransition.maybeOf(context)?.status);
    });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// 直接驱动页面路由过渡构建器的探针：动画时长与真实过渡一致。
class _TransitionHarness extends StatefulWidget {
  const _TransitionHarness();

  @override
  State<_TransitionHarness> createState() => _TransitionHarnessState();
}

class _TransitionHarnessState extends State<_TransitionHarness>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const ZhixinMotion().page,
  )..forward();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      ZhixinPageTransitionsBuilder().buildTransitions(
        MaterialPageRoute<void>(builder: (_) => const SizedBox.shrink()),
        context,
        _controller,
        kAlwaysDismissedAnimation,
        const Text('新页'),
      );
}

class _Counter extends StatefulWidget {
  const _Counter({super.key});

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _count = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => setState(() => _count++),
    child: Text('$_count'),
  );
}

/// 一栏里带共享元素与打开按钮的探针：两栏用同一个 Hero 标签，模拟“继续上次”
/// 卡片与记录列表里的同一条记录。
class _HeroTab extends StatelessWidget {
  const _HeroTab({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Hero(tag: 'shared-hero', child: Text(label)),
        TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute<void>(
              builder: (_) => const Scaffold(
                body: Center(
                  child: Hero(tag: 'shared-hero', child: Text('目标页')),
                ),
              ),
            ),
          ),
          child: const Text('打开第二页'),
        ),
      ],
    ),
  );
}
