import '../domain/models/buddy_protocol.dart';

/// 一种回答模式开放哪些能力；提示词构建与工具声明都从这一份派生（ADR-0123）。
class BuddyCapabilities {
  const BuddyCapabilities._({
    required this.memories,
    required this.nextSteps,
    required this.citations,
    required this.proposeQuestion,
    required this.gradeAttempt,
    required this.getAttempts,
    required this.planContext,
  });

  factory BuddyCapabilities.of(BuddyMode mode) => switch (mode) {
    BuddyMode.chat => const BuddyCapabilities._(
      memories: true,
      nextSteps: true,
      citations: true,
      proposeQuestion: true,
      gradeAttempt: false,
      getAttempts: true,
      planContext: true,
    ),
    BuddyMode.hint ||
    BuddyMode.explain ||
    BuddyMode.check => const BuddyCapabilities._(
      memories: true,
      nextSteps: false,
      citations: true,
      proposeQuestion: false,
      gradeAttempt: false,
      getAttempts: true,
      planContext: false,
    ),
    BuddyMode.grade => const BuddyCapabilities._(
      memories: true,
      nextSteps: true,
      citations: true,
      proposeQuestion: false,
      gradeAttempt: true,
      getAttempts: true,
      planContext: false,
    ),
  };

  final bool memories;
  final bool nextSteps;
  final bool citations;
  final bool proposeQuestion;
  final bool gradeAttempt;
  final bool getAttempts;
  final bool planContext;
}
