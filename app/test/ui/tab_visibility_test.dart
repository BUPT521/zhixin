import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/db/live_queries.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 页签显隐接到实时查询：隐藏的页签不再因变更查询，切回来补读一次。
///
/// 这里不解应用的服务与库，只用一个可控的 [LiveQueries] 与两栏页签栈：页面
/// 订阅时从 [tabVisibilityOf] 取到本栏显隐。订阅的第一次读取保留，对应底栏
/// 放行预读的那一次；此后隐藏期间的表变更不再执行读取。
void main() {
  testWidgets('隐藏页签的订阅不再因变更查询，切回时只补读一次', (tester) async {
    final hub = _Hub();
    addTearDown(hub.dispose);
    await tester.pumpWidget(_app(hub, 0));
    await _settle(tester);
    expect(hub.readsOf('A'), 1, reason: '当前页签先读一次');
    expect(hub.readsOf('B'), 1, reason: '预读给隐藏的页签保留一次首读');
    expect(find.text('A:0'), findsOneWidget);

    // 停留在 A 页签，B 的表变更连来五批。
    for (var i = 0; i < 5; i++) {
      hub.publish();
      await _settle(tester);
    }
    expect(hub.readsOf('A'), 6, reason: '可见页签照常跟随写入重读');
    expect(hub.readsOf('B'), 1, reason: '预读之后隐藏期间零查询');

    // 切到 B：隐藏期间的五批变更合并成一次补读，结果是最新值。
    await tester.pumpWidget(_app(hub, 1));
    await tester.pumpAndSettle();
    expect(hub.readsOf('B'), 2, reason: '切回可见只补读一次');
    expect(hub.readsOf('A'), 6, reason: 'A 切走之后不再查询');
    expect(find.text('B:5'), findsOneWidget, reason: '补读拿到隐藏期间的最后一次结果');

    // 再在 B 上停留三批变更，切回 A 同样只补读一次。
    for (var i = 0; i < 3; i++) {
      hub.publish();
      await _settle(tester);
    }
    expect(hub.readsOf('B'), 5);
    expect(hub.readsOf('A'), 6);
    await tester.pumpWidget(_app(hub, 0));
    await tester.pumpAndSettle();
    expect(hub.readsOf('A'), 7, reason: '切回 A 只补读一次');
    expect(find.text('A:8'), findsOneWidget);
  });

  testWidgets('切换页签不重建页面状态：输入内容与页面计数都留住', (tester) async {
    final hub = _Hub();
    addTearDown(hub.dispose);
    await tester.pumpWidget(_app(hub, 0));
    await _settle(tester);
    await tester.enterText(find.byKey(const ValueKey('A-input')), '写了一半的问题');
    await tester.pump();

    await tester.pumpWidget(_app(hub, 1));
    await tester.pumpAndSettle();
    await tester.pumpWidget(_app(hub, 0));
    await tester.pumpAndSettle();

    expect(find.text('写了一半的问题'), findsOneWidget, reason: '页签常驻，输入内容不随切换重建');
    expect(hub.readsOf('A'), 1, reason: '隐藏期间没有变更，切回来不必再读一次');
  });

  testWidgets('嵌套页签栈的显隐与外层合成：外栏隐藏时里层也停读', (tester) async {
    final hub = _Hub();
    addTearDown(hub.dispose);

    await tester.pumpWidget(_nested(hub, outer: 0, inner: 0));
    await _settle(tester);
    expect(hub.readsOf('X'), 1, reason: '外栏隐藏时里层只保留预读的一次首读');

    await tester.pumpWidget(_nested(hub, outer: 1, inner: 0));
    await tester.pumpAndSettle();
    expect(hub.readsOf('X'), 1, reason: '预读之后没有新变更，外栏可见不再重复读');

    hub.publish();
    await _settle(tester);
    expect(hub.readsOf('X'), 2);

    // 外栏切走之后，里层当前页签也停读。
    await tester.pumpWidget(_nested(hub, outer: 0, inner: 0));
    await tester.pumpAndSettle();
    hub.publish();
    await _settle(tester);
    expect(hub.readsOf('X'), 2, reason: '外栏隐藏期间里层零查询');

    // 回来之后补读一次，并读到最新结果。
    await tester.pumpWidget(_nested(hub, outer: 1, inner: 0));
    await tester.pumpAndSettle();
    expect(hub.readsOf('X'), 3);
    expect(find.text('X:2'), findsOneWidget);

    // 里层切到另一栏：里层旧栏停读，新栏补读一次。
    await tester.pumpWidget(_nested(hub, outer: 1, inner: 1));
    await tester.pumpAndSettle();
    expect(hub.readsOf('X'), 3);
    expect(hub.readsOf('Y'), 2, reason: 'Y 在隐藏期间经过两次变更，显示时补读一次');
    expect(find.text('Y:2'), findsOneWidget);
  });
}

/// 可控的实时查询宿主：记录每个页签实际执行了多少次读取。
class _Hub {
  final StreamController<TableChange> _changes =
      StreamController<TableChange>.broadcast();

  late final LiveQueries queries = LiveQueries(
    changes: _changes.stream,
    run: <T>(Future<T> Function() read) => read(),
  );

  final Map<String, int> _reads = {};

  int version = 0;

  Future<int> read(String page) async {
    _reads[page] = (_reads[page] ?? 0) + 1;
    return version;
  }

  int readsOf(String page) => _reads[page] ?? 0;

  /// 一批已经提交的表变更。
  void publish() {
    version++;
    _changes.add(TableChange(const {'plan_item'}, Zone.current));
  }

  Future<void> dispose() => _changes.close();
}

/// 一栏页签的内容：订阅实时查询并把结果画在文字里，另带一个输入框用来核对
/// 切换页签时页面状态是否保留。
class _Probe extends StatefulWidget {
  const _Probe({required this.hub, required this.name});

  final _Hub hub;
  final String name;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  final TextEditingController _input = TextEditingController();
  StreamSubscription<int>? _subscription;
  int? _value;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_subscription != null) return;
    _subscription = widget.hub.queries
        .watch<int>(
          tables: const {'plan_item'},
          visible: tabVisibilityOf(context),
          read: () => widget.hub.read(widget.name),
        )
        .listen((value) {
          if (!mounted) return;
          setState(() => _value = value);
        });
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      Text('${widget.name}:${_value ?? '-'}'),
      TextField(key: ValueKey('${widget.name}-input'), controller: _input),
    ],
  );
}

Widget _app(_Hub hub, int index) => MaterialApp(
  home: Scaffold(
    body: TabSlideStack(
      index: index,
      children: [
        _Probe(hub: hub, name: 'A'),
        _Probe(hub: hub, name: 'B'),
      ],
    ),
  ),
);

Widget _nested(_Hub hub, {required int outer, required int inner}) =>
    MaterialApp(
      home: Scaffold(
        body: TabSlideStack(
          index: outer,
          children: [
            const SizedBox.shrink(),
            TabSlideStack(
              index: inner,
              children: [
                _Probe(hub: hub, name: 'X'),
                _Probe(hub: hub, name: 'Y'),
              ],
            ),
          ],
        ),
      ),
    );

/// 让通知、读取与回填各推进一轮。
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 1));
}
