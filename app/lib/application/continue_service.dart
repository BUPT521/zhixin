import '../data/repository/conversation_repository.dart';
import '../domain/models/conversation.dart';
import '../domain/models/question.dart';
import 'context_service.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';

/// 首页“继续上次”的一条入口：当前承载活跃学习讨论或待复习题目。
class ContinueEntry {
  const ContinueEntry.conversation(ConversationRecord this.record)
    : question = null;

  const ContinueEntry.reviewQuestion(Question this.question) : record = null;

  final ConversationRecord? record;
  final Question? question;

  bool get isConversation => record != null;
  bool get isReviewQuestion => question != null;

  DateTime? get lastActiveAt =>
      record?.lastMessageAt ??
      record?.updatedAt ??
      question?.lastAttemptedAt ??
      question?.updatedAt;

  int get _kindOrder => isReviewQuestion ? 0 : 1;
  String get _id => record?.id ?? question!.id;
}

/// 首页顶部的一屏摘要：继续入口与今日学习/复习活动。
class NowHome {
  const NowHome({required this.continueEntries, required this.activity});

  final List<ContinueEntry> continueEntries;
  final NowActivity activity;
}

/// 读取首页的继续入口与当前活动（ADR-0121：废除 `study_plan` 入口）。
class ContinueService {
  ContinueService({
    required this.conversations,
    required this.activity,
    required this.runtime,
  });

  final ConversationRepository conversations;
  final Future<NowActivity> Function() activity;
  final ServiceRuntime runtime;

  /// 按编号读取当前讨论；记录不存在或已永久删除时返回空。
  Future<ConversationRecord?> conversation(String id) => conversations.byId(id);

  /// 当前数据代次：换库、恢复之后随之变化，页面据此判断读到的旧结果是否还可用。
  int get dataEpoch => runtime.dataEpoch;

  Stream<NowHome> watchHome({int limit = 4}) => runtime.watch(
    tables: ScreenTables.home,
    read: () => loadHome(limit: limit),
  );

  Future<NowHome> loadHome({int limit = 4}) async {
    final (entries, current) = await (load(limit: limit), activity()).wait;
    return NowHome(continueEntries: entries, activity: current);
  }

  Future<List<ContinueEntry>> load({int limit = 4}) async {
    if (limit <= 0) return const [];
    final records = await conversations.recentlyActive(limit: limit);
    final entries = [
      for (final record in records) ContinueEntry.conversation(record),
    ];
    entries.sort(_byRecent);
    return entries.take(limit).toList(growable: false);
  }

  static int _byRecent(ContinueEntry left, ContinueEntry right) {
    final leftAt = left.lastActiveAt;
    final rightAt = right.lastActiveAt;
    if (leftAt != null && rightAt != null) {
      final byTime = rightAt.compareTo(leftAt);
      if (byTime != 0) return byTime;
    } else if (leftAt == null && rightAt != null) {
      return 1;
    } else if (leftAt != null && rightAt == null) {
      return -1;
    }
    final byKind = left._kindOrder.compareTo(right._kindOrder);
    return byKind != 0 ? byKind : right._id.compareTo(left._id);
  }
}
