import 'package:flutter/foundation.dart';

import '../../domain/models/material.dart';
import '../../domain/rules/search_terms.dart';
import '../shared/format.dart';

/// 材料正文里的一处命中：第几页、从第几个字符开始、有多长。
class MaterialPageMatch {
  const MaterialPageMatch({
    required this.pageNo,
    required this.start,
    required this.length,
  });

  final int pageNo;
  final int start;
  final int length;
}

/// 材料详情内的正文查找：输入防抖、逐页命中与当前一处。
///
/// 页面只把输入、订阅读到的页面与上一处、下一处交给它；命中位置、当前序号与
/// 命中计数由这里算，`build` 里只读这些字段，不在排版时改状态。页面提供
/// [onJumpRequested]，在查询生效与切换当前一处之后滚到对应页。
class MaterialFindController extends ChangeNotifier {
  MaterialFindController({this.debounceDuration = kDebounceDelay});

  /// 输入停下之后等待的时长。
  final Duration debounceDuration;

  late final Debouncer _debounce = Debouncer(duration: debounceDuration);

  /// 查询生效或当前一处变化之后调用；页面据此滚到当前这一处。
  VoidCallback? onJumpRequested;

  List<MaterialPage> _pages = const [];
  List<MaterialPageMatch> _matches = const [];
  String _query = '';
  int _index = 0;

  /// 已经生效的查询词。
  String get query => _query;

  bool get hasQuery => _query.isNotEmpty;

  /// 这一份材料里逐页的全部命中，按页码与位置先后排列。
  List<MaterialPageMatch> get matches => _matches;

  /// 当前这一处在 [matches] 里的位置；没有命中时为 0。
  int get index => _index;

  /// 当前这一处；没有命中时为空。
  MaterialPageMatch? get current => _matches.isEmpty ? null : _matches[_index];

  /// 这一份材料已读到的全部页面；材料内查找与滚动定位共用。
  List<MaterialPage> get pages => _pages;

  /// 光标和选区变化不会重查。输入过新词又撤回时也取消在途的防抖。
  void onInputChanged(String text) {
    final query = text.trim();
    if (query == _query) {
      _debounce.cancel();
    } else if (query.isEmpty) {
      clear();
    } else {
      _debounce(() => apply(query));
    }
  }

  /// 继续补全时只重读上一次命中的页，但仍在页内重新找全词，
  /// 避免重复字造成的重叠位置丢失。
  void apply(String text) {
    _debounce.cancel();
    final query = text.trim();
    if (_query != query) {
      final narrow =
          _query.isNotEmpty &&
          query.toLowerCase().contains(_query.toLowerCase());
      final matchedPages = narrow
          ? _matches.map((match) => match.pageNo).toSet()
          : null;
      _query = query;
      _recompute(pages: matchedPages);
      notifyListeners();
    }
    if (current != null) onJumpRequested?.call();
  }

  /// 订阅更新其他页时保留正在看的那一处。
  void updatePages(List<MaterialPage> pages) {
    _pages = List<MaterialPage>.unmodifiable(pages);
    if (_query.isEmpty) return;
    _recompute(keepCurrent: true);
    notifyListeners();
  }

  /// 上一处、下一处；到头之后从另一头继续，按键始终可用。
  void step(int delta) {
    if (_matches.isEmpty) return;
    _index = (_index + delta + _matches.length) % _matches.length;
    notifyListeners();
    onJumpRequested?.call();
  }

  /// 清空查询与命中，页面回到不带高亮的原样。
  void clear() {
    _query = '';
    _debounce.cancel();
    _index = 0;
    _matches = const [];
    notifyListeners();
  }

  void _recompute({Set<int>? pages, bool keepCurrent = false}) {
    final previous = keepCurrent || pages != null ? current : null;
    final matches = <MaterialPageMatch>[];
    var index = 0;
    if (_query.isNotEmpty) {
      for (final page in _pages) {
        if (pages != null && !pages.contains(page.pageNo)) continue;
        for (final start in literalOccurrences(page.content, _query)) {
          if (previous != null &&
              page.pageNo == previous.pageNo &&
              start <= previous.start &&
              start + _query.length >= previous.start + previous.length) {
            index = matches.length;
          }
          matches.add(
            MaterialPageMatch(
              pageNo: page.pageNo,
              start: start,
              length: _query.length,
            ),
          );
        }
      }
    }
    _matches = matches;
    _index = index;
  }

  @override
  void dispose() {
    _debounce.cancel();
    super.dispose();
  }
}
