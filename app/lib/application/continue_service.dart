import '../data/repository/continue_queries.dart';
import '../data/repository/conversation_repository.dart';
import '../domain/models/conversation.dart';
import '../domain/rules/read_visibility.dart';
import 'context_service.dart';
import 'screen_tables.dart';
import 'service_runtime.dart';

/// 对话首屏的一屏摘要：最近讨论、待办与到期题、空库判断。
class NowHome {
  const NowHome({
    this.recentDiscussions = const [],
    required this.activity,
    this.libraryEmpty = false,
    this.hasCompletedItems = false,
  });

  /// 最近讨论，最多三条；没有时首屏整节隐藏。
  final List<ConversationRecord> recentDiscussions;

  /// 未完成的待办与到期复习题目。
  final NowActivity activity;

  /// 题目、材料、讨论、待办与标签都还没有时，首屏显示三条起步动作。
  final bool libraryEmpty;

  /// 首屏只判断是否需要显示入口，展开后才读取已完成的待办。
  final bool hasCompletedItems;
}

/// 桌面小组件用的计数：只有数量与到期时刻，不含标题、正文与编号。
class DeskCounts {
  const DeskCounts({required this.todo, required this.dueAt});

  /// 全部未完成的人工待办，关联题进入复习期也保留原安排。
  final int todo;

  /// 已经到期与 [ContinueService.deskHorizon] 之内将要到期的复习时刻，升序。
  final List<DateTime> dueAt;
}

/// 读取对话首屏的最近讨论与待办（ADR-0121、ADR-0154 决定 1）。
///
/// 最近讨论与待办在一次订阅里并行读回；任一相关表写入之后整屏重读一次，
/// 页面不再自己刷新。不再混排材料续读与未提交草稿。
class ContinueService {
  factory ContinueService({
    required ConversationRepository conversations,
    required Future<NowActivity> Function() activity,
    required ServiceRuntime runtime,
    ContinueQueries? queries,
    Future<NowActivity> Function()? upcoming,
  }) => ContinueService._(conversations, activity, runtime, queries, upcoming);

  ContinueService._(
    this._conversations,
    this.activity,
    this._runtime,
    this.queries,
    this._upcoming,
  );

  final ConversationRepository _conversations;

  /// 空库判断的只读查询；测试或旧入口没有接线时按非空库处理。
  final ContinueQueries? queries;

  /// 首屏待办摘要的读法：未完成的待办与到期复习题。
  final Future<NowActivity> Function() activity;

  /// 与 [activity] 相同，另外带上 [deskHorizon] 之内将要到期的题。
  final Future<NowActivity> Function()? _upcoming;

  /// 桌面小组件往后看多久：应用一个月没有打开时计数不再增长。
  static const Duration deskHorizon = Duration(days: 30);

  final ServiceRuntime _runtime;

  /// 按编号读取当前讨论；记录不存在或已永久删除时返回空。
  Future<ConversationRecord?> conversation(String id) =>
      _conversations.byId(id);

  /// 当前数据代次：换库、恢复之后随之变化，页面据此判断读到的旧结果是否还可用。
  int get dataEpoch => _runtime.dataEpoch;

  /// 首屏摘要订阅：题目、讨论与待办都在表集合里。
  ///
  /// [visible] 是首屏所在页签的显隐：隐藏期间不再发起查询，切回来补读一次。
  Stream<NowHome> watchHome({int limit = 3, ReadVisibility? visible}) =>
      _runtime.watch(
        tables: ScreenTables.home,
        read: () => loadHome(limit: limit),
        visible: visible,
      );

  /// 桌面小组件的计数订阅：题目或待办写入之后重新给出。
  Stream<DeskCounts> watchDesk() => _runtime.watch(
    tables: const {'question', 'plan_item', 'link'},
    read: _loadDesk,
  );

  Future<DeskCounts> _loadDesk() async {
    final current = await (_upcoming ?? activity)();
    final rows = current.todoRows;
    return DeskCounts(
      todo: rows.where((row) => row.persistent).length,
      dueAt: [
        for (final row in rows)
          if (row.temporaryDue) ?row.dueAt,
      ]..sort(),
    );
  }

  /// 读一次首屏摘要：最近讨论、待办与空库判断互不依赖，同时发出。
  Future<NowHome> loadHome({int limit = 3}) async {
    final queries = this.queries;
    final recordsFuture = load(limit: limit);
    final activityFuture = activity();
    final (records, current, empty, hasCompleted) = await (
      recordsFuture,
      activityFuture,
      queries?.isLibraryEmpty() ?? Future.value(false),
      queries?.hasCompletedItems() ?? Future.value(false),
    ).wait;
    return NowHome(
      recentDiscussions: records,
      activity: current,
      libraryEmpty: empty,
      hasCompletedItems: hasCompleted,
    );
  }

  /// 最近讨论：按最后一条消息或更新时间倒序，只取前 [limit] 条。
  Future<List<ConversationRecord>> load({int limit = 3}) async {
    if (limit <= 0) return const [];
    return _conversations.recentlyActive(limit: limit);
  }
}
