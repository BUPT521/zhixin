import 'package:flutter/foundation.dart';

/// 第一页跟随写入更新、后面的页按页续读的列表状态。
///
/// 记录页的学习记录与安排页的已完成事项原先各写一份：第一页、已经读到的页、
/// 请求序号、续读失败与重读都在页面里。两处的规则相同：第一页被写入触发的重读
/// 换掉之后，已经翻过的页要按同一份条件重读，否则已经删除的行会留在屏幕上、
/// 续读的起点也会错开；翻页期间又来了第一页时，在途的续读结果作废；续读失败
/// 不打扰已经显示的内容，只在列表底部留一个重试入口。
///
/// 页面仍然决定第一页从哪来（[LiveView]）、每页读多少、按什么条件读，这里只
/// 保存第一页之外的状态与请求顺序。第一页的读取状态由 `LiveView` 给出，因此
/// 这里不保存它，只在失败时记一笔 [firstFailed] 供列表底部给重试入口。
class PagedList<T> {
  PagedList({this.key, this.pageSize = 30, this.more, this.onChanged});

  /// 已读条目的键；给出时按它去重，两页之间重复的行不会显示两次。
  final Object? Function(T item)? key;

  /// 一页的条数；续读时按它向后取。
  final int pageSize;

  /// 已经有 [loaded] 条、最后一页读到 [lastPageLength] 条时后面还有没有。
  ///
  /// 记录按“最后一页读满”判断，已完成事项按“已读条数小于总数”判断，两种口径
  /// 都由调用方给出；不给时按本次请求是否读满判断，重读时一次可能请求多页。
  final bool Function(int loaded, int lastPageLength)? more;

  /// 状态变化时通知页面重画；页面在这里做一次 `setState`。
  final VoidCallback? onChanged;

  List<T> _first = const [];
  List<T> _older = const [];
  bool _more = false;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  bool _firstFailed = false;

  /// 续读请求序号：重读与继续读取共用，晚到的结果按它丢弃。
  int _request = 0;

  /// 最近一次续读失败的原因；页面据此写本机诊断记录并给出说明。
  Object? _error;
  StackTrace? _errorStack;

  /// 第一页；没有被换掉时保留上一份，界面不会闪一下空白。
  List<T> get first => _first;

  /// 已经读到的全部条目：第一页在前，续读页去重之后接在后面。
  List<T> get items {
    if (_older.isEmpty) return _first;
    final keyOf = key;
    if (keyOf == null) return [..._first, ..._older];
    final seen = {for (final item in _first) keyOf(item)};
    return [
      ..._first,
      for (final item in _older)
        if (seen.add(keyOf(item))) item,
    ];
  }

  /// 已经读到的条数；按偏移续读的页面用它算起点。
  int get loadedCount => _first.length + _older.length;

  /// 后面还有没有；第一页与每页读完之后更新。
  bool get hasMore => _more;

  bool get loadingMore => _loadingMore;

  /// 续读下一页失败；已经显示的内容保持不变，列表底部留重试入口。
  bool get loadMoreFailed => _loadMoreFailed;

  /// 第一页读取失败；重试要换一条订阅重读，而不是接着往后翻。
  bool get firstFailed => _firstFailed;

  /// 最近一次续读失败的异常与调用栈；没有失败时为空。
  Object? get loadError => _error;
  StackTrace? get loadErrorStack => _errorStack;

  /// 第一页到达：换掉第一页并算出后面还有没有。
  ///
  /// 返回真表示已经翻过页，调用方要接着用 [reloadOlder] 按同样的页数重读；
  /// 在途的续读结果同时作废，它按旧的第一页算出的边界已经过时。
  bool setFirst(List<T> first, {bool notify = true}) {
    _request++;
    _first = first;
    _more = _moreAfter(first.length, first.length);
    _firstFailed = false;
    _loadMoreFailed = false;
    if (notify) _notify();
    return _older.isNotEmpty;
  }

  /// 第一页读取失败：只记下来，已经显示的内容由页面保持不动。
  void markFirstFailed({bool notify = true}) {
    _firstFailed = true;
    _loadMoreFailed = true;
    if (notify) _notify();
  }

  /// 清掉续读页，保留第一页；收起已完成列表与换筛选时用。
  void clearOlder({bool notify = true}) {
    _request++;
    _older = const [];
    _loadingMore = false;
    _loadMoreFailed = false;
    _firstFailed = false;
    if (notify) _notify();
  }

  /// 清掉第一页与续读页；换筛选、重试首读时用。
  void reset({bool notify = true}) {
    _request++;
    _first = const [];
    _older = const [];
    _more = false;
    _loadingMore = false;
    _loadMoreFailed = false;
    _firstFailed = false;
    if (notify) _notify();
  }

  /// 按当前第一页重读已经翻过的那几页，条数与之前读到的相同。
  ///
  /// [fetch] 收到这一页的条数与续读起点前一页的最后一条（按游标读的页面用它
  /// 定位，按偏移读的页面可以不用）。重读失败不打扰已经显示的第一页，下一次
  /// 写入或用户点重试时再试。
  Future<void> reloadOlder(
    Future<List<T>> Function(int limit, T? anchor) fetch,
  ) async {
    final count = _older.length;
    if (count == 0) return;
    final request = ++_request;
    try {
      final page = await fetch(count, _first.isEmpty ? null : _first.last);
      if (request != _request) return;
      _older = page;
      _loadingMore = false;
      _loadMoreFailed = false;
      _more = _moreAfter(loadedCount, page.length, limit: count);
      _notify();
    } catch (_) {
      // 保留已经显示的内容；下一次写入或用户点重试时再试。
    }
  }

  /// 继续向后读一页；正在读或后面没有时不发请求。
  ///
  /// [fetch] 收到这一页的条数与已经读到的最后一条，页面据此按游标或偏移接着读。
  Future<void> loadMore(
    Future<List<T>> Function(int limit, T? anchor) fetch,
  ) async {
    if (_loadingMore || !_more) return;
    final anchor = items.isEmpty ? null : items.last;
    final request = ++_request;
    _loadingMore = true;
    _loadMoreFailed = false;
    _error = null;
    _errorStack = null;
    _notify();
    try {
      final page = await fetch(pageSize, anchor);
      if (request != _request) {
        _loadingMore = false;
        _notify();
        return;
      }
      _older = _append(_older, page);
      _loadingMore = false;
      _more = _moreAfter(loadedCount, page.length);
      _notify();
    } catch (error, stack) {
      if (request != _request) {
        _loadingMore = false;
        _notify();
        return;
      }
      _loadingMore = false;
      _loadMoreFailed = true;
      _error = error;
      _errorStack = stack;
      _notify();
    }
  }

  bool _moreAfter(int loaded, int lastPageLength, {int? limit}) =>
      more?.call(loaded, lastPageLength) ??
      lastPageLength == (limit ?? pageSize);

  List<T> _append(List<T> older, List<T> page) {
    final keyOf = key;
    if (keyOf == null) return [...older, ...page];
    final seen = <Object?>{};
    return [
      for (final item in [...older, ...page])
        if (seen.add(keyOf(item))) item,
    ];
  }

  void _notify() => onChanged?.call();
}
