import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../ai/llm_client.dart';
import '../app_scope.dart';
import '../application/answer_outcome.dart';
import '../application/buddy_actions.dart';
import '../application/discussion_service.dart';
import '../application/memory_view.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/conversation.dart';
import '../domain/models/material.dart' show Citation;
import '../domain/models/study.dart';
import '../domain/rules/notices.dart';
import 'answer_notice.dart';
import 'buddy_flows.dart';
import 'buddy_timeline.dart';
import 'capture_entry.dart';
import 'discussion_activity.dart';
import 'discussion_attachments.dart';
import 'discussion_card_actions.dart';
import 'discussion_search.dart';
import 'discussion_search_controller.dart';
import 'discussion_stream.dart';
import 'failure_feedback.dart';
import 'goal_picker.dart';
import 'live_view.dart';
import 'material_picker.dart';
import 'navigation.dart';
import 'study_plan_setup.dart';
import 'voice_input_button.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';
import 'zhixin_icon_button.dart';
import 'zhixin_menu.dart';
import 'zhixin_sheet.dart';
import 'zhixin_toast.dart';

part 'discussion_chat_actions.dart';
part 'discussion_chat_sections.dart';

/// 同一条讨论的聊天区：文字或图片发起、继续、接受下一步、选择归属。
///
/// 调用方必须给出 `conversationId` 或把 `startNew` 设为 true，不存在第三种状态，
/// 因此打开页面时不会悄悄接上别的讨论。
class DiscussionChat extends StatefulWidget {
  const DiscussionChat({
    super.key,
    this.conversationId,
    this.startNew = false,
    this.initialText = '',
    this.initialImages = const [],
    this.onSubmitted,
    this.emptyHint = '提出问题或添加题目图片即可开始；目标为可选项。',
  }) : assert(conversationId != null || startNew, '打开讨论要给出记录编号，或者明确说这是新讨论');

  final String? conversationId;
  final bool startNew;

  /// 首页已经取好的文字与图片：进页面时摆进输入区，等用户确认后再发送。
  final String initialText;
  final List<XFile> initialImages;

  /// 首条消息写进记录之后回调，首页用它清空已经转进讨论的草稿。
  final VoidCallback? onSubmitted;

  final String emptyHint;

  @override
  State<DiscussionChat> createState() => DiscussionChatState();
}

class DiscussionChatState extends State<DiscussionChat> {
  final TextEditingController _input = TextEditingController();
  final ScrollController _scroll = ScrollController();

  /// 讨论内查找：查询、命中与当前一处由这一个控制器管。
  late final DiscussionSearch _search = DiscussionSearch(
    input: TextEditingController(),
    focus: FocusNode(),
    onChanged: _onSearchChanged,
    onReveal: _revealSearchHit,
    isMounted: () => mounted,
    conversationId: () => _conversationId,
    loadMessages: (id) =>
        AppScope.of(context).chat.discussion.messagesForSearch(id),
    describeError: (error, stack) => describeFailure(
      context,
      error,
      stack,
      action: '在讨论里查找',
      kind: 'discussion_search',
      kept: '讨论与已经显示的消息没有改动',
      next: '可以再试一次，也可以继续聊天',
    ),
    onMessagesLoaded: (messages) => setState(() => _olderMessages = messages),
  );

  /// 当前命中那一处消息的定位键；跳转靠它滚动到屏幕外的那一条。
  final Map<String, GlobalKey> _messageKeys = {};

  /// 流式回答的正文缓冲、生成标志与这一次的取消信号。
  final DiscussionStream _reply = DiscussionStream();

  String? _conversationId;

  /// 这条讨论的一屏订阅；记录、消息、归属、建议与记忆卡片都从它读
  /// （ADR-0014），写入之后由数据层重读，页面不再自己 `_load()`。
  Stream<ConversationView>? _stream;

  ConversationView? _view;

  /// 按“读取较早讨论”读出来的更早几页，从旧到新排列。
  ///
  /// 第一页由订阅给出，这几页由页面按需读取之后作为输入交给订阅，整屏读法
  /// 把两者按编号去重合并；建议、记忆卡片与回执也随之覆盖已经翻到的部分。
  List<ChatMessage> _olderMessages = const [];

  /// 发送流程已经拿到、但订阅还没有回填的消息；按编号去重之后补在最后。
  List<ChatMessage> _draftMessages = const [];

  /// 首读失败时不再显示骨架屏，改为直接显示可输入的空页面并提示原因。
  bool _readFailed = false;

  /// 输入区待发送的图片与取图状态。
  late final DiscussionAttachments _attachments = DiscussionAttachments(
    onChanged: _onAttachmentsChanged,
  );

  /// 建议、记忆卡片与回执的操作；确认框仍留在页面。
  late final DiscussionCardActions _cards = DiscussionCardActions(
    stream: _reply,
    onChanged: _onCardsChanged,
    showNotice: _showFailure,
  );

  /// 失败说明：用错误样式，按状态带重试入口。
  String? _failure;

  /// 一次回答的收尾说明或图片保存说明：只说明发生了什么，不画错误样式。
  String? _result;

  /// 用户消息已经落库、但这一轮没有保存回答；提示条据此给出重试入口。
  bool _retryableNotice = false;
  bool _followScheduled = false;
  bool _loadingOlder = false;
  bool _started = false;

  /// 时间线只向页面取当前消息、卡片与操作，排列与失败说明由共用组件负责。
  late final BuddyTimelineAdapter _timelineAdapter = _DiscussionTimeline(this);

  /// 模型是否可用（已经登录）：决定本地规则回答下方给登录入口还是重新回答入口。
  bool _configured = false;

  void _update(VoidCallback fn) {
    if (mounted) setState(fn);
  }

  @override
  void initState() {
    super.initState();
    _reply.text.addListener(_onStreamingTextChanged);
    _scroll.addListener(_onScroll);
  }

  /// 查找状态变了就让页面重建；查找控制器只改自己的字段。
  void _onSearchChanged() => _update(() {});

  /// 图片列表或取图状态变了就让页面重建。
  void _onAttachmentsChanged() => _update(() {});

  /// 显示一条失败说明：上一次的回答说明让位，重试入口由读取与发送状态决定。
  void _showFailure(String notice) {
    _update(() {
      _failure = notice;
      _result = null;
    });
  }

  /// 显示一条回答收尾或图片说明：上一次的失败说明不再保留。
  void _showResult(String notice) {
    _update(() {
      _failure = null;
      _result = notice;
    });
  }

  /// 卡片操作改了等待状态就让页面重建。
  void _onCardsChanged() => _update(() {});

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _conversationId = widget.conversationId;
    _input.text = widget.initialText;
    if (_conversationId != null) _stream = _createStream();
    _readConfigured();
    if (widget.initialImages.isNotEmpty) {
      // 图片已经在首页取好并框过，这里只摆进输入区；文字与图片由用户确认后再发。
      _attachments.adopt(widget.initialImages);
    } else if (widget.initialText.trim().isNotEmpty) {
      // 首条消息等页面挂上之后再发，输入区与骨架屏已经就位。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _send();
      });
    }
  }

  @override
  void dispose() {
    _reply.text.removeListener(_onStreamingTextChanged);
    _scroll.removeListener(_onScroll);
    _reply.dispose();
    _search.dispose();
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 当前记录；订阅回填之前为空，讨论栏与目标选择据此等待。
  ConversationRecord? get _record => _view?.record;

  List<LearningGoal> get _goals => _view?.goals ?? const [];

  List<PendingSuggestion> get _pending => _view?.pending ?? const [];

  List<MemoryItemView> get _memoryItems => _view?.memoryItems ?? const [];

  List<AppliedChange> get _changes => _view?.changes ?? const [];

  /// 查找读到整条讨论之后不再提示“读取较早讨论”，关闭查找时恢复原状态。
  bool get _hasOlderMessages =>
      _search.open && _search.ready ? false : (_view?.hasOlder ?? false);

  /// 屏幕上正在显示的消息：更早的几页在前，订阅给出的最近一页在后，发送流程
  /// 已经拿到但订阅还没有回填的消息补在最后，三处按编号去重。
  List<ChatMessage> get _messages {
    final seen = <String>{};
    return [
      for (final message in _olderMessages)
        if (seen.add(message.id)) message,
      for (final message in _view?.messages ?? const <ChatMessage>[])
        if (seen.add(message.id)) message,
      for (final message in _draftMessages)
        if (seen.add(message.id)) message,
    ];
  }

  /// 当前讨论的一屏订阅；阅读较早讨论之后带着新读到的几页重建，整屏读法把
  /// 它们与最近一页按编号去重合并。
  Stream<ConversationView> _createStream() {
    final id = _conversationId;
    if (id == null) throw StateError('还没有打开任何讨论');
    return AppScope.of(context).chat.discussion
        .watchConversation(id, olderMessages: _olderMessages);
  }

  /// 查找命中的当前一条；查找关闭或没有命中时为空。
  String? get _highlightedMessageId => _search.highlightedId;

  GlobalKey _messageKey(String messageId) =>
      _messageKeys.putIfAbsent(messageId, GlobalKey.new);

  /// 打开查找条：记下当前列表与滚动位置，关闭时原样恢复。
  void _openSearch() {
    _search.openBar(
      older: _olderMessages,
      offset: _scroll.hasClients ? _scroll.position.pixels : 0,
    );
  }

  /// 关闭查找：恢复打开之前的列表与滚动位置，当前高亮一并消失。
  void _closeSearch() {
    if (!_search.open) return;
    final restore = _search.close();
    _update(() => _olderMessages = restore.older);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      _scroll.jumpTo(
        restore.offset
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble(),
      );
    });
  }

  /// 把当前命中滚到屏幕中间：列表先按整列建出，屏幕外那一条的上下文才可用。
  void _revealSearchHit() {
    final id = _highlightedMessageId;
    if (id == null) return;
    final motion = context.zhixin.motion;
    final duration = context.motionOf(motion.standard);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_search.open || _highlightedMessageId != id) return;
      final target = _messageKeys[id]?.currentContext;
      if (target == null) return;
      Scrollable.ensureVisible(
        target,
        alignment: 0.5,
        duration: duration,
        curve: motion.move,
      );
    });
  }

  /// 回答下方的恢复入口由登录状态决定；它不随这些表写入变化，只读一次。
  /// 模型只有知新服务一种来源，登录之后才算可用（ADR-0050）。
  Future<void> _readConfigured() async {
    try {
      final ready = await AppScope.of(context).modelReady();
      if (!mounted) return;
      _update(() => _configured = ready);
    } catch (_) {
      // 登录状态读不到时按未登录显示，不打断讨论本身的读取与输入。
    }
  }

  /// 订阅回填一屏结果：替换记录与消息，并决定是否贴底与收起生成气泡。
  void _onConversation(ConversationView view) {
    final previousLastId = _view?.messages.lastOrNull?.id;
    final firstResult = _view == null;
    _view = view;
    _readFailed = false;
    final ids = {for (final message in view.messages) message.id};
    _draftMessages = [
      for (final message in _draftMessages)
        if (!ids.contains(message.id)) message,
    ];
    // 回答已经保存而发送流程还没有返回时，用保存的消息替换生成中的气泡，
    // 避免同一段回答同时以两种形式出现。
    final answeringAfter = _reply.answeringAfterMessageId;
    if (_reply.streaming &&
        answeringAfter != null &&
        view.messages.any(
          (message) =>
              message.id.compareTo(answeringAfter) > 0 &&
              message.role == MessageRole.assistant,
        )) {
      _reply.receivedAnswer();
    }
    final latestId = view.messages.lastOrNull?.id;
    if (firstResult || (latestId != previousLastId && _isNearBottom)) {
      _jumpToEnd();
    }
  }

  /// 读取失败时保留已经显示的内容，只提示一次；首读失败不再停在骨架屏。
  ///
  /// 说明放在时间线里就地显示，不再另外弹一条同样的 toast；重试入口随说明
  /// 一起给出，重新订阅之后读到结果就会收起。
  void _onConversationError(Object error, StackTrace stack) {
    if (!mounted) return;
    _readFailed = true;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取这条讨论',
      kind: 'discussion_read',
      kept: '已经保存的消息没有改动',
      next: '可以点下面「重试」再读一次',
    );
    _showFailure(message);
  }

  /// 读取失败之后重新订阅这条讨论；已经显示的消息留到新结果到达。
  void _retryRead() {
    final id = _conversationId;
    if (id == null) return;
    _update(() {
      _readFailed = false;
      _failure = null;
      _result = null;
      _stream = _createStream();
    });
  }

  void _onScroll() {
    if (_search.open ||
        !_scroll.hasClients ||
        _loadingOlder ||
        !_hasOlderMessages ||
        _scroll.position.pixels < _scroll.position.maxScrollExtent - 48) {
      return;
    }
    _loadOlder();
  }

  void _jumpToEnd() {
    final motion = context.zhixin.motion;
    final duration = context.motionOf(motion.standard);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      if (duration == Duration.zero) {
        _scroll.jumpTo(0);
      } else {
        _scroll.animateTo(0, duration: duration, curve: motion.move);
      }
    });
  }

  /// 流式正文变化时只排一次贴底，不跟着每个网络分片重复排队。
  void _onStreamingTextChanged() {
    if (!mounted || !_reply.streaming || !_isNearBottom || _followScheduled) {
      return;
    }
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted ||
          !_reply.streaming ||
          !_scroll.hasClients ||
          !_isNearBottom) {
        return;
      }
      _scroll.jumpTo(0);
    });
  }

  /// 用户往上翻着看时不再把画面拽回底部。
  bool get _isNearBottom {
    if (!_scroll.hasClients) return true;
    return _scroll.position.pixels <= 80;
  }

  String _imagePath(String stored) =>
      AppScope.of(context).paths.resolveImage(stored);

  /// 首读中：讨论已经打开，订阅还没有回填结果，页面也没有已经拿到的消息。
  ///
  /// 新讨论没有编号，读取不会发生，直接显示可输入的空页面；首读失败之后也
  /// 不停在骨架屏上（ADR-0014 的读取方式与原来的加载态一致）。
  bool get _firstLoad =>
      _conversationId != null &&
      _view == null &&
      !_readFailed &&
      _draftMessages.isEmpty;

  @override
  Widget build(BuildContext context) {
    return LiveView<ConversationView>(
      stream: _stream,
      onData: _onConversation,
      onError: _onConversationError,
      builder: (context, data, loading) {
        final theme = context.zhixin;
        final record = _record;
        // 首读时顶栏与输入区照常显示，只有消息区先放骨架，读完原位换成消息。
        final firstLoad = loading && _firstLoad;
        return DetailScaffold(
          header: _header(record),
          child: Column(
            children: [
              if (record != null) _recordBar(theme, record),
              ExpandReveal(
                visible: _search.open,
                child: DiscussionSearchBar(
                  controller: _search.input,
                  focusNode: _search.focus,
                  query: _search.input.text,
                  matchCount: _search.hits.length,
                  matchIndex: _search.index,
                  loading: _search.loading,
                  failure: _search.failure,
                  onSubmitted: _search.run,
                  onPrevious: () => _search.step(-1),
                  onNext: () => _search.step(1),
                  onRetry: _search.retry,
                  onClose: _closeSearch,
                ),
              ),
              Expanded(
                child: FadeIn(
                  trigger: firstLoad,
                  playOnInit: false,
                  child: firstLoad
                      ? ListSkeleton(
                          rows: 3,
                          padding: EdgeInsets.all(theme.space.page),
                        )
                      : BuddyTimeline(adapter: _timelineAdapter),
                ),
              ),
              _composer(),
            ],
          ),
        );
      },
    );
  }
}
