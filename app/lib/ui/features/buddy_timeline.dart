import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show ScrollCacheExtent, ScrollDirection;
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../ai/llm_client.dart';
import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/chat_message_payload.dart' show ChatProposal;
import '../../domain/models/material.dart' show Citation;
import '../../domain/models/memory.dart' show Memory;
import '../../domain/models/question.dart' show Question;
import '../../domain/rules/discussion_search.dart' show MessageHighlight;
import '../shared/copy.dart';
import 'discussion_cards.dart';
import 'discussion_message.dart';
import '../shared/markdown_text.dart';
import '../shared/streaming_reply.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';

import '../../domain/rules/text.dart';

/// 折叠空白用的正则：预览每一行都要用，编译一次复用。
final RegExp _whitespace = RegExp(r'\s+');

/// 时间线里的一条内容。
///
/// 讨论页从记录消息生成，学习页从这次作答的帮助与最近讨论生成；两页的数据
/// 来源不同，共用的是同一套排列、记忆卡片、回执与失败说明。
sealed class BuddyTimelineEntry {
  const BuddyTimelineEntry();

  /// 这一条在时间线里的身份：新条目进入时按它判断是不是刚出现的，列表换位、
  /// 重新订阅与读取更早的讨论都不重播进入动画。
  Object get identity;
}

/// 一条讨论消息。
class BuddyMessageEntry extends BuddyTimelineEntry {
  const BuddyMessageEntry({required this.message});

  final ChatMessage message;

  @override
  Object get identity => identityOf(message.id);

  static String identityOf(String id) => 'message:$id';
}

/// 正在生成的讨论回答。
class BuddyStreamingEntry extends BuddyTimelineEntry {
  const BuddyStreamingEntry(
    this.text, {
    this.phase,
    this.settling,
    this.fadeBudget,
  });

  final FadeBudget? fadeBudget;

  final ValueListenable<String> text;
  final ValueListenable<AnswerPhase>? phase;
  final ValueListenable<bool>? settling;

  /// 一次生成只有一条流式回答，正文逐字变化时不再算作新条目。
  @override
  Object get identity => 'streaming';
}

/// 学习页这次求助的帮助：生成中显示流式正文，生成完显示已保存的正文。
class BuddyHelpEntry extends BuddyTimelineEntry {
  const BuddyHelpEntry({
    this.text,
    this.generating = false,
    required this.streaming,
    this.phase,
    this.settling,
  });

  final String? text;
  final bool generating;
  final ValueListenable<String> streaming;
  final ValueListenable<AnswerPhase>? phase;
  final ValueListenable<bool>? settling;

  /// 学习页同时最多只有一条帮助，换一条求助是同一块内容换正文。
  @override
  Object get identity => 'help';
}

/// 一条记忆卡片：待确认时可以记下或不记，已写入时可以撤销。
class BuddyMemoryEntry extends BuddyTimelineEntry {
  const BuddyMemoryEntry(this.item);

  final MemoryItemView item;

  @override
  Object get identity => 'memory:${item.itemId}';
}

/// 一条本版本不认识种类或状态的提案：只读展示，不提供操作按钮。
class BuddyUnsupportedProposalEntry extends BuddyTimelineEntry {
  const BuddyUnsupportedProposalEntry({
    required this.messageId,
    required this.index,
    required this.proposal,
  });

  final String messageId;
  final int index;
  final ChatProposal proposal;

  @override
  Object get identity =>
      'unsupported-proposal:$messageId:$index:${proposal.id}';
}

/// 一条批改给出的建议标签提案：讨论页只读展示，确认入口在题目页。
class BuddyTagProposalEntry extends BuddyTimelineEntry {
  const BuddyTagProposalEntry({
    required this.messageId,
    required this.index,
    required this.proposal,
  });

  final String messageId;
  final int index;
  final ChatProposal proposal;

  @override
  Object get identity => 'tag-proposal:$messageId:$index:${proposal.id}';
}

/// 一条还没有收入题库的题目提案；只有讨论里会出现。
class BuddyProposalEntry extends BuddyTimelineEntry {
  const BuddyProposalEntry(this.proposal);

  final PendingQuestionProposal proposal;

  @override
  Object get identity =>
      'proposal:${proposal.messageId}:${proposal.proposalId}:'
      '${proposal.draft.contentId}';
}

/// 同一条回答里识别出的题目提案合在一张提案卡里；部分收入时保留已收编的紧凑资产行。
class BuddyProposalGroupEntry extends BuddyTimelineEntry {
  const BuddyProposalGroupEntry(this.proposals, {this.acceptedRows = const []});

  final List<PendingQuestionProposal> proposals;
  final List<AcceptedProposalAsset> acceptedRows;

  // 改题干和移除题图只更新原卡，题组成员变更时才换卡。
  @override
  Object get identity =>
      'proposals:${proposals.map((p) => '${p.messageId}:${p.proposalId}').join(',')}';
}

/// 一条曾收进题库但原题事后已被删除的记录行。
class BuddyDeletedQuestionEntry extends BuddyTimelineEntry {
  const BuddyDeletedQuestionEntry({
    required this.messageId,
    required this.proposalId,
    required this.stem,
  });

  final String messageId;
  final String proposalId;
  final String stem;

  @override
  Object get identity => 'deleted-question:$messageId:$proposalId';
}

/// 一条已经关联到讨论的题目：在消息流里用题目卡呈现，点“去作答”整页进入。
class BuddyQuestionEntry extends BuddyTimelineEntry {
  const BuddyQuestionEntry(this.question);

  final Question question;

  @override
  Object get identity => 'question:${question.id}';
}

/// 本次回答实际写入的改动，每条都可以单独撤销。
class BuddyChangesEntry extends BuddyTimelineEntry {
  const BuddyChangesEntry(this.changes);

  final List<AppliedChange> changes;

  @override
  Object get identity =>
      'changes:${changes.map((change) => change.receiptId).join(',')}';
}

/// 本机提问只在讨论末尾保留一个操作，登录成功后可在原处重试。
class BuddyQuestionActionEntry extends BuddyTimelineEntry {
  const BuddyQuestionActionEntry({required this.action});

  final Widget action;

  @override
  Object get identity => 'question-action';
}

/// 一段说明：这一轮没有完成什么、已经保留了什么，以及可以怎么继续。
///
/// [failed] 为真表示失败，用错误样式并可以带重试；为假表示一次操作的说明，
/// 例如回答被截断或本次跳过了哪些记忆，用同一行小字，不再画成错误。
class BuddyNoticeEntry extends BuddyTimelineEntry {
  const BuddyNoticeEntry({
    required this.message,
    this.actions = const [],
    this.failed = true,
  });

  final String message;
  final List<Widget> actions;
  final bool failed;

  @override
  Object get identity => 'notice:$message';
}

/// 页面交给时间线的数据与操作。
///
/// 讨论页把记录里的消息、建议与回执填进来，学习页把未提交尝试上的帮助、
/// 记忆建议与最近讨论填进来；两页只需要实现取数与操作转发，排列与卡片样式
/// 由 [BuddyTimeline] 统一负责。
abstract class BuddyTimelineAdapter {
  /// 从旧到新的条目；[BuddyTimeline] 会按页面类型决定正向或倒序排列。
  List<BuddyTimelineEntry> get entries;

  /// 空时间线的说明；学习页始终有原题与草稿，不需要。
  Widget? get emptyState => null;

  /// 讨论页是一列可倒序滚动的消息，学习页是页面里的普通一列。
  bool get scrollable => false;

  bool get hasOlder => false;
  bool get loadingOlder => false;
  Future<void> loadOlder() async {}
  ScrollController? get controller => null;

  /// 讨论消息里的图片按应用私有目录解析。
  String imagePath(String stored);

  /// 查找只改变一处高亮，单独通知对应的消息。学习页不订阅。
  Listenable? get highlightChanges => null;
  String? get highlightedMessageId => null;
  MessageHighlight? get highlightedPhrase => null;

  /// 当前一处消息的定位键；只有正在查找时需要，跳转靠它滚到屏幕外的那一条。
  Key? messageKey(String messageId) => null;

  /// 生成中的回答保存成消息后，沿用回答原来的定位键；页面据此更新自己记下的
  /// 键，之后按消息编号定位时拿到的是同一个。
  void adoptMessageKey(String messageId, GlobalKey key) {}

  /// 查找时完整排版已加载的长消息，避免定位之后正文继续展开。
  bool get revealAll => false;

  /// 底部悬浮输入条占用的高度，注入滚动容器底部留白让最新消息完整露在输入条上方。
  ValueListenable<double>? get bottomClearance => null;

  /// 打开引用对应的材料原文；学习页的摘要不显示引用。
  void openCitation(Citation citation) {}

  /// 把一条消息转存成笔记；为空时消息下方不显示这个入口，学习页不实现。
  ValueChanged<ChatMessage>? get onSaveAsNote => null;

  /// 把一条用户消息收入题库并进入作答；为空时消息下方不显示这个入口，学习页不实现。
  ValueChanged<ChatMessage>? get onAddToQuestion => null;

  /// 这条消息的转存笔记是否仍然有效；回执撤销之后按钮恢复成“转存为笔记”。
  bool isNoteSaved(ChatMessage message) => false;

  /// 这条用户消息是否已经收入题库。
  bool isQuestionSaved(ChatMessage message) => false;

  /// 提案引用到的材料主键到标题的映射。
  Map<String, String> get materialTitles => const {};

  /// 编辑超长记忆后再记下；为空时超长记忆按钮禁用。
  void Function(MemoryItemView item)? get onEditMemory => null;

  /// 命中相似旧记忆时合并到已有条目；为空时不显示合并入口。
  void Function(MemoryItemView item, Memory target)? get onMergeMemory => null;

  /// 从一条题目提案移除误挂的照片；为空时不显示移除入口。
  void Function(PendingQuestionProposal proposal, String imageHash)?
  get onRemoveProposalImage => null;

  void acceptMemory(MemoryItemView item);
  void dismissMemory(MemoryItemView item);
  void undoMemory(MemoryItemView item);

  /// 提案操作回调；只读时间线适配器无需覆写。
  void acceptProposal(PendingQuestionProposal proposal) {}
  void deferProposal(PendingQuestionProposal proposal) {}
  void editProposalStem(PendingQuestionProposal proposal) {}
  Future<void> regroupQuestions(List<PendingQuestionProposal> items) async {}

  /// 把提案追加到已有题目；只有讨论页实现，学习页的摘要不出现提案卡。
  void appendProposal(PendingQuestionProposal proposal) {}

  /// 提案卡一次提交多道题；默认逐条转发给 [acceptProposal]，已有实现无需改动。
  Future<void> acceptProposals(List<PendingQuestionProposal> proposals) async {
    for (final proposal in proposals) {
      acceptProposal(proposal);
    }
  }

  /// 点题目卡的“去作答”：整页进入题目页。
  void openQuestion(Question question) {}

  /// 题目卡菜单：以这道题新建一条待办。
  void createItemForQuestion(Question question) {}

  void undoChange(AppliedChange change) {}
}

/// 讨论与学习页共用的时间线。
///
/// 讨论页给出完整消息与倒序滚动，学习页给出帮助、记忆、回执与最近讨论；
/// 两页原先各写一遍条目拼接、记忆卡片操作与失败说明，改一处时另一处容易
/// 漏掉。现在由这里统一排列，页面只通过 [BuddyTimelineAdapter] 提供数据与
/// 操作。
///
/// 追加到末尾的新条目淡入并上移几个像素，旧条目与读取更早的讨论不重播：
/// 条目按 [BuddyTimelineEntry.identity] 判断是不是本次新出现的，倒序列表据此
/// 给每条稳定的 key，换位时元素跟着条目走，动画不会挂到别的消息上。
class BuddyTimeline extends StatefulWidget {
  const BuddyTimeline({super.key, required this.adapter});

  final BuddyTimelineAdapter adapter;

  @override
  BuddyTimelineState createState() => BuddyTimelineState();
}

class BuddyTimelineState extends State<BuddyTimeline> {
  Map<Object, int> _indices = const {};
  final _origin = ValueNotifier<Object?>(null);

  Object? _readingOrigin;

  /// 临时查词前记住当前列表的起点。滚动距离只在同一个起点下可复用。
  void rememberReadingOrigin() => _readingOrigin = _origin.value;

  void restoreReadingOrigin() {
    _origin.value = _readingOrigin;
    _readingOrigin = null;
  }

  /// 跨屏定位从原句向两侧按需排版，普通阅读仍从最新消息开始。
  bool startAtMessage(String id) {
    final key = _successors[id]?.$1 ?? BuddyMessageEntry.identityOf(id);
    final index = _indices[key];
    if (index == null) return false;
    final next = index == 0 ? null : key;
    if (_origin.value == next) {
      widget.adapter.controller?.jumpTo(0);
    } else {
      _origin.value = next;
    }
    return true;
  }

  bool startAtEnd() {
    if (_origin.value == null) return false;
    _origin.value = null;
    return true;
  }

  /// 已经出现过的条目身份；第一次拿到的整屏内容不算新条目。
  final Set<Object> _seen = {};
  final Set<String> _settledFromStreaming = {};
  bool _hadContent = false;
  bool _hadStreaming = false;

  /// 播过进入动画的条目身份。之后重建仍要保留同一层淡入组件，换成别的外层
  /// 会让整条内容卸载重建；其余条目不套淡入，少一层控制器与重绘边界。
  final Set<Object> _animated = {};

  /// 生成中回答在列表里的键与消息键。收尾时保存后的消息沿用这两个键，在同一
  /// 个列表位置原地更新，已经排好版的正文不卸载、不重排；之后这条消息一直用
  /// 它们，换键同样会让整条回答重建。
  int _replySerial = 0;
  Object? _streamListKey;
  GlobalKey? _streamMessageKey;
  final Map<String, (Object, GlobalKey)> _successors = {};

  /// 讨论列表里留住已经排好版的长消息，来回滑动时不必反复重建与排版。
  final _KeepAliveBudget _keepAlive = _KeepAliveBudget(limit: 8);

  /// 本次需要播进入动画的条目身份。
  ///
  /// 只认追加在最后一条已知条目之后的条目：读取更早的讨论把条目插在前面，
  /// 重新订阅换掉整屏内容时都找不到上一个已知位置，因此不播。
  Set<Object> _freshOf(List<BuddyTimelineEntry> entries) {
    final identities = [for (final entry in entries) entry.identity];
    final streamingNow = identities.contains('streaming');
    if (_hadStreaming && !streamingNow) {
      // 流式回答收尾时，同一条回答换成保存后的消息：正文不再从透明开始，并
      // 接过回答的列表键与消息键。题目卡等已见过的条目可能排在它后面，所以
      // 不按位置判断，只认这一次新出现的回答。
      BuddyMessageEntry? successor;
      for (final entry in entries) {
        if (entry is BuddyMessageEntry &&
            entry.message.role == MessageRole.assistant &&
            !_seen.contains(entry.identity)) {
          _settledFromStreaming.add(entry.message.id);
          successor = entry;
        }
      }
      final listKey = _streamListKey;
      final messageKey = _streamMessageKey;
      if (successor != null && listKey != null && messageKey != null) {
        final id = successor.message.id;
        _successors[id] = (listKey, messageKey);
        widget.adapter.adoptMessageKey(id, messageKey);
      }
      _streamListKey = null;
      _streamMessageKey = null;
    }
    if (streamingNow && _streamListKey == null) {
      _streamListKey = ('reply', ++_replySerial);
      _streamMessageKey = GlobalKey();
    }
    final fresh = <Object>{};
    if (_hadContent && identities.isNotEmpty) {
      var lastKnown = -1;
      for (var index = 0; index < identities.length; index++) {
        if (_seen.contains(identities[index])) lastKnown = index;
      }
      if (lastKnown >= 0) {
        for (var index = lastKnown + 1; index < identities.length; index++) {
          final entry = entries[index];
          if (entry is BuddyMessageEntry &&
              _settledFromStreaming.contains(entry.message.id)) {
            continue;
          }
          fresh.add(identities[index]);
          _animated.add(_listKeyOf(entry));
        }
      }
    }
    _seen.addAll(identities);
    if (entries.isNotEmpty) _hadContent = true;
    _hadStreaming = streamingNow;
    return fresh;
  }

  /// 条目在列表里的键：生成中的回答与接替它的消息共用一个，其余按身份。
  Object _listKeyOf(BuddyTimelineEntry entry) => switch (entry) {
    BuddyStreamingEntry() => _streamListKey ?? entry.identity,
    BuddyMessageEntry(:final message) =>
      _successors[message.id]?.$1 ?? entry.identity,
    _ => entry.identity,
  };

  @override
  Widget build(BuildContext context) {
    final adapter = widget.adapter;
    final entries = adapter.entries;
    final fresh = _freshOf(entries);
    if (adapter.scrollable) {
      final list = _scrolling(context, entries, fresh);
      final changes = adapter.highlightChanges;
      if (changes == null) return list;
      return ListenableBuilder(
        listenable: changes,
        builder: (context, child) => _TimelineHighlight(
          id: adapter.highlightedMessageId,
          phrase: adapter.highlightedPhrase,
          child: child!,
        ),
        child: list,
      );
    }
    if (entries.isEmpty) return adapter.emptyState ?? const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [for (final entry in entries) _entryView(entry, fresh)],
    );
  }

  @override
  void dispose() {
    _origin.dispose();
    _keepAlive.clear();
    super.dispose();
  }

  Widget _entryView(
    BuddyTimelineEntry entry,
    Set<Object> fresh, {
    bool progressive = false,
  }) {
    final identity = entry.identity;
    final listKey = _listKeyOf(entry);
    final messageId = entry is BuddyMessageEntry ? entry.message.id : null;
    Widget child = BuddyTimelineEntryView(
      adapter: widget.adapter,
      entry: entry,
      justSettled:
          messageId != null && _settledFromStreaming.contains(messageId),
      messageKey: messageId != null
          ? _successors[messageId]?.$2
          : entry is BuddyStreamingEntry
          ? _streamMessageKey
          : null,
      progressive: progressive,
    );
    // 生成中的回答也套同一层，收尾换成保存后的消息时层级不变。
    if (widget.adapter.scrollable &&
        (entry is BuddyMessageEntry || entry is BuddyStreamingEntry)) {
      child = _KeepAliveSlot(
        budget: _keepAlive,
        // 短消息重建很快，只留住排版成本高的长消息，限制常驻的内存。
        eligible:
            entry is BuddyMessageEntry && entry.message.content.length >= 400,
        child: child,
      );
    }
    final key = ValueKey<Object>(listKey);
    if (!_animated.contains(listKey)) {
      return KeyedSubtree(key: key, child: child);
    }
    return FadeIn(key: key, playOnInit: fresh.contains(identity), child: child);
  }

  /// 列表正在向较早的消息滚动，或者刚打开停在最新处：这时新建的条目都在
  /// 读者上方、以底边为锚，长回答可以先排最后几段再向上补齐。
  bool _buildsAboveReader(BuildContext context) {
    if (widget.adapter.revealAll) return false;
    // 切回普通阅读的这一帧，旧视口还没卸载，只读当前消息所属的视口。
    final position = Scrollable.maybeOf(context)?.position;
    if (position == null) return false;
    return switch (position.userScrollDirection) {
      ScrollDirection.reverse => true,
      ScrollDirection.idle => position.pixels <= 0.5,
      ScrollDirection.forward => false,
    };
  }

  Widget _scrolling(
    BuildContext context,
    List<BuddyTimelineEntry> entries,
    Set<Object> fresh,
  ) {
    final adapter = widget.adapter;
    final clearance = adapter.bottomClearance;
    // 倒序列表按条目反着取，这里把身份映射到它当前所在的列表位置，条目插入
    // 或读取更早的一页之后，已经有元素的 key 能跟着条目移动而不是重建。
    final indices = <Object, int>{
      for (var index = 0; index < entries.length; index++)
        _listKeyOf(entries[index]): entries.length - 1 - index,
    };
    // 从学习库或题目打开旧消息时，第一屏直接排原句，避免先闪过讨论末尾。
    final initial = adapter.highlightedMessageId;
    if (_indices.isEmpty && initial != null) {
      final key = BuddyMessageEntry.identityOf(initial);
      if ((indices[key] ?? 0) > 0) _origin.value = key;
    }
    _indices = indices;
    // 输入条换行、附件展开时只有底部留白变化。复用同一个 delegate，
    // 让 SliverList 保留视口里已经构建好的消息和选择区。
    SliverChildBuilderDelegate range(int start, int step, int count) =>
        SliverChildBuilderDelegate(
          (context, local) {
            final index = start + step * local;
            if (index == entries.length) return _olderFooter(context);
            final entry = entries[entries.length - 1 - index];
            // 条目在布局时才按需建出，这里读到的是此刻的滚动方向。
            return _entryView(
              entry,
              fresh,
              progressive:
                  step > 0 &&
                  !fresh.contains(entry.identity) &&
                  _buildsAboveReader(context),
            );
          },
          childCount: count,
          findChildIndexCallback: (key) {
            final index = key is ValueKey<Object> ? indices[key.value] : null;
            if (index == null) return null;
            final local = (index - start) * step;
            return local >= 0 && local < count ? local : null;
          },
        );
    final count = entries.length + (adapter.hasOlder ? 1 : 0);
    Widget withClearance(Widget Function(double) content) {
      if (clearance == null) return content(0);
      return ValueListenableBuilder<double>(
        valueListenable: clearance,
        builder: (context, bottom, _) => content(bottom),
      );
    }

    if (entries.isEmpty) {
      return withClearance((bottom) {
        final empty = adapter.emptyState ?? const SizedBox.shrink();
        return bottom > 0
            ? Padding(
                padding: EdgeInsets.only(bottom: bottom),
                child: empty,
              )
            : empty;
      });
    }
    final space = context.zhixin.space;
    final delegate = range(0, 1, count);
    return ValueListenableBuilder<Object?>(
      valueListenable: _origin,
      builder: (context, origin, _) {
        final pivot = indices[origin];
        if (pivot != null) {
          // 视口原点在命中行的上沿。较新消息由此向下排，较早消息向上排，
          // 相隔很远的两处之间不必为了计算高度而构建每条消息。
          const center = ValueKey('discussion-earlier');
          final newer = range(pivot, -1, pivot + 1);
          final older = range(pivot + 1, 1, count - pivot - 1);
          return withClearance(
            (bottom) => CustomScrollView(
              key: ValueKey(origin),
              controller: adapter.controller,
              dragStartBehavior: pageDragStartBehavior,
              reverse: true,
              center: center,
              anchor: pivot == count - 1 ? 1 : .6,
              // 连续定位时只预排视口两边的一小段，用户仍能直接向两边滚动。
              scrollCacheExtent: const ScrollCacheExtent.viewport(.15),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.only(bottom: space.md + bottom),
                  sliver: SliverList(delegate: newer),
                ),
                SliverPadding(
                  key: center,
                  padding: EdgeInsets.only(top: space.md),
                  sliver: SliverList(delegate: older),
                ),
              ],
            ),
          );
        }
        return withClearance(
          (bottom) => ListView.custom(
            controller: adapter.controller,
            dragStartBehavior: pageDragStartBehavior,
            // 倒序列表把最新一条放在偏移 0，打开长讨论时直接落在底部。
            reverse: true,
            // 滑动聊天记录时交互式收起键盘，贴合 iOS 消息流体验。
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: EdgeInsets.fromLTRB(0, space.md, 0, space.md + bottom),
            childrenDelegate: delegate,
          ),
        );
      },
    );
  }

  Widget _olderFooter(BuildContext context) {
    return Center(
      child: Padding(
        padding: EdgeInsets.all(context.zhixin.space.md),
        child: widget.adapter.loadingOlder
            ? const forui.FCircularProgress(size: .sm)
            : forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: widget.adapter.loadOlder,
                child: const Text('读取较早讨论'),
              ),
      ),
    );
  }
}

/// 消息按自己的编号订阅，切换命中不重新组装整条讨论与列表索引。
class _TimelineHighlight extends InheritedModel<String> {
  const _TimelineHighlight({
    required this.id,
    required this.phrase,
    required super.child,
  });

  final String? id;
  final MessageHighlight? phrase;

  static _TimelineHighlight? forMessage(BuildContext context, String id) {
    final mark = InheritedModel.inheritFrom<_TimelineHighlight>(
      context,
      aspect: id,
    );
    return mark?.id == id ? mark : null;
  }

  @override
  bool updateShouldNotify(_TimelineHighlight oldWidget) =>
      oldWidget.id != id || oldWidget.phrase != phrase;

  @override
  bool updateShouldNotifyDependent(
    _TimelineHighlight oldWidget,
    Set<String> dependencies,
  ) => dependencies.contains(oldWidget.id) || dependencies.contains(id);
}

/// 时间线里的一条内容。
///
/// 讨论页由 [BuddyTimeline] 把它铺进滚动列表；学习页把它直接作为页面列表的
/// 一项，于是帮助、记忆与说明各自只在自己滚到附近时才建树，一次全建出来
/// 的只有当前视口里的几条。
class BuddyTimelineEntryView extends StatelessWidget {
  const BuddyTimelineEntryView({
    super.key,
    required this.adapter,
    required this.entry,
    this.justSettled = false,
    this.messageKey,
    this.progressive = false,
  });

  final BuddyTimelineAdapter adapter;
  final BuddyTimelineEntry entry;
  final bool justSettled;

  /// 生成中的回答与接替它的消息共用的消息键；为空时按 [adapter] 给的键。
  final GlobalKey? messageKey;

  /// 消息正文第一次挂载时从最后几段排起，见 [MarkdownText.progressive]。
  final bool progressive;

  @override
  Widget build(BuildContext context) {
    final space = context.zhixin.space;
    final mark = switch (entry) {
      BuddyMessageEntry(:final message) when adapter.highlightChanges != null =>
        _TimelineHighlight.forMessage(context, message.id),
      _ => null,
    };
    return switch (entry) {
      BuddyMessageEntry(:final message) => Padding(
        padding: EdgeInsets.symmetric(horizontal: space.page),
        child: DiscussionMessage(
          key: messageKey ?? adapter.messageKey(message.id),
          message: message,
          imagePath: adapter.imagePath,
          highlighted: mark != null,
          highlight: mark?.phrase,
          justSettled: justSettled,
          progressive: progressive,
          onOpenCitation: adapter.openCitation,
          onSaveAsNote: adapter.onSaveAsNote,
          onAddToQuestion: adapter.onAddToQuestion,
          noteSaved: adapter.isNoteSaved(message),
          questionSaved: adapter.isQuestionSaved(message),
        ),
      ),
      BuddyStreamingEntry(
        :final text,
        :final phase,
        :final settling,
        :final fadeBudget,
      ) =>
        Padding(
          padding: EdgeInsets.symmetric(horizontal: space.page),
          child: DiscussionMessage.live(
            key: messageKey,
            imagePath: adapter.imagePath,
            live: LiveReply(
              text: text,
              phase: phase,
              settling: settling,
              fadeBudget: fadeBudget,
            ),
          ),
        ),
      BuddyHelpEntry help => _helpCard(context, help),
      BuddyMemoryEntry(:final item) => Padding(
        padding: EdgeInsets.only(top: adapter.scrollable ? 0 : space.sm),
        child: MemoryCard(
          item: item,
          onAccept: () => adapter.acceptMemory(item),
          onDismiss: () => adapter.dismissMemory(item),
          onUndo: () => adapter.undoMemory(item),
          onEdit: adapter.onEditMemory == null
              ? null
              : () => adapter.onEditMemory!(item),
          onMerge: adapter.onMergeMemory == null
              ? null
              : (target) => adapter.onMergeMemory!(item, target),
        ),
      ),
      BuddyUnsupportedProposalEntry(:final proposal) => UnsupportedProposalCard(
        proposal: proposal,
      ),
      BuddyTagProposalEntry(:final proposal) => TagProposalCard(
        proposal: proposal,
      ),
      BuddyProposalEntry(:final proposal) => QuestionProposalCard(
        proposals: [proposal],
        imagePath: adapter.imagePath,
        materialTitles: adapter.materialTitles,
        onRemoveImage: adapter.onRemoveProposalImage,
        onAccept: adapter.acceptProposals,
        onRegroup: adapter.regroupQuestions,
        onEditStem: adapter.editProposalStem,
        onDefer: adapter.deferProposal,
        onAppend: adapter.appendProposal,
      ),
      BuddyProposalGroupEntry(:final proposals, :final acceptedRows) =>
        QuestionProposalCard(
          proposals: proposals,
          acceptedRows: acceptedRows,
          onOpenAccepted: adapter.openQuestion,
          imagePath: adapter.imagePath,
          materialTitles: adapter.materialTitles,
          onRemoveImage: adapter.onRemoveProposalImage,
          onAccept: adapter.acceptProposals,
          onRegroup: adapter.regroupQuestions,
          onEditStem: adapter.editProposalStem,
          onDefer: adapter.deferProposal,
          onAppend: adapter.appendProposal,
        ),
      BuddyDeletedQuestionEntry(:final stem) => DeletedQuestionRow(stem: stem),
      BuddyQuestionEntry(:final question) => QuestionCard(
        stem: question.displayTitle,
        mastery: question.mastery,
        imagePaths: [
          for (final hash in question.imageHashes) adapter.imagePath(hash),
        ],
        onAnswer: () => adapter.openQuestion(question),
        onCreateItem: () => adapter.createItemForQuestion(question),
      ),
      BuddyChangesEntry(:final changes) => ChangeReceiptCard(
        changes: changes,
        onUndo: adapter.undoChange,
      ),
      BuddyQuestionActionEntry(:final action) => Padding(
        padding: EdgeInsets.symmetric(
          horizontal: space.page,
          vertical: space.sm,
        ),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: action,
        ),
      ),
      BuddyNoticeEntry(:final message, :final actions, :final failed) =>
        Padding(
          padding: adapter.scrollable
              ? EdgeInsets.fromLTRB(
                  space.page,
                  space.tight,
                  space.page,
                  space.xs,
                )
              : EdgeInsets.only(top: space.sm),
          child: InlineNotice(
            message: message,
            actions: actions,
            margin: EdgeInsets.zero,
            tone: failed ? NoticeTone.failure : NoticeTone.info,
          ),
        ),
    };
  }
}

/// 讨论列表里常驻的长消息名额。
///
/// 滑出视口的消息默认随列表回收，滑回来要重新构建、排版并注册选择区；来回
/// 翻看时每次都在同一帧里付这笔成本。这里按最近使用留住少量长消息，超出
/// 名额时放掉最久没有建过的那条。
class _KeepAliveBudget {
  _KeepAliveBudget({required this.limit});

  final int limit;
  final Set<_KeepAliveSlotState> _held = <_KeepAliveSlotState>{};

  /// 这条消息刚建过：排到最新，超出名额时放掉最旧的。
  void touch(_KeepAliveSlotState slot) {
    _held.remove(slot);
    _held.add(slot);
    while (_held.length > limit) {
      final oldest = _held.first;
      _held.remove(oldest);
      oldest._release();
    }
  }

  void forget(_KeepAliveSlotState slot) => _held.remove(slot);

  void clear() => _held.clear();
}

class _KeepAliveSlot extends StatefulWidget {
  const _KeepAliveSlot({
    required this.budget,
    required this.eligible,
    required this.child,
  });

  final _KeepAliveBudget budget;
  final bool eligible;
  final Widget child;

  @override
  State<_KeepAliveSlot> createState() => _KeepAliveSlotState();
}

class _KeepAliveSlotState extends State<_KeepAliveSlot>
    with AutomaticKeepAliveClientMixin {
  bool _keep = false;
  bool _touchScheduled = false;

  @override
  bool get wantKeepAlive => _keep;

  void _release() {
    if (!_keep || !mounted) return;
    _keep = false;
    updateKeepAlive();
  }

  /// 帧末再记一次使用。跳转或快速翻页时，列表要把途经的消息逐条建出来量
  /// 高度，量完就在同一帧里回收；这些读者没看到的消息不该挤掉真正看过的。
  void _scheduleTouch() {
    if (_touchScheduled) return;
    _touchScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _touchScheduled = false;
      if (!mounted || !widget.eligible) return;
      final wasKept = _keep;
      _keep = true;
      widget.budget.touch(this);
      if (!wasKept) updateKeepAlive();
    }, debugLabel: 'BuddyTimeline.keepAlive');
  }

  @override
  void dispose() {
    widget.budget.forget(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.eligible) {
      _scheduleTouch();
    } else if (_keep) {
      _keep = false;
      widget.budget.forget(this);
      updateKeepAlive();
    }
    super.build(context);
    return widget.child;
  }
}

/// 学习页的帮助卡：一次求助开始生成时淡入并上移几个像素。
///
/// 帮助卡在页面里按位置复用，元素可能被别的条目借去，挂载即播会在换位时重播，
/// 所以只在 [active] 由假变真时播一次；生成结束换成整段正文时不再动，系统要求
/// 减少动态效果时直接到终态。
class _HelpReveal extends StatefulWidget {
  const _HelpReveal({required this.active, required this.child});

  /// 这一次求助是否正在生成。
  final bool active;
  final Widget child;

  @override
  State<_HelpReveal> createState() => _HelpRevealState();
}

class _HelpRevealState extends State<_HelpReveal>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    value: 1,
  );
  late final CurvedAnimation _fade = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().enter,
  );
  late final CurvedAnimation _move = CurvedAnimation(
    parent: _controller,
    curve: const ZhixinMotion().move,
  );
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    if (widget.active) _play();
  }

  @override
  void didUpdateWidget(covariant _HelpReveal oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.active && widget.active) _play();
  }

  void _play() {
    const motion = ZhixinMotion();
    final duration = context.motionOf(motion.standard);
    if (duration == Duration.zero) {
      _controller.value = 1;
      return;
    }
    _controller.duration = duration;
    _controller.forward(from: 0);
  }

  @override
  void dispose() {
    _move.dispose();
    _fade.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const motion = ZhixinMotion();
    final content = RepaintBoundary(child: widget.child);
    return AnimatedBuilder(
      animation: _move,
      builder: (context, child) => Transform.translate(
        offset: Offset(0, (1 - _move.value) * motion.rise),
        child: child,
      ),
      child: FadeTransition(opacity: _fade, child: content),
    );
  }
}

/// 学习页的帮助卡：生成中显示流式正文，生成完显示这一次保存的正文。
///
/// 与回答、记忆、建议共用 [DiscussionCard]，帮助不再单独用提醒色底——这个
/// 颜色只表示草稿与优先这类需要留意的状态。
Widget _helpCard(BuildContext context, BuddyHelpEntry entry) {
  if (!entry.generating && (entry.text?.trim().isEmpty ?? true)) {
    return const SizedBox.shrink();
  }
  return _HelpCard(entry: entry);
}

class _HelpCard extends StatefulWidget {
  const _HelpCard({required this.entry});

  final BuddyHelpEntry entry;

  @override
  State<_HelpCard> createState() => _HelpCardState();
}

class _HelpCardState extends State<_HelpCard> {
  final GlobalKey _bodyKey = GlobalKey();
  late bool _hasText = _checkHasText();

  bool _checkHasText() =>
      widget.entry.generating && widget.entry.streaming.value.trim().isNotEmpty;

  @override
  void initState() {
    super.initState();
    if (widget.entry.generating) {
      widget.entry.streaming.addListener(_onStreamingChanged);
    }
  }

  @override
  void didUpdateWidget(covariant _HelpCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldEntry = oldWidget.entry;
    final newEntry = widget.entry;
    if (oldEntry.streaming != newEntry.streaming ||
        oldEntry.generating != newEntry.generating) {
      if (oldEntry.generating) {
        oldEntry.streaming.removeListener(_onStreamingChanged);
      }
      _hasText = _checkHasText();
      if (newEntry.generating) {
        newEntry.streaming.addListener(_onStreamingChanged);
      }
    }
  }

  void _onStreamingChanged() {
    if (!widget.entry.generating) return;
    final value = widget.entry.streaming.value;
    if (_hasText) {
      // 流式期间文本只增不减；仅在清空复位时解除锁存，避免每块重扫整段正文。
      if (value.isEmpty) setState(() => _hasText = false);
      return;
    }
    if (value.trim().isNotEmpty) {
      setState(() => _hasText = true);
    }
  }

  @override
  void dispose() {
    if (widget.entry.generating) {
      widget.entry.streaming.removeListener(_onStreamingChanged);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final entry = widget.entry;
    final theme = context.zhixin;
    return _HelpReveal(
      active: entry.generating,
      child: DiscussionCard(
        margin: EdgeInsets.only(top: theme.space.md),
        icon: FLucideIcons.lightbulb,
        title: '搭子的帮助',
        status: entry.generating && _hasText ? '正在生成' : null,
        animateSize: !entry.generating,
        children: [
          _HelpReplyBody(
            key: _bodyKey,
            generating: entry.generating,
            text: entry.text,
            streaming: entry.streaming,
            phase: entry.phase,
            settling: entry.settling,
          ),
        ],
      ),
    );
  }
}

/// 帮助卡正文：生成中与完成后使用同一层 [MarkdownText]，收尾时已排好的段落
/// 留在原地，不随状态切换卸载重建。
class _HelpReplyBody extends StatefulWidget {
  const _HelpReplyBody({
    super.key,
    required this.generating,
    required this.streaming,
    this.text,
    this.phase,
    this.settling,
  });

  final bool generating;
  final String? text;
  final ValueListenable<String> streaming;
  final ValueListenable<AnswerPhase>? phase;
  final ValueListenable<bool>? settling;

  @override
  State<_HelpReplyBody> createState() => _HelpReplyBodyState();
}

class _HelpReplyBodyState extends State<_HelpReplyBody> {
  bool _sawEmpty = false;
  late Listenable _merged = _buildMerged();

  Listenable _buildMerged() =>
      Listenable.merge([widget.streaming, ?widget.phase, ?widget.settling]);

  @override
  void initState() {
    super.initState();
    _sawEmpty = widget.generating && widget.streaming.value.trim().isEmpty;
  }

  @override
  void didUpdateWidget(covariant _HelpReplyBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streaming != widget.streaming ||
        oldWidget.phase != widget.phase ||
        oldWidget.settling != widget.settling) {
      _merged = _buildMerged();
    }
    if (widget.generating && widget.streaming.value.trim().isEmpty) {
      _sawEmpty = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _merged,
      builder: (context, _) {
        final Widget markdown;
        if (widget.generating) {
          final text = widget.streaming.value;
          final phase = widget.phase?.value;
          if (text.trim().isEmpty) {
            return StreamingWaitingIndicator(
              label: phase == null ? '正在生成' : answerPhaseLabel(phase),
            );
          }
          markdown = MarkdownText(
            text,
            streaming: true,
            large: true,
            phase: phase,
            settling: widget.settling?.value ?? false,
          );
        } else {
          markdown = MarkdownText(widget.text ?? '', large: true);
        }
        return _sawEmpty ? FadeIn(rise: false, child: markdown) : markdown;
      },
    );
  }
}

/// 学习页底部的一条讨论摘要：只显示前两行，完整讨论另开。
class ChatMessagePreview extends StatelessWidget {
  const ChatMessagePreview({super.key, required this.message});

  final ChatMessage message;

  @override
  Widget build(BuildContext context) {
    final text = message.content.replaceAll(_whitespace, ' ').trim();
    final preview = text.isEmpty
        ? (message.hasImages ? '[图片]' : '[空消息]')
        : truncateCodePoints(text, 80);
    return Padding(
      padding: EdgeInsets.only(top: context.zhixin.space.xs),
      child: Text(
        '${_roleLabel(message.role)}：$preview',
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: context.zhixin.text.bodySmall,
      ),
    );
  }

  String _roleLabel(MessageRole role) => switch (role) {
    MessageRole.user => '你',
    MessageRole.assistant => buddyName,
    MessageRole.unknown => '系统',
  };
}
