import '../application/evidence_service.dart';
import '../data/repository/material_repository.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/models/search.dart';
import '../domain/rules/search_fusion.dart';
import '../domain/rules/search_terms.dart';
import 'paged_result.dart';

/// 材料查找命中的原因；同一份材料同时命中时按这个次序取。
enum MaterialMatchKind { title, source, pageLabel, pageContent }

/// 记录类查找（题目、材料、讨论）从混合结果里拆出来的方式。
///
/// 检索仍走原来的 [SearchService] 口径：原样、关键词与语义三路融合后，再按来源
/// 拆开。题目把同一道题的题目与作答命中并到一行；材料按材料页各占一行；讨论按
/// 会话各占一行，只有消息命中才算讨论结果。
enum RecordSearchKind { question, material, discussion }

/// 一条材料命中：哪一份材料、因为什么命中，页码与摘要只在页内命中时有值。
class MaterialMatch {
  const MaterialMatch({
    required this.material,
    required this.kind,
    this.pageNo,
    this.pageLabel,
    this.snippet,
  });

  final Material material;
  final MaterialMatchKind kind;
  final int? pageNo;
  final String? pageLabel;
  final String? snippet;

  /// 列表里写出的命中原因；页内命中统一按页码定位。
  String get reason => switch (kind) {
    MaterialMatchKind.title => '标题命中',
    MaterialMatchKind.source => '来源命中',
    MaterialMatchKind.pageLabel => '${material.position(pageNo)}的标签命中',
    MaterialMatchKind.pageContent => '${material.position(pageNo)}的正文命中',
  };
}

/// 统一检索服务（ADR-0124）：同时承接全库混合检索与材料本地查找，不调用模型。
class SearchService {
  SearchService({required this.evidence, this.materials});

  final EvidenceService evidence;
  final MaterialRepository? materials;

  /// 带索引命中时字面候选的固定窗口；超过这个条数的更早记录不进入本次融合。
  static const int fusionWindow = 2000;

  /// 记录页与全库检索：取去重后的第 [offset] 条学习记录起的一页。
  Future<PagedResult<SearchEntry>> searchPage(
    String query, {
    EvidenceScope scope = const EvidenceScope.userAll(),
    int offset = 0,
    int pageSize = kSearchPageSize,
    List<EvidenceHit> semanticHits = const [],
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const PagedResult<SearchEntry>();
    if (semanticHits.isNotEmpty) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: fusionWindow,
        includeIndex: false,
      );
      final fused = fuseSearch(_entries(window.hits), semanticHits);
      final page = fused.skip(offset).take(pageSize).toList(growable: false);
      return PagedResult(
        items: page,
        hasMore: offset + page.length < fused.length,
        nextOffset: offset + page.length,
      );
    }
    var maxHits = 800;
    while (true) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: maxHits,
      );
      final entries = _entries(window.hits);
      final filled = entries.length > offset + pageSize;
      if (filled || !window.more || maxHits >= 6400) {
        final page = entries.skip(offset).take(pageSize).toList();
        return PagedResult(
          items: page,
          hasMore: filled || window.more,
          nextOffset: offset + page.length,
        );
      }
      maxHits *= 4;
    }
  }

  /// 按来源拆开的记录类查找：题目、材料与讨论各自一页，条数与翻页只算这一组。
  ///
  /// 字面、关键词与语义三路仍走 [searchPage] 使用的同一批候选与 [fuseSearch]
  /// 排序，只在融合之后按 [kind] 过滤与合并：题目把同一道题的题目、作答命中
  /// 合成一条，材料按材料页，讨论只取有消息命中的会话。因此切换范围不会换一套
  /// 检索口径，只是把同一份命中拆到对应的范围里。
  ///
  /// [countAll] 为真时一直读到候选穷尽再给总数，供“全部”里的组名写条数；单范围
  /// 翻页只在凑够这一页或候选到头时返回，命中很多时不提前读完整个窗口。
  Future<PagedResult<SearchEntry>> searchGroupPage(
    String query, {
    required RecordSearchKind kind,
    EvidenceScope scope = const EvidenceScope.userAll(),
    int offset = 0,
    int pageSize = kSearchPageSize,
    List<EvidenceHit> semanticHits = const [],
    bool countAll = false,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty || pageSize <= 0) {
      return const PagedResult<SearchEntry>();
    }
    if (semanticHits.isNotEmpty) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: fusionWindow,
        includeIndex: false,
      );
      final all = _groupEntries(
        fuseSearch(_entries(window.hits), semanticHits),
        kind,
      );
      final page = all.skip(offset).take(pageSize).toList(growable: false);
      return PagedResult(
        items: page,
        hasMore: offset + page.length < all.length,
        nextOffset: offset + page.length,
        total: all.length,
      );
    }
    var maxHits = 800;
    while (true) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: maxHits,
      );
      final all = _groupEntries(_entries(window.hits), kind);
      final enough = all.length > offset + pageSize;
      final exhausted = !window.more || maxHits >= 6400;
      if (exhausted || (enough && !countAll)) {
        final page = all.skip(offset).take(pageSize).toList(growable: false);
        return PagedResult(
          items: page,
          hasMore: enough || window.more,
          nextOffset: offset + page.length,
          total: exhausted ? all.length : null,
        );
      }
      maxHits *= 4;
    }
  }

  /// 材料列表与材料选择器共用的本机查找，按材料更新时间倒序分页。
  Future<PagedResult<MaterialMatch>> searchMaterialsPage(
    String query, {
    int offset = 0,
    int pageSize = kSearchPageSize,
  }) async {
    final repo = materials;
    if (repo == null) return const PagedResult<MaterialMatch>();
    final text = query.trim();
    if (text.isEmpty || pageSize <= 0) {
      return const PagedResult<MaterialMatch>();
    }
    final rows = await repo.search(text, limit: pageSize + 1, offset: offset);
    final hasMore = rows.length > pageSize;
    final page = hasMore ? rows.sublist(0, pageSize) : rows;
    return PagedResult(
      items: [for (final row in page) _matchMaterial(text, row)],
      hasMore: hasMore,
      nextOffset: offset + page.length,
    );
  }

  MaterialMatch _matchMaterial(String query, MaterialSearchRow row) {
    final material = row.material;
    if (literalMatchIndex(material.title, query) >= 0) {
      return MaterialMatch(material: material, kind: MaterialMatchKind.title);
    }
    final sourceFileName = material.sourceFileName;
    if (sourceFileName != null &&
        literalMatchIndex(sourceFileName, query) >= 0) {
      return MaterialMatch(material: material, kind: MaterialMatchKind.source);
    }
    final pageNo = row.pageNo;
    if (pageNo != null) {
      final label = row.pageLabel;
      if (label != null && literalMatchIndex(label, query) >= 0) {
        return MaterialMatch(
          material: material,
          kind: MaterialMatchKind.pageLabel,
          pageNo: pageNo,
          pageLabel: label,
        );
      }
      final content = row.pageContent ?? '';
      return MaterialMatch(
        material: material,
        kind: MaterialMatchKind.pageContent,
        pageNo: pageNo,
        pageLabel: label,
        snippet: searchSnippet(content, [query], literal: true),
      );
    }
    return MaterialMatch(material: material, kind: MaterialMatchKind.title);
  }

  /// 按学习记录去重：同一条记录的题目、消息与作答只占一个位置。
  static List<SearchEntry> _entries(List<EvidenceHit> hits) {
    final index = <String, SearchEntry>{};
    final order = <String>[];
    for (final hit in hits) {
      final key = searchEntryKey(hit);
      final entry = index[key];
      if (entry == null) {
        index[key] = SearchEntry(
          key: key,
          hits: [hit],
          localRank: order.length + 1,
        );
        order.add(key);
        continue;
      }
      if (hit.kind == EvidenceKind.message &&
          entry.hits.any((item) => item.kind == EvidenceKind.message)) {
        continue;
      }
      entry.hits.add(hit);
    }
    return [for (final key in order) index[key]!];
  }

  /// 把融合后的记录列表按来源拆开；一组里各条仍保持融合后的先后。
  static List<SearchEntry> _groupEntries(
    List<SearchEntry> entries,
    RecordSearchKind kind,
  ) {
    switch (kind) {
      case RecordSearchKind.material:
        return [
          for (final entry in entries)
            if (entry.hits.any((hit) => hit.kind == EvidenceKind.materialPage))
              entry,
        ];
      case RecordSearchKind.discussion:
        return [
          for (final entry in entries)
            if (entry.hits.any((hit) => hit.kind == EvidenceKind.message))
              entry,
        ];
      case RecordSearchKind.question:
        // 一条会话命中可能同时带题目、作答与消息；题目范围里每道题只占一行，
        // 同一道题的作答并到那一行里，题目的题干命中排在作答前面。
        final byQuestion = <String, List<EvidenceHit>>{};
        for (final entry in entries) {
          for (final hit in entry.hits) {
            if (hit.kind != EvidenceKind.question &&
                hit.kind != EvidenceKind.answer) {
              continue;
            }
            final questionId = hit.location.questionId;
            if (questionId == null) continue;
            final hits = byQuestion.putIfAbsent(questionId, () => []);
            if (hit.kind == EvidenceKind.question) {
              if (!hits.any((item) => item.kind == EvidenceKind.question)) {
                hits.insert(0, hit);
              }
            } else if (!hits.any((item) => item.identity == hit.identity)) {
              hits.add(hit);
            }
          }
        }
        return [
          for (final (index, item) in byQuestion.entries.indexed)
            SearchEntry(
              key: 'question:${item.key}',
              hits: item.value,
              localRank: index + 1,
            ),
        ];
    }
  }
}
