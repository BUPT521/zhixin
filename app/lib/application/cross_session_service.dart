import '../data/repository/evidence_repository.dart';
import '../domain/models/evidence.dart';
import '../domain/models/evidence_id.dart';
import '../domain/models/time_values.dart';
import '../domain/rules/score_weights.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_condition.dart';

/// 一次跨次综合的结果：按时间顺序的作答、缺少证据时待确认的内容与命中上下文。
class CrossSessionSummary {
  const CrossSessionSummary({
    this.attempts = const [],
    this.pendingNotes = const [],
    this.evidence = const [],
    this.timeLabel,
    this.threadLabel,
  });

  final List<ThreadAttempt> attempts;
  final List<String> pendingNotes;
  final List<EvidenceHit> evidence;
  final String? timeLabel;
  final String? threadLabel;

  bool get isEmpty => attempts.isEmpty && pendingNotes.isEmpty;

  /// 把各次作答写成可供回答引用的说明，区分使用过的分级提示与无提示独立表现。
  String get narrative {
    if (attempts.isEmpty) return pendingNotes.join('\n');
    final lines = <String>[];
    for (final entry in attempts) {
      final attempt = entry.attempt;
      final at = attempt.submittedAt;
      final when = at == null
          ? '时间未记录'
          : '${at.month} 月 ${at.day} 日 '
                '${at.hour.toString().padLeft(2, '0')}:'
                '${at.minute.toString().padLeft(2, '0')}';
      final hintText = attempt.hintUsed
          ? '，使用至 L${attempt.maxHintLevel} 提示'
          : '，未使用提示';
      final feedbackText = attempt.feedback.trim().isEmpty
          ? ''
          : '，批改反馈：${attempt.feedback.trim()}';
      lines.add('$when：${attempt.judgmentLabel}$hintText$feedbackText');
    }
    return lines.join('\n');
  }
}

class _ThreadTier {
  const _ThreadTier({
    required this.label,
    this.conversationId,
    this.stem,
    this.materialId,
    this.pageNo,
    this.goalId,
    this.includeUnassigned = false,
  });

  final String label;
  final String? conversationId;
  final String? stem;
  final String? materialId;
  final int? pageNo;
  final String? goalId;
  final bool includeUnassigned;
}

/// 跨次综合：沿当前讨论、同一道题、这份材料页与用户选定的目标找齐作答。
class CrossSessionService {
  CrossSessionService({required this.repository});

  final EvidenceRepository repository;

  Future<CrossSessionSummary> resolve({
    required String query,
    required EvidenceScope scope,
    required DateTime now,
    String? stem,
    String? excludeAttemptId,
    int limit = 5,
  }) async {
    if (!scope.isAnswerContext) return const CrossSessionSummary();
    final condition = TimeCondition.parse(query, now);
    final cue = TimeCondition.hasTemporalCue(query);
    if (condition == null && !cue) return const CrossSessionSummary();

    final questionTiers = <_ThreadTier>[
      if (scope.conversationId != null)
        _ThreadTier(label: '当前讨论', conversationId: scope.conversationId),
      if (!scope.restrictsToCurrentRecord &&
          stem != null &&
          stem.trim().isNotEmpty)
        _ThreadTier(
          label: '同一道题',
          stem: stem.trim(),
          goalId: scope.goalId,
          includeUnassigned: scope.goalId != null,
        ),
    ];
    final tiers = scope.restrictsToCurrentRecord
        ? questionTiers
        : questionTiers.isNotEmpty
        ? questionTiers
        : <_ThreadTier>[
            if (scope.materialId != null)
              _ThreadTier(
                label: '这份材料',
                materialId: scope.materialId,
                pageNo: scope.pageNo,
              ),
            if (scope.materialId == null && scope.goalId != null)
              _ThreadTier(label: '当前目标', goalId: scope.goalId),
          ];

    final collected = <String, ThreadAttempt>{};
    String? threadLabel;
    for (final tier in tiers) {
      final found = await repository.threadAttempts(
        conversationId: tier.conversationId,
        stem: tier.stem,
        materialId: tier.materialId,
        pageNo: tier.pageNo,
        goalId: tier.goalId,
        includeUnassigned: tier.includeUnassigned,
        from: condition?.from,
        to: condition?.to,
        limit: limit,
      );
      for (final entry in found) {
        if (entry.attempt.id == excludeAttemptId) continue;
        collected.putIfAbsent(entry.attempt.id, () => entry);
      }
      if (found.any((entry) => entry.attempt.id != excludeAttemptId)) {
        threadLabel ??= tier.label;
      }
    }

    final attempts = collected.values.toList(growable: false)
      ..sort((left, right) {
        final leftAt = left.attempt.submittedAt;
        final rightAt = right.attempt.submittedAt;
        if (leftAt == null && rightAt == null) {
          return left.attempt.id.compareTo(right.attempt.id);
        }
        if (leftAt == null) return -1;
        if (rightAt == null) return 1;
        return leftAt.compareTo(rightAt);
      });

    final capped = _recent(
      attempts,
      limit: limit,
      keepLaterPair: TimeCondition.wantsLaterPerformance(query),
    );

    final pending = <String>[];
    if (capped.isEmpty) {
      pending.add(
        '${condition == null ? '这次范围里' : '${condition.label}这一天'}'
        '没有找到更多作答，尚待确认：是否记错了日期，或那次学习没有提交作答。',
      );
    }
    var unjudged = 0;
    for (final entry in capped) {
      if (entry.attempt.isCorrect == null) unjudged++;
    }
    if (unjudged > 0) {
      pending.add('有 $unjudged 次作答还没有标定对错，尚待确认掌握情况。');
    }
    if (capped.length == 1 && TimeCondition.wantsLaterPerformance(query)) {
      pending.add('目前只有一次作答，缺少后来的重做对比，尚待确认。');
    }

    final evidence = <EvidenceHit>[
      for (var index = 0; index < capped.length; index++)
        _hitFor(capped[index], index),
    ];
    return CrossSessionSummary(
      attempts: capped,
      pendingNotes: pending,
      evidence: evidence,
      timeLabel: condition?.label,
      threadLabel: threadLabel,
    );
  }

  static List<ThreadAttempt> _recent(
    List<ThreadAttempt> attempts, {
    required int limit,
    required bool keepLaterPair,
  }) {
    if (attempts.length <= limit) return attempts;
    final kept = <int>{
      for (
        var index = attempts.length - limit;
        index < attempts.length;
        index++
      )
        index,
    };
    if (keepLaterPair) {
      final pair = _laterPair(attempts);
      if (pair != null) {
        kept.addAll([pair.at, pair.later]);
        for (
          var index = 0;
          kept.length > limit && index < attempts.length;
          index++
        ) {
          if (index == pair.at || index == pair.later) continue;
          kept.remove(index);
        }
      }
    }
    final ordered = kept.toList()..sort();
    final chosen = ordered.length <= limit
        ? ordered
        : ordered.sublist(ordered.length - limit);
    return [for (final index in chosen) attempts[index]];
  }

  /// 最近一次无提示做对，以及它之前最近一次需要分级提示的作答。
  static ({int at, int later})? _laterPair(List<ThreadAttempt> attempts) {
    int? later;
    for (var index = attempts.length - 1; index >= 0; index--) {
      final attempt = attempts[index].attempt;
      if (attempt.isCorrect == true && !attempt.hintUsed) {
        later = index;
        break;
      }
    }
    if (later == null) return null;
    for (var index = later - 1; index >= 0; index--) {
      final attempt = attempts[index].attempt;
      if (attempt.hintUsed || attempt.isCorrect == false) {
        return (at: index, later: later);
      }
    }
    return null;
  }

  EvidenceHit _hitFor(ThreadAttempt entry, int index) {
    final attempt = entry.attempt;
    final at = attempt.submittedAt;
    final when = at == null
        ? '时间未记录'
        : '${at.month} 月 ${at.day} 日 ${ClockTime(at.hour, at.minute).format()}';
    final answer = attempt.answerText.replaceAll(RegExp(r'\s+'), ' ');
    final shortAnswer = truncateCodePoints(answer, 60);
    final parts = <String>[
      '$when 提交',
      attempt.judgmentLabel,
      if (answer.isNotEmpty) '答案：$shortAnswer',
      if (attempt.feedback.trim().isNotEmpty) '批改反馈：${attempt.feedback.trim()}',
      if (attempt.hintUsed) '使用分级提示 L${attempt.maxHintLevel}',
      if (attempt.redoOfAttemptId != null) '重做练习',
    ];
    return EvidenceHit(
      kind: EvidenceKind.answer,
      identity: EvidenceId.attempt(attempt.id).value,
      title: '一次已提交作答 · $when',
      snippet: parts.join('；'),
      matchedText: answer,
      literal: false,
      score: crossSessionScore(index),
      location: EvidenceLocation(
        conversationId: entry.conversationId,
        questionId: entry.questionId,
        attemptId: attempt.id,
        materialId: entry.materialId,
        pageNo: entry.pageNo,
      ),
      createdAt: at,
      text: parts.join('；'),
    );
  }
}
