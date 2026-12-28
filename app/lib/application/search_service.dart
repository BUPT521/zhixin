import '../application/evidence_service.dart';
import '../data/repository/material_repository.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/conversation.dart';
import '../domain/models/evidence.dart';
import '../domain/models/evidence_id.dart';
import '../domain/models/material.dart';
import '../domain/models/search.dart';
import '../domain/rules/query_shape.dart';
import '../domain/rules/search_fusion.dart';
import '../domain/rules/search_terms.dart';
import 'paged_result.dart';

/// 材料查找命中的原因；同一份材料同时命中时按这个次序取。
enum MaterialMatchKind { title, source, pageLabel, pageContent }

/// 记录类查找（题目、材料、讨论）从混合结果里拆出来的方式。
///
/// 检索仍走原来的 [SearchService] 口径：原样、关键词与语义三路融合后，再按来源
/// 拆开。题目把同一道题的题目与作答命中并到一行；材料按材料页各占一行；讨论按
/// 会话各占一行，正文命中时保留与原消息的关联。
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

  // 本地查询从 800 条开始，两次按四倍扩展。到达上限后不再提供空的下一页。
  static const _initialWindow = 800;
  static const _largestWindow = _initialWindow * 4 * 4;

  /// 评价和复习时间也会更新题目的版本。仅当这道题的原文、署名和出处
  /// 都未变时才沿用已显示的摘录，带入回答时须使用刚核对过的版本。
  Future<List<EvidenceHit>?> currentQuestionSources(
    SearchEntry entry, {
    required EvidenceScope scope,
  }) async {
    final hits = entry.hits;
    if (hits.isEmpty) return null;
    final current = await evidence.repository.currentInScope(
      hits,
      scope: scope,
    );
    if (current.length != hits.length) return null;
    for (final (index, hit) in hits.indexed) {
      final fresh = current[index];
      if (hit.kind != fresh.kind ||
          (hit.kind != EvidenceKind.question &&
              hit.sourceVersion != fresh.sourceVersion) ||
          hit.title != fresh.title ||
          hit.text != fresh.text ||
          hit.location.questionId != fresh.location.questionId ||
          hit.location.attemptId != fresh.location.attemptId ||
          hit.location.conversationId != fresh.location.conversationId ||
          hit.location.messageId != fresh.location.messageId ||
          hit.location.materialId != fresh.location.materialId ||
          hit.location.pageNo != fresh.location.pageNo ||
          hit.questionFields.length != fresh.questionFields.length ||
          hit.questionFields.entries.any(
            (field) => fresh.questionFields[field.key] != field.value,
          )) {
        return null;
      }
    }
    return current;
  }

  /// 读完原文返回查找页时，核对刚刚打开的摘录与出处是否仍然有效。
  Future<bool> isCurrent(
    EvidenceHit hit, {
    required EvidenceScope scope,
  }) async {
    final current = await evidence.repository.current(hit);
    return current != null &&
        current.sourceVersion == hit.sourceVersion &&
        current.materialTitle == hit.materialTitle &&
        current.conversationTitle == hit.conversationTitle &&
        current.messageRole == hit.messageRole &&
        (scope.kind == EvidenceScopeKind.all ||
            await evidence.repository.inScope(current, scope));
  }

  /// 翻页时只复用本次查询的候选，不重复发起语义请求。重新核对范围和原文
  /// 版本，文件名由本次本机查询提供，不能从缓存读出第一页正文。
  Future<List<EvidenceHit>> _verifiedHits(
    Iterable<EvidenceHit> hits,
    EvidenceScope scope,
  ) async {
    final candidates = hits.where((hit) => !hit.fileNameOnly).toList();
    final verified = await evidence.repository.verify(
      candidates,
      scope: scope,
      limit: candidates.length,
    );
    return verified.hits;
  }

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
      final indexed = await _verifiedHits(semanticHits, scope);
      final fused = fuseSearch(_entries(window.hits), indexed);
      final page = fused.skip(offset).take(pageSize).toList(growable: false);
      return PagedResult(
        items: page,
        hasMore: offset + page.length < fused.length,
        nextOffset: offset + page.length,
      );
    }
    var maxHits = _initialWindow;
    while (true) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: maxHits,
      );
      final entries = _entries(window.hits);
      final filled = entries.length > offset + pageSize;
      if (filled || !window.more || maxHits >= _largestWindow) {
        final page = entries.skip(offset).take(pageSize).toList();
        return PagedResult(
          items: page,
          hasMore: filled,
          nextOffset: offset + page.length,
        );
      }
      maxHits *= 4;
    }
  }

  /// 按来源拆开的记录类查找：题目、材料与讨论各自一页，条数与翻页只算这一组。
  ///
  /// 字面、关键词与语义三路仍走 [searchPage] 使用的同一批候选与 [fuseSearch]
  /// 排序。题目按题目合并题干、作答命中，材料按材料页列出。讨论只用原消息
  /// 参加融合，另列仅标题命中的讨论。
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
    final shape = shapeQuery(trimmed);
    final terms = shape.literal
        ? const <String>[]
        : searchTerms(shape.libraryKeywords, maxTerms: 16);
    final discussion = kind == RecordSearchKind.discussion;
    final titles = discussion
        ? await evidence.repository.discussionTitles(
            shape.text,
            scope: scope,
            limit: semanticHits.isEmpty ? _largestWindow : fusionWindow,
          )
        : const <ConversationRecord>[];
    // 一条讨论可以关联多道题。融合前只保留当前组的来源，题目和每次提交
    // 分别参与排名，展示时再按题目合并，避免第一条消息占去整组的位置。
    bool selected(EvidenceHit hit) => switch (kind) {
      RecordSearchKind.discussion => hit.kind == EvidenceKind.message,
      RecordSearchKind.material => hit.kind == EvidenceKind.materialPage,
      RecordSearchKind.question => _questionResult(hit, shape.text),
    };
    String keyOf(EvidenceHit hit) =>
        discussion ? searchEntryKey(hit) : hit.identity;

    final verified = await _verifiedHits(semanticHits.where(selected), scope);
    final indexed = EvidenceService.prioritizeSharedTerms(verified, terms);
    List<SearchEntry> grouped(List<EvidenceHit> hits) {
      final entries = _entries(
        hits.where(selected),
        keyOf: keyOf,
        discussionTerms: discussion ? terms : null,
      );
      final fused = indexed.isEmpty
          ? entries
          : fuseSearch(entries, indexed, keyOf: keyOf);
      if (discussion && indexed.isNotEmpty && terms.length >= 2) {
        // 融合只记每条讨论的最高排名，其余命中的消息仍按普通查找的规则选取原话。
        final byKey = {for (final entry in fused) entry.key: entry.hits};
        for (final hit in indexed) {
          _keepDiscussionMatch(byKey[searchEntryKey(hit)]!, hit, terms);
        }
      }
      return _groupEntries(fused, kind, titles);
    }

    if (semanticHits.isNotEmpty) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: fusionWindow,
        includeIndex: false,
      );
      final all = grouped(window.hits);
      final page = all.skip(offset).take(pageSize).toList(growable: false);
      return PagedResult(
        items: page,
        hasMore: offset + page.length < all.length,
        nextOffset: offset + page.length,
        total: all.length,
      );
    }
    var maxHits = _initialWindow;
    while (true) {
      final window = await evidence.userSearchWindow(
        trimmed,
        scope: scope,
        maxHits: maxHits,
      );
      final all = grouped(window.hits);
      final enough = all.length > offset + pageSize;
      final exhausted = !window.more || maxHits >= _largestWindow;
      // 一条长讨论可以占满第一批候选。若本页已用标题补位，继续查更早的原话，
      // 避免翻页时新读到的消息挤到已经看过的位置。
      final usesTitle =
          titles.isNotEmpty &&
          all.take(offset + pageSize).any((entry) => entry.titleMatch != null);
      if (exhausted || (enough && !countAll && !usesTitle)) {
        final page = all.skip(offset).take(pageSize).toList(growable: false);
        return PagedResult(
          items: page,
          hasMore: enough,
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

  /// 题名以 Markdown 前缀和题干一起保存。业务库与索引都可能命中存储前缀，
  /// 这时只保留能在题名、题干或参考解法中找到同一原文的题目。
  static bool _questionResult(EvidenceHit hit, String query) {
    if (hit.kind == EvidenceKind.answer) return true;
    if (hit.kind != EvidenceKind.question) return false;
    if (!hit.questionFields.containsKey(QuestionField.title)) return true;
    if (!hit.literal && literalMatchIndex(hit.text, query) < 0) return true;
    return hit.questionFields.values.any(
      (text) => literalMatchIndex(text, query) >= 0,
    );
  }

  /// 混合查找按学习记录去重，按类别查找由 [keyOf] 指定合并范围。
  static List<SearchEntry> _entries(
    Iterable<EvidenceHit> hits, {
    String Function(EvidenceHit) keyOf = searchEntryKey,
    List<String>? discussionTerms,
  }) {
    final index = <String, SearchEntry>{};
    final order = <String>[];
    for (final hit in hits) {
      final key = keyOf(hit);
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
        if (discussionTerms != null) {
          _keepDiscussionMatch(entry.hits, hit, discussionTerms);
        }
        continue;
      }
      entry.hits.add(hit);
    }
    return [for (final key in order) index[key]!];
  }

  /// 一条讨论只占一个位置。两人分别说过相关的话时，各保留一段原文，
  /// 不把同一讨论中未命中的相邻消息当成解释或总结。
  static void _keepDiscussionMatch(
    List<EvidenceHit> hits,
    EvidenceHit candidate,
    List<String> terms,
  ) {
    final first = hits.first;
    if (first.location.messageId == candidate.location.messageId) return;
    if (hits.length > 1 && SearchEntry.differentSpeakers(first, hits.last)) {
      return;
    }
    final repeated = candidate.literal && first.literal;
    if (!repeated) {
      if (candidate.semantic ||
          terms.length < 2 ||
          !containsSearchTerms(candidate.snippet, terms)) {
        return;
      }
      // 索引排名靠前的片段可能只提到一个词，仍然优先展示实词齐全的原话。
      if (!first.literal &&
          (first.semantic || !containsSearchTerms(first.snippet, terms))) {
        hits.first = candidate;
        return;
      }
    }
    if (!SearchEntry.differentSpeakers(first, candidate)) {
      // 同一人多次命中时只显示第一处，保留第二处以便打开讨论后继续翻阅。
      if (repeated && hits.length == 1) hits.add(candidate);
      return;
    }
    // 另一人的原话也逐字命中时可以替换第二个位置。只命中关键词时仍需
    // 保留这个位置，才能从原问句翻到同一人另一次逐字命中的原话。
    if (repeated && hits.length == 2) hits.removeLast();
    // 逐字命中优先。两人都只命中关键词时，先读自己的原话。
    if (!first.literal && candidate.messageRole == MessageRole.user) {
      hits.insert(0, candidate);
    } else {
      hits.add(candidate);
    }
  }

  /// 把融合后的记录列表按来源拆开；一组里各条仍保持融合后的先后。
  static List<SearchEntry> _groupEntries(
    List<SearchEntry> entries,
    RecordSearchKind kind,
    List<ConversationRecord> titles,
  ) {
    switch (kind) {
      case RecordSearchKind.material:
        return [
          for (final entry in entries)
            if (entry.hits.any((hit) => hit.kind == EvidenceKind.materialPage))
              entry,
        ];
      case RecordSearchKind.discussion:
        // 同一条讨论只列一次。原话优先，其次是完整标题命中，最后才是相近内容。
        final discussions = <String, SearchEntry>{
          for (final entry in entries)
            if (entry.hasLiteral) entry.key: entry,
        };
        for (final title in titles) {
          final key = EvidenceId.conversation(title.id).value;
          discussions[key] ??= SearchEntry(
            key: key,
            titleMatch: title,
            hits: const [],
          );
        }
        for (final entry in entries) {
          discussions[entry.key] ??= entry;
        }
        return discussions.values.toList(growable: false);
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
