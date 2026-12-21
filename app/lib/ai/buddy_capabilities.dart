import '../domain/models/buddy_protocol.dart';

/// 一种回答模式开放哪些能力；提示词构建与工具声明都从这一份派生（ADR-0123）。
class BuddyCapabilities {
  const BuddyCapabilities._({
    required this.memories,
    required this.citations,
    required this.proposeQuestion,
    required this.gradeAttempt,
    required this.getAttempts,
    required this.planContext,
  });

  factory BuddyCapabilities.of(BuddyMode mode) => switch (mode) {
    BuddyMode.chat => const BuddyCapabilities._(
      memories: true,
      citations: true,
      proposeQuestion: true,
      gradeAttempt: false,
      getAttempts: true,
      planContext: true,
    ),
    BuddyMode.hint || BuddyMode.explain => const BuddyCapabilities._(
      memories: true,
      citations: true,
      proposeQuestion: false,
      gradeAttempt: false,
      getAttempts: true,
      planContext: false,
    ),
    BuddyMode.grade => const BuddyCapabilities._(
      memories: true,
      citations: true,
      proposeQuestion: false,
      gradeAttempt: true,
      getAttempts: true,
      planContext: false,
    ),
  };

  final bool memories;
  final bool citations;
  final bool proposeQuestion;
  final bool gradeAttempt;
  final bool getAttempts;
  final bool planContext;

  /// 这一模式的成功结果必须由工具交付。批改没有 `grade_attempt` 结论时只有
  /// 正文，不能算批改成功，也不为它补发一次只能得到正文的请求（ADR-0154）。
  bool get requiresToolResult => gradeAttempt;
}
