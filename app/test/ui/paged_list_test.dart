import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/paged_list.dart';

class _Row {
  const _Row(this.id);

  final String id;
}

void main() {
  test('第一页按页大小判断后面还有没有，续读页按键去重', () async {
    final list = PagedList<_Row>(key: (row) => row.id, pageSize: 2);
    expect(list.setFirst(const [_Row('a'), _Row('b')]), isFalse);
    expect(list.hasMore, isTrue);

    await list.loadMore((limit, anchor) async {
      expect(limit, 2);
      expect(anchor?.id, 'b');
      return const [_Row('b'), _Row('c')];
    });
    expect(list.items.map((row) => row.id), ['a', 'b', 'c']);
    // 去重只影响屏幕上的一列，读到的条数照算：下一层的起点要用它。
    expect(list.loadedCount, 4);
    // 这一页读满了，后面可能还有。
    expect(list.hasMore, isTrue);

    await list.loadMore((limit, anchor) async {
      expect(anchor?.id, 'c');
      return const [_Row('e')];
    });
    expect(list.items.map((row) => row.id), ['a', 'b', 'c', 'e']);
    // 最后一页只有一条，说明已经读到末尾。
    expect(list.hasMore, isFalse);
  });

  test('后面还有没有可以由调用方按总数判断', () async {
    final list = PagedList<_Row>(
      pageSize: 2,
      more: (loaded, lastPageLength) => loaded < 3,
    );
    list.setFirst(const [_Row('a'), _Row('b')]);
    expect(list.hasMore, isTrue);
    await list.loadMore((limit, anchor) async => const [_Row('c')]);
    expect(list.hasMore, isFalse);
  });

  test('第一页重读之后，在途的续读结果丢弃', () async {
    final list = PagedList<_Row>(key: (row) => row.id, pageSize: 1);
    list.setFirst(const [_Row('a')]);
    final gate = Completer<List<_Row>>();
    final pending = list.loadMore((limit, anchor) => gate.future);
    list.setFirst(const [_Row('b')]);
    gate.complete(const [_Row('a')]);
    await pending;
    expect(list.items.map((row) => row.id), ['b']);
    expect(list.loadingMore, isFalse);
  });

  test('第一页重读之后按同样的条数重读续读页', () async {
    final list = PagedList<_Row>(key: (row) => row.id, pageSize: 2);
    list.setFirst(const [_Row('a'), _Row('b')]);
    await list.loadMore((limit, anchor) async => const [_Row('c'), _Row('d')]);
    expect(list.setFirst(const [_Row('a2'), _Row('b2')]), isTrue);

    await list.reloadOlder((limit, anchor) async {
      expect(limit, 2);
      expect(anchor?.id, 'b2');
      return const [_Row('c2'), _Row('d2')];
    });
    expect(list.items.map((row) => row.id), ['a2', 'b2', 'c2', 'd2']);
  });

  test('120 条记录读到 90 条后刷新，重读两页仍能继续读完最后一页', () async {
    final rows = List<int>.generate(120, (i) => i);
    final list = PagedList<int>(key: (id) => id);
    Future<List<int>> fetch(int limit, int? anchor) async =>
        rows.skip((anchor ?? -1) + 1).take(limit).toList();

    list.setFirst(rows.take(30).toList());
    await list.loadMore(fetch);
    await list.loadMore(fetch);
    expect(list.loadedCount, 90);

    expect(list.setFirst(rows.take(30).toList()), isTrue);
    await list.reloadOlder(fetch);
    expect(list.items, rows.take(90));
    expect(list.hasMore, isTrue);
    await list.loadMore(fetch);
    expect(list.items, rows);
    await list.loadMore(fetch);
    expect(list.hasMore, isFalse);
  });

  test('重读两页只剩一整页时不再续读', () async {
    final list = PagedList<int>(pageSize: 2);
    list.setFirst([0, 1]);
    await list.loadMore((_, _) async => [2, 3]);
    await list.loadMore((_, _) async => [4, 5]);

    list.setFirst([0, 1]);
    await list.reloadOlder((_, _) async => [2, 3]);
    expect(list.items, [0, 1, 2, 3]);
    expect(list.hasMore, isFalse);
  });

  test('续读失败保留已经显示的内容并记下原因', () async {
    final list = PagedList<_Row>(pageSize: 1);
    list.setFirst(const [_Row('a')]);
    await list.loadMore((limit, anchor) async => throw StateError('读取失败'));
    expect(list.items.map((row) => row.id), ['a']);
    expect(list.loadMoreFailed, isTrue);
    expect(list.loadError, isA<StateError>());
    expect(list.loadErrorStack, isNotNull);
  });

  test('清掉续读页保留第一页，重置清掉全部；批量改动可以不带通知', () async {
    var notified = 0;
    final list = PagedList<_Row>(pageSize: 1, onChanged: () => notified++);
    list.setFirst(const [_Row('a')]);
    await list.loadMore((limit, anchor) async => const [_Row('b')]);
    expect(list.items.length, 2);

    list.clearOlder(notify: false);
    expect(list.items.map((row) => row.id), ['a']);
    expect(notified, 3);

    list.reset(notify: false);
    expect(list.items, isEmpty);
    expect(list.hasMore, isFalse);
    expect(notified, 3);
  });
}
