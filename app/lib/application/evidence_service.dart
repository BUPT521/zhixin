import '../data/repository/evidence_repository.dart';
import '../domain/models/evidence.dart';
import '../domain/models/source_excerpt.dart';
import '../domain/rules/query_shape.dart';
import '../domain/rules/search_terms.dart';
import 'cross_session_service.dart';
import 'search_index_service.dart';
import 'user_failure.dart';

/// 用户查找读到的一段候选；[more] 为真表示还有更早的命中没有读进来。
class SearchWindow {
  const SearchWindow({
    required this.query,
    required this.scope,
    this.hits = const [],
    this.more = false,
  });

  final String query;
  final EvidenceScope scope;
  final List<EvidenceHit> hits;
  final bool more;
}

/// 检索入口：字面命中、关键词与语义候选在这里合并，交给上层按来源标识去重。
///
/// 两条路径的服务范围不同。用户查找默认覆盖本机全部记录，也可以只在选定的
/// 标签或材料里找；回答前检索由调用方传入当前标签、材料与讨论，不会读到范围
/// 之外的记录。字面命中来自当前业务库，SQL 已按范围过滤；关键词与语义候选
/// 都由索引一次给出，读取时另行核对版本与范围。字面命中固定在前面，题号、
/// 页码与原句不会因为排序被挤掉。
class EvidenceService {
  EvidenceService({required this.repository, this.index, this.crossSession});

  final EvidenceRepository repository;

  /// 检索索引；索引不可用时只使用字面命中。
  final SearchIndexService? index;

  /// 跨次综合；查询带有显式时间或回看意图时补齐同题的各次作答。
  final CrossSessionService? crossSession;

  /// 分批读取的候选窗口：最多读到 [maxHits] 条，超出时 [SearchWindow.more]
  /// 为真，调用方据此扩大窗口或停止翻页。
  ///
  /// [includeIndex] 为假时只取字面命中，供调用方已经在同一批索引结果上融合时
  /// 使用，避免同一批候选被计入两次。
  Future<SearchWindow> userSearchWindow(
    String query, {
    EvidenceScope scope = const EvidenceScope.userAll(),
    int maxHits = 800,
    int batchSize = 100,
    bool includeIndex = true,
  }) async {
    final shape = shapeQuery(query);
    if (shape.isEmpty) {
      return SearchWindow(query: shape.text, scope: scope);
    }
    final loaded = await _loadWindow(
      shape,
      scope: scope,
      maxHits: maxHits,
      batchSize: batchSize,
      includeIndex: includeIndex,
    );
    final merged = EvidenceBundle.merge(shape.text, scope, loaded.hits).hits;
    final keywords = shape.libraryKeywords;
    final terms = shape.literal
        ? const <String>[]
        : searchTerms(keywords, maxTerms: 16);
    return SearchWindow(
      query: shape.text,
      scope: scope,
      hits: prioritizeSharedTerms(merged, terms),
      more: loaded.more,
    );
  }

  /// 保留逐字命中和各组内部原有的排序。多词查找优先列出能在一段摘录里
  /// 核对全部词的结果，不改变模型检索的打分或读取范围。
  static List<EvidenceHit> prioritizeSharedTerms(
    List<EvidenceHit> hits,
    List<String> terms,
  ) {
    if (terms.length < 2) return hits;
    final exact = <EvidenceHit>[];
    final shared = <EvidenceHit>[];
    final others = <EvidenceHit>[];
    for (final hit in hits) {
      if (hit.literal) {
        exact.add(hit);
      } else if (!hit.semantic && containsSearchTerms(hit.snippet, terms)) {
        shared.add(hit);
      } else {
        others.add(hit);
      }
    }
    return [...exact, ...shared, ...others];
  }

  /// 回答前检索：候选限制在本次范围里，并排除当前材料页。
  ///
  /// 用户从查找结果“加入本次回答”的来源按标识直接读取，不要求命中本次查询，
  /// 并且排在检索结果之前：这些来源是用户明确指定的，条数很少，不能让关键词
  /// 排序把它们挤掉（Issue #22）。同一来源同时被检索命中时只保留一份。
  Future<EvidenceBundle> forAnswer({
    required String query,
    required EvidenceScope scope,
    SelectedSources selectedSources = const {},
    int perKindLimit = 6,
    int? limit,
    (String, int)? excludePage,
    required DateTime now,
    String? stem,
    String? excludeAttemptId,
  }) async {
    final brought = await _broughtHits(scope, selectedSources);
    final bundle = await _lookup(
      query,
      scope: scope,
      perKindLimit: perKindLimit,
      limit: limit,
      excludeConversationId: scope.conversationId,
      excludePage: excludePage,
      now: now,
      stem: stem,
      excludeAttemptId: excludeAttemptId,
    );
    if (brought.isEmpty) return bundle;
    final hits = <EvidenceHit>[...brought];
    final seen = {for (final hit in brought) hit.identity};
    for (final hit in bundle.hits) {
      if (seen.add(hit.identity)) hits.add(hit);
    }
    final kept = limit == null || hits.length <= limit
        ? hits
        : hits.sublist(0, limit);
    return EvidenceBundle(
      query: bundle.query,
      scope: bundle.scope,
      hits: kept,
      dropped: bundle.dropped + (hits.length - kept.length),
      indexFailed: bundle.indexFailed,
      timings: bundle.timings,
    );
  }

  /// 先核对本轮明确选中的片段。原文有变时停止，避免相同编号的新内容
  /// 通过随后按范围进行的检索重新进入回答。
  Future<List<EvidenceHit>> _broughtHits(
    EvidenceScope scope,
    SelectedSources selectedSources,
  ) async {
    if (!scope.isAnswerContext) return const [];
    final hits = <EvidenceHit>[];
    for (final identity in {
      ...selectedSources.keys,
      ...scope.broughtIdentities,
    }) {
      final hit = await repository.currentByIdentity(identity);
      final anchor = selectedSources[identity];
      if (anchor == null) {
        if (hit != null) hits.add(hit);
        continue;
      }
      final excerpt = hit == null ? null : anchor.resolve(hit);
      if (excerpt == null) {
        throw const UserFailure('选中的原文已变更或无法查看，本次未发送。请重新选择来源。');
      }
      hits.add(excerpt);
    }
    return hits;
  }

  Future<EvidenceBundle> _lookup(
    String query, {
    required EvidenceScope scope,
    required int? perKindLimit,
    int? limit,
    String? excludeConversationId,
    (String, int)? excludePage,
    DateTime? now,
    String? stem,
    String? excludeAttemptId,
  }) async {
    final shape = shapeQuery(query);
    if (shape.isEmpty) {
      return EvidenceBundle(query: shape.text, scope: scope);
    }
    final literalHits = perKindLimit == null
        ? await repository.allLiteral(
            shape.text,
            scope: scope,
            excludeConversationId: excludeConversationId,
            excludePage: excludePage,
          )
        : await repository.literal(
            shape.text,
            scope: scope,
            limitPerKind: perKindLimit,
            excludeConversationId: excludeConversationId,
            excludePage: excludePage,
          );
    // 关键词与语义候选都由索引一次给出；索引不可用时只保留字面命中。
    var indexHits = const <EvidenceHit>[];
    var indexFailed = false;
    EvidenceTimings? timings;
    final indexService = index;
    if (indexService != null) {
      final result = await indexService.search(
        shape.text,
        scope: scope,
        limit: limit ?? perKindLimit ?? 40,
      );
      final indexTimings = result.timings;
      timings = EvidenceTimings(
        embedMs: indexTimings.embedMs,
        indexMs: indexTimings.indexMs,
        totalMs: indexTimings.totalMs,
        verifiedOut: indexTimings.verifiedOut,
        candidates: indexTimings.candidates,
      );
      if (result.usable) {
        indexHits = result.hits;
      } else {
        indexFailed = true;
      }
    }

    // 跨次综合：只在查询带有显式时间或回看意图时沿同题补齐各次作答，找到的
    // 作答作为证据候选参与合并。
    final crossService = crossSession;
    var crossHits = const <EvidenceHit>[];
    if (crossService != null && scope.isAnswerContext && now != null) {
      final summary = await crossService.resolve(
        query: shape.text,
        scope: scope,
        now: now,
        stem: stem,
        excludeAttemptId: excludeAttemptId,
      );
      crossHits = summary.evidence;
    }

    return EvidenceBundle.merge(
      shape.text,
      scope,
      [...literalHits, ...indexHits, ...crossHits],
      limit: limit,
      indexFailed: indexFailed,
      timings: timings,
    );
  }

  /// 按批读取候选：字面命中每批最多读 [maxHits] 条，[includeIndex] 为真时
  /// 再从索引一次取回关键词与语义候选。任一路径还有更早的命中时记为
  /// [SearchWindow.more]。
  Future<({List<EvidenceHit> hits, bool more})> _loadWindow(
    QueryShape shape, {
    required EvidenceScope scope,
    required int maxHits,
    required int batchSize,
    required bool includeIndex,
  }) async {
    final hits = <EvidenceHit>[];
    var more = false;
    Future<void> loadLiteral() async {
      SearchCursor? cursor;
      var loaded = 0;
      do {
        final page = await repository.searchBatch(
          shape.text,
          scope: scope,
          batchSize: batchSize,
          after: cursor,
        );
        hits.addAll(page.hits);
        loaded += page.hits.length;
        cursor = page.hasMore ? page.cursor : null;
        if (cursor != null && loaded >= maxHits) {
          more = true;
          break;
        }
      } while (cursor != null);
    }

    await loadLiteral();
    // 普通查找不发送搜索词。只有用户选择“按意思找”时才另行请求远程向量。
    // 本机候选受 maxHits 限制，不再分批翻页。
    // 带下划线或符号的未加引号查询仍优先按字面匹配（避免 `a_b` 混入 `a_bc`）；
    // 文件名独自命中时也允许回退到全文索引，避免漏掉 `Corrected_Marker` 这类
    // 被连写进更长标识符里的正文词项。
    final service = index;
    if (includeIndex &&
        service != null &&
        (!shape.literal ||
            (!shape.quoted && hits.every((hit) => hit.fileNameOnly)))) {
      final result = await service.search(
        shape.libraryKeywords,
        scope: scope,
        limit: maxHits,
        localOnly: true,
      );
      if (result.usable) hits.addAll(result.hits);
    }
    return (hits: hits, more: more);
  }
}
