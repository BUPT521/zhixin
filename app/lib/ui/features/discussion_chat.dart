import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart'
    show RenderSliverMultiBoxAdaptor, SliverMultiBoxAdaptorParentData;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/answer_outcome.dart';
import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/chat_message_payload.dart' show ChatProposal;
import '../../domain/models/material.dart' show Citation;
import '../../domain/models/memory.dart' show Memory;
import '../../domain/models/question.dart' show Question;
import '../../domain/rules/discussion_search.dart';
import '../shared/answer_notice.dart';
import '../shared/buddy_flows.dart';
import 'buddy_timeline.dart';
import 'discussion_cards.dart' show AcceptedProposalAsset, tagProposalNames;
import 'discussion_composer.dart';
import 'discussion_controller.dart';
import 'discussion_draft.dart';
import 'material_markdown_highlight.dart' show currentMatchTop;
import 'selected_sources.dart';
import 'source_panes.dart';
import 'discussion_header.dart';
import 'discussion_search.dart';
import 'discussion_source.dart';
import '../shared/live_view.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_toast.dart';

/// 同一条讨论的聊天页：文字或图片发起、继续、选择归属与转存为笔记。
///
/// 调用方必须给出 `conversationId` 或把 `startNew` 设为 true，不存在第三种状态，
/// 因此打开页面时不会悄悄接上别的讨论。状态与业务流由 [DiscussionController] 管理，
/// 视图层只负责滚动协调与组件装配。
class DiscussionChat extends StatefulWidget {
  const DiscussionChat({
    super.key,
    this.conversationId,
    this.initialMessageId,
    this.initialMatch,
    this.planItemId,
    this.startNew = false,
    this.initialText = '',
    this.initialDocumentId,
    this.initialImages = const [],
    this.autoSend = true,
    this.initialMaterialId,
    this.initialPageNo,
    this.onSubmitted,
    this.draftHandoff,
  }) : assert(conversationId != null || startNew, '打开讨论要给出记录编号，或者明确说这是新讨论');

  final String? conversationId;
  final String? initialMessageId;
  final DiscussionMatch? initialMatch;
  final String? planItemId;
  final bool startNew;

  /// 首页、材料页或外部入口带进来的文字与图片：进页面时摆进输入区。
  final String initialText;
  final String? initialDocumentId;
  final List<XFile> initialImages;

  /// 从首页或材料页进入且无需核对时自动发出；从分享或拖拽带入时保持为假，由用户确认后发送。
  final bool autoSend;

  /// 从材料页“就这一页提问”进入时带上的材料与页码：新讨论按这一页取上下文。
  final String? initialMaterialId;
  final int? initialPageNo;

  /// 首条消息写进记录之后回调，原入口用它清空已经转进讨论的草稿。
  final VoidCallback? onSubmitted;
  final DraftHandoff? draftHandoff;

  @override
  State<DiscussionChat> createState() => _DiscussionChatState();
}

class _DiscussionChatState extends State<DiscussionChat> {
  // 跨屏查找会改变列表的零点，关闭查找时按进入前保存的位置还原。
  final ScrollController _scroll = ScrollController(keepScrollOffset: false);
  final _timeline = GlobalKey<BuddyTimelineState>();
  final Map<String, GlobalKey> _messageKeys = {};
  final ValueNotifier<bool> _showScrollToBottom = ValueNotifier<bool>(false);
  final _composerClearance = ClearanceNotifier(76.0);

  late final DiscussionController _controller = DiscussionController(
    onSubmitted: widget.onSubmitted,
    isNearBottom: () => _isNearBottom,
    reduceMotion: () => mounted && context.reduceMotion,
    currentScrollOffset: () => _scroll.hasClients ? _scroll.position.pixels : 0,
    onJumpToEnd: _jumpToEnd,
    onFollowSettled: _revealSettledAnswer,
    onJumpToBottomImmediate: _jumpToBottomImmediate,
    onJumpToOffset: _jumpToOffset,
    onRevealSearchHit: _revealSearchHit,
  );

  late final BuddyTimelineAdapter _timelineAdapter = _DiscussionTimelineAdapter(
    this,
  );

  bool _followScheduled = false;
  bool _userDragging = false;
  bool _telemetryRecorded = false;
  Timer? _revealTimer;

  @override
  void initState() {
    super.initState();
    _controller.reply.text.addListener(_onStreamingTextChanged);
    _scroll.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_telemetryRecorded) {
      _telemetryRecorded = true;
      AppScope.maybeOf(context)?.recordTelemetryFeature('ai_chat');
    }
    _controller.initialize(
      context,
      conversationId: widget.conversationId,
      initialMessageId: widget.initialMessageId,
      initialMatch: widget.initialMatch,
      initialText: widget.initialText,
      initialDocumentId: widget.initialDocumentId,
      initialImages: widget.initialImages,
      initialDraft: widget.draftHandoff?.initial,
      autoSend: widget.autoSend,
      initialMaterialId: widget.initialMaterialId,
      initialPageNo: widget.initialPageNo,
    );
  }

  @override
  void dispose() {
    _revealTimer?.cancel();
    _controller.reply.text.removeListener(_onStreamingTextChanged);
    _scroll.removeListener(_onScroll);
    _controller.dispose();
    _scroll.dispose();
    _showScrollToBottom.dispose();
    _composerClearance.dispose();
    super.dispose();
  }

  bool get _isNearBottom {
    if (!_scroll.hasClients) return true;
    return _scroll.position.extentBefore <= 80;
  }

  GlobalKey _messageKey(String messageId) =>
      _messageKeys.putIfAbsent(messageId, GlobalKey.new);

  void _updateScrollButton() {
    if (!_scroll.hasClients) return;
    final farFromBottom = _scroll.position.extentBefore > 240;
    if (_showScrollToBottom.value != farFromBottom) {
      _showScrollToBottom.value = farFromBottom;
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    _updateScrollButton();
    if (_controller.search.open ||
        _controller.loadingOlder ||
        !_controller.hasOlderMessages ||
        _scroll.position.pixels < _scroll.position.maxScrollExtent - 48) {
      return;
    }
    _controller.loadOlder(context);
  }

  void _jumpToEnd() {
    if (_timeline.currentState?.startAtEnd() == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _updateScrollButton();
      });
      return;
    }
    final motion = context.zhixin.motion;
    final duration = context.motionOf(motion.standard);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      if (duration == Duration.zero) {
        _scroll.jumpTo(0);
      } else {
        _scroll.animateTo(0, duration: duration, curve: motion.move);
      }
    });
  }

  void _jumpToBottomImmediate() {
    _timeline.currentState?.startAtEnd();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(0);
    });
  }

  /// 回答落定后仍把这条回答留在视野里。流式期间可视区贴着回答末尾；落定后
  /// 其后的题目占位卡会出现在列表底部，继续贴底只看见占位卡和复制入口，键盘
  /// 展开时整段正文都在上方以外。这里只把回答的末尾对齐到输入条上方预留的
  /// 边界，回答比可用高度还长时改为展示它的开头；用户已向上翻阅时不抢滚动。
  void _revealSettledAnswer() {
    // 通知重建后的头几帧仍在收起流式气泡、重排题目占位卡与底部留白，立即
    // 测量会拿到短暂的高度和可滚动范围；等布局落定再量，结果才与用户看到的
    // 输入条上方区域一致。这段延迟不影响已经显示的回答，只决定是否补一次定位。
    _revealTimer?.cancel();
    _revealTimer = Timer(const Duration(milliseconds: 360), () {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            !_scroll.hasClients ||
            _userDragging ||
            _controller.reply.streaming ||
            !_isNearBottom) {
          return;
        }
        final messages = _controller.messages;
        String? answerId;
        for (final message in messages.reversed) {
          if (message.role == MessageRole.assistant &&
              message.content.trim().isNotEmpty) {
            answerId = message.id;
            break;
          }
        }
        if (answerId == null) return;
        final target = _messageKeys[answerId]?.currentContext;
        if (target == null || !_onStage(target)) return;
        final box = target.findRenderObject();
        if (box is! RenderBox || !box.attached) return;
        final height = box.size.height;
        if (height <= 1) return;
        final reserve = _composerClearance.value + context.zhixin.space.sm;
        final position = _scroll.position;
        final viewport = position.context.notificationContext
            ?.findRenderObject();
        if (viewport is! RenderBox || !viewport.attached) return;
        final visibleTop = viewport.localToGlobal(Offset.zero).dy;
        final visibleBottom = visibleTop + position.viewportDimension;
        final usable = visibleBottom - visibleTop - reserve;
        // 列表反向布局：滚动位置增大时，较早的已保存回答随内容向下移动。
        final currentTop = box.localToGlobal(Offset.zero).dy;
        final wantedTop = height > usable
            ? visibleTop
            : visibleBottom - reserve - height;
        final targetOffset = (position.pixels + wantedTop - currentTop)
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble();
        if ((position.pixels - targetOffset).abs() < 0.5) return;
        final motion = context.zhixin.motion;
        final duration = context.motionOf(motion.fast);
        if (duration == Duration.zero) {
          _scroll.jumpTo(targetOffset);
        } else {
          _scroll.animateTo(
            targetOffset,
            duration: duration,
            curve: motion.move,
          );
        }
      });
    });
  }

  void _jumpToOffset(double offset) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      _scroll.jumpTo(
        offset
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble(),
      );
      _updateScrollButton();
    });
  }

  final _panes = GlobalKey<SourcePanesState>();
  String? _pageHit;

  void _followPage(String id, int page) {
    _controller.followPage(id, page);
    final hit = _controller.messages.reversed
        .where(
          (m) =>
              DiscussionService.citationsOf(m)
                  .any((c) => c.materialId == id && c.pageNo == page),
        )
        .firstOrNull;
    _pageHit = hit?.id;
    if (hit != null && !_controller.search.open) {
      _revealAttempt(
        hit.id,
        duration: context.motionOf(context.zhixin.motion.standard),
        curve: context.zhixin.motion.move,
        byPage: true,
      );
    }
  }

  void _openSearch() {
    _timeline.currentState?.rememberReadingOrigin();
    _controller.openSearch();
  }

  void _closeSearch() {
    if (_controller.manualSearchOpen) {
      _timeline.currentState?.restoreReadingOrigin();
    }
    _controller.closeSearch();
  }

  void _revealSearchHit() {
    final id = _controller.highlightedMessageId;
    if (id == null) return;
    final motion = context.zhixin.motion;
    final duration = context.motionOf(motion.standard);
    _revealAttempt(id, duration: duration, curve: motion.move);
  }

  /// 以实际视口为准，倒序列表的偏移增加时，原句向下移动。材料页和题目
  /// 可能只提供消息编号，此时短消息完整显示，长回答从开头读起。
  void _revealContent(
    BuildContext target,
    Duration duration,
    Curve curve, {
    required bool byPage,
  }) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final viewport = position.context.notificationContext?.findRenderObject();
    final message = target.findRenderObject();
    final visible = position.viewportDimension - _composerClearance.value;
    if (viewport == null || message is! RenderBox || visible <= 0) return;
    final phrase = !byPage && _controller.highlightedPhrase != null
        ? currentMatchTop(message, viewport: viewport)
        : null;
    final top =
        phrase ?? message.localToGlobal(Offset.zero, ancestor: viewport).dy;
    final readable = phrase != null
        ? top >= visible * .1 && top <= visible * .7
        : top >= 0 && top + message.size.height <= visible;
    if (!position.isScrollingNotifier.value && readable) return;
    final wanted = phrase != null
        ? visible * .4
        : (visible - message.size.height).clamp(0, visible) / 2;
    final offset = (position.pixels + wanted - top)
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if ((offset - position.pixels).abs() < 0.5) return;
    // 远处的命中直接定位，避免在一次短动画里滚过数屏正文。
    if (duration == Duration.zero ||
        (offset - position.pixels).abs() > visible) {
      _scroll.jumpTo(offset);
    } else {
      _scroll.animateTo(offset, duration: duration, curve: curve);
    }
  }

  void _revealAttempt(
    String id, {
    required Duration duration,
    required Curve curve,
    bool positioned = false,
    bool byPage = false,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _userDragging ||
          (byPage
              ? _pageHit != id || _controller.search.open
              : _controller.highlightedMessageId != id)) {
        return;
      }
      final target = _messageKeys[id]?.currentContext;
      if (target != null && _onStage(target)) {
        _updateScrollButton();
        _revealContent(target, duration, curve, byPage: byPage);
        return;
      }
      if (positioned || !_scroll.hasClients) return;
      if (_timeline.currentState?.startAtMessage(id) == true) {
        // 下一帧目标行已经在视口内，只需定位到段内的原句。
        _revealAttempt(
          id,
          duration: duration,
          curve: curve,
          positioned: true,
          byPage: byPage,
        );
      }
    });
  }

  /// 这条消息此刻是否排在列表里。
  ///
  /// 时间线会留住滑出视口的长消息，它们仍然挂着、拿得到上下文，但位置停在
  /// 上次排版的旧值。离开视口的消息需要从它本身开始排版。
  static bool _onStage(BuildContext target) {
    RenderObject? node = target.findRenderObject();
    while (node != null) {
      final parent = node.parent;
      if (parent is RenderSliverMultiBoxAdaptor) {
        final data = node.parentData;
        return data is! SliverMultiBoxAdaptorParentData || !data.keptAlive;
      }
      node = parent;
    }
    return true;
  }

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification is ScrollStartNotification) {
      _userDragging = notification.dragDetails != null;
    } else if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails != null) _userDragging = true;
    } else if (notification is ScrollEndNotification) {
      _userDragging = false;
    }
    return false;
  }

  void _onStreamingTextChanged() {
    // 倒序列表在偏移 0 时自动贴底。新分片无需再注册帧尾回调，
    // 已在执行的贴底动画也不应随每次追加重新计时。
    if (!mounted ||
        !_controller.reply.streaming ||
        !_scroll.hasClients ||
        _scroll.position.extentBefore <= 0.5 ||
        _scroll.position.isScrollingNotifier.value ||
        !_isNearBottom ||
        _followScheduled ||
        _userDragging) {
      return;
    }
    _followScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _followScheduled = false;
      if (!mounted ||
          !_controller.reply.streaming ||
          !_scroll.hasClients ||
          !_isNearBottom ||
          _userDragging) {
        return;
      }
      final position = _scroll.position;
      if (position.extentBefore <= 0.5 || position.isScrollingNotifier.value) {
        return;
      }
      final motion = context.zhixin.motion;
      final duration = context.motionOf(motion.fast);
      if (duration == Duration.zero) {
        _scroll.jumpTo(position.minScrollExtent);
      } else {
        _scroll.animateTo(
          position.minScrollExtent,
          duration: duration,
          curve: motion.move,
        );
      }
    });
  }

  String _imagePath(String stored) =>
      AppScope.of(context).paths.resolveImage(stored);

  /// 最后一条回答的收尾说明与恢复入口。
  ///
  /// 回答本身不写角色名、不画来源图标，也不给失败的回答加标签：失败、截断与
  /// 停止要说明的事都放在回答下方同一条提示里，和学习页的帮助卡一样，说明与
  /// 入口都只有一处。重新打开讨论时按保存下来的状态写同一条说明，刷新前后
  /// 看到的是同一处。
  BuddyTimelineEntry? _replyNotice() {
    if (_controller.reply.streaming) return null;
    final messages = _controller.messages;
    final last = messages.isEmpty ? null : messages.last;
    final assistant = last?.role == MessageRole.assistant ? last : null;
    final payload = assistant?.payload;
    final fromModel = payload?.fromModel == true;
    final unfinished =
        assistant != null &&
        (assistant.stopped || assistant.interrupted || assistant.truncated);
    final failed = payload?.modelFailed == true;
    final saved = assistant == null
        ? const SavedAnswerStatus()
        : savedAnswerStatus(assistant);
    final recovery =
        assistant != null &&
        (!fromModel || unfinished) &&
        !_controller.reply.streaming;

    final failure = _controller.failure;
    if (failure != null) {
      return BuddyNoticeEntry(
        message: failure,
        failed: true,
        actions: [
          if (_controller.readFailed && !_controller.reply.streaming)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: () => _controller.retryRead(context),
              prefix: const Icon(FLucideIcons.refreshCw),
              child: const Text('重试'),
            ),
          if (_controller.retryableNotice && !_controller.reply.streaming)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => _controller.retry(context),
              prefix: const Icon(FLucideIcons.refreshCw),
              child: const Text('重试'),
            ),
        ],
      );
    }

    // 未登录时保存的问题没有在线回答。账号状态变化后只替换该操作，
    // 不再用保存时的登录状态解释当下，也不代替用户重新发送。
    if (recovery &&
        !fromModel &&
        saved.loginRequired &&
        (!_controller.configured || _controller.result == null)) {
      return BuddyQuestionActionEntry(
        action: _recoveryButtons(label: '重试', saved: saved),
      );
    }
    final notice =
        _controller.result ??
        (recovery
            ? savedAnswerNoticeText(saved, keptPartial: fromModel)
            : null);
    if (notice == null) return null;
    return BuddyNoticeEntry(
      message: notice,
      failed: false,
      actions: [
        if (recovery)
          _recoveryButtons(
            label: failed || unfinished ? '重试' : '重新回答',
            saved: saved,
          ),
      ],
    );
  }

  /// 失败的回答与没写完的回答下方的恢复入口；按钮与失败类型都由保存的状态
  /// 给出，重新打开讨论之后仍然有效。
  Widget _recoveryButtons({
    required String label,
    required SavedAnswerStatus saved,
  }) {
    return ModelRecoveryButtons(
      signedIn: _controller.configured,
      loginRequired: saved.loginRequired,
      primaryLabel: label,
      onPrimary: () => _controller.retry(context),
      onSignIn: () => _controller.openModelAccount(context),
      onPurchasePoints: saved.canPurchasePoints
          ? () => openAccount(context)
          : null,
      enabled: !_controller.generating,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, child) => PopScope<Object?>(
        canPop: !_controller.manualSearchOpen,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _controller.manualSearchOpen) {
            _closeSearch();
          } else if (didPop && _controller.conversationId == null) {
            widget.draftHandoff?.onReturn(_controller.draftForReturn());
          }
        },
        child: SourcePanes(
          key: _panes,
          materialId: _controller.sourceId,
          page: _controller.sourcePage,
          onPage: _followPage,
          child: child!,
        ),
      ),
      child: _conversation(),
    );
  }

  Widget _conversation() {
    return ValueListenableBuilder<Stream<ConversationView>?>(
      valueListenable: _controller.streamListenable,
      builder: (context, stream, _) {
        return LiveView<ConversationView>(
          stream: stream,
          onData: _controller.onConversation,
          onError: (error, stack) =>
              _controller.onConversationError(context, error, stack),
          builder: (context, data, loading) {
            final theme = context.zhixin;
            // 手机横屏只有三百来点高：标签、材料与查找胶囊并进标题行，
            // 不再单独占一行，消息区多出一行高度。
            final inlineContext =
                TabScaffold.hasShortBody(context) &&
                MediaQuery.orientationOf(context) == Orientation.landscape;
            Widget? contextBar({required bool inline}) {
              if (!_controller.showsContextBar) return null;
              return DiscussionContextBar(
                inline: inline,
                tags: _controller.tags,
                materialLabel: _controller.materialLabel,
                sending: _controller.reply.sending,
                onChooseGoal: () => _controller.chooseGoal(context),
                onChooseMaterial: () => _controller.chooseMaterial(context),
                helpStem: _controller.threadQuestion?.displayTitle,
                onOpenHelpQuestion: _controller.threadQuestion == null
                    ? null
                    : () => _controller.openThreadQuestion(context),
                originTitle: _controller.threadOrigin?.displayTitle,
                onOpenOrigin: _controller.threadOrigin == null
                    ? null
                    : () => _controller.openThreadOrigin(context),
                originMissing: _controller.threadOriginMissing,
              );
            }

            return DetailScaffold(
              safeBottom: false,
              header: DiscussionEnterTransition(
                offset: const Offset(0, -8),
                fade: false,
                child: ListenableBuilder(
                  listenable: inlineContext
                      ? Listenable.merge([
                          _controller.headerListenable,
                          _controller.contextBarListenable,
                        ])
                      : _controller.headerListenable,
                  builder: (context, _) => DiscussionHeader(
                    inlineContext: inlineContext
                        ? contextBar(inline: true)
                        : null,
                    startNew: widget.startNew,
                    heroConversationId: widget.conversationId,
                    record: _controller.record,
                    hasMessages: _controller.messages.isNotEmpty,
                    sending: _controller.reply.sending,
                    onShowSource: () {
                      final record = _controller.record;
                      if (record != null) {
                        showDiscussionSourceSheet(
                          context,
                          record,
                          pageNo: _controller.sourcePage,
                        );
                      }
                    },
                    onOpenSearch: _openSearch,
                    searchOpen: _controller.search.open,
                  ),
                ),
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: DiscussionEnterTransition(
                      offset: const Offset(0, 8),
                      child: SafeArea(
                        bottom: false,
                        child: Column(
                          children: [
                            ListenableBuilder(
                              listenable: _controller.contextBarListenable,
                              builder: (context, _) {
                                final bar = inlineContext
                                    ? null
                                    : contextBar(inline: false);
                                if (bar == null) {
                                  return const SizedBox.shrink();
                                }
                                // 标签、材料、求助与查找这一行随记录读完才出现，按
                                // 高度展开，消息列表不在一帧里被它挤下去。
                                return ExpandReveal(
                                  visible: true,
                                  animateOnInit: true,
                                  child: bar,
                                );
                              },
                            ),
                            ListenableBuilder(
                              listenable: _controller.searchListenable,
                              builder: (context, _) {
                                final search = _controller.search;
                                return ExpandReveal(
                                  visible: search.open,
                                  child: DiscussionSearchBar(
                                    controller: search.input,
                                    focusNode: search.focus,
                                    query: search.input.text,
                                    matchCount: search.hits.length,
                                    matchIndex: search.index,
                                    loading: search.loading,
                                    failure: search.failure,
                                    onSubmitted: search.run,
                                    onPrevious: () => search.step(-1),
                                    onNext: () => search.step(1),
                                    onRetry: search.retry,
                                    onClose: _closeSearch,
                                  ),
                                );
                              },
                            ),
                            Expanded(
                              child: Stack(
                                children: [
                                  Positioned.fill(
                                    child: ListenableBuilder(
                                      listenable:
                                          _controller.timelineListenable,
                                      builder: (context, _) {
                                        final firstLoad =
                                            loading && _controller.firstLoad;
                                        return FadeIn(
                                          trigger: firstLoad,
                                          playOnInit: false,
                                          child: firstLoad
                                              ? DelayedListSkeleton(
                                                  rows: 3,
                                                  padding: EdgeInsets.all(
                                                    theme.space.page,
                                                  ),
                                                )
                                              : NotificationListener<
                                                  ScrollNotification
                                                >(
                                                  onNotification:
                                                      _onScrollNotification,
                                                  child: BuddyTimeline(
                                                    key: _timeline,
                                                    adapter: _timelineAdapter,
                                                  ),
                                                ),
                                        );
                                      },
                                    ),
                                  ),
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    bottom: 0,
                                    child: ZhixinToastClearance(
                                      ridesAboveKeyboard: true,
                                      onHeightChanged:
                                          _composerClearance.report,
                                      child: ListenableBuilder(
                                        listenable:
                                            _controller.composerListenable,
                                        builder: (context, _) =>
                                            DiscussionComposer(
                                              controller: _controller.input,
                                              page: _controller.composerPage,
                                              broughtSourcesCount: _controller
                                                  .sourceCount(
                                                    AppScope.of(context),
                                                  ),
                                              pickedPhotos: _controller
                                                  .attachments
                                                  .picked,
                                              pickingPhotos:
                                                  _controller.composerBusy,
                                              saving:
                                                  _controller.generating &&
                                                  !_controller
                                                      .showAnswerProgress,
                                              sending:
                                                  _controller.generating &&
                                                  _controller
                                                      .showAnswerProgress,
                                              onReviewBroughtSources: () =>
                                                  reviewSelectedSources(
                                                    context,
                                                    documents: _controller
                                                        .attachments
                                                        .documents,
                                                    removeDocument: _controller
                                                        .attachments
                                                        .removeSource,
                                                  ),
                                              onClearBroughtSources: () =>
                                                  _controller
                                                      .clearBroughtSources(
                                                        context,
                                                      ),
                                              onPickPhotos: () => _controller
                                                  .attachments
                                                  .choose(context),
                                              onRemovePhoto: _controller
                                                  .attachments
                                                  .removeAt,
                                              onSend: () =>
                                                  _controller.send(context),
                                              onStop: _controller.stop,
                                            ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // 液态玻璃按钮独立于淡入转场层之外，进退场只做位移而不外包离屏 Opacity。
                  Positioned(
                    right: 0,
                    bottom: 0,
                    child: SafeArea(
                      top: false,
                      bottom: false,
                      child: _ScrollButtonRouteSlide(
                        offset: const Offset(0, 8),
                        child: ValueListenableBuilder<double>(
                          valueListenable: _composerClearance,
                          builder: (context, clearance, child) => Padding(
                            padding: EdgeInsets.only(
                              right: theme.space.page,
                              bottom: clearance + theme.space.sm,
                            ),
                            child: child,
                          ),
                          child: ListenableBuilder(
                            listenable: _controller.timelineListenable,
                            builder: (context, _) {
                              final hasMessages =
                                  _controller.messages.isNotEmpty;
                              return ValueListenableBuilder<bool>(
                                valueListenable: _showScrollToBottom,
                                builder: (context, visible, _) =>
                                    DiscussionScrollToBottomButton(
                                      visible: visible && hasMessages,
                                      onPressed: _jumpToEnd,
                                    ),
                              );
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

/// 讨论页打开与返回时，标题栏与内容各自的归位方式。
///
/// 整页不做不透明度动画：讨论页与首页铺的是同一层点阵纸，整页淡入只是让两层
/// 一模一样的内容互相透出，纸和底色都看不出变化；而且标题栏的液态玻璃一旦被
/// [Opacity] 包住，模糊取不到背景，过渡途中会变成一块灰。这里只让内容动：标题栏
/// 从上方 8 个逻辑像素落到原位，正文淡入并上移 8 个逻辑像素，纸留在原处不动。
///
/// 动画取所在这条路由的 [ModalRoute.animation]：首页的“新建”与继续入口、记录与
/// 安排里的讨论都经由同一个路由打开，三处因此是同一种归位方式。系统开减少动态
/// 效果时直接给终态。
class DiscussionEnterTransition extends StatefulWidget {
  const DiscussionEnterTransition({
    super.key,
    required this.child,
    required this.offset,
    this.fade = true,
  });

  final Widget child;

  /// 动画起点的位移，归位到零；标题栏从上方来，正文从下方来。
  final Offset offset;

  /// 是否同时淡入。标题栏里有液态玻璃，只做位移。
  final bool fade;

  @override
  State<DiscussionEnterTransition> createState() =>
      _DiscussionEnterTransitionState();
}

class _DiscussionEnterTransitionState extends State<DiscussionEnterTransition> {
  Animation<double>? _routeAnimation;
  CurvedAnimation? _fade;
  CurvedAnimation? _move;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ModalRoute.of(context)?.animation;
    if (next == _routeAnimation) return;
    _routeAnimation = next;
    _rebind();
  }

  @override
  void didUpdateWidget(covariant DiscussionEnterTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fade != widget.fade) _rebind();
  }

  void _rebind() {
    _disposeCurves();
    final parent = _routeAnimation;
    if (parent == null) return;
    const motion = ZhixinMotion();
    _move = CurvedAnimation(
      parent: parent,
      curve: motion.move,
      reverseCurve: motion.exit,
    );
    if (widget.fade) {
      _fade = CurvedAnimation(
        parent: parent,
        curve: motion.enter,
        reverseCurve: motion.exit,
      );
    }
  }

  void _disposeCurves() {
    _fade?.dispose();
    _move?.dispose();
    _fade = null;
    _move = null;
  }

  @override
  void dispose() {
    _disposeCurves();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final move = _move;
    if (move == null || context.reduceMotion) return widget.child;
    Widget content = RepaintBoundary(child: widget.child);
    final fade = _fade;
    if (widget.fade && fade != null) {
      content = FadeTransition(opacity: fade, child: content);
    }
    return AnimatedBuilder(
      animation: move,
      child: content,
      builder: (context, child) => Transform.translate(
        offset: widget.offset * (1 - move.value),
        child: child,
      ),
    );
  }
}

/// “回到底部”玻璃按钮的路由进退场位移动画；与 [DiscussionEnterTransition] 区分类型，
/// 既保证玻璃层不经过淡入离屏合成，也保持页面对进场容器数量的约定。
class _ScrollButtonRouteSlide extends StatefulWidget {
  const _ScrollButtonRouteSlide({required this.offset, required this.child});

  final Offset offset;
  final Widget child;

  @override
  State<_ScrollButtonRouteSlide> createState() =>
      _ScrollButtonRouteSlideState();
}

class _ScrollButtonRouteSlideState extends State<_ScrollButtonRouteSlide> {
  Animation<double>? _routeAnimation;
  CurvedAnimation? _move;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = ModalRoute.of(context)?.animation;
    if (next == _routeAnimation) return;
    _move?.dispose();
    _routeAnimation = next;
    if (next == null) {
      _move = null;
      return;
    }
    const motion = ZhixinMotion();
    _move = CurvedAnimation(
      parent: next,
      curve: motion.move,
      reverseCurve: motion.exit,
    );
  }

  @override
  void dispose() {
    _move?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final move = _move;
    if (move == null || context.reduceMotion) return widget.child;
    return AnimatedBuilder(
      animation: move,
      child: RepaintBoundary(child: widget.child),
      builder: (context, child) => Transform.translate(
        offset: widget.offset * (1 - move.value),
        child: child,
      ),
    );
  }
}

class _DiscussionTimelineAdapter extends BuddyTimelineAdapter {
  _DiscussionTimelineAdapter(this._state);

  final _DiscussionChatState _state;

  DiscussionController get _c => _state._controller;

  /// 首条消息发出前，原文放在输入区上方。已有讨论保留原来的消息位置。
  @override
  Widget? get emptyState => _c.conversationId != null
      ? null
      : ListenableBuilder(
          listenable: _c.composerListenable,
          builder: (context, _) {
            final scope = AppScope.of(context);
            if (_c.sourceCount(scope) == 0 || _c.generating) {
              return const SizedBox.shrink();
            }
            return DraftSourcesPreview(
              key: ValueKey((scope, scope.dataVersion.value)),
              selected: scope.broughtSources.selection,
              documents: Set.unmodifiable(_c.attachments.documents),
              removeDocument: _c.attachments.removeSource,
            );
          },
        );

  @override
  List<BuddyTimelineEntry> get entries {
    final streaming = _c.reply.streaming;
    final afterId = _c.reply.answeringAfterMessageId;
    final hiddenAssistantIds = <String>{
      if (streaming && afterId != null)
        for (final message in _c.messages)
          if (message.role == MessageRole.assistant &&
              message.id.compareTo(afterId) > 0)
            message.id,
    };
    final notice = _state._replyNotice();
    final visibleMessageIds = <String>{
      for (final message in _c.messages)
        if (!hiddenAssistantIds.contains(message.id)) message.id,
    };
    // 卡片排在原消息下方。没有归属或原消息尚未加载时，卡片排在时间线末尾。
    final proposalGroups = <String, List<PendingQuestionProposal>>{};
    final orphanProposals = <PendingQuestionProposal>[];
    for (final proposal in _c.proposals) {
      if (hiddenAssistantIds.contains(proposal.messageId)) continue;
      if (visibleMessageIds.contains(proposal.messageId)) {
        proposalGroups.putIfAbsent(proposal.messageId, () => []).add(proposal);
      } else {
        orphanProposals.add(proposal);
      }
    }
    final memoryByMessage = <String, List<MemoryItemView>>{};
    final orphanMemories = <MemoryItemView>[];
    for (final item in _c.memoryItems) {
      final messageId = item.messageId;
      if (messageId != null && hiddenAssistantIds.contains(messageId)) continue;
      if (messageId != null && visibleMessageIds.contains(messageId)) {
        memoryByMessage.putIfAbsent(messageId, () => []).add(item);
      } else {
        orphanMemories.add(item);
      }
    }
    final questionsById = <String, Question>{
      for (final question in _c.questions) question.id: question,
    };
    final questionsByMessage = <String, List<Question>>{};
    final orphanQuestions = <Question>[];
    for (final question in _c.questions) {
      final originMessageId = question.originMessageId;
      if (originMessageId != null &&
          hiddenAssistantIds.contains(originMessageId)) {
        continue;
      }
      if (originMessageId != null &&
          visibleMessageIds.contains(originMessageId)) {
        questionsByMessage.putIfAbsent(originMessageId, () => []).add(question);
      } else {
        orphanQuestions.add(question);
      }
    }
    final consumedQuestionIds = <String>{};
    final changesByMessage = <String, List<AppliedChange>>{};
    final orphanChanges = <AppliedChange>[];
    if (hiddenAssistantIds.isEmpty) {
      for (final change in _c.changes) {
        final messageId = change.messageId;
        if (messageId != null && visibleMessageIds.contains(messageId)) {
          changesByMessage.putIfAbsent(messageId, () => []).add(change);
        } else {
          orphanChanges.add(change);
        }
      }
    }
    return [
      for (final message in _c.messages) ...[
        if (!hiddenAssistantIds.contains(message.id) && !_blankAnswer(message))
          BuddyMessageEntry(message: message),
        if (!hiddenAssistantIds.contains(message.id)) ...[
          // 本版本不认识种类或状态的提案按只读灰卡挂在原消息下方（清单 A2）。
          if (message.role == MessageRole.assistant)
            for (final (index, proposal)
                in (message.payload?.unsupportedProposals ??
                        const <ChatProposal>[])
                    .indexed)
              BuddyUnsupportedProposalEntry(
                messageId: message.id,
                index: index,
                proposal: proposal,
              ),
          // 批改消息里的建议标签提案在题目页采用或忽略；讨论页只展示轻量只读行。
          if (message.role == MessageRole.assistant)
            for (final (index, proposal)
                in (message.payload?.tagProposals ?? const <ChatProposal>[])
                    .indexed)
              if (proposal.statusKnown && tagProposalNames(proposal).isNotEmpty)
                BuddyTagProposalEntry(
                  messageId: message.id,
                  index: index,
                  proposal: proposal,
                ),
          if (memoryByMessage[message.id] case final items?)
            for (final item in items) BuddyMemoryEntry(item),
          ..._proposalAndAssetEntries(
            message: message,
            pending: proposalGroups[message.id] ?? const [],
            questionsById: questionsById,
            consumedQuestionIds: consumedQuestionIds,
          ),
          if (questionsByMessage[message.id] case final qs?)
            for (final question in qs)
              if (consumedQuestionIds.add(question.id))
                BuddyQuestionEntry(question),
          if (changesByMessage[message.id] case final changes?)
            BuddyChangesEntry(changes),
        ],
      ],
      if (streaming && _c.showAnswerProgress)
        BuddyStreamingEntry(
          _c.reply.text,
          phase: _c.reply.phase,
          settling: _c.reply.settling,
          fadeBudget: _c.reply.fadeBudget,
        ),
      for (final item in orphanMemories) BuddyMemoryEntry(item),
      if (orphanProposals.isNotEmpty) BuddyProposalGroupEntry(orphanProposals),
      for (final question in orphanQuestions)
        if (!consumedQuestionIds.contains(question.id))
          BuddyQuestionEntry(question),
      if (orphanChanges.isNotEmpty) BuddyChangesEntry(orphanChanges),
      ?notice,
    ];
  }

  /// 提案确认原地演进为资产卡：部分收编时在同一提案卡内保留紧凑资产行，全部
  /// 收编后在原位置直接替换为题目卡或“题目已删除”记录行。
  List<BuddyTimelineEntry> _proposalAndAssetEntries({
    required ChatMessage message,
    required List<PendingQuestionProposal> pending,
    required Map<String, Question> questionsById,
    required Set<String> consumedQuestionIds,
  }) {
    final accepted = [
      for (final proposal in message.payload?.questionProposals ?? const [])
        if (proposal.acceptedQuestionId != null) proposal,
    ];
    if (accepted.isEmpty) {
      return pending.isEmpty ? const [] : [BuddyProposalGroupEntry(pending)];
    }
    if (pending.isNotEmpty) {
      final rows = <AcceptedProposalAsset>[];
      for (final proposal in accepted) {
        final targetId = proposal.acceptedQuestionId!;
        final question = questionsById[targetId];
        if (question != null) consumedQuestionIds.add(question.id);
        rows.add(
          AcceptedProposalAsset(stem: proposal.stem, question: question),
        );
      }
      return [BuddyProposalGroupEntry(pending, acceptedRows: rows)];
    }
    final entries = <BuddyTimelineEntry>[];
    for (final proposal in accepted) {
      final targetId = proposal.acceptedQuestionId!;
      final question = questionsById[targetId];
      if (question != null) {
        if (consumedQuestionIds.add(question.id)) {
          entries.add(BuddyQuestionEntry(question));
        }
      } else {
        entries.add(
          BuddyDeletedQuestionEntry(
            messageId: message.id,
            proposalId: proposal.id,
            stem: proposal.stem,
          ),
        );
      }
    }
    return entries;
  }

  /// 纯图片提问在未登录时没有进入模型调用，也没有回答正文，只保留登录入口。
  bool _blankAnswer(ChatMessage message) =>
      message.role == MessageRole.assistant &&
      message.content.trim().isEmpty &&
      (message.payload?.modelFailed == true ||
          savedAnswerStatus(message).loginRequired);

  @override
  bool get scrollable => true;

  @override
  bool get hasOlder => _c.hasOlderMessages;

  @override
  bool get loadingOlder => _c.loadingOlder;

  @override
  Future<void> loadOlder() => _c.loadOlder(_state.context);

  @override
  ScrollController get controller => _state._scroll;

  @override
  String imagePath(String stored) => _state._imagePath(stored);

  @override
  Listenable get highlightChanges => _c.searchListenable;

  @override
  String? get highlightedMessageId => _c.highlightedMessageId;

  @override
  MessageHighlight? get highlightedPhrase => _c.highlightedPhrase;

  @override
  Key? messageKey(String messageId) => _state._messageKey(messageId);

  @override
  void adoptMessageKey(String messageId, GlobalKey key) =>
      _state._messageKeys[messageId] = key;

  @override
  bool get revealAll => _c.search.open;

  @override
  ValueListenable<double>? get bottomClearance => _state._composerClearance;

  @override
  void openCitation(Citation citation) {
    if (_state._panes.currentState?.locate(
          citation.materialId,
          citation.pageNo,
          quote: citation.quote,
          verified: citation.verified,
        ) ==
        true) {
      _state._controller.followPage(citation.materialId, citation.pageNo);
      return;
    }
    openMaterial(
      _state.context,
      citation.materialId,
      pageFrom: citation.pageNo,
      pageTo: citation.pageNo,
      stepTitle: '引用原文',
      citationQuote: citation.quote,
      citationVerified: citation.verified,
    );
  }

  @override
  void openQuestion(Question question) {
    openLearning(
      _state.context,
      question.id,
      planItemId: _state.widget.planItemId,
      fromConversationId: _c.conversationId,
    );
  }

  @override
  void createItemForQuestion(Question question) {
    TodoActions.add(
      _state.context,
      questionId: question.id,
      suggestedTitle: question.displayTitle,
    );
  }

  @override
  void acceptMemory(MemoryItemView item) =>
      _c.acceptMemory(_state.context, item);

  @override
  void Function(MemoryItemView item)? get onEditMemory =>
      (item) => _c.editMemory(_state.context, item);

  @override
  void Function(MemoryItemView item, Memory target)? get onMergeMemory =>
      (item, target) => _c.mergeMemory(_state.context, item, target);

  @override
  Map<String, String> get materialTitles => _c.materialTitles;

  @override
  void Function(PendingQuestionProposal proposal, String imageHash)?
  get onRemoveProposalImage =>
      (proposal, hash) =>
          _c.removeProposalImage(_state.context, proposal, hash);

  @override
  void dismissMemory(MemoryItemView item) =>
      _c.dismissMemory(_state.context, item);

  @override
  void undoMemory(MemoryItemView item) => _c.undoMemory(_state.context, item);

  @override
  ValueChanged<ChatMessage>? get onSaveAsNote =>
      (message) => _c.saveAsNote(_state.context, message);

  @override
  ValueChanged<ChatMessage>? get onAddToQuestion => (message) {
    final saved = _c.questions
        .where((q) => q.originMessageId == message.id)
        .firstOrNull;
    if (saved != null) {
      openQuestion(saved);
      return;
    }
    _c.startAnswering(
      _state.context,
      planItemId: _state.widget.planItemId,
      message: message,
    );
  };

  @override
  bool isNoteSaved(ChatMessage message) => _c.hasSavedNote(message.id);

  @override
  bool isQuestionSaved(ChatMessage message) =>
      _c.questions.any((question) => question.originMessageId == message.id);

  @override
  void acceptProposal(PendingQuestionProposal proposal) =>
      _c.acceptProposal(_state.context, proposal);

  @override
  void deferProposal(PendingQuestionProposal proposal) =>
      _c.deferProposal(_state.context, proposal);

  @override
  void appendProposal(PendingQuestionProposal proposal) =>
      _c.appendProposal(_state.context, proposal);

  @override
  Future<void> regroupQuestions(List<PendingQuestionProposal> items) =>
      _c.regroupQuestions(_state.context, items);

  @override
  void editProposalStem(PendingQuestionProposal proposal) =>
      _c.editProposalStem(_state.context, proposal);

  @override
  Future<void> acceptProposals(List<PendingQuestionProposal> proposals) =>
      _c.acceptProposals(_state.context, proposals);

  @override
  void undoChange(AppliedChange change) =>
      _c.undoChange(_state.context, change);
}
