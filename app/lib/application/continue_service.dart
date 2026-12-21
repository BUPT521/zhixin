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
  });

  /// 最近讨论，最多三条；没有时首屏整节隐藏。
  final List<ConversationRecord> recentDiscussions;

  /// 未完成的待办与到期复习题目。
  final NowActivity activity;

  /// 题目、材料、讨论、待办与课程都还没有时，首屏显示三条起步动作。
  final bool libraryEmpty;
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
  }) => ContinueService._(conversations, activity, runtime, queries);

  ContinueService._(
    this._conversations,
    this.activity,
    this._runtime,
    this.queries,
  );

  final ConversationRepository _conversations;

  /// 空库判断的只读查询；测试或旧入口没有接线时按非空库处理。
  final ContinueQueries? queries;

  /// 首屏待办摘要的读法：未完成的待办与到期复习题。
  final Future<NowActivity> Function() activity;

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

  /// 读一次首屏摘要：最近讨论、待办与空库判断互不依赖，同时发出。
  Future<NowHome> loadHome({int limit = 3}) async {
    final queries = this.queries;
    final recordsFuture = load(limit: limit);
    final activityFuture = activity();
    final emptyFuture = queries == null
        ? Future<bool>.value(false)
        : queries.isLibraryEmpty();
    final (records, current, empty) = await (
      recordsFuture,
      activityFuture,
      emptyFuture,
    ).wait;
    return NowHome(
      recentDiscussions: records,
      activity: current,
      libraryEmpty: empty,
    );
  }

  /// 最近讨论：按最后一条消息或更新时间倒序，只取前 [limit] 条。
  Future<List<ConversationRecord>> load({int limit = 3}) async {
    if (limit <= 0) return const [];
    return _conversations.recentlyActive(limit: limit);
  }
}
