import '../domain/models/buddy_protocol.dart';
import '../domain/models/question.dart';

/// 一次上下文组装的输入；单流讨论、题目复习与批改共用这一个请求对象。
class ContextRequest {
  const ContextRequest({
    this.question,
    this.attempt,
    this.mode = BuddyMode.chat,
    this.hintLevel,
    this.reviewMode = false,
    this.revealHistoryInReview = false,
    this.goalId,
    this.materialId,
    this.pageNo,
    this.conversationId,
    this.routingSessionId,
    this.query = '',
    this.broughtIdentities = const {},
    this.reusedPageKeys = const [],
    this.includeEarlier = true,
  });

  final Question? question;
  final Attempt? attempt;
  final BuddyMode mode;
  final int? hintLevel;
  final bool reviewMode;
  final bool revealHistoryInReview;
  final String? goalId;
  final String? materialId;
  final int? pageNo;
  final String? conversationId;
  final String? routingSessionId;
  final String query;
  final Set<String> broughtIdentities;
  final List<(String, int)> reusedPageKeys;
  final bool includeEarlier;
}
