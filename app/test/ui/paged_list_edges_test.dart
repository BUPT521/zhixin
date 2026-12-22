import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/paged_list.dart';

class _Row {
  const _Row(this.id);

  final String id;
}

/// 分页列表的边角：第一页失败的标记、清与重置默认通知、晚到的续读失败与
/// 重读续读页失败。主路径在 `paged_list_test.dart`，这里只补没有走到的分支。
void main() {
  test('第一页失败记一笔，补读成功之后两处失败标记都清掉', () {
    var changes = 0;
    final list = PagedList<_Row>(pageSize: 2, onChanged: () => changes++);
    expect(list.first, isEmpty);

    list.setFirst(const [_Row('a')]);
    expect(list.first.map((row) => row.id), ['a']);
    expect(changes, 1);

    // 第一页读不到：已经显示的内容由页面保持，列表底部据此给重试入口。
    list.markFirstFailed();
    expect(list.firstFailed, isTrue);
    expect(list.loadMoreFailed, isTrue);
    expect(changes, 2);
    expect(list.items.map((row) => row.id), ['a']);

    list.setFirst(const [_Row('a'), _Row('b')]);
    expect(list.firstFailed, isFalse);
    expect(list.loadMoreFailed, isFalse);
  });

  test('清掉续读页与重置默认都通知页面重画', () async {
    var changes = 0;
    final list = PagedList<_Row>(pageSize: 1, onChanged: () => changes++);
    list.setFirst(const [_Row('a')]);
    await list.loadMore((limit, anchor) async => const [_Row('b')]);
    expect(list.items.length, 2);
    // setFirst 一次，loadMore 开始时与读完之后各一次。
    expect(changes, 3);

    // 收起已完成列表这类批量改动仍要重画：默认不带参数的调用就通知一次。
    list.clearOlder();
    expect(changes, 4);
    expect(list.items.map((row) => row.id), ['a']);

    list.reset();
    expect(changes, 5);
    expect(list.first, isEmpty);
    expect(list.loadedCount, 0);
  });

  test('续读还挂在旧请求上时，晚到的失败不再标记到界面上', () async {
    final list = PagedList<_Row>(pageSize: 1);
    // 第一页只有一条且读满一页，后面当还有。
    list.setFirst(const [_Row('a')]);
    expect(list.hasMore, isTrue);
    final gate = Completer<List<_Row>>();
    final pending = list.loadMore((limit, anchor) => gate.future);
    expect(list.loadingMore, isTrue);

    // 第一页被写入触发的重读换掉：在途续读按旧边界算，失败也不再惊动界面。
    list.setFirst(const [_Row('b')]);
    gate.completeError(StateError('读取失败'));
    await pending;
    expect(list.loadingMore, isFalse);
    expect(list.loadMoreFailed, isFalse);
    expect(list.loadError, isNull);
    expect(list.loadErrorStack, isNull);
    expect(list.items.map((row) => row.id), ['b']);
  });

  test('正在读时不重复发请求，重读续读页失败不换掉第一页', () async {
    var calls = 0;
    final list = PagedList<_Row>(pageSize: 2);
    // 第一页只有一条、不满一页：按默认口径后面没有了，不再发请求。
    list.setFirst(const [_Row('a')]);
    await list.loadMore((limit, anchor) async {
      calls++;
      return const [_Row('b')];
    });
    expect(calls, 0);
    expect(list.items.map((row) => row.id), ['a']);

    // 还有下一页时，第一次读取没回来之前第二次调用直接返回。
    final paged = PagedList<_Row>(pageSize: 2, more: (loaded, last) => true);
    paged.setFirst(const [_Row('a'), _Row('b')]);
    final gate = Completer<List<_Row>>();
    final first = paged.loadMore((limit, anchor) => gate.future);
    await paged.loadMore((limit, anchor) async => const [_Row('c')]);
    expect(paged.loadingMore, isTrue);
    gate.complete(const [_Row('c'), _Row('d')]);
    await first;
    expect(paged.items.map((row) => row.id), ['a', 'b', 'c', 'd']);

    // 重读已经翻过的那几页失败时，第一页与上次读到的续读页都留着，等下一次
    // 写入或用户点重试再试。
    paged.setFirst(const [_Row('a2')]);
    await paged.reloadOlder((limit, anchor) async => throw StateError('重读失败'));
    expect(paged.items.map((row) => row.id), ['a2', 'c', 'd']);
    expect(paged.loadingMore, isFalse);
  });

  test('没有翻过页时重读续读页不发请求', () async {
    var reads = 0;
    final list = PagedList<_Row>(pageSize: 2);
    list.setFirst(const [_Row('a')]);
    await list.reloadOlder((limit, anchor) async {
      reads++;
      return const [_Row('b')];
    });
    expect(reads, 0);
    expect(list.items.map((row) => row.id), ['a']);
  });
}
