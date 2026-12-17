import '../data/repository/continue_queries.dart';
import '../data/repository/conversation_repository.dart';
import '../domain/models/conversation.dart';
import 'context_service.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';

/// 首页“接着来”的一行：未提交的草稿、材料续读或最近讨论。
///
/// 三类入口共用同一个最近时间键与同一个比较顺序。草稿取最近保存的时间，
/// 材料取最近读过的时间，讨论取最后一条消息或更新时间。
sealed class ContinueEntry {
  const ContinueEntry();

  /// 最近一次学习行为的时间；没有时间的入口排在有时间的入口之后。
  DateTime? get lastActiveAt;

  /// 稳定标识，用于排序打平与界面上的行键。
  String get key;

  /// 旧接口留下的讨论记录访问；只有 [ConversationContinueEntry] 有这条记录。
  ConversationRecord get record => switch (this) {
    ConversationContinueEntry(:final record) => record,
    _ => throw StateError('只有讨论入口带有讨论记录'),
  };

  /// 构造一条讨论入口；保留旧调用方的写法。
  const factory ContinueEntry.conversation(ConversationRecord record) =
      ConversationContinueEntry;
}

/// 未提交的草稿：来自 `attempt` 里 `submitted_at IS NULL` 且有内容的一行。
final class DraftContinueEntry extends ContinueEntry {
  const DraftContinueEntry({
    required this.attemptId,
    required this.questionId,
    required this.title,
    required this.updatedAt,
  });

  final String attemptId;
  final String questionId;
  final String title;
  final DateTime updatedAt;

  @override
  DateTime? get lastActiveAt => updatedAt;

  @override
  String get key => 'draft:$questionId';
}

/// 材料续读：读到的页码与最近阅读时间。
final class MaterialContinueEntry extends ContinueEntry {
  const MaterialContinueEntry({
    required this.materialId,
    required this.title,
    required this.pageNo,
    required this.totalPages,
    required this.lastReadAt,
  });

  final String materialId;
  final String title;
  final int pageNo;
  final int totalPages;
  final DateTime lastReadAt;

  @override
  DateTime? get lastActiveAt => lastReadAt;

  @override
  String get key => 'material:$materialId';
}

/// 最近讨论：沿用原来的讨论记录。
final class ConversationContinueEntry extends ContinueEntry {
  const ConversationContinueEntry(this.record);

  @override
  final ConversationRecord record;

  @override
  DateTime? get lastActiveAt => record.lastMessageAt ?? record.updatedAt;

  @override
  String get key => 'conversation:${record.id}';
}

/// 首页顶部的一屏摘要：继续入口、今日学习/复习活动与空库判断。
class NowHome {
  const NowHome({
    required this.continueEntries,
    required this.activity,
    this.libraryEmpty = false,
  });

  final List<ContinueEntry> continueEntries;
  final NowActivity activity;

  /// 题目、材料、讨论、事项、目标与学习记录都还没有时，今天页显示起步动作。
  final bool libraryEmpty;
}

/// 读取首页的继续入口与当前活动（ADR-0121：废除 `study_plan` 入口）。
///
/// 草稿、材料续读、最近讨论与今日活动在一次订阅里并行读回；任一相关表写入
/// 之后整屏重读一次，页面不再自己刷新。
class ContinueService {
  ContinueService({
    required this.conversations,
    required this.activity,
    required this.runtime,
    this.queries,
  });

  final ConversationRepository conversations;

  /// 草稿与材料续读的只读查询；测试或旧入口没有接线时只读最近讨论。
  final ContinueQueries? queries;

  /// 首页活动摘要的读法：到期题、今日时间条、快到期事项与累计时长。
  final Future<NowActivity> Function() activity;

  final ServiceRuntime runtime;

  /// 按编号读取当前讨论；记录不存在或已永久删除时返回空。
  Future<ConversationRecord?> conversation(String id) => conversations.byId(id);

  /// 当前数据代次：换库、恢复之后随之变化，页面据此判断读到的旧结果是否还可用。
  int get dataEpoch => runtime.dataEpoch;

  /// 首页摘要订阅：题目、作答、材料、讨论、目标、事项与学习记录都在表集合里。
  Stream<NowHome> watchHome({int limit = 3}) => runtime.watch(
    tables: ScreenTables.home,
    read: () => loadHome(limit: limit),
  );

  /// 读一次首页摘要：继续入口、当前活动与空库判断互不依赖，同时发出。
  Future<NowHome> loadHome({int limit = 3}) async {
    final queries = this.queries;
    final entriesFuture = load(limit: limit);
    final activityFuture = activity();
    final emptyFuture = queries == null
        ? Future<bool>.value(false)
        : queries.isLibraryEmpty();
    final (entries, current, empty) = await (
      entriesFuture,
      activityFuture,
      emptyFuture,
    ).wait;
    return NowHome(
      continueEntries: entries,
      activity: current,
      libraryEmpty: empty,
    );
  }

  /// 三类入口各读前 limit 条，合并后按最近时间取前 limit 条。
  ///
  /// 每一类只读前 limit 条：全局前 limit 名一定在自己这一类的前 limit 名里，
  /// 因此结果与读全库再排序相同，读取量只跟显示条数有关。
  Future<List<ContinueEntry>> load({int limit = 3}) async {
    if (limit <= 0) return const [];
    final queries = this.queries;
    final recordsFuture = conversations.recentlyActive(limit: limit);
    final draftsFuture = queries == null
        ? Future<List<ContinueDraft>>.value(const [])
        : queries.drafts(limit: limit);
    final materialsFuture = queries == null
        ? Future<List<ContinueMaterial>>.value(const [])
        : queries.continuedMaterials(limit: limit);
    final (records, drafts, materials) = await (
      recordsFuture,
      draftsFuture,
      materialsFuture,
    ).wait;
    final entries = <ContinueEntry>[
      for (final draft in drafts)
        DraftContinueEntry(
          attemptId: draft.attemptId,
          questionId: draft.questionId,
          title: draft.title,
          updatedAt: draft.updatedAt,
        ),
      for (final material in materials)
        MaterialContinueEntry(
          materialId: material.materialId,
          title: material.title,
          pageNo: material.pageNo,
          totalPages: material.totalPages,
          lastReadAt: material.updatedAt,
        ),
      for (final record in records) ConversationContinueEntry(record),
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
    final byKind = _kindOrder(left).compareTo(_kindOrder(right));
    if (byKind != 0) return byKind;
    return right.key.compareTo(left.key);
  }

  /// 同一时刻的排法：草稿最前，其次材料，最后讨论。
  static int _kindOrder(ContinueEntry entry) => switch (entry) {
    DraftContinueEntry() => 0,
    MaterialContinueEntry() => 1,
    ConversationContinueEntry() => 2,
  };
}
