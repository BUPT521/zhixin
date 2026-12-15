import '../data/repository/memory_repository.dart';
import '../domain/models/memory.dart';
import '../domain/rules/search_terms.dart';

/// 按常驻与相关两层取本次回答要带的扁平自由文本记忆（ADR-0124 决定第 2、3 条）。
///
/// 在业务库筛除已删除、已过期及不匹配当前目标/材料范围的条目后，进程内直接按
/// 字面与二元组重合度、使用热度及更新时间排序；常驻（全局、未过期、已置顶）优先
/// 进入 [memoryResidentBudgetChars]，其余按相关性竞争剩余上下文预算。
class MemoryRecallService {
  MemoryRecallService(this.repository);

  final MemoryRepository repository;

  /// 每次回答最多带入的记忆条数。
  static const int defaultLimit = 40;

  Future<MemoryRecallResult> recall({
    required DateTime now,
    String? goalId,
    String? materialId,
    String query = '',
    int limit = defaultLimit,
  }) async {
    final candidates = await _loadCandidates(
      now,
      goalId: goalId,
      materialId: materialId,
    );
    return rank(candidates: candidates, now: now, query: query, limit: limit);
  }

  /// 主动搜索记忆：在有效、范围允许的条目里按查询相关性与使用热度排序，取前 [limit] 条。
  Future<List<Memory>> search({
    required DateTime now,
    String? goalId,
    String? materialId,
    required String query,
    int limit = 5,
  }) async {
    final text = query.trim();
    if (text.isEmpty || limit <= 0) return const [];
    final candidates = await _loadCandidates(
      now,
      goalId: goalId,
      materialId: materialId,
    );
    if (candidates.isEmpty) return const [];
    final wanted = bigrams(text).toSet();
    final lowerQuery = text.toLowerCase();
    final minBigrams = wanted.length <= 2 ? 1 : 2;
    final scored = <(int, Memory)>[];
    for (final memory in candidates) {
      var score = 0;
      if (memory.content.toLowerCase().contains(lowerQuery)) {
        score += 100;
      }
      if (wanted.isNotEmpty) {
        final hits = bigrams(memory.content)
            .toSet()
            .intersection(wanted)
            .length;
        if (hits >= minBigrams) {
          score += hits * 10;
        }
      }
      if (score > 0) scored.add((score, memory));
    }
    scored.sort((left, right) {
      final byScore = right.$1.compareTo(left.$1);
      if (byScore != 0) return byScore;
      final byUsage = _heat(right.$2).compareTo(_heat(left.$2));
      if (byUsage != 0) return byUsage;
      final byTime = _byUpdatedDesc(left.$2, right.$2);
      if (byTime != 0) return byTime;
      return right.$2.id.compareTo(left.$2.id);
    });
    return [for (final entry in scored.take(limit)) entry.$2];
  }

  Future<List<Memory>> _loadCandidates(
    DateTime now, {
    String? goalId,
    String? materialId,
  }) async {
    final active = await repository.list();
    return [
      for (final memory in active)
        if (memory.isValidAt(now) &&
            memory.appliesTo(goalId: goalId, materialId: materialId))
          memory,
    ];
  }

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
    final residentCandidates = [
      for (final memory in candidates)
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
      for (final memory in candidates)
        if (!residentIds.contains(memory.id)) memory,
    ];

    final ranks = _relevanceRanks(relatedCandidates, query);
    final related = [...relatedCandidates]
      ..sort((left, right) {
        final byRelevance = (ranks[left.id] ?? 0) - (ranks[right.id] ?? 0);
        if (byRelevance != 0) return byRelevance;
        final byUsage = _heat(right).compareTo(_heat(left));
        if (byUsage != 0) return byUsage;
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

  static Map<String, int> _relevanceRanks(List<Memory> memories, String query) {
    final trimmed = query.trim();
    if (memories.length < 2 || trimmed.isEmpty) return const {};
    final wanted = bigrams(trimmed).toSet();
    final lowerQuery = trimmed.toLowerCase();
    final scores = <String, int>{};
    for (final memory in memories) {
      var score = 0;
      if (memory.content.toLowerCase().contains(lowerQuery)) {
        score += 100;
      }
      if (wanted.isNotEmpty) {
        score += bigrams(memory.content).toSet().intersection(wanted).length;
      }
      scores[memory.id] = score;
    }
    final distinct = scores.values.toSet().toList()
      ..sort((left, right) => right.compareTo(left));
    final rankOfScore = {
      for (final (rank, score) in distinct.indexed) score: rank,
    };
    return {
      for (final entry in scores.entries) entry.key: rankOfScore[entry.value]!,
    };
  }

  static int _heat(Memory memory) => memory.recallCount + memory.searchCount;

  static int _byUpdatedDesc(Memory left, Memory right) {
    final leftTime = left.updatedAt?.millisecondsSinceEpoch ?? 0;
    final rightTime = right.updatedAt?.millisecondsSinceEpoch ?? 0;
    return rightTime.compareTo(leftTime);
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
