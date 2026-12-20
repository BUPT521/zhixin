/// 待办查找与待办页筛选的条件、命中与分页规则（docs/02、V10）。
///
/// schema 42 起待办只保留题目关联、标题、两态状态与可选开始日期，因此查找与
/// 筛选只按状态和标题关键词进行。
library;

import '../domain/models/study.dart';
import '../domain/rules/search_terms.dart';
import 'paged_result.dart';
import 'user_failure.dart';

/// 一次待办查找的条件；全部为空时页面只显示入口提示，不发起查询。
class PlanSearchQuery {
  const PlanSearchQuery({this.keyword = '', this.status});

  /// 关键词；按 [planSearchMatches] 的规则匹配事项标题。
  final String keyword;

  /// 状态筛选；为空表示全部状态。
  final PlanItemStatus? status;

  bool get isEmpty => keyword.trim().isEmpty && status == null;

  @override
  bool operator ==(Object other) =>
      other is PlanSearchQuery &&
      other.keyword == keyword &&
      other.status == status;

  @override
  int get hashCode => Object.hash(keyword, status);
}

/// 待办页与查找页共用的一份筛选：只看状态。
class PlanFilter {
  const PlanFilter({this.status});

  /// 没有筛选。
  static const none = PlanFilter();

  /// 状态筛选；为空表示全部状态。
  final PlanItemStatus? status;

  bool get isActive => status != null;

  /// 换状态，其余条件不变。
  PlanFilter withStatus(PlanItemStatus? status) => PlanFilter(status: status);

  /// 带上关键词的一次查找条件。
  PlanSearchQuery withKeyword(String keyword) =>
      PlanSearchQuery(keyword: keyword, status: status);

  @override
  bool operator ==(Object other) =>
      other is PlanFilter && other.status == status;

  @override
  int get hashCode => Object.hash(status);
}

/// 关键词是否命中一份事项：按空白与标点切词，每一段都出现在标题里。
///
/// 切词沿用本地检索的 [searchTerms]，与记录页的关键词规则是同一份；拉丁字母
/// 不区分大小写，中文按原样比对。关键词为空时视为命中。
bool planSearchMatches(String keyword, {required String title}) {
  final terms = searchTerms(keyword.trim());
  if (terms.isEmpty) return true;
  final haystack = title.toLowerCase();
  return terms.every((term) => haystack.contains(term.toLowerCase()));
}

/// 一条事项查找结果。
class PlanSearchHit {
  const PlanSearchHit.item(this.item);

  final PlanItem item;

  String get id => item.id;
  String get title => item.title;
  PlanItemStatus get status => item.status;
  DateTime? get at => item.startAt;
}

/// 最终顺序：有时间的结果按时间从晚到早，没有时间的排在最后，同一时刻按
/// 标题与编号定序。分页在这个总顺序上切片，翻页因此不会重复或漏掉最早的
/// 一条（V10）。
int comparePlanSearchHits(PlanSearchHit a, PlanSearchHit b) {
  final left = a.at;
  final right = b.at;
  if (left != null && right != null) {
    final byTime = right.compareTo(left);
    if (byTime != 0) return byTime;
  } else if (left != null) {
    return -1;
  } else if (right != null) {
    return 1;
  }
  final byTitle = a.title.compareTo(b.title);
  if (byTitle != 0) return byTitle;
  return a.id.compareTo(b.id);
}

/// 把候选排成最终顺序，切出第 [offset] 条起的一页。
PagedResult<PlanSearchHit> pagePlanSearchHits(
  List<PlanSearchHit> hits, {
  required int offset,
  required int pageSize,
}) {
  if (offset < 0) throw const UserFailure('查找位置不能为负数');
  if (pageSize <= 0) throw const UserFailure('每页条数要大于零');
  final sorted = [...hits]..sort(comparePlanSearchHits);
  final page = sorted.skip(offset).take(pageSize).toList(growable: false);
  return PagedResult(
    items: page,
    hasMore: offset + page.length < sorted.length,
    nextOffset: offset + page.length,
  );
}

/// 查找入口的读法：页面默认走安排服务的 `searchPage`，测试可以换一份。
typedef PlanSearchRunner = Future<PagedResult<PlanSearchHit>> Function(
  PlanSearchQuery query, {
  int offset,
});
