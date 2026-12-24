import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/shared/tab_aware_state.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';

import '../support/ui_harness.dart';

/// 页码与时序：一级栏目的活动与预读监听，以及详情页滚动折叠与首读骨架的切换。
void main() {
  group('栏目的活动与预读监听', () {
    testWidgets('切到这一栏时才回调，切走与换监听对象之后都不再打扰', (tester) async {
      final counters = _TabCounters();
      final first = ValueNotifier<int>(0);
      final second = ValueNotifier<int>(0);
      addTearDown(first.dispose);
      addTearDown(second.dispose);

      Widget probe(ValueListenable<int> tabs) => pageHost(
        _TabProbe(
          key: const ValueKey('probe'),
          tabs: tabs,
          index: 0,
          counters: counters,
        ),
      );

      await tester.pumpWidget(probe(first));
      expect(
        tester.state<_TabProbeState>(find.byType(_TabProbe)).isTabActive,
        isTrue,
      );

      // 切走的这一栏不回调，切回来才回调一次。
      first.value = 1;
      await tester.pump();
      expect(counters.active, 0);
      first.value = 0;
      await tester.pump();
      expect(counters.active, 1);

      // 同一个页面换了一条监听对象：旧的一条要退订，新的一条才收得到。
      await tester.pumpWidget(probe(second));
      first.value = 1;
      await tester.pump();
      expect(counters.active, 1, reason: '已经换掉的那条监听不再回调');
      second.value = 1;
      await tester.pump();
      expect(counters.active, 1, reason: '切到别的栏目不打扰');
      second.value = 0;
      await tester.pump();
      expect(counters.active, 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('预读放行转发成切到这一栏，页面据此开始首读', (tester) async {
      final tabs = ValueNotifier<int>(0);
      final preload = ValueNotifier<bool>(false);
      addTearDown(tabs.dispose);
      addTearDown(preload.dispose);

      // 这一栏只实现取监听对象与下标，默认的转发与空回调因此真的被走到。
      await tester.pumpWidget(
        pageHost(
          _QuietProbe(
            key: const ValueKey('quiet'),
            tabs: tabs,
            preload: preload,
            index: 1,
          ),
        ),
      );
      final state = tester.state<_QuietProbeState>(find.byType(_QuietProbe));
      expect(state.isTabActive, isFalse);
      expect(state.shouldReadTab, isFalse);

      preload.value = true;
      await tester.pump();
      expect(state.shouldReadTab, isTrue, reason: '预读放行之后可以开始首读');
      expect(state.isTabActive, isFalse, reason: '还在后台，只是放行读取');

      tabs.value = 1;
      await tester.pump();
      expect(state.isTabActive, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('生成状态变化时只重画当前栏目，切走之后不再重建', (tester) async {
      final counters = _TabCounters();
      final tabs = ValueNotifier<int>(0);
      addTearDown(tabs.dispose);
      await tester.pumpWidget(
        pageHost(
          _TabProbe(
            key: const ValueKey('probe'),
            tabs: tabs,
            index: 0,
            counters: counters,
          ),
        ),
      );
      final state = tester.state<_TabProbeState>(find.byType(_TabProbe));
      final before = counters.builds;

      state.repaintOnGeneratingChanged();
      await tester.pump();
      expect(counters.builds, before + 1);

      tabs.value = 1;
      await tester.pump();
      final away = counters.builds;
      state.repaintOnGeneratingChanged();
      await tester.pump();
      expect(away, counters.builds, reason: '不在前台时不重建这一栏');
    });
  });

  group('详情页的滚动折叠与首读骨架', () {
    double progressOf(WidgetTester tester) => tester
        .widget<ZhixinHeaderScrollScope>(find.byType(ZhixinHeaderScrollScope))
        .progress
        .value;

    Widget page({required bool reduceMotion}) => pageHost(
      MediaQuery(
        data: MediaQueryData(disableAnimations: reduceMotion),
        child: TabScaffold(
          header: const ZhixinHeader(title: Text('记录')),
          child: ListView(
            children: [
              for (var row = 0; row < 40; row++)
                SizedBox(height: 60, child: Text('第 $row 行')),
            ],
          ),
        ),
      ),
    );

    /// 切页签时把顶栏折叠进度同步到目标偏移；真实页面从分段页签里调它。
    void sync(
      WidgetTester tester,
      BuildContext context, {
      required double offset,
    }) => ZhixinHeaderScrollScope.sync(context, offset);

    testWidgets('切换页签时顶栏折叠进度平滑同步，减少动态效果时直接落位', (tester) async {
      late BuildContext contentContext;
      await tester.pumpWidget(
        pageHost(
          MediaQuery(
            data: const MediaQueryData(disableAnimations: true),
            child: TabScaffold(
              header: const ZhixinHeader(title: Text('记录')),
              child: Builder(
                builder: (context) {
                  contentContext = context;
                  return const SizedBox.shrink();
                },
              ),
            ),
          ),
        ),
      );
      expect(progressOf(tester), 0);
      sync(tester, contentContext, offset: 40);
      await tester.pump();
      expect(progressOf(tester), 1, reason: '减少动态效果时直接到目标状态');
      sync(tester, contentContext, offset: 0);
      await tester.pump();
      expect(progressOf(tester), 0);

      // 常规动效下先按弹簧过渡，过渡途中滚动会接管进度。
      await tester.pumpWidget(page(reduceMotion: false));
      contentContext = tester.element(find.byType(ListView));
      sync(tester, contentContext, offset: 40);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final halfway = progressOf(tester);
      expect(halfway, greaterThan(0));
      expect(halfway, lessThan(1));

      // 过渡还没走完时开始滚动：折叠进度改由滚动位置决定，动画停下。
      await tester.drag(find.byType(ListView), const Offset(0, -20));
      await tester.pump();
      expect(progressOf(tester), closeTo(0.5, 0.01));
      await tester.pumpAndSettle();
      expect(progressOf(tester), closeTo(0.5, 0.01));
      expect(tester.takeException(), isNull);
    });

    testWidgets('首读先摆骨架，等过渡落定之后再建正文', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var built = 0;
      Widget view({required bool loading}) => pageHost(
        DetailLoadingView(
          loading: loading,
          controller: controller,
          waitForTransition: true,
          builder: (context) {
            built++;
            return const Text('正文');
          },
        ),
      );

      await tester.pumpWidget(view(loading: true));
      final skeleton = find.byType(ListSkeleton);
      await tester.pump(const Duration(milliseconds: 179));
      expect(skeleton, findsNothing);
      await tester.pump(const Duration(milliseconds: 1));
      expect(skeleton, findsOneWidget);
      expect(tester.widget<ListSkeleton>(skeleton).rows, 3);
      expect(built, 0, reason: '首读期间不建正文');

      // 读完这一帧仍在过渡里：先留着骨架，过渡结束才整块淡入。
      await tester.pumpWidget(view(loading: false));
      expect(find.text('正文'), findsNothing);
      expect(built, 0, reason: '过渡没走完之前不建正文');
      await tester.pumpAndSettle();
      expect(find.text('正文'), findsOneWidget);
      expect(built, 1);
      expect(tester.takeException(), isNull);
    });
  });
}

/// 一次测试里要数的回调与重建次数。
class _TabCounters {
  int active = 0;
  int builds = 0;
}

/// 只实现取监听对象与下标的页面；两个回调都走默认实现。
class _QuietProbe extends StatefulWidget {
  const _QuietProbe({
    super.key,
    required this.tabs,
    required this.preload,
    required this.index,
  });

  final ValueListenable<int> tabs;
  final ValueListenable<bool> preload;
  final int index;

  @override
  State<_QuietProbe> createState() => _QuietProbeState();
}

class _QuietProbeState extends State<_QuietProbe>
    with TabAwareState<_QuietProbe> {
  @override
  ValueListenable<int>? get tabActiveListenable => widget.tabs;

  @override
  int get tabIndex => widget.index;

  @override
  ValueListenable<bool>? get tabPreloadListenable => widget.preload;

  @override
  Widget build(BuildContext context) => Text('栏目 ${widget.index}');
}

/// 记下切到这一栏的次数与重建次数的页面。
class _TabProbe extends StatefulWidget {
  const _TabProbe({
    super.key,
    required this.tabs,
    required this.index,
    required this.counters,
  });

  final ValueListenable<int> tabs;
  final int index;
  final _TabCounters counters;

  @override
  State<_TabProbe> createState() => _TabProbeState();
}

class _TabProbeState extends State<_TabProbe> with TabAwareState<_TabProbe> {
  @override
  ValueListenable<int>? get tabActiveListenable => widget.tabs;

  @override
  int get tabIndex => widget.index;

  @override
  void onTabBecameActive() => widget.counters.active++;

  @override
  Widget build(BuildContext context) {
    widget.counters.builds++;
    return Text('栏目 ${widget.index}');
  }
}
