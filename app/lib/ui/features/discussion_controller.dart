import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../../ai/llm_client.dart';
import '../../app_scope.dart';
import '../../application/answer_outcome.dart';
import '../../application/buddy_actions.dart';
import '../../application/discussion_service.dart';
import '../../application/memory_view.dart';
import '../../application/user_failure.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/conversation.dart';
import '../../domain/models/memory.dart' show Memory;
import '../../domain/models/question.dart' show Question;
import '../../domain/models/study.dart';
import '../../domain/rules/discussion_search.dart';
import '../../domain/rules/notices.dart';
import '../shared/answer_notice.dart';
import 'capture_entry.dart';
import 'discussion_activity.dart';
import 'discussion_attachments.dart';
import 'discussion_card_actions.dart';
import 'discussion_draft.dart';
import 'discussion_search_controller.dart';
import 'discussion_stream.dart';
import '../shared/failure_feedback.dart';
import 'tag_picker.dart';
import '../design/haptics.dart';
import 'material_picker.dart';
import 'navigation.dart';
import 'selected_sources.dart';
import 'study_surface.dart';
import '../design/zhixin_toast.dart';

/// 讨论页的统一状态与业务操作控制器。
///
/// 将原先分散在 `DiscussionChatState` 及其两个 `part` 文件中的订阅、分页、
/// 发送/重答/停止、归属与材料选择、卡片动作及讨论内查找收口到一个可监听的
/// 控制器中，视图层只负责渲染与滚动协调。
class DiscussionController extends ChangeNotifier {
  DiscussionController({
    required this._onSubmitted,
    required this.isNearBottom,
    required this.reduceMotion,
    required this.currentScrollOffset,
    required this.onJumpToEnd,
    required this.onFollowSettled,
    required this.onJumpToBottomImmediate,
    required this.onJumpToOffset,
    required this.onRevealSearchHit,
  });

  VoidCallback? _onSubmitted;
  final bool Function() isNearBottom;
  final bool Function() reduceMotion;
  final double Function() currentScrollOffset;
  final VoidCallback onJumpToEnd;

  /// 生成收尾后仍贴着底部时，把刚保存的回答带回视野。
  ///
  /// 正式回答之后的题目占位卡可能比回答还高；只滚到列表末端会让键盘展开时的
  /// 可视区只剩这张卡和复制按钮，回答正文全被顶到上方。
  final VoidCallback onFollowSettled;
  final VoidCallback onJumpToBottomImmediate;
  final ValueChanged<double> onJumpToOffset;
  final VoidCallback onRevealSearchHit;

  late final DiscussionDraft _draft;
  TextEditingController get input => _draft.input;
  DiscussionAttachments get attachments => _draft.attachments;
  bool get composerBusy => attachments.busy || _draft.sending;
  late final DiscussionStream reply = DiscussionStream(
    onSettled: _onReplySettled,
  );

  late final DiscussionCardActions cards = DiscussionCardActions(
    stream: reply,
    onChanged: _notify,
    showNotice: showFailure,
  );

  final ValueNotifier<Stream<ConversationView>?> _streamNotifier =
      ValueNotifier<Stream<ConversationView>?>(null);
  final _ControllerSignal _headerSignal = _ControllerSignal();
  final _ControllerSignal _contextBarSignal = _ControllerSignal();
  final _ControllerSignal _searchSignal = _ControllerSignal();
  final _ControllerSignal _timelineSignal = _ControllerSignal();
  final _ControllerSignal _composerSignal = _ControllerSignal();

  ValueListenable<Stream<ConversationView>?> get streamListenable =>
      _streamNotifier;
  Listenable get headerListenable => _headerSignal;
  Listenable get contextBarListenable => _contextBarSignal;
  Listenable get searchListenable => _searchSignal;
  Listenable get timelineListenable => _timelineSignal;
  Listenable get composerListenable => _composerSignal;

  DiscussionSearch? _search;
  DiscussionSearch get search => _search!;

  String? _conversationId;

  /// 重开讨论时恢复用户选择的材料页。阅读期间的临时翻页只影响眼前的提问，
  /// 新消息与标签更新不会重置阅读位置。
  String? _materialId;
  String? _materialTitle;
  int? _pageNo;
  String? get sourceId => _materialId;
  int? get sourcePage => _pageNo;

  void followPage(String id, int page) {
    if (_materialId != id || page == _pageNo) return;
    _pageNo = page;
    _notifyComposer();
  }

  BuildContext? _context;

  Stream<ConversationView>? _stream;
  ConversationView? _view;
  // 历史页只记录已经读到的位置。正文始终来自当前订阅，查找不覆盖分页位置。
  String? _historyStart;
  int? _expandedLimit;
  bool _searchHistory = false;
  List<ChatMessage> _draftMessages = const [];
  String? _initialMessageId;
  String? _initialSearchQuery;
  MessageHighlight? _initialHighlight;

  bool _readFailed = false;
  bool _loadingOlder = false;
  bool _retryableNotice = false;
  bool _configured = false;
  late final Future<void> _initialLogin;
  bool _receivedText = false;
  bool _initialized = false;
  BroughtSources? _broughtSources;
  bool _disposed = false;
  bool _followOnSettle = false;

  String? _failure;
  String? _result;

  String? get conversationId => _conversationId;
  Stream<ConversationView>? get stream => _stream;
  ConversationView? get view => _view;
  ConversationRecord? get record => _view?.record;

  /// 输入条上方的材料上下文：“关于《材料名》第 N 页”。
  ///
  /// 只在问题限定到某一页时显示：只有材料名时顶部材料胶囊已经写着同一个名字，
  /// 输入条上方再写一遍只是多占一行。
  ({String title, int pageNo})? get composerPage {
    final title = _materialTitle?.trim();
    final pageNo = _pageNo;
    if (title == null || title.isEmpty || pageNo == null) return null;
    return (title: title, pageNo: pageNo);
  }

  /// 限定页面时，输入框里已经有材料名和页码，顶部只保留更换入口。
  String? get materialLabel {
    if (composerPage != null) return '更换材料';
    final current = record;
    if (current != null) {
      return current.hasMaterial ? current.materialLabel : null;
    }
    if (_materialId == null) return null;
    final title = _materialTitle?.trim() ?? '';
    return title.isEmpty ? '已带入材料' : title;
  }

  /// 新讨论发出第一条消息之前选好的标签，随第一条消息写进新记录。
  List<Tag> _pendingTags = const [];

  /// 顶部标签胶囊上的标签：已有记录按记录，新讨论按发送前的选择。
  List<Tag> get tags {
    final current = record;
    return current != null ? current.tags : _pendingTags;
  }

  /// 上下文条是否显示：已有记录读完之后，或者这是一条还没发消息的新讨论。
  bool get showsContextBar => record != null || _conversationId == null;

  List<PendingQuestionProposal> get proposals => _view?.proposals ?? const [];
  List<MemoryItemView> get memoryItems => _view?.memoryItems ?? const [];
  List<Question> get questions => _view?.questions ?? const [];
  List<AppliedChange> get changes => _view?.changes ?? const [];
  bool hasSavedNote(String id) =>
      _view?.savedNoteMessages.contains(id) ?? false;
  Map<String, String> get materialTitles => _view?.materialTitles ?? const {};

  /// 这条讨论是某次作答的求助线程时对应的题目；自由讨论为空。
  Question? get threadQuestion => _view?.threadQuestion;

  /// 求助线程的题目来自哪条讨论；题目没有来源讨论时为空。
  ConversationRecord? get threadOrigin => _view?.threadOrigin;

  /// 题目带有来源讨论链接，但那条讨论已被删除。
  bool get threadOriginMissing => _view?.threadOriginMissing ?? false;
  bool get readFailed => _readFailed;
  bool get loadingOlder => _loadingOlder;
  bool get retryableNotice => _retryableNotice;
  bool get configured => _configured;
  bool get showAnswerProgress => _configured || _receivedText;
  String? get failure => _failure;
  String? get result => _result;

  /// 查找读到整条讨论之后不再提示“读取较早讨论”，关闭查找时恢复原状态。
  bool get hasOlderMessages => !_searchHistory && (_view?.hasOlder ?? false);

  /// 讨论内查找优先，关闭后恢复进入讨论时定位的原消息。
  String? get highlightedMessageId =>
      (_search?.open ?? false) ? _search?.highlightedId : _initialMessageId;

  MessageHighlight? get highlightedPhrase =>
      (_search?.open ?? false) ? _search?.highlightedPhrase : _initialHighlight;

  /// 手动查找返回原来的聊天位置，从学习库直接打开的查找返回学习库。
  bool get manualSearchOpen => search.open && _initialSearchQuery == null;

  /// 首读中：讨论已经打开，订阅还没有回填结果，页面也没有已经拿到的消息。
  bool get firstLoad =>
      _conversationId != null &&
      _view == null &&
      !_readFailed &&
      _draftMessages.isEmpty;

  // 同一批消息在查找、定位和组装时间线时共享去重结果。
  (List<ChatMessage>?, List<ChatMessage>)? _messageSources;
  List<ChatMessage> _mergedMessages = const [];

  /// 屏幕上正在显示的消息：订阅中的连续记录与待回填草稿，按编号去重。
  List<ChatMessage> get messages {
    final sources = (_view?.messages, _draftMessages);
    if (sources == _messageSources) return _mergedMessages;
    final seen = <String>{};
    _mergedMessages = List.unmodifiable([
      for (final message in _view?.messages ?? const <ChatMessage>[])
        if (seen.add(message.id)) message,
      for (final message in _draftMessages)
        if (seen.add(message.id)) message,
    ]);
    _messageSources = sources;
    return _mergedMessages;
  }

  void _notify() {
    if (_disposed) return;
    _headerSignal.fire();
    _contextBarSignal.fire();
    _searchSignal.fire();
    _timelineSignal.fire();
    _composerSignal.fire();
    notifyListeners();
  }

  void _notifyComposer() {
    if (_disposed) return;
    _contextBarSignal.fire();
    _composerSignal.fire();
    notifyListeners();
  }

  bool _searchWasOpen = false;
  String? _previousHighlight;
  MessageHighlight? _previousPhrase;

  void _notifySearch() {
    if (_disposed) return;
    if (_searchHistory != search.needsHistory) {
      _searchHistory = search.needsHistory;
      if (_conversationId == null) {
        if (search.loading) search.refresh(messages);
      } else {
        _setStream(_createStream(_context!));
      }
    }
    final changed = _searchWasOpen != search.open;
    _searchWasOpen = search.open;
    if (changed) _headerSignal.fire();
    _searchSignal.fire();
    if (changed ||
        _previousHighlight != highlightedMessageId ||
        _previousPhrase != highlightedPhrase) {
      _previousHighlight = highlightedMessageId;
      _previousPhrase = highlightedPhrase;
      _timelineSignal.fire();
    }
    notifyListeners();
  }

  void _setStream(Stream<ConversationView>? next) {
    _stream = next;
    if (!_disposed) _streamNotifier.value = next;
  }

  HomeQuestionDraft draftForHome() => HomeQuestionDraft(
    input: input.value.copyWith(composing: TextRange.empty),
    images: List.unmodifiable(attachments.picked),
    documents: Set.unmodifiable(attachments.documents),
    tags: List.unmodifiable(_pendingTags),
    materialId: _materialId,
    pageNo: _pageNo,
  );

  /// 初始化一次会话：挂接查找控制器、首读订阅与带入的文字或图片。
  void initialize(
    BuildContext context, {
    required String? conversationId,
    String? initialMessageId,
    DiscussionMatch? initialMatch,
    required String initialText,
    String? initialDocumentId,
    required List<XFile> initialImages,
    HomeQuestionDraft? homeDraft,
    bool autoSend = true,
    String? initialMaterialId,
    int? initialPageNo,
  }) {
    if (_initialized) return;
    _draft = DiscussionDraft.open(AppScope.of(context), conversationId)
      ..addListener(_notifyComposer);
    _broughtSources = AppScope.of(context).broughtSources
      ..addListener(_notifyComposer);
    _initialized = true;
    // 入口预填不能覆盖或代发这条讨论原先的草稿，补充的来源仍可预览。
    final canAutoSend =
        autoSend &&
        !composerBusy &&
        !_draft.hasContent &&
        homeDraft?.hasSelections != true &&
        AppScope.of(context).broughtSources.isEmpty &&
        initialDocumentId == null;
    if (!composerBusy) {
      if (homeDraft != null) {
        _pendingTags = homeDraft.tags;
        attachments.documents.addAll(homeDraft.documents);
      }
      if (initialDocumentId != null) attachments.addSource(initialDocumentId);
      if (input.text.isEmpty) {
        input.value = homeDraft?.input ?? TextEditingValue(text: initialText);
      }
    }
    _context = context;
    _conversationId = conversationId;
    _initialMessageId = initialMessageId;
    if (initialMessageId != null && initialMatch != null) {
      _initialHighlight = (text: initialMatch.text, requireBoundary: true);
      if (initialMatch.multiple) _initialSearchQuery = initialMatch.text;
    }
    _searchHistory = _initialSearchQuery != null;
    _materialId = initialMaterialId ?? homeDraft?.materialId ?? _materialId;
    _pageNo = initialPageNo ?? homeDraft?.pageNo ?? _pageNo;

    _search = DiscussionSearch(
      input: TextEditingController(),
      focus: FocusNode(),
      onChanged: _notifySearch,
      onReveal: onRevealSearchHit,
      isMounted: () => !_disposed && context.mounted,
    );

    if (_conversationId != null) {
      _setStream(_createStream(context));
    }
    if (_materialId != null) {
      // 新讨论还没有记录可读，先把材料名读出来，输入条上方的上下文在发送前
      // 就能写清“关于《…》第 N 页”。
      _resolveMaterialTitle();
    }
    _initialLogin = readConfigured(context);

    final images = [...?homeDraft?.images, ...initialImages];
    if (images.isNotEmpty) {
      // 图片已经在首页或分享面板取好，这里只摆进输入区；文字与图片由用户确认后再发。
      if (!composerBusy && attachments.picked.isEmpty) {
        attachments.adopt(images);
      }
    } else if (canAutoSend && input.text.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && context.mounted) send(context);
      });
    }
  }

  Stream<ConversationView> _createStream(BuildContext context) {
    final id = _conversationId;
    if (id == null) throw StateError('还没有打开任何讨论');
    return AppScope.of(context).chat.discussion.watchConversation(
      id,
      expandedLimit: _expandedLimit,
      throughMessageId: _historyStart ?? _initialMessageId,
      searchHistory: _searchHistory,
    );
  }

  /// 读一次当前材料的标题；读不到时输入条不显示上下文行，不打断讨论。
  Future<void> _resolveMaterialTitle() async {
    final id = _materialId;
    final context = _context;
    if (id == null || context == null || !context.mounted) return;
    try {
      final material = await AppScope.of(context).library.material.byId(id);
      if (_disposed || !context.mounted || _materialId != id) return;
      final title = material?.title.trim() ?? '';
      if (title.isEmpty || _materialTitle == title) return;
      _materialTitle = title;
      _notifyComposer();
    } catch (_) {
      // 标题只是输入条上的一行上下文，读不到时不影响发送。
    }
  }

  /// 显示一条失败说明：上一次的回答说明让位。
  void showFailure(String notice) {
    _failure = notice;
    _result = null;
    _notify();
  }

  /// 显示一条回答收尾或图片说明：上一次的失败说明不再保留。
  void showResult(String notice) {
    _failure = null;
    _result = notice;
    _notify();
  }

  int sourceCount(AppScopeState scope) =>
      scope.broughtSources.length + attachments.documents.length;

  /// 清空“已带入来源”并刷新输入区。
  void clearBroughtSources(BuildContext context) {
    clearSelectedSources(
      context,
      documents: attachments.documents,
      onDocumentsChanged: attachments.onChanged,
    );
  }

  /// 回答下方的恢复入口由登录状态决定；它不随这些表写入变化，只读一次。
  Future<void> readConfigured(BuildContext context) async {
    try {
      final ready = await AppScope.of(context).modelReady();
      if (_disposed || !context.mounted) return;
      _configured = ready;
      _notify();
    } catch (_) {
      // 登录状态读不到时按未登录显示，不打断讨论本身的读取与输入。
    }
  }

  /// 订阅回填一屏结果：替换记录与消息，并决定是否贴底与收起生成气泡。
  void onConversation(ConversationView view) {
    final previousSource = _view?.record;
    final previousLastId = _view?.messages.lastOrNull?.id;
    final firstResult = _view == null;
    _view = view;
    final current = view.record;
    if (current != null) {
      if (current.materialId != null) {
        final switched = _materialId != current.materialId;
        final changedPage =
            previousSource != null && previousSource.pageNo != current.pageNo;
        if (switched || changedPage || _pageNo == null) {
          _pageNo = current.pageNo;
        }
        if (switched) _materialTitle = null;
        _materialId = current.materialId;
        final title = current.materialTitle?.trim() ?? '';
        if (title.isNotEmpty) {
          _materialTitle = title;
        } else if (_materialTitle == null) {
          _resolveMaterialTitle();
        }
      } else {
        _materialId = null;
        _materialTitle = null;
        _pageNo = null;
      }
    }
    _readFailed = false;
    final ids = {for (final message in view.messages) message.id};
    _draftMessages = [
      for (final message in _draftMessages)
        if (!ids.contains(message.id)) message,
    ];
    final answeringAfter = reply.answeringAfterMessageId;
    if (reply.streaming &&
        answeringAfter != null &&
        view.messages.any(
          (message) =>
              message.id.compareTo(answeringAfter) > 0 &&
              message.role == MessageRole.assistant,
        )) {
      _followOnSettle = _followOnSettle || isNearBottom();
      reply.receivedAnswer(immediate: reduceMotion());
    }
    final latestId = view.messages.lastOrNull?.id;
    if (firstResult && _initialMessageId != null) {
      if (current != null && ids.contains(_initialMessageId)) {
        if (_initialSearchQuery case final query?) {
          search.openAt(view.messages, query, _initialMessageId!);
          if (!search.open) _resumePagedHistory();
        }
        onRevealSearchHit();
      } else {
        _initialMessageId = null;
        _resumePagedHistory();
        showResult(current == null ? '这条讨论已删除' : '没有找到原消息，已打开这条讨论');
      }
      return;
    }
    if (search.needsHistory) {
      search.refresh(current == null ? const [] : view.messages);
      return;
    }
    if ((firstResult && currentScrollOffset() > 0.5) ||
        (!firstResult &&
            !reply.streaming &&
            latestId != previousLastId &&
            isNearBottom())) {
      onJumpToEnd();
    }
  }

  /// 读取失败时保留已经显示的内容，只提示一次；首读失败不再停在骨架屏。
  void onConversationError(
    BuildContext context,
    Object error,
    StackTrace stack,
  ) {
    if (_disposed || !context.mounted) return;
    if (search.needsHistory) {
      search.fail(
        describeFailure(
          context,
          error,
          stack,
          action: '在讨论里查找',
          kind: 'discussion_search',
          next: '可以再试一次，也可以继续聊天',
        ),
      );
      return;
    }
    _readFailed = true;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取这条讨论',
      kind: 'discussion_read',
      next: retryInline,
    );
    showFailure(message);
  }

  /// 读取失败之后重新订阅这条讨论；已经显示的消息留到新结果到达。
  void retryRead(BuildContext context) {
    if (_conversationId == null) return;
    _readFailed = false;
    _failure = null;
    _result = null;
    _setStream(_createStream(context));
    _notify();
  }

  void openSearch() {
    search.openBar(offset: currentScrollOffset());
  }

  // 从学习库进入时，原消息或其他命中已经删除，直接恢复分页读取。
  void _resumePagedHistory() {
    if (_initialSearchQuery == null) return;
    _initialSearchQuery = null;
    _searchHistory = false;
    final context = _context;
    if (context != null && context.mounted) {
      _setStream(_createStream(context));
    }
  }

  void closeSearch() {
    if (!search.open) return;
    final fromLibrary = _initialSearchQuery != null;
    if (fromLibrary) {
      _initialMessageId = search.highlightedId ?? _initialMessageId;
      _initialHighlight = search.highlightedPhrase ?? _initialHighlight;
      _initialSearchQuery = null;
    }
    final offset = search.close();
    _notify();
    if (fromLibrary) {
      onRevealSearchHit();
      return;
    }
    onJumpToOffset(offset);
  }

  Future<void> loadOlder(BuildContext context) async {
    final id = _conversationId;
    final current = _view?.messages ?? const <ChatMessage>[];
    if (id == null ||
        search.open ||
        _loadingOlder ||
        !hasOlderMessages ||
        current.isEmpty) {
      return;
    }
    final beforeId = current.first.id;
    final oldOffset = currentScrollOffset();
    _loadingOlder = true;
    _notify();
    try {
      final page = await AppScope.of(context).chat.discussion
          .historyPage(id, beforeMessageId: beforeId);
      if (_disposed || !context.mounted) return;
      _loadingOlder = false;
      if (search.open) {
        _notify();
        return;
      }
      _historyStart = page.messages.firstOrNull?.id ?? beforeId;
      _expandedLimit = current.length + page.messages.length;
      _setStream(_createStream(context));
      _notify();
      onJumpToOffset(oldOffset);
    } catch (error, stack) {
      if (_disposed || !context.mounted) return;
      _loadingOlder = false;
      _failure = describeFailure(
        context,
        error,
        stack,
        action: '读取较早讨论',
        kind: 'discussion_read_older',
        next: '可以再点一次读取较早讨论',
      );
      _result = null;
      _notify();
    }
  }

  void _showUserMessage(ChatMessage message) {
    if (_disposed || messages.any((item) => item.id == message.id)) return;
    reply.resume();
    _draftMessages = [..._draftMessages, message];
    _notify();
    onJumpToBottomImmediate();
  }

  void _onReplySettled() {
    if (_disposed) return;
    _notify();
    if (_followOnSettle && isNearBottom()) {
      _followOnSettle = false;
      onFollowSettled();
    }
  }

  void _settleReply(
    List<ChatMessage> settledMessages,
    String? notice, {
    List<MemorySkip> skipped = const [],
  }) {
    _followOnSettle = isNearBottom();
    _draftMessages = settledMessages;
    _failure = null;
    _result = mergeAnswerNotice(notice, skipped);
    _retryableNotice = false;
    reply.settle(immediate: reduceMotion());
    _notify();
    if (!reply.streaming && _followOnSettle) {
      _followOnSettle = false;
      onFollowSettled();
    }
  }

  LlmCancelToken _beginReply({required bool retrying}) {
    _followOnSettle = false;
    _receivedText = false;
    final cancel = reply.begin(
      retrying: retrying,
      afterMessageId: messages.lastOrNull?.id ?? '',
    );
    _failure = null;
    _result = null;
    _retryableNotice = false;
    _notify();
    return cancel;
  }

  void _failReply(
    BuildContext context,
    String reason, {
    String? fallbackConversationId,
    bool retryable = true,
  }) {
    if (_disposed || !context.mounted) return;
    reply.fail();
    if (fallbackConversationId != null && _conversationId == null) {
      _conversationId = fallbackConversationId;
      _setStream(_createStream(context));
    }
    _failure = reason;
    _result = null;
    _retryableNotice = retryable;
    _notify();
  }

  void _endReply(
    LlmCancelToken cancel, {
    required bool retrying,
    String? activityId,
    required AnswerOutcome? outcome,
  }) {
    StudySurface.finish(
      cancel,
      complete: cancel.isCancelled || outcome?.stopped == true
          ? null
          : outcome?.usable ?? false,
    );
    if (activityId != null) DiscussionActivity.end(activityId);
    reply.end(cancel, retrying: retrying);
    _notify();
  }

  bool get generating => reply.sending || reply.retrying;

  void _showPartial(String text) {
    reply.showPartial(text);
    if (!_receivedText && text.isNotEmpty) {
      _receivedText = true;
      if (!_configured) _notify();
    }
  }

  Future<void> send(BuildContext context) async {
    if (generating || composerBusy) return;
    final text = input.text.trim();
    final picks = attachments.picked;
    if (text.isEmpty && picks.isEmpty) return;
    final scope = AppScope.of(context);
    final version = scope.dataVersion.value;
    final brought = scope.broughtSources.beginSend();
    final documents = Set<String>.unmodifiable(attachments.documents);
    ZhixinHaptics.light();
    final submittedRevision = _draft.beginSend();
    final cancel = _beginReply(retrying: false);
    AnswerOutcome? outcome;
    String? generatingId;
    var tracking = false;
    void handleUserMessage(ChatMessage message) {
      generatingId = message.conversationId;
      if (!scope.mounted || version != scope.dataVersion.value) return;
      _draft.submitted(generatingId!, submittedRevision);
      tracking = _configured;
      if (tracking) DiscussionActivity.begin(generatingId!);
      if (!_disposed && context.mounted) {
        if (tracking) {
          unawaited(StudySurface.track(context, generatingId!, cancel));
        }
        _showUserMessage(message);
      }
      // 首条问题可能在离开讨论后才写入，仍需通知原入口，后续追问不再清空它的草稿。
      final submitted = _onSubmitted;
      _onSubmitted = null;
      submitted?.call();
    }

    var paths = const <String>[];
    var sent = false;
    try {
      paths = await attachments.persist(scope);
      // 材料页可在首帧后立即发送。先等初次登录状态，避免误弹通知或漏掉在线进度。
      await _initialLogin;
      if (!scope.mounted || version != scope.dataVersion.value) {
        throw const UserFailure('资料库已更新，本条消息未发送');
      }
      if (paths.length != picks.length) {
        throw const UserFailure('图片未能全部保存，本条消息未发送');
      }
      final result = await scope.chat.discussion.reply(
        conversationId: _conversationId,
        text: text,
        imagePaths: paths,
        materialId: _materialId,
        pageNo: _pageNo,
        tags: _conversationId == null ? _pendingTags : const [],
        selectedSources: brought.sources,
        attachedMaterialIds: documents,
        onUserMessage: handleUserMessage,
        onPartial: _showPartial,
        cancelToken: cancel,
      );
      outcome = result.outcome;
      sent = true;
      final id = result.userMessage.conversationId;
      if (_disposed || !context.mounted) return;
      _conversationId = id;
      if (_stream == null) _setStream(_createStream(context));
      _settleReply(
        [result.userMessage, result.assistantMessage],
        _visibleAnswerNotice(result.outcome),
        skipped: result.skipped,
      );
    } catch (error, stack) {
      final saved = sent || generatingId != null;
      if (!saved && scope.mounted && scope.dataVersion.value == version) {
        brought.restoreIfUnsent();
      }
      if (!saved && paths.isNotEmpty) {
        await discardCapturedImages(scope, paths);
      }
      if (_disposed || !context.mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: saved ? '生成回答' : '发送这条消息',
        kind: 'discussion_send',
        kept: saved ? '问题已保存' : null,
        next: saved ? null : retryNext,
      );
      _failReply(
        context,
        message,
        fallbackConversationId: generatingId,
        retryable: saved,
      );
    } finally {
      // 问题落库后重试回答只读消息中的图片，只有问题尚未写入才需保留取图副本。
      if (sent || generatingId != null) await deleteTemporaryCaptures(picks);
      _draft.finishSend();
      _endReply(
        cancel,
        outcome: outcome,
        retrying: false,
        activityId: tracking ? generatingId : null,
      );
    }
  }

  void stop() {
    ZhixinHaptics.selection();
    reply.stop();
  }

  Future<void> startAnswering(
    BuildContext context, {
    String? planItemId,
    String? stem,
    ChatMessage? message,
  }) async {
    final id = _conversationId;
    if (id == null) return;
    _failure = null;
    _result = null;
    _notify();
    await cards.startAnswering(
      context,
      id,
      planItemId: planItemId,
      stem: stem,
      message: message,
    );
  }

  Future<void> chooseGoal(BuildContext context) async {
    final current = record;
    if (current == null) {
      if (_conversationId == null) await _choosePendingGoal(context);
      return;
    }
    final picked = await showTagPickerFor(
      context,
      selected: current.tags,
      title: '选择标签',
    );
    if (picked == null || _disposed || !context.mounted) return;
    final service = AppScope.of(context).chat.discussion;
    try {
      await service.setTags(current.id, picked);
    } catch (error, stack) {
      if (_disposed || !context.mounted) return;
      showFailure(
        describeFailure(
          context,
          error,
          stack,
          action: '修改这条讨论的标签',
          kind: 'discussion_goal',
          next: retryReselect,
        ),
      );
    }
  }

  /// 新讨论还没有记录：标签先记在页面上，第一条消息发出时随新记录一起写入。
  Future<void> _choosePendingGoal(BuildContext context) async {
    final picked = await showTagPickerFor(
      context,
      selected: _pendingTags,
      title: '选择标签',
    );
    if (picked == null || _disposed || !context.mounted) return;
    _pendingTags = picked;
    _notify();
  }

  Future<void> chooseMaterial(BuildContext context) async {
    final current = record;
    if (current == null) {
      if (_conversationId != null) return;
      // 新讨论：材料与页码先记在页面上，第一条消息按它取上下文并写进新记录。
      final selection = await showMaterialPicker(
        context,
        initialMaterialId: _materialId,
        initialPageNo: _pageNo,
      );
      if (selection == null || _disposed || !context.mounted) return;
      _materialId = selection.materialId;
      _materialTitle = selection.materialTitle;
      _pageNo = selection.pageNo;
      _notify();
      return;
    }
    final selection = await showMaterialPicker(
      context,
      initialMaterialId: current.materialId,
      initialPageNo: _pageNo,
    );
    if (selection == null || _disposed || !context.mounted) return;
    final service = AppScope.of(context).chat.discussion;
    try {
      await service.setMaterial(
        current.id,
        materialId: selection.materialId,
        pageNo: selection.pageNo,
      );
      if (_disposed || !context.mounted) return;
      _materialId = selection.materialId;
      _materialTitle = selection.materialTitle;
      _pageNo = selection.pageNo;
      _notifyComposer();
    } catch (error, stack) {
      if (_disposed || !context.mounted) return;
      showFailure(
        describeFailure(
          context,
          error,
          stack,
          action: '关联材料',
          kind: 'discussion_material',
          next: retryReselect,
        ),
      );
    }
  }

  /// 打开求助线程对应的题目页；来源讨论入口只在题目有来源时显示。
  Future<void> openThreadQuestion(BuildContext context) async {
    final question = threadQuestion;
    if (question == null) return;
    await openLearning(
      context,
      question.id,
      fromConversationId: _conversationId,
    );
  }

  /// 回到求助线程的题的来源讨论。
  Future<void> openThreadOrigin(BuildContext context) async {
    final origin = threadOrigin;
    if (origin == null) return;
    final question = threadQuestion;
    await openDiscussion(
      context,
      origin.id,
      initialMessageId: question?.conversationId == origin.id
          ? question?.originMessageId
          : null,
    );
  }

  Future<void> saveAsNote(BuildContext context, ChatMessage message) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.saveAsNote(context, conversationId: id, message: message);
  }

  Future<ProposalAcceptOutcome> acceptProposal(
    BuildContext context,
    PendingQuestionProposal proposal, {
    bool notify = true,
  }) async {
    final id = _conversationId;
    if (id == null) {
      return const ProposalAcceptOutcome(ProposalAcceptStatus.cancelled);
    }
    return cards.acceptQuestionProposal(
      context,
      conversationId: id,
      proposal: proposal,
      notify: notify,
    );
  }

  /// 批量收入题目提案：中途取消或失败立即停下，并在结束后合并提示一次。
  Future<void> acceptProposals(
    BuildContext context,
    List<PendingQuestionProposal> proposals,
  ) async {
    final id = _conversationId;
    if (id == null || proposals.isEmpty) return;
    if (proposals.length == 1) {
      await acceptProposal(context, proposals.first);
      return;
    }
    var added = 0;
    var appended = 0;
    var stoppedStatus = ProposalAcceptStatus.accepted;
    String? lastQuestionId;
    for (final proposal in proposals) {
      if (_disposed || !context.mounted) {
        stoppedStatus = ProposalAcceptStatus.cancelled;
        break;
      }
      final outcome = await cards.acceptQuestionProposal(
        context,
        conversationId: id,
        proposal: proposal,
        notify: false,
      );
      if (outcome.status == ProposalAcceptStatus.accepted) {
        added++;
        lastQuestionId = outcome.questionId;
      } else if (outcome.status == ProposalAcceptStatus.appended) {
        appended++;
        lastQuestionId = outcome.questionId;
      } else {
        stoppedStatus = outcome.status;
        break;
      }
    }
    if (_disposed || !context.mounted) return;
    final total = added + appended;
    if (stoppedStatus == ProposalAcceptStatus.failed && total == 0) return;
    if (total == 0) return;
    final summary = stoppedStatus == ProposalAcceptStatus.cancelled
        ? '已处理 $total 道题，其余未继续'
        : stoppedStatus == ProposalAcceptStatus.failed
        ? '已处理 $total 道题，后续因失败停止'
        : appended == 0
        ? '已收入 $added 道题'
        : added == 0
        ? '已追加 $appended 道题'
        : '已处理 $total 道题（新增 $added 道、追加 $appended 道）';
    if (lastQuestionId != null) {
      showActionToast(
        context,
        summary,
        label: '查看题目',
        onPressed: () => openLearning(
          context,
          lastQuestionId!,
          fromConversationId: _conversationId,
        ),
      );
    } else {
      showToast(context, summary);
    }
  }

  Future<void> removeProposalImage(
    BuildContext context,
    PendingQuestionProposal proposal,
    String imageHash,
  ) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.removeQuestionProposalImage(
      context,
      conversationId: id,
      proposal: proposal,
      imageHash: imageHash,
    );
  }

  Future<void> deferProposal(
    BuildContext context,
    PendingQuestionProposal proposal,
  ) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.deferQuestionProposal(
      context,
      conversationId: id,
      proposal: proposal,
    );
  }

  Future<void> appendProposal(
    BuildContext context,
    PendingQuestionProposal proposal,
  ) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.appendQuestionProposal(
      context,
      conversationId: id,
      proposal: proposal,
    );
  }

  Future<void> regroupQuestions(
    BuildContext context,
    List<PendingQuestionProposal> items,
  ) async {
    final id = _conversationId;
    if (id != null) await cards.regroupQuestions(context, id, items);
  }

  Future<void> editProposalStem(
    BuildContext context,
    PendingQuestionProposal proposal,
  ) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.editQuestionProposalStem(
      context,
      conversationId: id,
      proposal: proposal,
    );
  }

  Future<void> undoChange(BuildContext context, AppliedChange change) =>
      cards.undoChange(context, change);

  Future<void> acceptMemory(BuildContext context, MemoryItemView item) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.acceptMemory(context, conversationId: id, item: item);
  }

  Future<void> editMemory(BuildContext context, MemoryItemView item) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.editAndAcceptMemory(context, conversationId: id, item: item);
  }

  Future<void> mergeMemory(
    BuildContext context,
    MemoryItemView item,
    Memory target,
  ) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.mergeMemory(
      context,
      conversationId: id,
      item: item,
      target: target,
    );
  }

  Future<void> dismissMemory(BuildContext context, MemoryItemView item) async {
    final id = _conversationId;
    if (id == null) return;
    await cards.dismissMemory(context, conversationId: id, item: item);
  }

  Future<void> undoMemory(BuildContext context, MemoryItemView item) async {
    await cards.undoMemory(context, item: item);
  }

  String? _visibleAnswerNotice(AnswerOutcome outcome) {
    if (!_configured &&
        (outcome.failure == LlmFailure.notConfigured ||
            outcome.notices.contains(Notice.modelNotConfigured))) {
      return null;
    }
    const covered = {
      Notice.modelNotConfigured,
      Notice.modelConfigReadFailed,
      Notice.userStopped,
      Notice.answerTruncated,
      Notice.generationInterrupted,
    };
    if (outcome.notices.isNotEmpty && outcome.notices.every(covered.contains)) {
      return null;
    }
    return answerNoticeText(outcome);
  }

  Future<void> openModelAccount(BuildContext context) async {
    await openAccount(context);
    if (!_disposed && context.mounted) await readConfigured(context);
  }

  Future<void> retry(BuildContext context) async {
    final id = _conversationId;
    if (id == null || generating || composerBusy) return;
    if (!_configured) {
      await openModelAccount(context);
      return;
    }
    final cancel = _beginReply(retrying: true);
    DiscussionActivity.begin(id);
    unawaited(StudySurface.track(context, id, cancel));
    AnswerOutcome? outcome;
    try {
      final result = await AppScope.of(context).chat.discussion.reply(
        conversationId: id,
        repeatLast: true,
        pageNo: _pageNo,
        onPartial: reply.showPartial,
        cancelToken: cancel,
      );
      outcome = result.outcome;
      if (_disposed || !context.mounted) return;
      _settleReply(
        [
          for (final message in _draftMessages)
            if (message.id != result.assistantMessage.id) message,
          result.assistantMessage,
        ],
        _visibleAnswerNotice(result.outcome),
        skipped: result.skipped,
      );
    } on LlmException catch (error) {
      if (_disposed || !context.mounted) return;
      _failReply(
        context,
        answerFailureText(error.failure, error.quotaReason, retrying: true),
      );
    } catch (error, stack) {
      if (_disposed || !context.mounted) return;
      _failReply(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '重新回答',
          kind: 'discussion_retry',
          next: retryInline,
        ),
      );
    } finally {
      _endReply(cancel, outcome: outcome, retrying: true, activityId: id);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    reply.dispose();
    _search?.dispose();
    _broughtSources?.removeListener(_notifyComposer);
    if (_initialized) _draft.detach(_notifyComposer);
    _streamNotifier.dispose();
    _headerSignal.dispose();
    _contextBarSignal.dispose();
    _searchSignal.dispose();
    _timelineSignal.dispose();
    _composerSignal.dispose();
    super.dispose();
  }
}

class _ControllerSignal extends ChangeNotifier {
  void fire() => notifyListeners();
}
