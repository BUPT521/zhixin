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

  /// 测试入口注入的一次性材料查找失败：下一次 [searchMaterialsPage] 抛出后复位。
  Object? nextMaterialSearchFailure;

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
    final failure = nextMaterialSearchFailure;
    if (failure != null) {
      nextMaterialSearchFailure = null;
      throw failure;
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
        snippet: searchSnippet(content, [query], limit: 80),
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
}
