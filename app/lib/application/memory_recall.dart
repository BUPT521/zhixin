import '../data/repository/memory_repository.dart';
import '../domain/models/memory.dart';
import '../domain/rules/search_terms.dart';

/// 按常驻与相关两层取本次回答要带的扁平自由文本记忆（ADR-0153、ADR-0155）。
///
/// 去掉作用域与 `memory_usage` 热度统计后，排序只看 `is_pinned` 优先、关键词与
/// 二元组重合度以及 `updated_at` 倒序，行为对用户可预期。置顶条目照常常驻；
/// 其余条目还必须达到最低相关性门槛，不会因为预算有剩余就被带入上下文。
class MemoryRecallService {
  MemoryRecallService(this.repository);

  final MemoryRepository repository;

  /// 每次回答最多带入的记忆条数。
  static const int defaultLimit = 40;

  Future<MemoryRecallResult> recall({
    required DateTime now,
    String query = '',
    int limit = defaultLimit,
  }) async {
    final candidates = await repository.list();
    return rank(candidates: candidates, now: now, query: query, limit: limit);
  }

  /// 主动搜索记忆：在未删除且未过期的条目里按置顶常驻、关键词与二元组命中及
  /// 更新时间排序，取前 [limit] 条。
  Future<List<Memory>> search({
    required DateTime now,
    required String query,
    int limit = 5,
  }) async {
    final text = query.trim();
    if (text.isEmpty || limit <= 0) return const [];
    final candidates = _available(await repository.list(), now);
    if (candidates.isEmpty) return const [];
    final relevance = _MemoryRelevance(text);
    final scored = <(int, Memory)>[];
    for (final memory in candidates) {
      final score = relevance.score(memory.content);
      if (score > 0) scored.add((score, memory));
    }
    scored.sort((left, right) {
      final byPinned = (right.$2.isPinned ? 1 : 0).compareTo(
        left.$2.isPinned ? 1 : 0,
      );
      if (byPinned != 0) return byPinned;
      final byScore = right.$1.compareTo(left.$1);
      if (byScore != 0) return byScore;
      final byTime = _byUpdatedDesc(left.$2, right.$2);
      if (byTime != 0) return byTime;
      return right.$2.id.compareTo(left.$2.id);
    });
    return [for (final entry in scored.take(limit)) entry.$2];
  }

  static List<Memory> _available(Iterable<Memory> candidates, DateTime now) => [
    for (final memory in candidates)
      if (memory.isValidAt(now) && memory.content.trim().isNotEmpty) memory,
  ];

  /// 把候选分成常驻与相关两层并排出先后；预算截断后放不下的一条跳过、保留后面更短条目。
  Future<MemoryRecallResult> rank({
    required List<Memory> candidates,
    required DateTime now,
    String query = '',
    int limit = defaultLimit,
  }) async {
    if (candidates.isEmpty || limit <= 0) {
      return const MemoryRecallResult.empty();
    }
    final available = _available(candidates, now);
    final residentCandidates = [
      for (final memory in available)
        if (memory.resident) memory,
    ]..sort(_byUpdatedDesc);

    final resident = <Memory>[];
    var residentChars = 0;
    for (final memory in residentCandidates) {
      if (resident.length >= limit) break;
      final length = memory.content.runes.length;
      if (residentChars + length > memoryResidentBudgetChars) continue;
      resident.add(memory);
      residentChars += length;
    }

    final residentIds = {for (final memory in resident) memory.id};
    final relatedCandidates = [
      for (final memory in available)
        if (!residentIds.contains(memory.id)) memory,
    ];

    final relevance = _MemoryRelevance(query);
    final scores = {
      for (final memory in relatedCandidates)
        memory.id: relevance.score(memory.content),
    };
    final related =
        [
          for (final memory in relatedCandidates)
            if (scores[memory.id]! > 0) memory,
        ]..sort((left, right) {
          final byRelevance = scores[right.id]!.compareTo(scores[left.id]!);
          if (byRelevance != 0) return byRelevance;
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
      if (relatedChars + length > relatedBudget) continue;
      chosen.add(memory);
      relatedChars += length;
    }
    return MemoryRecallResult(
      resident: List.unmodifiable(resident),
      related: List.unmodifiable(chosen),
    );
  }

  static int _byUpdatedDesc(Memory left, Memory right) {
    final leftTime = left.updatedAt?.millisecondsSinceEpoch ?? 0;
    final rightTime = right.updatedAt?.millisecondsSinceEpoch ?? 0;
    return rightTime.compareTo(leftTime);
  }
}

/// 一条记忆相对本次查询的词汇相关性分数；零分表示没有达到最低门槛。
///
/// 相关层召回与主动搜索共用这套规则：整句出现在正文里直接计分，否则至少要
/// 命中最低数量的二元组才计入。短查询只有一个或两个二元组时允许一个命中，
/// 长查询至少命中两个，避免零星字面重合把无关条目带入上下文。
class _MemoryRelevance {
  _MemoryRelevance(String query)
    : this._(
        query.trim(),
        bigrams(query.trim()).toSet(),
        query.trim().toLowerCase(),
      );

  _MemoryRelevance._(this._query, this._wanted, this._lowerQuery);

  final String _query;
  final Set<String> _wanted;
  final String _lowerQuery;

  int score(String content) {
    if (_query.isEmpty) return 0;
    var score = 0;
    if (content.toLowerCase().contains(_lowerQuery)) score += 100;
    if (_wanted.isNotEmpty) {
      final hits = bigrams(content).toSet().intersection(_wanted).length;
      final minimum = _wanted.length <= 2 ? 1 : 2;
      if (hits >= minimum) score += hits * 10;
    }
    return score;
  }
}

/// 一次召回的结果：常驻层与相关层分开。
class MemoryRecallResult {
  const MemoryRecallResult({required this.resident, required this.related});

  const MemoryRecallResult.empty() : resident = const [], related = const [];

  final List<Memory> resident;
  final List<Memory> related;

  List<Memory> get all => [...resident, ...related];
  bool get isEmpty => resident.isEmpty && related.isEmpty;
}
