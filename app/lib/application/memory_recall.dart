import '../data/repository/memory_repository.dart';
import '../domain/models/memory.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/embedding.dart';
import '../domain/rules/search_terms.dart';
import 'memory_usage_service.dart';

/// 按三层取本次回答要带的记忆（ADR-0051 决定第 5、6 条）。
///
/// 先由仓库筛掉过期的、已删除的、其他范围的条目，再在这里分层：常驻（语义或
/// 程序、范围是全局、没有有效期）排在最前，其余是当前范围内的相关层，按记忆
/// 正文与本次问题的相关性排序，相关程度相同时按更新时间倒序。索引不可用时退回
/// 本机的二元组切分。待确认的记忆提案不在 `memory` 表里，确认之前不会成为
/// 候选。
///
/// 相关层沿用现有“当前范围内的条目全带”的行为，得分下限留到定下来之后才用来
/// 只带达到下限的条目；超过上限时截到上限。召回本身不在每次召回时写库，使用
/// 记录交给 [MemoryUsageService] 在内存与本机缓冲。
class MemoryRecallService {
  MemoryRecallService(this.repository, {this.ranker});

  final MemoryRepository repository;

  /// 相关性排序用的索引；为空时只用本机的二元组切分。
  final MemoryRelevanceRanker? ranker;

  /// 每次回答最多带入的记忆条数。
  static const int defaultLimit = 40;

  Future<MemoryRecallResult> recall({
    required DateTime now,
    required MemoryRecallPurpose purpose,
    String? scope,
    String query = '',
    int limit = defaultLimit,
    Map<String, MemoryUsage> usage = const {},
    DateTime? usageStartedAt,
  }) async {
    final loaded = await _load(now, scope);
    return rank(
      candidates: loaded.candidates,
      indexable: loaded.valid,
      now: now,
      query: query,
      limit: limit,
      usage: usage,
      usageStartedAt: usageStartedAt,
    );
  }

  /// 主动读记忆：在当前有效、范围允许的条目里按查询排序，只取命中的前几条。
  ///
  /// 与召回走同一份检索：先进索引，索引不可用时按二元组切分；只有零星字重合
  /// 的条目不返回，避免把“相似”说得比实际更宽。
  Future<List<Memory>> search({
    required DateTime now,
    String? scope,
    required String query,
    int limit = 5,
  }) async {
    final text = query.trim();
    if (text.isEmpty || limit <= 0) return const [];
    final loaded = await _load(now, scope);
    final candidates = loaded.candidates;
    if (candidates.isEmpty) return const [];
    final indexed = await _indexedSearch(candidates, loaded.valid, text, limit);
    if (indexed != null) return indexed;
    return _bigramHits(candidates, text, limit);
  }

  /// 一次召回或搜索只读一次记忆表：当前有效的全部条目交给索引同步（范围之外
  /// 的也留在索引里，换目标或材料时不必重写），本次范围允许的是候选。
  ///
  /// 有效与范围的判断与仓库的 `memoriesForContext` 同一口径；顺序沿用
  /// [MemoryRepository.list] 的更新时间倒序，分层与排序由 [rank] 决定。
  Future<({List<Memory> valid, List<Memory> candidates})> _load(
    DateTime now,
    String? scope,
  ) async {
    final active = await repository.list();
    final valid = [
      for (final memory in active)
        if (memory.isValidAt(now)) memory,
    ];
    final candidates = [
      for (final memory in valid)
        if (memory.appliesTo(scope)) memory,
    ];
    return (valid: valid, candidates: candidates);
  }

  /// 在本次候选里按索引取命中的前 [limit] 条；索引不可用时返回空值。
  ///
  /// 检索只在候选里做：先在全部记忆里取前几条再筛范围，会让范围之外的命中
  /// 占满名额，把范围之内本来能命中的条目挤掉。
  Future<List<Memory>?> _indexedSearch(
    List<Memory> candidates,
    List<Memory> indexable,
    String query,
    int limit,
  ) async {
    final sorter = ranker;
    if (sorter == null) return null;
    try {
      final order = await sorter.searchMemories(
        query: query,
        memories: indexable,
        candidateIds: [for (final memory in candidates) memory.id],
        limit: limit,
      );
      if (order == null) return null;
      final byId = {for (final memory in candidates) memory.id: memory};
      return [for (final id in order) ?byId[id]]
          .take(limit)
          .toList(growable: false);
    } catch (_) {
      return null;
    }
  }

  /// 索引不可用时的本机命中：按二元组重合数排序，短查询至少命中一个。
  static List<Memory> _bigramHits(
    List<Memory> memories,
    String query,
    int limit,
  ) {
    final wanted = bigrams(query).toSet();
    if (wanted.isEmpty) return const [];
    final floor = wanted.length <= 2 ? 1 : 2;
    final scored = <(int, Memory)>[];
    for (final memory in memories) {
      final score = bigrams('${memory.content}\n${memory.searchTerms}')
          .toSet()
          .intersection(wanted)
          .length;
      if (score >= floor) scored.add((score, memory));
    }
    scored.sort((left, right) {
      final byScore = right.$1.compareTo(left.$1);
      if (byScore != 0) return byScore;
      final byTime = _byUpdatedDesc(left.$2, right.$2);
      if (byTime != 0) return byTime;
      return right.$2.id.compareTo(left.$2.id);
    });
    return [for (final entry in scored.take(limit)) entry.$2];
  }

  /// 把候选分成常驻与相关两层并排出先后；调用方已经按有效性、范围筛过。
  ///
  /// 常驻按更新时间倒序，累计到 [memoryResidentBudgetChars] 为止，没放下的退回
  /// 相关层；相关层按检索相关性、再按更新时间倒序，与常驻一起不超过
  /// [memoryPromptBudgetChars]。超出预算的条目留在本机，由模型用 `search_memory`
  /// 按需读取。
  ///
  /// [indexable] 是交给索引同步的全部有效记忆；为空时在这里读一次记忆表。
  Future<MemoryRecallResult> rank({
    required List<Memory> candidates,
    List<Memory>? indexable,
    required DateTime now,
    String query = '',
    int limit = defaultLimit,
    Map<String, MemoryUsage> usage = const {},
    DateTime? usageStartedAt,
  }) async {
    if (candidates.isEmpty) {
      return const MemoryRecallResult(resident: [], related: []);
    }
    final residentCandidates = [
      for (final memory in candidates)
        if (memory.resident) memory,
    ]..sort(_byUpdatedDesc);
    final resident = <Memory>[];
    var residentChars = 0;
    for (final memory in residentCandidates) {
      if (resident.length >= limit) break;
      final length = memory.content.runes.length;
      if (residentChars + length > memoryResidentBudgetChars) break;
      resident.add(memory);
      residentChars += length;
    }
    final residentIds = {for (final memory in resident) memory.id};
    final relatedCandidates = [
      for (final memory in candidates)
        if (!residentIds.contains(memory.id)) memory,
    ];
    final ranks = await _relevanceRanks(
      relatedCandidates,
      query,
      now,
      indexable,
    );
    final positions = {
      for (var index = 0; index < relatedCandidates.length; index++)
        relatedCandidates[index].id: index,
    };
    // 很久没被用到、又没有写有效期的旧条目排在新鲜条目之后：降权只改顺序与
    // 整理提示，不自动删除（ADR-0051 决定第 8 条）。
    final stale = {
      for (final memory in relatedCandidates)
        memory.id: _isStale(memory, usage, usageStartedAt, now),
    };
    final related = [...relatedCandidates]
      ..sort((left, right) {
        final byRelevance =
            (ranks[positions[left.id] ?? 0] ?? relatedCandidates.length) -
            (ranks[positions[right.id] ?? 0] ?? relatedCandidates.length);
        if (byRelevance != 0) return byRelevance;
        final byStale =
            (stale[left.id] == true ? 1 : 0) -
            (stale[right.id] == true ? 1 : 0);
        if (byStale != 0) return byStale;
        final byTime = _byUpdatedDesc(left, right);
        if (byTime != 0) return byTime;
        return right.id.compareTo(left.id);
      });
    final room = limit - resident.length;
    final relatedBudget = memoryPromptBudgetChars - residentChars;
    final chosen = <Memory>[];
    var relatedChars = 0;
    for (final memory in related) {
      if (chosen.length >= room) break;
      final length = memory.content.runes.length;
      if (relatedChars + length > relatedBudget) break;
      chosen.add(memory);
      relatedChars += length;
    }
    return MemoryRecallResult(
      resident: List.unmodifiable(resident),
      related: List.unmodifiable(chosen),
    );
  }

  /// 候选记忆的名次：先问索引，索引不可用时按二元组切分。
  ///
  /// 没有查询或只有一个候选时保持原顺序。
  Future<Map<int, int>> _relevanceRanks(
    List<Memory> memories,
    String query,
    DateTime now,
    List<Memory>? indexable,
  ) async {
    if (memories.length < 2 || query.trim().isEmpty) return const {};
    final indexed = await _indexedRanks(memories, query, now, indexable);
    if (indexed != null) return indexed;
    return _bigramRanks(memories, query);
  }

  /// 用检索索引给候选排序；索引不可用或同步失败时返回空值。
  ///
  /// 交给索引的是当前有效且未过期的全部记忆：范围之外的条目留在索引里，换
  /// 目标或材料时不必重新写入；本次范围只决定哪些条目参与排序。
  Future<Map<int, int>?> _indexedRanks(
    List<Memory> memories,
    String query,
    DateTime now,
    List<Memory>? indexable,
  ) async {
    final sorter = ranker;
    if (sorter == null) return null;
    try {
      final valid =
          indexable ??
          [
            for (final memory in await repository.list())
              if (memory.isValidAt(now)) memory,
          ];
      final order = await sorter.rankMemories(
        query: query,
        memories: valid,
        candidateIds: [for (final memory in memories) memory.id],
      );
      return order == null ? null : _ranksFromOrder(memories, order);
    } catch (_) {
      return null;
    }
  }

  /// 命中条目的名次照索引给的先后，未命中的排在它们后面并保持原有顺序。
  static Map<int, int> _ranksFromOrder(
    List<Memory> memories,
    List<String> order,
  ) {
    final hits = <String, int>{};
    for (var rank = 0; rank < order.length; rank++) {
      hits.putIfAbsent(order[rank], () => rank);
    }
    final ranks = <int, int>{};
    var next = order.length;
    for (var index = 0; index < memories.length; index++) {
      ranks[index] = hits[memories[index].id] ?? next++;
    }
    return ranks;
  }

  /// 索引不可用时的本机排序：按命中的二元组数量打分，命中的词越多越前。
  static Map<int, int> _bigramRanks(List<Memory> memories, String query) {
    final wanted = bigrams(query).toSet();
    if (wanted.isEmpty) return const {};
    final scores = <int, int>{
      for (var index = 0; index < memories.length; index++)
        index: bigrams(memories[index].content)
            .toSet()
            .intersection(wanted)
            .length,
    };
    // 并列时按原有顺序，名次因此稳定。
    final order = List<int>.generate(memories.length, (index) => index);
    order.sort((left, right) {
      final byScore = scores[right]!.compareTo(scores[left]!);
      return byScore != 0 ? byScore : left.compareTo(right);
    });
    return {for (final (rank, index) in order.indexed) index: rank};
  }

  /// 更新时间倒序；没有时间的一方排在后面。
  static int _byUpdatedDesc(Memory left, Memory right) {
    final leftTime = left.updatedAt?.millisecondsSinceEpoch ?? 0;
    final rightTime = right.updatedAt?.millisecondsSinceEpoch ?? 0;
    return rightTime.compareTo(leftTime);
  }

  /// 是否“很久没用到”：常驻、保护期内、没有统计起点时都不算。
  static bool _isStale(
    Memory memory,
    Map<String, MemoryUsage> usage,
    DateTime? startedAt,
    DateTime now,
  ) {
    if (memory.resident || startedAt == null) return false;
    final created = memory.createdAt;
    if (created != null &&
        now.difference(created).inDays < memoryProtectionDays) {
      return false;
    }
    final last = _latest([
      usage[memory.id]?.lastUsedAt,
      memory.reviewedAt,
      created,
      startedAt,
    ]);
    if (last == null) return false;
    return now.difference(last).inDays >= memoryIdleDays;
  }

  static DateTime? _latest(List<DateTime?> times) {
    DateTime? latest;
    for (final time in times) {
      if (time == null) continue;
      if (latest == null || time.isAfter(latest)) latest = time;
    }
    return latest;
  }
}

/// 一次召回的结果：常驻层与相关层分开，两层都按进入提示词的先后排好。
class MemoryRecallResult {
  const MemoryRecallResult({required this.resident, required this.related});

  const MemoryRecallResult.empty() : resident = const [], related = const [];

  final List<Memory> resident;
  final List<Memory> related;

  /// 进入本次提示词的全部记忆：常驻在前，相关层在后。
  List<Memory> get all => [...resident, ...related];

  bool get isEmpty => resident.isEmpty && related.isEmpty;
}

/// 记忆排序用的索引能力；运行时由 `SearchIndexService` 实现。
///
/// 索引只接收调用方读到的记忆条目与本次候选，不读业务库：有效性、范围与
/// 版本仍由仓库层判断。
abstract interface class MemoryRelevanceRanker {
  /// 同步索引之后按 [query] 给出 [candidateIds] 的先后，最相关的在前；
  /// 索引不可用时返回空值，调用方退回本机的二元组排序。
  Future<List<String>?> rankMemories({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
  });

  /// 同步 [memories] 之后，在 [candidateIds] 里按 [query] 取最相关的前
  /// [limit] 条，只返回命中的编号；索引不可用时返回空值，调用方退回本机的
  /// 二元组排序。
  Future<List<String>?> searchMemories({
    required String query,
    required List<Memory> memories,
    required List<String> candidateIds,
    required int limit,
  });
}

/// 记忆在索引里的来源键；与证据来源分开，清理与预过滤都按这个前缀。
String memorySourceKey(String id) => 'memory:$id';

/// 记忆在索引里的定位信息；记忆不属于任何材料或讨论。
SemanticLocator memoryLocator(String id) =>
    SemanticLocator(kind: 'memory', sourceKey: memorySourceKey(id));

/// 记忆的来源版本：正文、更新时间与检索线索一起参与，编辑、纠正或恢复之后
/// 重新写入。
String memorySourceVersion(Memory memory) => contentHash(
  '${memory.content}\n${memory.searchTerms}\n${memory.updatedAt ?? ''}'
      .codeUnits,
);

/// 从来源键还原记忆编号；不是记忆来源时返回空。
String? memoryIdOf(String sourceKey) {
  const prefix = 'memory:';
  if (!sourceKey.startsWith(prefix)) return null;
  return sourceKey.substring(prefix.length);
}
