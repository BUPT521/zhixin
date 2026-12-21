import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 一栏所在子树的 TickerMode：非当前栏应当为假。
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

Widget _host(Widget child, {bool reduce = false}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: reduce),
    child: Scaffold(body: child),
  ),
);

void main() {
  testWidgets('过渡中销毁路由，等待过渡结束的一方也会结束', (tester) async {
    var settled = false;
    late NavigatorState navigator;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme.copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Builder(
            builder: (context) {
              navigator = Navigator.of(context);
              return const Text('首页');
            },
          ),
        ),
      ),
    );

    final route = MaterialPageRoute<void>(
      builder: (_) => _TransitionWaiter(onSettled: () => settled = true),
    );
    unawaited(navigator.push(route));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(settled, isFalse, reason: '推入过渡还没有走完');

    // 过渡途中移除路由：动画停在半路，状态回调不会再发，等待方不能一直挂着。
    navigator.removeRoute(route);
    await tester.pump();
    await tester.pump();
    expect(settled, isTrue, reason: '等待过渡的一方在路由销毁时结束');
  });

  testWidgets('减少动态效果时滑动切栏，只有新页签活跃', (tester) async {
    await tester.pumpWidget(_host(const _SwipeHost(), reduce: true));
    await tester.pumpAndSettle();
    expect(_tickerEnabled(tester, '第一栏'), isTrue);
    expect(_tickerEnabled(tester, '第二栏'), isFalse);

    await tester.timedDrag(
      find.byType(TabSlideStack),
      const Offset(-400, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pump();
    expect(find.text('第二栏'), findsOneWidget);
    expect(_tickerEnabled(tester, '第一栏'), isFalse, reason: '旧页签不再活跃');
    expect(_tickerEnabled(tester, '第二栏'), isTrue, reason: '新页签活跃');
    expect(tester.binding.hasScheduledFrame, isFalse, reason: '没有动画在排帧');
  });
}

/// 进入页面后等过渡结束再报告；路由中途被销毁时同样要报告。
class _TransitionWaiter extends StatefulWidget {
  const _TransitionWaiter({required this.onSettled});

  final VoidCallback onSettled;

  @override
  State<_TransitionWaiter> createState() => _TransitionWaiterState();
}

class _TransitionWaiterState extends State<_TransitionWaiter> {
  var _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    context.afterTransition().then((_) => widget.onSettled());
  }

  @override
  Widget build(BuildContext context) =>
      const Scaffold(body: Center(child: Text('第二页')));
}

/// 划动切栏的宿主：页面栈自己不知道要切到哪一栏，由父层换掉 index。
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
