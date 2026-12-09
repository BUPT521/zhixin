/// 安排查找与安排页筛选的条件、命中与分页规则（docs/02 第 3.14 节、V10）。
///
/// 查找覆盖学习事项（含系统学习步骤），在同一次查找的条件之上按标题与说明匹配
/// 关键词；目标归属、状态与截止日期收在 [PlanFilter] 里，由安排页与查找页共用，
/// 两页打开的是同一张筛选面板、改的是同一份条件。
library;

import '../domain/models/study.dart';
import '../domain/rules/search_terms.dart';
import 'paged_result.dart';
import 'user_failure.dart';

/// 一次安排查找的条件；全部为空时页面只显示入口提示，不发起查询。
class PlanSearchQuery {
  const PlanSearchQuery({
    this.keyword = '',
    this.goalId,
    this.unassignedOnly = false,
    this.status,
    this.day,
  });

  /// 关键词；按 [planSearchMatches] 的规则匹配事项标题与说明。
  final String keyword;

  /// 目标筛选；为空表示全部目标。
  final String? goalId;

  /// 只查没有归属的事项；与 [goalId] 互斥，为真时 [goalId] 一律按空处理。
  final bool unassignedOnly;

  /// 状态筛选；为空表示全部状态。
  final PlanItemStatus? status;

  /// 日期筛选的自然日；为空表示全部日期。
  final DateTime? day;

  bool get isEmpty =>
      keyword.trim().isEmpty &&
      goalId == null &&
      !unassignedOnly &&
      status == null &&
      day == null;

  @override
  bool operator ==(Object other) =>
      other is PlanSearchQuery &&
      other.keyword == keyword &&
      other.goalId == goalId &&
      other.unassignedOnly == unassignedOnly &&
      other.status == status &&
      other.day == day;

  @override
  int get hashCode => Object.hash(keyword, goalId, unassignedOnly, status, day);
}

/// 安排页与查找页共用的一份筛选：目标归属、状态与截止日期。
///
/// 安排页用它筛事项列表，查找页在它之内按关键词查，两个页面打开的是同一张面板、
/// 改的是同一份条件。目标归属分全部、无归属与某个目标三种，用 [unassignedOnly]
/// 把“无归属”与“全部”分开，不使用空串之类的哨兵。
class PlanFilter {
  const PlanFilter({
    this.goalId,
    this.unassignedOnly = false,
    this.status,
    this.day,
  });

  /// 没有筛选。
  static const none = PlanFilter();

  /// 目标筛选；为空表示全部目标，[unassignedOnly] 为真时表示无归属。
  final String? goalId;
  final bool unassignedOnly;

  /// 状态筛选；为空表示全部状态。
  final PlanItemStatus? status;

  /// 截止日期的自然日；为空表示全部日期。
  final DateTime? day;

  bool get isActive =>
      goalId != null || unassignedOnly || status != null || day != null;

  /// 换目标归属，其余条件不变。
  PlanFilter withGoal({String? goalId, bool unassigned = false}) => PlanFilter(
    goalId: unassigned ? null : goalId,
    unassignedOnly: unassigned,
    status: status,
    day: day,
  );

  /// 换状态，其余条件不变。
  PlanFilter withStatus(PlanItemStatus? status) => PlanFilter(
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    status: status,
    day: day,
  );

  /// 换截止日期，其余条件不变。
  PlanFilter withDay(DateTime? day) => PlanFilter(
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    status: status,
    day: day,
  );

  /// 带上关键词的一次查找条件。
  PlanSearchQuery withKeyword(String keyword) => PlanSearchQuery(
    keyword: keyword,
    goalId: goalId,
    unassignedOnly: unassignedOnly,
    status: status,
    day: day,
  );

  @override
  bool operator ==(Object other) =>
      other is PlanFilter &&
      other.goalId == goalId &&
      other.unassignedOnly == unassignedOnly &&
      other.status == status &&
      other.day == day;

  @override
  int get hashCode => Object.hash(goalId, unassignedOnly, status, day);
}

/// 关键词是否命中一份事项：按空白与标点切词，每一段都出现在标题或说明里。
///
/// 切词沿用本地检索的 [searchTerms]，与记录页的关键词规则是同一份；拉丁字母
/// 不区分大小写，中文按原样比对。关键词为空时视为命中，由调用方决定是否按
/// 其他筛选条件查询。
bool planSearchMatches(String keyword, {required String title, String? note}) {
  final terms = searchTerms(keyword.trim());
  if (terms.isEmpty) return true;
  final haystack = (note == null ? title : '$title\n$note').toLowerCase();
  return terms.every((term) => haystack.contains(term.toLowerCase()));
}

/// 一条事项查找结果。
class PlanSearchHit {
  const PlanSearchHit.item(this.item);

  final PlanItem item;

  String get id => item.id;
  String get title => item.title;
  String? get note => item.note;
  PlanItemStatus get status => item.status;
  DateTime? get at => item.dueAt;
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
