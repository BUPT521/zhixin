import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/ui/shared/search_page_frame.dart';
import 'package:zhixin/ui/shared/search_panel_shell.dart';
import 'package:zhixin/ui/shared/search_results_view.dart';
import 'package:zhixin/ui/shared/search_state.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';

/// 查找结果区与面板外壳：骨架、入口、空态、失败与分页底行各占哪个位置，以及
/// 筛选胶囊与附带控件同时出现时的排布。
Widget _host(Widget child) => pageHost(Scaffold(body: child), scaffold: true);

Widget _row(BuildContext context, String item, int index) =>
    SizedBox(height: 24, child: Text(item));

List<String> _items(int count) => [for (var i = 0; i < count; i++) '第 $i 条'];

SearchState<String> _state(WidgetTester tester) {
  final state = SearchState<String>();
  addTearDown(state.dispose);
  return state;
}

ScrollController _scroll() {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return controller;
}

Future<SearchState<String>> _ready(
  WidgetTester tester, {
  List<String> items = const ['一'],
  bool hasMore = false,
  int? total,
}) async {
  final state = _state(tester);
  await state.refresh(
    active: true,
    fetch: (offset) async => PagedResult<String>(
      items: items,
      hasMore: hasMore,
      nextOffset: items.length,
      total: total,
    ),
  );
  return state;
}

Widget _view(
  SearchState<String> state, {
  Widget? entry,
  Widget Function(BuildContext context)? empty,
  String? notice,
  VoidCallback? onRetry,
  Widget? leading,
  Widget? trailing,
  Future<void> Function()? onLoadMore,
  bool holdEmpty = false,
  EdgeInsetsGeometry? loadingPadding,
}) => SearchResultsView<String>(
  state: state,
  controller: _scroll(),
  entry: entry ?? const Text('输入要查找的文字'),
  empty: empty ?? (context) => const Text('没有找到'),
  itemBuilder: _row,
  notice: notice,
  onRetry: onRetry,
  leading: leading,
  trailing: trailing,
  onLoadMore: onLoadMore,
  holdEmpty: holdEmpty,
  loadingPadding: loadingPadding,
);

void main() {
  group('查找结果区', () {
    testWidgets('首查失败时说明与重试都放进结果区，不再显示入口', (tester) async {
      final state = _state(tester);
      await state.refresh(
        active: true,
        fetch: (offset) async => throw StateError('读不到'),
      );
      var retried = 0;
      await tester.pumpWidget(
        _host(_view(state, notice: '记录没有读出来', onRetry: () => retried++)),
      );
      expect(find.text('记录没有读出来'), findsOneWidget);
      expect(find.text('输入要查找的文字'), findsNothing);

      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(retried, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('首查失败没有给说明时写一句通用说法，没有重试就不留按钮', (tester) async {
      final state = _state(tester);
      await state.refresh(
        active: true,
        fetch: (offset) async => throw StateError('读不到'),
      );
      await tester.pumpWidget(_host(_view(state)));
      expect(find.text('查找没有完成，可以再试一次。'), findsOneWidget);
      expect(find.text('重试'), findsNothing);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('查询词变化立即撤下旧结果，防抖期间不显示空态或骨架', (tester) async {
      final state = _state(tester);
      await state.refresh(
        active: true,
        query: '原条件',
        fetch: (_) async => const PagedResult<String>(items: ['原条目']),
      );
      state.onQueryChanged(
        active: true,
        query: '新条件',
        fetch: (_) async => const PagedResult<String>(items: ['新条目']),
      );
      await tester.pumpWidget(_host(_view(state)));
      expect(find.text('原条目'), findsNothing);
      expect(find.text('没有找到'), findsNothing);
      expect(find.byType(ListSkeleton), findsNothing);
      await tester.pump(state.debounceDuration);
      await tester.pumpWidget(_host(_view(state)));
      expect(find.text('新条目'), findsOneWidget);
    });

    testWidgets('同一条件刷新失败保留结果，切换条件后失败不显示旧结果', (tester) async {
      final state = _state(tester);
      await state.refresh(
        active: true,
        query: '原条件',
        fetch: (_) async => const PagedResult<String>(items: ['旧结果']),
      );
      await tester.pumpWidget(_host(_view(state)));
      final original = tester.getRect(find.text('旧结果'));
      for (final query in ['原条件', '其他条件']) {
        await state.refresh(
          active: true,
          query: query,
          fetch: (_) async => throw StateError('读取失败'),
        );
        await tester.pumpWidget(
          _host(_view(state, notice: '读取失败', onRetry: () {})),
        );
        await tester.pumpAndSettle();
        expect(find.text('读取失败'), findsOneWidget);
        expect(find.text('重试'), findsOneWidget);
        expect(find.text('没有找到'), findsNothing);
        expect(find.byType(ListSkeleton), findsNothing);
        if (query == '原条件') {
          expect(tester.getRect(find.text('旧结果')), original);
        } else {
          expect(find.text('旧结果'), findsNothing);
        }
      }
    });

    testWidgets('翻页失败只替换列表末尾，重试使用原来的下一页起点', (tester) async {
      final state = _state(tester);
      final offsets = <int>[];
      await state.refresh(
        active: true,
        fetch: (offset) async {
          offsets.add(offset);
          if (offsets.length == 2) throw StateError('下一页读不到');
          return PagedResult<String>(
            items: offset == 0 ? ['一', '二'] : ['三'],
            hasMore: offset == 0,
            nextOffset: offset == 0 ? 2 : 3,
          );
        },
      );
      await state.loadMore();
      expect(state.loadMoreFailed, isTrue);
      const message = '继续读取没有完成，可以重试读取下一页。';
      await tester.pumpWidget(
        _host(
          _view(state, notice: message, onRetry: () => fail('翻页失败不能重查第一页')),
        ),
      );
      await tester.pumpAndSettle();
      expect(offsets, [0, 2], reason: '失败后停止自动翻页');
      final first = tester.getRect(find.text('一'));
      expect(
        tester.getTopLeft(find.text(message)).dy,
        greaterThan(first.bottom),
      );
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(offsets, [0, 2, 2]);
      expect(state.error, isNull);
      await tester.pumpWidget(_host(_view(state)));
      await tester.pumpAndSettle();
      expect(find.text('三'), findsOneWidget);
      expect(tester.getRect(find.text('一')), first);
      expect(tester.takeException(), isNull);
    });

    testWidgets('首查摆三行骨架并按给定留白排，还没条件时只给入口说明', (tester) async {
      final state = _state(tester);
      final gate = Completer<PagedResult<String>>();
      final loading = state.refresh(
        active: true,
        fetch: (offset) => gate.future,
      );
      await tester.pumpWidget(
        _host(_view(state, loadingPadding: const EdgeInsets.only(left: 8))),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(ListSkeleton), findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      final skeleton = find.byType(ListSkeleton);
      expect(skeleton, findsOneWidget);
      expect(tester.widget<ListSkeleton>(skeleton).rows, 3);
      expect(
        tester
            .widget<SingleChildScrollView>(
              find.ancestor(
                of: skeleton,
                matching: find.byType(SingleChildScrollView),
              ),
            )
            .padding,
        const EdgeInsets.only(left: 8),
      );

      // 首读回来之后骨架换成结果，入口说明不在这两处中间插一脚。
      gate.complete(const PagedResult<String>(items: ['一'], nextOffset: 1));
      await loading;
      await tester.pumpWidget(
        _host(_view(state, loadingPadding: const EdgeInsets.only(left: 8))),
      );
      await tester.pumpAndSettle();
      expect(find.byType(ListSkeleton), findsNothing);
      expect(find.text('一'), findsOneWidget);

      final idle = _state(tester);
      await tester.pumpWidget(_host(_view(idle)));
      expect(find.text('输入要查找的文字'), findsOneWidget);
      expect(find.byType(ListSkeleton), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('有条件但没命中时给一句说明，新的条件还没读完就先空着', (tester) async {
      final state = await _ready(tester, items: const []);
      await tester.pumpWidget(_host(_view(state)));
      expect(find.text('没有找到'), findsOneWidget);

      // 同一条件重新读取时，空态等这次读完再判断。
      final gate = Completer<PagedResult<String>>();
      final loading = state.refresh(
        active: true,
        fetch: (offset) => gate.future,
      );
      await tester.pumpWidget(_host(_view(state)));
      expect(find.text('没有找到'), findsNothing);
      expect(find.text('输入要查找的文字'), findsNothing);

      gate.complete(const PagedResult<String>());
      await loading;
      await tester.pumpWidget(_host(_view(state)));
      await tester.pumpAndSettle();
      expect(find.text('没有找到'), findsOneWidget);

      // 有条件但没有命中时先不显示空态，等调用方另一步读完成。
      await tester.pumpWidget(_host(_view(state, holdEmpty: true)));
      expect(find.text('没有找到'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('结果末尾按还有没有下一页写加载更多或结束语，不足一页时不写', (tester) async {
      var loads = 0;
      final more = await _ready(tester, items: _items(20), hasMore: true);
      await tester.pumpWidget(
        _host(_view(more, onLoadMore: () async => loads++)),
      );
      await tester.pump();
      expect(find.text('已经到最后一条'), findsNothing);
      final footer = find.text('加载更多结果');
      expect(footer, findsOneWidget);
      // 自动读下一页由 AutoLoadMore 负责；这里只核对底部这枚按钮还能再点一次。
      final before = loads;
      await tester.tap(footer);
      await tester.pumpAndSettle();
      expect(loads, before + 1);

      final done = await _ready(tester, items: _items(20));
      await tester.pumpWidget(_host(_view(done)));
      expect(find.text('已经到最后一条'), findsOneWidget);
      expect(find.text('加载更多结果'), findsNothing);

      final short = await _ready(tester, items: _items(3));
      await tester.pumpWidget(_host(_view(short)));
      expect(find.text('已经到最后一条'), findsNothing);
      expect(find.text('加载更多结果'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('首行与末行的附加说明各占一行，不足一页时末行只有附加说明', (tester) async {
      final state = await _ready(tester, items: _items(3), total: 3);
      await tester.pumpWidget(
        _host(
          _view(
            state,
            leading: const Text('共 3 条记忆'),
            trailing: const Text('按意思查找最多读取 200 条'),
          ),
        ),
      );
      expect(find.text('共 3 条记忆'), findsOneWidget);
      expect(find.text('按意思查找最多读取 200 条'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('共 3 条记忆')).dy,
        lessThan(tester.getTopLeft(find.text('第 0 条')).dy),
      );
      expect(
        tester.getTopLeft(find.text('按意思查找最多读取 200 条')).dy,
        greaterThan(tester.getTopLeft(find.text('第 2 条')).dy),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('全部里的一组结果', () {
    SearchPreview preview(SearchRange range, {VoidCallback? open}) =>
        SearchPreview(
          query: '泰勒',
          range: range,
          open: open ?? () {},
          status: SearchPreviewStatus(),
        );

    testWidgets('读失败时组名与重试都留，没有说明时与单栏共用措辞', (tester) async {
      final state = _state(tester);
      await state.refresh(
        active: true,
        fetch: (offset) async => throw StateError('读不到'),
      );
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: state,
            preview: preview(SearchRange.questions),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      expect(find.text('题目'), findsOneWidget);
      expect(find.text('查找没有完成，可以再试一次。'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);

      // 没有给重试入口时，说明条上的按钮直接进这一组。
      var opened = 0;
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: state,
            preview: preview(SearchRange.questions, open: () => opened++),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('重试'));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('还没读到第一页时先摆一行骨架，读到空结果整组让位', (tester) async {
      final reading = _state(tester);
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: reading,
            preview: preview(SearchRange.materials),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byType(ListSkeleton), findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      final skeleton = find.byType(ListSkeleton);
      expect(skeleton, findsOneWidget);
      expect(tester.widget<ListSkeleton>(skeleton).rows, 1);

      final empty = await _ready(tester, items: const []);
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: empty,
            preview: preview(SearchRange.materials),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      expect(find.text('材料'), findsNothing, reason: '没有命中就不画空组名');
      expect(tester.takeException(), isNull);
    });

    testWidgets('组名写条数，超过三条时给“查看全部”，总数未知时写“N+”', (tester) async {
      var opened = 0;
      final state = await _ready(tester, items: _items(5), hasMore: true);
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: state,
            preview: preview(SearchRange.questions, open: () => opened++),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      expect(find.text('题目 · 5+'), findsOneWidget);
      // 每组最多先显示三条，其余留给“查看全部”。
      expect(find.text('第 2 条'), findsOneWidget);
      expect(find.text('第 3 条'), findsNothing);

      await tester.pumpAndSettle();
      await tester.tap(find.text('查看全部'));
      await tester.pumpAndSettle();
      expect(opened, 1);

      // 这一页只显示五条，总数八条：组名写总数，仍然给“查看全部”。
      final known = await _ready(tester, items: _items(5), total: 8);
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: known,
            preview: preview(SearchRange.questions),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      expect(find.text('题目 · 8'), findsOneWidget);
      expect(find.text('查看全部'), findsOneWidget);

      final exact = await _ready(tester, items: _items(2), total: 2);
      await tester.pumpWidget(
        _host(
          SearchResultsView<String>(
            state: exact,
            preview: preview(SearchRange.questions),
            controller: _scroll(),
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
          ),
        ),
      );
      expect(find.text('题目 · 2'), findsOneWidget);
      expect(find.text('查看全部'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('查找面板外壳', () {
    testWidgets('刷新进度的出现和消失不移动搜索框和结果', (tester) async {
      final input = SearchInput(text: '泰勒', select: (_) {});
      addTearDown(input.dispose);
      final scroll = _scroll();
      const key = ValueKey('search-field');
      Widget frame(bool busy) => pageHost(
        SearchPageFrame(
          range: SearchRange.memory,
          searchFieldKey: key,
          input: input,
          hint: '输入要查找的文字',
          scroll: scroll,
          busy: busy,
          onChanged: (_) {},
          onSubmitted: (_) {},
          onCleared: () {},
          results: const Align(
            alignment: Alignment.topLeft,
            child: Text('旧结果'),
          ),
        ),
      );
      await tester.pumpWidget(frame(false));
      final field = tester.getRect(find.byKey(key));
      final row = tester.getRect(find.text('旧结果'));
      for (final busy in [true, false]) {
        await tester.pumpWidget(frame(busy));
        await tester.pump(const Duration(milliseconds: 500));
        expect(tester.getRect(find.byKey(key)), field);
        expect(tester.getRect(find.text('旧结果')), row);
      }
    });

    testWidgets('没有筛选条件行与附带控件时不留这一行', (tester) async {
      final input = SearchInput(text: '泰勒', select: (_) {});
      addTearDown(input.dispose);
      final state = await _ready(tester, items: const []);
      await tester.pumpWidget(
        pageHost(
          SearchPanelShell<String>(
            range: SearchRange.memory,
            searchFieldKey: const ValueKey('memory-search-field'),
            input: input,
            hint: '输入要查找的文字',
            scroll: _scroll(),
            state: state,
            onChanged: (_) {},
            onSubmitted: (_) {},
            onCleared: () {},
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
            onOpenFilter: () async {},
          ),
        ),
      );
      expect(find.byKey(const ValueKey('search-filter-clear')), findsNothing);
      // 搜索框与结果区都还在，只是中间这一行按空值收起。
      expect(find.byKey(const ValueKey('memory-search-field')), findsOneWidget);
      expect(find.text('没有找到'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('筛选胶囊与附带控件同时出现时上下排开，点筛选先收起键盘', (tester) async {
      final input = SearchInput(text: '泰勒', select: (_) {});
      addTearDown(input.dispose);
      var opened = 0;
      var cleared = 0;
      final state = await _ready(tester, items: _items(2), total: 2);
      await tester.pumpWidget(
        pageHost(
          SearchPanelShell<String>(
            range: SearchRange.memory,
            searchFieldKey: const ValueKey('memory-search-field'),
            input: input,
            hint: '输入要查找的文字',
            scroll: _scroll(),
            state: state,
            onChanged: (_) {},
            onSubmitted: (_) {},
            onCleared: () => cleared++,
            entry: const Text('入口'),
            empty: (context) => const Text('没有找到'),
            itemBuilder: _row,
            filterButtonKey: const ValueKey('memory-search-filter-entry'),
            filtersActive: true,
            filterSummary: '仅置顶常驻',
            onClearFilter: () => cleared++,
            onOpenFilter: () async => opened++,
            extraControls: const Text('按意思找'),
          ),
        ),
      );

      final condition = find.text('仅置顶常驻');
      final extra = find.text('按意思找');
      expect(condition, findsOneWidget);
      expect(extra, findsOneWidget);
      expect(
        tester.getTopLeft(condition).dy,
        lessThan(tester.getTopLeft(extra).dy),
        reason: '筛选胶囊在上，附带控件接着往下排',
      );

      input.focus.requestFocus();
      await tester.pump();
      expect(input.focus.hasFocus, isTrue);
      await tester.tap(
        find.byKey(const ValueKey('memory-search-filter-entry')),
      );
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(input.focus.hasFocus, isFalse, reason: '打开筛选之前先收起键盘');
      await tester.tap(find.byKey(const ValueKey('search-filter-clear')));
      await tester.pumpAndSettle();
      expect(cleared, 1);
      expect(tester.takeException(), isNull);
    });
  });

  group('“全部”的预览状态', () {
    test('默认按当前状态同步，也可以逐项覆盖', () async {
      final state = SearchState<String>();
      addTearDown(state.dispose);
      final status = SearchPreviewStatus();
      final preview = SearchPreview(
        query: '泰勒',
        range: SearchRange.questions,
        open: () {},
        status: status,
      );
      expect(
        () => publishSearchPreview<String>(null, state),
        returnsNormally,
        reason: '没有预览时不做任何事',
      );

      await state.refresh(
        active: true,
        fetch: (offset) async => const PagedResult<String>(
          items: ['a', 'b'],
          hasMore: true,
          nextOffset: 2,
          total: 5,
        ),
      );
      publishSearchPreview(preview, state);
      expect(status.settled, isTrue);
      expect(status.failed, isFalse);
      expect(status.count, 5);
      expect(status.hasMore, isTrue);

      // 保存的“正在读”“已失败”这类中间状态由调用方按自己的进度给出。
      publishSearchPreview(
        preview,
        state,
        settled: false,
        failed: true,
        count: 9,
        hasMore: false,
      );
      expect(status.settled, isFalse);
      expect(status.failed, isTrue);
      expect(status.count, 9);
      expect(status.hasMore, isFalse);
    });
  });

  group('共用搜索框', () {
    testWidgets('有内容时才给清除按钮，没有清除回调时按提交空串处理', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final submitted = <String>[];
      await tester.pumpWidget(
        pageHost(
          ZhixinSearchField(
            controller: controller,
            hint: '搜索记录',
            onSubmitted: submitted.add,
          ),
          scaffold: true,
        ),
      );
      expect(find.byIcon(FLucideIcons.x), findsNothing);

      await tester.enterText(find.byType(EditableText), '泰勒');
      await tester.pump();
      expect(find.byIcon(FLucideIcons.x), findsOneWidget);

      await tester.tap(find.byIcon(FLucideIcons.x));
      await tester.pumpAndSettle();
      expect(controller.text, isEmpty);
      expect(submitted, ['']);
      expect(find.byIcon(FLucideIcons.x), findsNothing);

      final cleared = <void>[];
      await tester.pumpWidget(
        pageHost(
          ZhixinSearchField(
            controller: controller,
            hint: '搜索记录',
            onCleared: () => cleared.add(null),
          ),
          scaffold: true,
        ),
      );
      await tester.enterText(find.byType(EditableText), '泰勒');
      await tester.pump();
      await tester.tap(find.byIcon(FLucideIcons.x));
      await tester.pumpAndSettle();
      expect(cleared, hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('只读入口不显示清除按钮，也不接提交', (tester) async {
      final controller = TextEditingController(text: '泰勒');
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        pageHost(
          ZhixinSearchField(
            controller: controller,
            hint: '输入要查找的文字',
            readOnly: true,
            onTap: () {},
          ),
          scaffold: true,
        ),
      );
      expect(find.byIcon(FLucideIcons.x), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('过渡结束后才请求焦点，已有浮层要等时由调用方拦下', (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      var skip = false;
      await tester.pumpWidget(
        pageHost(
          Scaffold(
            body: Column(
              children: [
                TextField(focusNode: node),
                forui.FButton(
                  onPress: () => focusSearchAfterTransition(
                    tester.element(find.byType(TextField)),
                    node,
                    skip: () => skip,
                  ),
                  child: const Text('聚焦搜索框'),
                ),
              ],
            ),
          ),
        ),
      );
      expect(node.hasFocus, isFalse);
      await tester.tap(find.text('聚焦搜索框'));
      await tester.pumpAndSettle();
      expect(node.hasFocus, isTrue);

      // 过渡期间已经有浮层打开或框体已聚焦时不再抢焦点。
      node.unfocus();
      await tester.pumpAndSettle();
      skip = true;
      await tester.tap(find.text('聚焦搜索框'));
      await tester.pumpAndSettle();
      expect(node.hasFocus, isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
