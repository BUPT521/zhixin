import 'source_panes.dart';

import 'dart:async' show Timer, unawaited;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../ai/llm_client.dart';
import '../../app_scope.dart';
import '../../application/answer_outcome.dart';
import '../../application/learning_service.dart';
import '../../application/memory_view.dart';
import '../../domain/models/buddy_protocol.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/notices.dart';
import '../../domain/rules/text.dart';
import '../design/haptics.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';
import '../shared/answer_notice.dart';
import '../shared/buddy_flows.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import '../shared/markdown_text.dart';
import '../shared/streaming_reply.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import 'discussion_cards.dart' show MemoryCard;
import 'learning_question_parts.dart';
import 'learning_question_widgets.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'question_picker.dart';

/// 题目页按左右两栏排的宽度门槛（界面重设计方案第 6 节），按页面自己拿到的
/// 宽度判断：宽屏学习库右栏较窄时仍是一列。
const double learningWideBreakpoint = 740;

/// 题目页两栏时正文与标题栏的最大宽度：每栏仍接近单栏的阅读宽度。
const double learningMaxWidth = 1120;

/// 学习中：读题、写草稿、按提示推进，提交后在同一页切换为订正视图。
///
/// 题卡、草稿、提示、检查与订正分层排列；防剧透时参考解法、历次作答和来源讨论
/// 都不出现。草稿自动保存，离开、暂停、求助与提交前都会先落库。
class LearningPage extends StatefulWidget {
  const LearningPage({
    super.key,
    required this.questionId,
    this.reviewMode = false,
    this.startRedo = false,
    this.planItemId,
    this.reviewQueue,
    this.reviewKind,
    this.reviewIndex = 0,
    this.fromDiscussion = false,
  });

  final String questionId;
  final bool reviewMode;
  final String? planItemId;

  /// 从记录页的复查入口进入时直接进入独立重做，不再让用户先点一次。
  final bool startRedo;

  /// 这一轮复习的题号；空或只有一题时不显示下一题。
  final List<String>? reviewQueue;

  /// 这一轮是每日复习还是主动抽查；为空时按普通复习处理。
  final LearningRoundKind? reviewKind;

  /// 当前题在这一轮中的下标，从 0 起算。
  final int reviewIndex;

  /// 从讨论页的题目卡整页进入；返回与“来自讨论”都直接退回原讨论，不另开一页。
  final bool fromDiscussion;

  @override
  State<LearningPage> createState() => _LearningPageState();
}

class _LearningPageState extends State<LearningPage>
    with FailureReporting<LearningPage>, WidgetsBindingObserver {
  /// 这道题的一屏订阅：原题、历次尝试、本次帮助与记忆建议都从它读。
  Stream<QuestionView>? _stream;
  QuestionView? _view;

  /// 首读失败的原因；页面据此在骨架屏位置显示说明，不再一直转圈。
  String? _readError;

  bool _busy = false;
  bool _leaving = false;
  bool _started = false;

  /// 非求助类的失败说明与它的重试入口。
  String? _failure;
  bool _failureIsHelp = false;
  VoidCallback? _failureRetry;
  String? _failureRetryLabel;

  /// 页面引导，例如提交前提示先写答案；只说明怎么做，不表示失败。
  String? _hint;

  /// 一次求助的流式正文；只重建帮助卡，不带着整页一起重建。
  late final StreamingReplyBuffer _helpStream = StreamingReplyBuffer(
    onSettled: () {
      if (mounted) setState(() {});
    },
  );
  LlmCancelToken? _cancelToken;
  int _helpToken = 0;

  /// 模型是否可用（已经登录）；失败时据此决定给登录入口还是重试入口。
  bool _configured = false;

  /// 草稿留在页面上，检查与提交都读这一份；未提交尝试是它的保存处。
  final _answerDraft = TextEditingController();
  final _solutionDraft = TextEditingController();
  final _feedbackDraft = TextEditingController();
  final _checkableDraft = TextEditingController();
  final _draftFocus = FocusNode();
  final ScrollController _scroll = ScrollController();

  /// 宽屏右栏（草稿与订正）的滚动；窄屏时不挂在任何列表上。
  final ScrollController _workScroll = ScrollController();

  /// 草稿的保存状态：最近一次落库的草稿、是否正在保存、是否失败。
  AnswerDraft _lastSavedDraft = const AnswerDraft();
  DraftSaveStatus _draftSaveState = DraftSaveStatus.idle;
  bool _draftSaveFailed = false;
  bool _applyingDraft = false;
  bool _draftFocused = false;
  bool _showNotes = false;
  Timer? _autoSaveTimer;
  String? _draftAttemptId;

  /// 最近一次本轮求助的交付结果（流式结束后展示卡片与恢复入口）。
  AnswerOutcome? _lastHelpOutcome;
  BuddyMode? _lastHelpMode;
  int? _lastHelpLevel;
  int? _lastDeliveredHintLevel;
  String? _lastHelpNotice;
  int? _lastCheckLineNo;
  String? _lastHelpDraftInput;

  /// 最近一次求助是否只为这一次请求放开参考解法与历史；失败重试沿用同一次口径。
  bool _lastHelpRevealHistory = false;

  /// 复习模式下默认防剧透；进入订正视图时才放开参考解法与历次作答。
  bool _revealHistoryInReview = false;

  /// 用户选择先不看上次答案重做时，隐藏历次尝试，求助不带入旧讨论回答与困难。
  bool _independentRedo = false;

  /// 从记录页复查入口进入时，第一次读取之后自动进入独立重做。
  bool _autoRedoStarted = false;
  bool _autoRedoPending = false;

  /// 来源讨论的标题；非复习时在题卡上显示“来自讨论：…”。
  String? _originConversationId;
  String? _originTitle;

  /// 提交作答后同一页切换为订正视图；此时草稿锁定，确认后才落库。
  bool _submittedView = false;
  bool _confirmed = false;
  CorrectionForm? _form;
  String? _receiptId;
  SelfEvaluation? _selfEval;
  QuestionMastery? _manualMastery;
  MasteryTransition? _appliedTransition;
  ({SelfEvaluation? selfEval, QuestionMastery? manualMastery})?
  _formBeforeConfirm;
  int _gradeToken = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _answerDraft.addListener(_onDraftChanged);
    _solutionDraft.addListener(_onDraftChanged);
    _feedbackDraft.addListener(_onDraftChanged);
    _checkableDraft.addListener(_onDraftChanged);
    _draftFocus.addListener(_onDraftFocusChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoSaveTimer?.cancel();
    _helpStream.dispose();
    _draftFocus
      ..removeListener(_onDraftFocusChanged)
      ..dispose();
    _answerDraft
      ..removeListener(_onDraftChanged)
      ..dispose();
    _solutionDraft
      ..removeListener(_onDraftChanged)
      ..dispose();
    _feedbackDraft
      ..removeListener(_onDraftChanged)
      ..dispose();
    _checkableDraft
      ..removeListener(_onDraftChanged)
      ..dispose();
    _scroll.dispose();
    _workScroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      unawaited(_saveDraftOnPause());
    }
  }

  Future<void> _saveDraftOnPause() async {
    if (!mounted || _view == null || _submittedView || _busy || _leaving) {
      return;
    }
    _autoSaveTimer?.cancel();
    await _saveDraft(notify: false);
  }

  // ───────────────────────── 读取与订阅 ─────────────────────────

  Stream<QuestionView> _createQuestionStream() =>
      AppScope.of(context).chat.learning.watchQuestion(
        widget.questionId,
        reviewMode: widget.reviewMode,
        revealHistory: _revealHistoryInReview,
      );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _stream = _createQuestionStream();
    _readConfigured();
  }

  /// 模型配置决定帮助失败后的恢复入口；它不随这些表写入变化，只读一次。
  Future<void> _readConfigured() async {
    try {
      final ready = await AppScope.of(context).modelReady();
      if (!mounted) return;
      setState(() => _configured = ready);
    } catch (_) {
      // 配置读不到时按未配置显示，不打断题目与作答本身的读取。
    }
  }

  /// 订阅回填一屏结果：换掉题目与尝试，并把草稿与独立重做状态一次处理完。
  void _onQuestion(QuestionView view) {
    _view = view;
    _readError = null;
    final open = view.openAttempt;
    // 只把数据库里明确记着重做的尝试标成重做；刚点“重做”之后旧订阅还可能
    // 送来上一份草稿，不能据此把本次重做状态清掉。
    if (!_submittedView && open?.redoOfAttemptId != null) {
      _independentRedo = true;
    }
    if (!_submittedView) {
      _applyDraft(open);
      _recoverLastHelp(view, open);
    }
    _loadOriginTitle(_originDiscussionOf(view));
    if (widget.startRedo && !_autoRedoStarted) {
      if (open?.redoOfAttemptId != null) {
        _autoRedoStarted = true;
      } else if (open != null || view.hasSubmittedAttempt) {
        _autoRedoStarted = true;
        _autoRedoPending = true;
        WidgetsBinding.instance.addPostFrameCallback((_) async {
          if (!mounted) return;
          await _startRedo();
          if (mounted) setState(() => _autoRedoPending = false);
        });
      }
    }
  }

  /// 读取失败时保留已经显示的内容并就地说明一次；首读失败不再停在骨架屏。
  void _onQuestionError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取这道题与作答记录',
    kind: 'learning_read',
    kept: '本机记录没有改动',
    next: retryInline,
    show: (message) {
      if (_view == null) {
        _readError = message;
      } else {
        _failure = message;
        _failureIsHelp = false;
        _failureRetry = null;
        _failureRetryLabel = null;
      }
    },
  );

  /// 首读失败之后重新订阅这道题；已经显示的内容留到新结果到达。
  void _retryRead() {
    setState(() {
      _readError = null;
      _stream = _createQuestionStream();
    });
  }

  /// 把未提交的尝试读回草稿；同一条尝试上的修改不覆盖用户正在写的内容。
  void _applyDraft(Attempt? attempt, {bool force = false}) {
    if (!force && attempt?.id == _draftAttemptId) return;
    _autoSaveTimer?.cancel();
    _draftAttemptId = attempt?.id;
    final draft = AnswerDraft.from(attempt);
    _applyingDraft = true;
    try {
      _answerDraft.text = draft.answer;
      _solutionDraft.text = draft.solution;
      _feedbackDraft.text = draft.feedback;
      _checkableDraft.text = draft.checkable;
      _lastSavedDraft = draft;
      _draftSaveState = draft.hasContent
          ? DraftSaveStatus.saved
          : DraftSaveStatus.idle;
      _draftSaveFailed = false;
    } finally {
      _applyingDraft = false;
    }
  }

  /// 从已保存的帮助消息里恢复失败状态，让重开页面后仍能重试。
  void _recoverLastHelp(QuestionView view, Attempt? open) {
    if (_lastHelpOutcome != null || open == null) return;
    for (final message in view.recentMessages.reversed) {
      if (message.attemptId != open.id || message.helpKind == null) continue;
      if (message.helpKind == MessageHelpKind.grade) continue;
      final status = savedAnswerStatus(message);
      final problem =
          status.notices.contains(Notice.answerTruncated) ||
          status.notices.contains(Notice.modelCallFailed) ||
          status.notices.contains(Notice.generationInterrupted) ||
          status.notices.contains(Notice.userStopped);
      if (!problem) break;
      final mode = switch (message.helpKind!) {
        MessageHelpKind.hint => BuddyMode.hint,
        MessageHelpKind.explain => BuddyMode.explain,
        MessageHelpKind.check => BuddyMode.check,
        MessageHelpKind.grade => BuddyMode.grade,
        MessageHelpKind.unknown => BuddyMode.hint,
      };
      final recovered = AnswerOutcome(
        text: message.content,
        fromModel: message.payload?.fromModel ?? true,
        stopped: message.payload?.stopped ?? false,
        interrupted: message.payload?.interrupted ?? false,
        modelFailed: message.payload?.modelFailed ?? false,
        notices: status.notices,
        failure: status.failure,
        quotaReason: status.quotaReason,
      );
      _lastHelpMode = mode;
      _lastHelpOutcome = recovered;
      _lastHelpNotice = mergeAnswerNotice(
        answerNoticeText(recovered),
        const [],
      );
      _lastDeliveredHintLevel = null;
      if (mode == BuddyMode.hint) {
        _lastHelpLevel =
            message.payload?.hintLevel ??
            _clampHintLevel(open.maxHintLevel + 1);
      }
      break;
    }
  }

  /// 这道题是否真的有来源讨论。
  String? _originDiscussionOf(QuestionView view) => view.originConversationId;

  /// 读取来源讨论的标题；没有来源讨论时清空，不发请求。
  void _loadOriginTitle(String? conversationId) {
    if (conversationId == _originConversationId) return;
    _originConversationId = conversationId;
    _originTitle = null;
    if (conversationId == null) return;
    final scope = AppScope.of(context);
    unawaited(() async {
      try {
        final record = await scope.chat.discussion.byId(conversationId);
        if (!mounted || _originConversationId != conversationId) return;
        setState(() => _originTitle = record?.displayTitle);
      } catch (_) {
        // 读不到标题时题卡上仍显示“来自讨论：原讨论”，入口照常可用。
      }
    }());
  }

  // ───────────────────────── 草稿与自动保存 ─────────────────────────

  AnswerDraft get _draft => AnswerDraft(
    answer: _answerDraft.text,
    solution: _solutionDraft.text,
    feedback: _feedbackDraft.text,
    checkable: _checkableDraft.text,
  );

  bool get _hasPendingDraft => _draft != _lastSavedDraft;

  void _onDraftFocusChanged() {
    final focused = _draftFocus.hasFocus;
    if (focused == _draftFocused || !mounted) return;
    setState(() => _draftFocused = focused);
  }

  void _onDraftChanged() {
    if (_applyingDraft || _submittedView) return;
    _autoSaveTimer?.cancel();
    final dirty = _hasPendingDraft;
    if (mounted) {
      setState(() {
        if (dirty) {
          _draftSaveState = DraftSaveStatus.saving;
        } else if (_draftSaveState == DraftSaveStatus.saving) {
          _draftSaveState = _lastSavedDraft.hasContent
              ? DraftSaveStatus.saved
              : DraftSaveStatus.idle;
        }
      });
    }
    if (!dirty) return;
    _autoSaveTimer = Timer(const Duration(milliseconds: 600), () {
      unawaited(_autoSave());
    });
  }

  Future<void> _autoSave() async {
    if (!mounted ||
        _submittedView ||
        _busy ||
        _leaving ||
        _applyingDraft ||
        !_hasPendingDraft) {
      return;
    }
    await _saveDraft(notify: false);
  }

  /// 保存整份草稿；检查、提示、提交、离开与暂停前都先调用它。
  Future<bool> _saveDraft({bool notify = false}) async {
    final draft = _draft;
    if (draft == _lastSavedDraft) {
      if (mounted) {
        final next = _lastSavedDraft.hasContent
            ? DraftSaveStatus.saved
            : DraftSaveStatus.idle;
        if (_draftSaveState != next) {
          setState(() => _draftSaveState = next);
        }
      }
      if (notify && mounted) showToast(context, '草稿已保存');
      return true;
    }
    final service = AppScope.of(context).chat.learning;
    try {
      final attempt = await service.openAttempt(widget.questionId);
      await service.saveDraft(
        attemptId: attempt.id,
        draftText: _answerDraft.text,
        solutionNote: _solutionDraft.text,
      );
      if (!mounted) return true;
      setState(() {
        _draftAttemptId = attempt.id;
        _lastSavedDraft = draft;
        _draftSaveState = DraftSaveStatus.saved;
        if (_draftSaveFailed) {
          _draftSaveFailed = false;
          if (_failure != null && !_failureIsHelp) {
            _failure = null;
            _failureRetry = null;
            _failureRetryLabel = null;
          }
        }
      });
      if (notify) showToast(context, '草稿已保存');
      return true;
    } catch (error, stack) {
      if (!mounted) return false;
      setState(() {
        _draftSaveFailed = true;
        _draftSaveState = DraftSaveStatus.failed;
        _failureIsHelp = false;
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '保存草稿',
          kind: 'learning_draft_save',
          kept: '已经写下的内容还在页面上',
          next: '可以再点一次保存',
        );
        _failureRetry = () => unawaited(_retrySave());
        _failureRetryLabel = '重试保存';
      });
      return false;
    }
  }

  Future<void> _retrySave() async {
    if (_busy || _submittedView) return;
    _autoSaveTimer?.cancel();
    setState(() => _draftSaveState = DraftSaveStatus.saving);
    await _saveDraft(notify: false);
  }

  /// 把符号插到草稿光标处；没有有效选区时追加到末尾。
  void _insertSymbol(String symbol) {
    if (_submittedView || _busy) return;
    final value = _answerDraft.value;
    final text = value.text;
    var start = value.selection.isValid ? value.selection.start : text.length;
    var end = value.selection.isValid ? value.selection.end : text.length;
    if (start < 0 || end < start || end > text.length) {
      start = text.length;
      end = text.length;
    }
    final next = text.replaceRange(start, end, symbol);
    _answerDraft.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + symbol.length),
    );
    if (!_draftFocus.hasFocus) _draftFocus.requestFocus();
  }

  /// 草稿最后一行（跳过末尾空行）及其行号；只用于“检查这一步”。
  ({int lineNo, String text})? _lastDraftLine() {
    final raw = _answerDraft.text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n');
    if (raw.trim().isEmpty) return null;
    final lines = raw.split('\n');
    var index = lines.length - 1;
    while (index >= 0 && lines[index].trim().isEmpty) {
      index--;
    }
    if (index < 0) return null;
    return (lineNo: index + 1, text: lines[index].trim());
  }

  // ───────────────────────── 提示、检查与失败恢复 ─────────────────────────

  int get _maxHint =>
      _view?.openAttempt?.maxHintLevel ?? _form?.maxHintLevel ?? 0;

  int get _nextHintLevel => _clampHintLevel(_maxHint + 1);

  int _clampHintLevel(int value) {
    if (value < 1) return 1;
    if (value > maxHintLevelLimit) return maxHintLevelLimit;
    return value;
  }

  bool _helpFailed(AnswerOutcome? outcome) {
    if (outcome == null) return false;
    final notices = outcome.notices;
    return outcome.modelFailed ||
        notices.contains(Notice.modelCallFailed) ||
        notices.contains(Notice.generationInterrupted) ||
        notices.contains(Notice.answerTruncated) ||
        notices.contains(Notice.userStopped);
  }

  bool _helpNeedsModel(AnswerOutcome? outcome) =>
      outcome != null && (!outcome.fromModel || _helpFailed(outcome));

  Future<void> _onHintButton() async {
    if (_busy || _submittedView) return;
    final maxHint = _maxHint;
    if (maxHint >= maxHintLevelLimit) return;
    if (maxHint >= maxHintLevelLimit - 1) {
      await _requestFullExplanation();
      return;
    }
    await _askHelp(BuddyMode.hint, hintLevel: maxHint + 1);
  }

  /// 看完整讲解：复习/抽查等防剧透场景先拉起页内确认面板，非复习直接请求 L5。
  Future<void> _requestFullExplanation() async {
    if (_busy || _submittedView) return;
    final view = _view;
    if (view == null) return;
    if (_maxHint >= maxHintLevelLimit) return;
    if (_isSpoilerHidden(view)) {
      final confirmed = await _confirmFullExplanation();
      if (confirmed != true || !mounted) return;
    }
    await _askHelp(
      BuddyMode.hint,
      hintLevel: maxHintLevelLimit,
      revealHistoryInReview: true,
    );
  }

  Future<bool?> _confirmFullExplanation() {
    FocusScope.of(context).unfocus();
    final theme = context.zhixin;
    return showZhixinSheet<bool>(
      context: context,
      title: '看完整讲解',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '这次记为按提示完成，掌握度最多到模糊，明天再出现。',
            style: theme.text.bodyMedium.copyWith(height: 1.6),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: () => Navigator.of(sheetContext).pop(false),
                child: const Text('先不看'),
              ),
              quizButton(
                key: const ValueKey('confirm-full-explanation'),
                label: '看完整讲解',
                onPress: () => Navigator.of(sheetContext).pop(true),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 检查这一步：先拉起页内面板写明检查第几行，确认后只把最后一行交给检查。
  Future<void> _startCheck() async {
    if (_busy || _submittedView) return;
    final last = _lastDraftLine();
    if (last == null) {
      setState(() {
        _failure = null;
        _failureIsHelp = false;
        _failureRetry = null;
        _failureRetryLabel = null;
        _hint = '先写下要检查的步骤，再从最后一行开始检查。';
      });
      return;
    }
    FocusScope.of(context).unfocus();
    final theme = context.zhixin;
    final confirmed = await showZhixinSheet<bool>(
      context: context,
      title: '检查这一步',
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '检查第 ${last.lineNo} 行',
            style: sheetContext.zhixin.text.titleMedium,
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: ShapeDecoration(
              color: theme.colors.card,
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${last.lineNo}',
                  style: theme.text.figures.copyWith(
                    fontSize: 13,
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    last.text,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: theme.text.bodyMedium,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '只看这一行，不给后续步骤，也不算提交。',
            style: theme.text.bodySmall.copyWith(
              fontSize: 13,
              color: theme.colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 8,
            children: [
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: () => Navigator.of(sheetContext).pop(false),
                child: const Text('取消'),
              ),
              quizButton(
                key: const ValueKey('confirm-check-line'),
                label: '检查这一行',
                onPress: () => Navigator.of(sheetContext).pop(true),
              ),
            ],
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _askHelp(
      BuddyMode.check,
      draftInput: last.text,
      checkLineNo: last.lineNo,
    );
  }

  /// 提示与检查共用一次求助：先落草稿，再调 help；只把成功交付记为提示等级。
  Future<void> _askHelp(
    BuddyMode mode, {
    int? hintLevel,
    String? draftInput,
    int? checkLineNo,
    bool? revealHistoryInReview,
  }) async {
    if (_busy || _submittedView) return;
    final app = AppScope.of(context);
    final service = app.chat.learning;
    final revealHistory = revealHistoryInReview ?? _revealHistoryInReview;
    final progress = AnswerProgress();
    final cancel = LlmCancelToken(progress: progress);
    final token = ++_helpToken;
    _cancelToken = cancel;
    _helpStream.begin(progress);
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _hint = null;
      _lastHelpOutcome = null;
      _lastHelpNotice = null;
      _lastHelpMode = mode;
      _lastHelpLevel = hintLevel;
      _lastDeliveredHintLevel = null;
      _lastCheckLineNo = checkLineNo;
      _lastHelpDraftInput = draftInput ?? _answerDraft.text;
      _lastHelpRevealHistory = revealHistory;
    });
    final saved = await _saveDraft(notify: false);
    if (!saved || cancel.isCancelled || token != _helpToken) {
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      if (mounted && token == _helpToken) setState(() => _busy = false);
      return;
    }
    try {
      final brought = app.broughtSources.identities;
      final result = await service.help(
        questionId: widget.questionId,
        mode: mode,
        hintLevel: hintLevel,
        reviewMode: widget.reviewMode || _independentRedo || _autoRedoPending,
        revealHistoryInReview: revealHistory,
        draftInput: draftInput ?? _answerDraft.text,
        broughtIdentities: brought,
        cancelToken: cancel,
        onText: (text) {
          if (!mounted || !_helpStream.active || token != _helpToken) return;
          _helpStream.showPartial(text);
        },
      );
      app.broughtSources.clear();
      if (!mounted || token != _helpToken) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.requestSettle(immediate: context.reduceMotion);
      setState(() {
        _lastHelpOutcome = result.outcome;
        _lastHelpMode = mode;
        _lastHelpLevel = hintLevel;
        _lastDeliveredHintLevel = result.deliveredHintLevel;
        _lastHelpNotice = mergeAnswerNotice(
          answerNoticeText(result.outcome),
          result.skipped,
        );
      });
    } catch (error, stack) {
      if (!mounted || token != _helpToken) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      setState(() {
        _lastHelpOutcome = null;
        _lastHelpNotice = null;
        _failureIsHelp = true;
        _failureRetry = () => unawaited(_retryLastHelp());
        _failureRetryLabel = '重试这次回答';
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '获取帮助',
          kind: 'learning_help',
          kept: '题目与草稿已经保存',
          next: retryNext,
        );
      });
    } finally {
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      if (mounted && token == _helpToken) setState(() => _busy = false);
    }
  }

  /// 停止本次生成。
  void _stopHelp() {
    _helpStream.markStopped();
    _cancelToken?.cancel();
  }

  /// 用同一个模式、同一级提示或同一行草稿重试上一次求助。
  Future<void> _retryLastHelp() async {
    if (_busy || _submittedView) return;
    final mode = _lastHelpMode;
    if (mode == null) return;
    if (mode == BuddyMode.hint) {
      await _askHelp(
        BuddyMode.hint,
        hintLevel: _clampHintLevel(_lastHelpLevel ?? _nextHintLevel),
        revealHistoryInReview: _lastHelpRevealHistory,
      );
    } else if (mode == BuddyMode.check) {
      final last = _lastDraftLine();
      final text = (_lastHelpDraftInput?.trim().isNotEmpty ?? false)
          ? _lastHelpDraftInput!.trim()
          : (last?.text ?? '');
      if (text.isEmpty) {
        setState(() => _hint = '先写下要检查的步骤，再从最后一行开始检查。');
        return;
      }
      await _askHelp(
        BuddyMode.check,
        draftInput: text,
        checkLineNo: _lastCheckLineNo ?? last?.lineNo,
      );
    } else if (mode == BuddyMode.grade) {
      final form = _form;
      if (form != null) await _grade(form);
    } else if (mode == BuddyMode.explain || mode == BuddyMode.chat) {
      await _askHelp(mode);
    }
  }

  String _checkTitle() =>
      _lastCheckLineNo == null ? '检查这一步' : '检查第 $_lastCheckLineNo 行';

  /// 失败后的恢复按钮：已登录给重试，未登录或需要重新登录时并排给登录入口。
  Widget _recoveryButtons(AnswerOutcome? outcome) {
    final status = outcome == null
        ? const SavedAnswerStatus()
        : SavedAnswerStatus(
            notices: outcome.notices,
            failure: outcome.failure,
            quotaReason: outcome.quotaReason,
          );
    final retry = outcome == null || _helpFailed(outcome) || !outcome.fromModel;
    final mode = _lastHelpMode;
    return ModelRecoveryButtons(
      signedIn: _configured,
      loginRequired: status.loginRequired,
      primaryLabel: retry
          ? (mode == BuddyMode.check ? '重试这次检查' : '重试这次回答')
          : '用模型重新获取',
      onPrimary: () => unawaited(_retryLastHelp()),
      onSignIn: () => unawaited(_openModelAccount()),
      onPurchasePoints: status.canPurchasePoints
          ? () => unawaited(openAccount(context))
          : null,
      enabled: !_busy,
    );
  }

  Future<void> _openModelAccount() async {
    await openAccount(context);
    if (mounted) await _readConfigured();
  }

  // ───────────────────────── 提交与订正 ─────────────────────────

  /// 点“提交作答”：先保存草稿、固定快照并进入订正视图；有模型时先批改开放尝试，
  /// 此时还不 submit、不改掌握度。
  Future<void> _beginCorrection() async {
    if (_busy || _submittedView) return;
    final answer = _answerDraft.text.trim();
    if (answer.isEmpty) {
      setState(() {
        _failure = null;
        _failureIsHelp = false;
        _failureRetry = null;
        _failureRetryLabel = null;
        _hint = '先写下答案或关键步骤，草稿会留在记录里。';
      });
      return;
    }
    final scope = AppScope.of(context);
    final service = scope.chat.learning;
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _hint = null;
    });
    try {
      final saved = await _saveDraft(notify: false);
      if (!saved) {
        if (mounted) setState(() => _busy = false);
        return;
      }
      if (!mounted) return;
      final attempt = await service.openAttempt(widget.questionId);
      final revealed = await service.loadQuestion(
        widget.questionId,
        reviewMode: widget.reviewMode,
        revealHistory: true,
      );
      if (!mounted) return;
      final prior = revealed.attempts
          .where((item) => item.submitted && item.id != attempt.id)
          .toList(growable: false);
      final form = CorrectionForm(
        attemptId: attempt.id,
        answer: answer,
        solutionNote: _solutionDraft.text,
        feedback: _feedbackDraft.text.trim(),
        userBasis: nullableText(_checkableDraft.text),
        maxHintLevel: attempt.maxHintLevel,
        masteryBefore: revealed.question.mastery,
        intervalBefore: revealed.question.intervalDays,
        reviewCountBefore: revealed.question.reviewCount,
        history: prior,
        referenceSolution: revealed.question.referenceSolution.trim(),
        conversationId: _originConversationId,
        modelIsCorrect: attempt.isCorrect,
      );
      // 先按“正在批改”占住按钮与自评；没有模型时查完再退回无批改段。
      form.grading = true;
      setState(() {
        _form = form;
        _submittedView = true;
        _confirmed = false;
        _receiptId = null;
        _selfEval = null;
        _manualMastery = null;
        _appliedTransition = null;
        _formBeforeConfirm = null;
        _revealHistoryInReview = true;
        _draftFocus.unfocus();
      });
      _retryRead();
      _scrollToTop();
      // 进入订正时再确认一次模型是否可用：登录可能在打开页面之后才完成，
      // 只看页面首次读到的配置会把这次作答误当成“没有模型”。
      var modelReady = _configured;
      if (!modelReady) {
        try {
          modelReady = await AppScope.of(context).modelReady();
          if (modelReady) _configured = true;
        } catch (_) {
          modelReady = false;
        }
      }
      if (!mounted) return;
      if (!modelReady || _form != form || !_submittedView) {
        if (modelReady) return;
        setState(() {
          form.grading = false;
          _busy = false;
        });
      } else {
        await _grade(form);
      }
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failureIsHelp = false;
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '提交作答',
          kind: 'learning_correction',
          kept: '答案还留在页面上',
          next: retryNext,
        );
        _failureRetry = () => unawaited(_beginCorrection());
        _failureRetryLabel = '重试提交作答';
      });
    }
  }

  /// 对开放中的尝试发起模型批改；结论只是建议，用户确认后才随 submit 落库。
  Future<void> _grade(CorrectionForm form) async {
    if (!_submittedView || _form != form) return;
    final app = AppScope.of(context);
    final token = ++_gradeToken;
    final progress = AnswerProgress();
    final cancel = LlmCancelToken(progress: progress);
    _cancelToken = cancel;
    _helpStream.begin(progress);
    setState(() {
      _busy = true;
      form.grading = true;
      form.gradeAttempted = true;
      form.graded = false;
      form.modelResult = null;
      form.gradeText = '';
      form.gradeFeedback = '';
      form.modelBasis = '';
      form.firstErrorPoint = null;
      form.gradeNotice = null;
      form.gradeStatus = null;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
    });
    try {
      final result = await app.chat.learning.help(
        questionId: widget.questionId,
        mode: BuddyMode.grade,
        reviewMode: widget.reviewMode || _independentRedo || _autoRedoPending,
        revealHistoryInReview: true,
        draftInput: form.answer,
        broughtIdentities: app.broughtSources.identities,
        cancelToken: cancel,
        onText: (text) {
          if (!mounted || token != _gradeToken) return;
          _helpStream.showPartial(text);
        },
      );
      app.broughtSources.clear();
      if (!mounted || token != _gradeToken || _form != form) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.requestSettle(immediate: context.reduceMotion);
      final grade = result.gradeResult;
      final outcome = result.outcome;
      final updated = result.attempt;
      final feedback = (grade?.feedback ?? updated.feedback).trim();
      setState(() {
        form.grading = false;
        form.graded = grade != null;
        form.modelResult = grade?.modelResult ?? updated.modelResult;
        form.modelIsCorrect = updated.isCorrect;
        form.modelBasis = (grade?.modelBasis ?? updated.modelBasis ?? '')
            .trim();
        form.firstErrorPoint = grade?.firstErrorPoint;
        form.gradeFeedback = feedback;
        form.gradeText = outcome.text.trim().isNotEmpty
            ? outcome.text.trim()
            : feedback;
        form.gradeStatus = SavedAnswerStatus(
          notices: outcome.notices,
          failure: outcome.failure,
          quotaReason: outcome.quotaReason,
        );
        form.gradeNotice = grade == null
            ? (mergeAnswerNotice(answerNoticeText(outcome), result.skipped) ??
                  '模型这次没有给出批改结论，可以自己判断对错，或重新批改。')
            : mergeAnswerNotice(answerNoticeText(outcome), result.skipped);
        if (grade != null) {
          _selfEval = initialSelfEvaluation(grade.modelResult);
          _manualMastery = null;
        } else {
          _selfEval = null;
          _manualMastery = null;
        }
        _busy = false;
      });
    } catch (error, stack) {
      if (!mounted || token != _gradeToken || _form != form) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      setState(() {
        form.grading = false;
        form.graded = false;
        form.modelResult = null;
        form.gradeNotice = describeFailure(
          context,
          error,
          stack,
          action: '批改这次作答',
          kind: 'learning_grade',
          kept: '答案还留在订正页上',
          next: retryNext,
        );
        _busy = false;
      });
    } finally {
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      if (mounted && token == _gradeToken && form.grading == false) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openModelAccountThenGrade(CorrectionForm form) async {
    await _openModelAccount();
    if (mounted && _form == form && _submittedView) await _grade(form);
  }

  Widget? _gradeActions(CorrectionForm form) {
    if (_busy || !form.gradeAttempted || form.graded || form.grading) {
      return null;
    }
    final status = form.gradeStatus;
    return ModelRecoveryButtons(
      signedIn: _configured,
      loginRequired: status?.loginRequired ?? false,
      primaryLabel: '重试这次批改',
      onPrimary: () => unawaited(_grade(form)),
      onSignIn: () => unawaited(_openModelAccountThenGrade(form)),
      onPurchasePoints: status?.canPurchasePoints == true
          ? () => unawaited(openAccount(context))
          : null,
      enabled: !_busy,
    );
  }

  void _onSelectSelfEval(SelfEvaluation evaluation) {
    if (_busy || _confirmed || _form?.grading == true) return;
    setState(() {
      _selfEval = evaluation;
      _manualMastery = null;
    });
  }

  void _onSelectMastery(QuestionMastery mastery) {
    if (_busy || _confirmed || _form?.grading == true) return;
    if (mastery == QuestionMastery.unknown) return;
    setState(() => _manualMastery = mastery);
  }

  void _onClearMasteryOverride() {
    if (_busy || _confirmed || _form?.grading == true) return;
    setState(() => _manualMastery = null);
  }

  /// 确认提交：把选定自评与手改档位一起交给 submit，成功后出现回执与“撤销”。
  Future<void> _confirmSubmit() async {
    final form = _form;
    if (_busy || form == null || _confirmed || _submittedView == false) return;
    final scope = AppScope.of(context);
    final now = scope.timePolicy.now;
    final plan = form.masteryPlan(
      selection: _selfEval,
      manualOverride: _manualMastery,
      now: now,
    );
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
    });
    try {
      final result = await scope.chat.learning.submit(
        attemptId: form.attemptId,
        answerText: form.answer,
        solutionNote: form.solutionNote,
        isCorrect: _selfEval?.isCorrect,
        userBasis: form.userBasis,
        feedback: form.feedback,
        masteryOverride: _manualMastery,
      );
      ZhixinHaptics.medium();
      if (!mounted) return;
      setState(() {
        _confirmed = true;
        _receiptId = result.receiptId;
        _appliedTransition = plan.transition;
        _formBeforeConfirm = (
          selfEval: _selfEval,
          manualMastery: _manualMastery,
        );
        _busy = false;
        _independentRedo = false;
        _lastHelpOutcome = null;
        _lastHelpMode = null;
        _lastHelpLevel = null;
        _lastHelpNotice = null;
        _lastDeliveredHintLevel = null;
        _lastHelpRevealHistory = false;
      });
      _retryRead();
      _scrollToTop();
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failureIsHelp = false;
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '记录这次作答',
          kind: 'learning_submit',
          kept: '答案还留在订正页上',
          next: retryNext,
        );
        _failureRetry = () => unawaited(_confirmSubmit());
        _failureRetryLabel = '重试确认';
      });
    }
  }

  /// 撤销本次提交：撤回记录与调度，并恢复确认前的自评、手改档位与确认按钮。
  Future<void> _undoConfirm() async {
    final receiptId = _receiptId;
    if (receiptId == null || _busy) return;
    final snapshot = _formBeforeConfirm;
    setState(() => _busy = true);
    await undoCommitWithFeedback(
      context,
      receiptId,
      onUndone: () {
        if (!mounted) return;
        setState(() {
          _confirmed = false;
          _receiptId = null;
          _appliedTransition = null;
          _failure = null;
          _failureIsHelp = false;
          _failureRetry = null;
          _failureRetryLabel = null;
          _selfEval = snapshot?.selfEval;
          _manualMastery = snapshot?.manualMastery;
          _formBeforeConfirm = null;
          _revealHistoryInReview = false;
          _busy = false;
        });
        _retryRead();
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  /// 退出订正视图回草稿：不提交、不改掌握度；草稿还留在开放尝试里。
  void _exitCorrection() {
    if (!_submittedView || _confirmed) return;
    _gradeToken++;
    _cancelToken?.cancel();
    _helpStream.fail();
    _autoSaveTimer?.cancel();
    setState(() {
      _submittedView = false;
      _confirmed = false;
      _receiptId = null;
      _form = null;
      _selfEval = null;
      _manualMastery = null;
      _appliedTransition = null;
      _formBeforeConfirm = null;
      _revealHistoryInReview = false;
      _busy = false;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _hint = null;
      _lastHelpOutcome = null;
      _lastHelpMode = null;
      _lastHelpLevel = null;
      _lastHelpNotice = null;
      _lastDeliveredHintLevel = null;
      _lastCheckLineNo = null;
      _lastHelpDraftInput = null;
      _lastHelpRevealHistory = false;
    });
    _retryRead();
  }

  // ───────────────────────── 跳过、下一题与离开 ─────────────────────────

  LearningRoundKind? get _roundKind {
    final queue = widget.reviewQueue;
    if (queue == null || queue.isEmpty) return null;
    return widget.reviewKind;
  }

  bool get _isRound => _roundKind != null;

  bool get _reviewContext =>
      widget.reviewMode ||
      widget.reviewKind != null ||
      (widget.reviewQueue?.isNotEmpty ?? false) ||
      _independentRedo ||
      _autoRedoPending;

  bool _isSpoilerHidden(QuestionView view) =>
      view.hideSpoilers || _independentRedo || _autoRedoPending;

  String _headerTitle() {
    final kind = _roundKind;
    if (kind != null) {
      final queue = widget.reviewQueue!;
      return '${kind.label} ${widget.reviewIndex + 1} / ${queue.length}';
    }
    return '题目';
  }

  String get _postConfirmLabel {
    if (_isRound) return '下一题';
    final conversationId = _form?.conversationId;
    if (!widget.reviewMode && conversationId != null) return '回到讨论';
    return '完成';
  }

  /// 跳过每日复习或把题移出主动抽查本轮：不改掌握度，推进到下一题。
  Future<void> _skipOrRemove() async {
    final kind = _roundKind;
    final queue = widget.reviewQueue;
    if (_busy || _leaving || kind == null || queue == null || queue.isEmpty) {
      return;
    }
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
    });
    try {
      final saved = await _saveDraft(notify: false);
      if (!saved || !mounted) return;
      if (kind == LearningRoundKind.daily) {
        await AppScope.of(context).chat.learning.skipReview(widget.questionId);
      }
      if (!mounted) return;
      final nextIndex = widget.reviewIndex + 1;
      final message = kind == LearningRoundKind.daily
          ? '已推迟，24 小时后再出现'
          : '已移出本轮';
      if (nextIndex < queue.length) {
        showToast(context, message);
        await replaceReviewQuestion(
          context,
          queue,
          kind: kind,
          index: nextIndex,
        );
        return;
      }
      showToast(context, message);
      if (mounted) Navigator.of(context).maybePop();
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '跳过这道题',
          kind: 'learning_skip_review',
          kept: '复习时间保持原样',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _nextReviewQuestion() async {
    if (_busy) return;
    final queue = widget.reviewQueue;
    if (queue == null || queue.isEmpty) {
      _finish();
      return;
    }
    final nextIndex = widget.reviewIndex + 1;
    if (nextIndex >= queue.length) {
      showToast(context, '这一轮做完了');
      _finish();
      return;
    }
    await replaceReviewQuestion(
      context,
      queue,
      kind: _roundKind ?? LearningRoundKind.active,
      index: nextIndex,
    );
  }

  void _finish() {
    if (mounted) Navigator.of(context).maybePop();
  }

  Future<void> _postConfirmAction() async {
    if (_busy) return;
    if (_isRound) {
      await _nextReviewQuestion();
      return;
    }
    final conversationId = _form?.conversationId;
    if (!widget.reviewMode && conversationId != null) {
      await _returnToDiscussion(conversationId);
      return;
    }
    _finish();
  }

  /// 回到来源讨论：退出学习页并把 planItemId 一并交给讨论页。
  Future<void> _returnToDiscussion(String conversationId) async {
    final navigator = Navigator.of(context);
    if (widget.fromDiscussion && navigator.canPop()) {
      navigator.pop();
      return;
    }
    if (navigator.canPop()) navigator.pop();
    await openDiscussion(
      navigator.context,
      conversationId,
      planItemId: widget.planItemId,
    );
  }

  /// 重做这道题：把已有开放草稿清成独立重做（没有草稿时新建），隐藏参考解法与历次作答。
  Future<void> _startRedo() async {
    if (_busy || _submittedView) return;
    _autoSaveTimer?.cancel();
    final service = AppScope.of(context).chat.learning;
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _hint = null;
      _lastHelpOutcome = null;
      _lastHelpMode = null;
      _lastHelpLevel = null;
      _lastHelpNotice = null;
      _lastDeliveredHintLevel = null;
      _lastCheckLineNo = null;
      _lastHelpDraftInput = null;
      _lastHelpRevealHistory = false;
    });
    try {
      await service.openAttempt(widget.questionId, independentRedo: true);
      if (!mounted) return;
      _autoSaveTimer?.cancel();
      _applyingDraft = true;
      try {
        _answerDraft.clear();
        _solutionDraft.clear();
        _feedbackDraft.clear();
        _checkableDraft.clear();
      } finally {
        _applyingDraft = false;
      }
      setState(() {
        _independentRedo = true;
        _revealHistoryInReview = false;
        _draftAttemptId = null;
        _lastSavedDraft = const AnswerDraft();
        _draftSaveState = DraftSaveStatus.idle;
        _draftSaveFailed = false;
        _draftFocus.unfocus();
      });
      _retryRead();
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '开始独立重做',
          kind: 'learning_redo_start',
          kept: '原来的草稿与历次尝试没有改动',
          next: '可以返回学习库再打开这道题',
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editTags(Question question) async {
    final raw = await showZhixinDialog<String>(
      context: context,
      builder: (_) => TagEditorDialog(
        initialText: question.tags.map((tag) => tag.name).join('、'),
      ),
    );
    if (raw == null || !mounted) return;
    final names = raw
        .split(RegExp(r'[,，、\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList(growable: false);
    try {
      await AppScope.of(context).chat.learning
          .setQuestionTags(question.id, names);
      if (mounted) showToast(context, '知识点标签已更新');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '保存知识点标签',
          kind: 'learning_tags',
          kept: '原有标签未改动',
          next: retryNext,
        ),
      );
    }
  }

  Future<void> _mergeQuestion(Question target) async {
    if (_busy || !await _saveDraft() || !mounted) return;
    final learning = AppScope.of(context).chat.learning;
    setState(() => _busy = true);
    try {
      final choices = await learning.withQuestionTags(
        (await learning.listQuestions())
            .where((q) => q.id != target.id)
            .toList(),
      );
      if (!mounted) return;
      if (choices.isEmpty) {
        showToast(context, '题库里没有其他题目');
        return;
      }
      final id = await showZhixinSheet<String>(
        context: context,
        title: '选择要并入的题目',
        subtitle: '保留当前题的题干、目标和出处。',
        detents: const [0.7, 0.92],
        builder: (_) => QuestionPicker(questions: choices),
      );
      if (id == null || !mounted) return;
      final source = choices.firstWhere((q) => q.id == id);
      final confirmed = await confirmZhixin(
        context: context,
        title: '合并到当前题？',
        content: Text(
          '“${truncateCodePoints(source.displayStem, 32)}”将移入回收站。作答、题图、解法、知识点、消息、事项和学习记录将归入当前题，复习取较早的到期日。',
          maxLines: 8,
          overflow: TextOverflow.ellipsis,
        ),
        confirmLabel: '合并',
      );
      if (!confirmed || !mounted) return;
      final result = await learning.mergeQuestions(
        sourceId: id,
        targetId: target.id,
      );
      if (!mounted) return;
      showActionToast(
        context,
        '已合并到当前题',
        label: '撤销',
        onPressed: () => undoCommitWithFeedback(context, result.receiptId!),
      );
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '合并题目',
          kind: 'merge_questions',
          kept: '两道题均已保留',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _editQuestion() async {
    if (_busy) return;
    final learning = AppScope.of(context).chat.learning;
    setState(() => _busy = true);
    final Question question;
    try {
      // 防剧透视图里的 referenceSolution 已被置空，编辑前读取完整题目，避免
      // 只改题干时把空串写回参考解法。
      question = (await learning.loadQuestion(
        widget.questionId,
        revealHistory: true,
      )).question;
    } catch (error, stack) {
      if (!mounted) return;
      setState(() => _busy = false);
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '读取题目',
          kind: 'learning_question_edit_read',
          kept: '题目内容保持原样',
          next: retryNext,
        ),
      );
      return;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    final result = await showZhixinDialog<QuestionEditResult>(
      context: context,
      builder: (_) => QuestionEditorDialog(
        initialStem: question.stem,
        initialSolution: question.referenceSolution,
        initialTags: question.tags.map((tag) => tag.name).join('、'),
      ),
    );
    if (result == null || !mounted) return;
    if (result.stem.trim().isEmpty) {
      showToast(context, '题干不能为空');
      return;
    }
    setState(() => _busy = true);
    try {
      await learning.updateQuestionContent(
        question.id,
        stem: result.stem,
        referenceSolution: result.referenceSolution,
        tagNames: result.tagNames,
      );
      if (mounted) showToast(context, '题目已更新');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '保存题目',
          kind: 'learning_question_edit',
          kept: '题目内容保持原样',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 打开这道题的来源讨论：先落下草稿，再把 planItemId 一并转交。
  Future<void> _openDiscussion() async {
    final conversationId = _originConversationId;
    if (conversationId == null || _busy) return;
    FocusScope.of(context).unfocus();
    if (!_confirmed) {
      final saved = await _saveDraft(notify: false);
      if (!saved || !mounted) return;
    }
    final navigator = Navigator.of(context);
    if (widget.fromDiscussion && navigator.canPop()) {
      navigator.pop();
      return;
    }
    await openDiscussion(
      context,
      conversationId,
      planItemId: widget.planItemId,
    );
  }

  Future<void> _arrangeReview(QuestionView view) async {
    if (_busy) return;
    await PlanActions.createItem(
      context,
      conversationId: view.question.conversationId,
      questionId: widget.questionId,
      materialId: view.question.materialId,
      pageNo: view.question.pageNo,
      suggestedTitle: '复习：${plainSummary(view.question.displayStem, max: 32)}',
    );
  }

  /// 返回：编辑时先落草稿再退出；订正未确认时回到草稿；已确认时直接离开。
  Future<void> _handleBack() async {
    if (_leaving) return;
    if (_submittedView) {
      if (_confirmed) {
        await _leave();
        return;
      }
      _exitCorrection();
      return;
    }
    await _leave();
  }

  /// 离开前先落下草稿，落不下就留在页面。
  Future<void> _leave() async {
    if (_leaving) return;
    if (_submittedView) {
      _gradeToken++;
      _cancelToken?.cancel();
      _helpStream.fail();
      if (mounted) Navigator.of(context).pop();
      return;
    }
    _leaving = true;
    _autoSaveTimer?.cancel();
    final saved = await _saveDraft(notify: false);
    if (!saved) {
      _leaving = false;
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  bool _canPop(QuestionView? view) {
    if (view == null) return true;
    if (_submittedView) return _confirmed;
    return !_hasPendingDraft;
  }

  void _scrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final controller in [_scroll, _workScroll]) {
        if (!controller.hasClients) continue;
        if (context.reduceMotion) {
          controller.jumpTo(0);
        } else {
          unawaited(
            controller.animateTo(
              0,
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOut,
            ),
          );
        }
      }
    });
  }

  DateTime _now() => AppScope.of(context).timePolicy.now;

  // ───────────────────────── 界面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    return LiveView<QuestionView>(
      stream: _stream,
      onData: _onQuestion,
      onError: _onQuestionError,
      builder: (context, data, loading) {
        // 只用订阅传进来的这一份：页面字段只给回调读，不参与这次渲染。
        final view = data;
        return SourcePanes(
          materialId: view?.question.materialId,
          page: view?.question.pageNo,
          child: PopScope<void>(
            canPop: _canPop(view),
            onPopInvokedWithResult: (didPop, _) {
              if (didPop) return;
              unawaited(_handleBack());
            },
            child: DetailScaffold(
              primaryScrollController: _scroll,
              // 宽屏两栏时正文放宽到 [learningMaxWidth]；窄屏时不受影响。
              maxContentWidth: learningMaxWidth,
              header: ZhixinHeader(
                title: ZhixinHero(
                  tag: ZhixinHeroTags.continueEntry(widget.questionId),
                  child: Text(_headerTitle()),
                ),
                showBack: true,
                onBack: view == null ? null : () => unawaited(_handleBack()),
                actions: [
                  if (view != null)
                    moreMenu(itemsBuilder: () => _menuItems(view)),
                ],
              ),
              child: Builder(
                builder: (context) => view == null
                    ? _readPlaceholder(context)
                    : _questionBody(context, view),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _readPlaceholder(BuildContext context) {
    final theme = context.zhixin;
    if (_readError == null) {
      return Padding(
        padding: theme.space.scrollInsets(context),
        child: const ListSkeleton(rows: 3),
      );
    }
    return Padding(
      padding: theme.space.scrollInsets(context),
      child: InlineNotice(message: _readError!, onRetry: _retryRead),
    );
  }

  List<ZhixinMenuItem> _menuItems(QuestionView view) {
    final maxHint = _submittedView ? (_form?.maxHintLevel ?? 0) : _maxHint;
    final items = <ZhixinMenuItem>[];
    if (!_submittedView) {
      if (_isRound) {
        final daily = _roundKind == LearningRoundKind.daily;
        items.add(
          ZhixinMenuItem(
            label: daily ? '跳过，24 小时后再出现' : '移出本轮',
            subtitle: '不改掌握度',
            enabled: !_busy,
            onSelected: () => unawaited(_skipOrRemove()),
          ),
        );
      }
      items.add(
        ZhixinMenuItem(
          label: '查看完整讲解',
          subtitle: maxHint >= maxHintLevelLimit ? '已经看过完整讲解' : null,
          enabled: !_busy && maxHint < maxHintLevelLimit,
          onSelected: () => unawaited(_requestFullExplanation()),
        ),
      );
      if (!_reviewContext) {
        items.add(
          ZhixinMenuItem(
            label: '重做这道题',
            enabled: !_busy,
            onSelected: () => unawaited(_startRedo()),
          ),
        );
      }
    }
    if (!_isRound && !_reviewContext && !_submittedView) {
      items.add(
        ZhixinMenuItem(
          label: '合并其他题目',
          enabled: !_busy,
          onSelected: () => unawaited(_mergeQuestion(view.question)),
        ),
      );
    }
    items.add(
      ZhixinMenuItem(
        label: '编辑题目',
        enabled: !_busy,
        onSelected: () => unawaited(_editQuestion()),
      ),
    );
    return items;
  }

  Widget _questionBody(BuildContext context, QuestionView view) {
    final theme = context.zhixin;
    final editing = !_submittedView;
    final hidden = _isSpoilerHidden(view);
    final images = [
      for (final hash in view.question.imageHashes)
        AppScope.of(context).paths.resolveImage(hash),
    ];
    // 题卡与提示一组（读题、看提示），草稿与订正一组（写、确认）。窄屏按原来
    // 的次序排成一列；宽屏（界面重设计方案第 6 节）左栏放前一组，右栏放后一组
    // 并把底部操作条收在右栏下方，两栏各自滚动。
    final card = <Widget>[];
    final study = <Widget>[];
    final work = <Widget>[];
    if (editing) {
      final lastAttempt = view.attempts
          .where((attempt) => attempt.submitted)
          .firstOrNull;
      card.add(
        QuizQuestionCard(
          question: view.question,
          hidden: hidden,
          imagePaths: images,
          originConversationId: _originConversationId,
          originTitle: _originTitle,
          lastAttempt: lastAttempt,
          showReference: !_reviewContext,
          showOrigin: !_reviewContext,
          showLastAttempt: !_reviewContext,
          onOpenDiscussion: () => unawaited(_openDiscussion()),
          onEditTags: () => unawaited(_editTags(view.question)),
        ),
      );
      if (AppScope.of(context).broughtSources.length > 0) {
        card.add(SizedBox(height: theme.space.gap));
        card.add(_broughtSourcesRow(theme));
      }
      work.add(
        QuizDraftEditor(
          controller: _answerDraft,
          focusNode: _draftFocus,
          enabled: !_busy,
          status: _draftSaveState,
          showNotes: _showNotes,
          onToggleNotes: () => setState(() => _showNotes = !_showNotes),
          solutionController: _solutionDraft,
        ),
      );
      if (_hint != null) {
        work.add(
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: InlineNotice(
              message: _hint!,
              tone: NoticeTone.info,
              margin: EdgeInsets.zero,
            ),
          ),
        );
      }
      if (_failure != null && !_failureIsHelp) {
        work.add(
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: _failureNotice(),
          ),
        );
      }
      study.add(QuizHintLadder(level: view.openAttempt?.maxHintLevel ?? 0));
      study.addAll(_helpCards(context, view));
      final memoryItems = view.memoryItems;
      if (memoryItems.isNotEmpty) {
        study.add(SizedBox(height: theme.space.md));
        for (final item in memoryItems) {
          study.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: MemoryCard(
                item: item,
                onAccept: () => unawaited(_acceptMemory(item)),
                onDismiss: () => unawaited(_dismissMemory(item)),
                onUndo: () => unawaited(_undoMemory(item)),
              ),
            ),
          );
        }
      }
      study.add(SizedBox(height: theme.space.section));
      study.add(_arrangeReviewRow(theme, view));
      study.add(const SizedBox(height: 16));
    } else {
      card.add(
        QuizQuestionCard(
          question: view.question,
          hidden: false,
          imagePaths: images,
          originConversationId: _originConversationId,
          originTitle: _originTitle,
          showReference: false,
          showOrigin: _originConversationId != null,
          showLastAttempt: false,
          onOpenDiscussion: () => unawaited(_openDiscussion()),
          onEditTags: null,
        ),
      );
      work.add(_correctionBody(context, view));
      work.add(const SizedBox(height: 24));
    }
    final bottom = _bottomArea(context, view);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= learningWideBreakpoint) {
          return _wideBody(
            context,
            theme,
            [
              ...card,
              if (study.isNotEmpty) SizedBox(height: theme.space.section),
              ...study,
            ],
            work,
            bottom,
          );
        }
        final children = editing
            ? [
                ...card,
                SizedBox(height: theme.space.section),
                ...work,
                SizedBox(height: theme.space.section),
                ...study,
              ]
            : [...card, SizedBox(height: theme.space.section), ...work];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                key: const ValueKey('learning-scroll'),
                controller: _scroll,
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: theme.space.scrollInsets(context, bottom: 16),
                children: children,
              ),
            ),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: theme.space.page),
              child: bottom,
            ),
          ],
        );
      },
    );
  }

  /// 宽屏两栏：左栏题卡与提示，右栏草稿或订正，底部操作条只占右栏宽度。
  ///
  /// 左栏沿用 [_scroll]，标题栏的收起跟着它走；右栏另用一条控制器，两栏的
  /// 滚动位置互不牵连。两栏之间按页边距留白，不画分隔线。
  Widget _wideBody(
    BuildContext context,
    ZhixinTheme theme,
    List<Widget> left,
    List<Widget> right,
    Widget bottom,
  ) {
    final insets = theme.space.scrollInsets(context, bottom: 16);
    return Row(
      key: const ValueKey('learning-wide'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          flex: 5,
          child: ListView(
            key: const ValueKey('learning-scroll'),
            controller: _scroll,
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: insets.copyWith(right: theme.space.page / 2),
            children: left,
          ),
        ),
        Expanded(
          flex: 6,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: ListView(
                  key: const ValueKey('learning-work-scroll'),
                  controller: _workScroll,
                  primary: false,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: insets.copyWith(left: theme.space.page / 2),
                  children: right,
                ),
              ),
              Padding(
                padding: EdgeInsets.only(
                  left: theme.space.page / 2,
                  right: theme.space.page,
                ),
                child: bottom,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _failureNotice() {
    final retry = _failureRetry;
    return InlineNotice(
      message: _failure!,
      tone: NoticeTone.failure,
      margin: EdgeInsets.zero,
      actions: [
        if (retry != null)
          quizButton(
            label: _failureRetryLabel ?? '重试',
            variant: forui.FButtonVariant.outline,
            onPress: retry,
          ),
      ],
    );
  }

  Widget _correctionNotice() {
    final failure = _failure;
    if (failure == null || _failureIsHelp) return const SizedBox.shrink();
    final retry = _failureRetry;
    return InlineNotice(
      message: failure,
      tone: NoticeTone.failure,
      margin: EdgeInsets.zero,
      actions: [
        if (retry != null && !_confirmed)
          quizButton(
            key: const ValueKey('learning-retry-confirm'),
            label: _failureRetryLabel ?? '重试确认',
            variant: forui.FButtonVariant.outline,
            onPress: retry,
          ),
      ],
    );
  }

  Widget _correctionBody(BuildContext context, QuestionView view) {
    final form = _form;
    if (form == null) {
      return const SizedBox.shrink();
    }
    final now = _now();
    final plan = form.masteryPlan(
      selection: _selfEval,
      manualOverride: _manualMastery,
      now: now,
    );
    return QuizCorrectionView(
      form: form,
      selected: _selfEval,
      manualMastery: _manualMastery,
      plan: plan,
      now: now,
      confirmed: _confirmed,
      applied: _appliedTransition,
      enabled: !_busy,
      onSelectSelfEval: _onSelectSelfEval,
      onSelectMastery: _onSelectMastery,
      onClearMasteryOverride: _onClearMasteryOverride,
      onContinueEditing: _exitCorrection,
      onArrangeReview: () => unawaited(_arrangeReview(view)),
      gradingBody: QuizStreamingBody(buffer: _helpStream, showWaiting: false),
      gradeActions: _gradeActions(form),
      notice: _failure == null ? null : _correctionNotice(),
    );
  }

  /// 帮助卡：已交付的提示卡、正在生成的那一条、检查结果、说明与恢复入口。
  List<Widget> _helpCards(BuildContext context, QuestionView view) {
    final widgets = <Widget>[];
    final openId = view.openAttempt?.id;
    final delivered = <ChatMessage>[];
    for (final message in view.recentMessages) {
      if (message.helpKind != MessageHelpKind.hint) continue;
      final level = message.payload?.hintLevel;
      if (level == null || level <= 0) continue;
      if (message.content.trim().isEmpty) continue;
      if (openId != null &&
          message.attemptId != null &&
          message.attemptId != openId) {
        continue;
      }
      delivered.add(message);
    }
    final streaming = _helpStream.active;
    final outcome = _lastHelpOutcome;
    final mode = _lastHelpMode;
    final level = _lastHelpLevel;
    final deliveredLevels = {
      for (final message in delivered) message.payload!.hintLevel!,
    };
    if (streaming) {
      if (mode == BuddyMode.check) {
        widgets.add(
          QuizCheckCard(
            title: _checkTitle(),
            status: '正在检查',
            child: QuizStreamingBody(buffer: _helpStream),
          ),
        );
      } else if (mode == BuddyMode.hint) {
        final activeLevel =
            _lastDeliveredHintLevel ??
            level ??
            (view.openAttempt?.maxHintLevel ?? 0) + 1;
        final clamped = _clampHintLevel(activeLevel);
        if (!deliveredLevels.contains(clamped)) {
          widgets.add(
            QuizHintCard(
              level: clamped,
              status: '正在生成',
              child: QuizStreamingBody(buffer: _helpStream),
            ),
          );
        }
      }
    } else {
      for (final message in delivered) {
        widgets.add(
          QuizHintCard(
            level: message.payload!.hintLevel!,
            text: message.content.trim(),
          ),
        );
      }
      if (outcome != null && mode == BuddyMode.hint) {
        final text = outcome.text.trim();
        final deliveredLevel = _lastDeliveredHintLevel;
        final duplicate =
            (deliveredLevel != null &&
                deliveredLevels.contains(deliveredLevel)) ||
            (text.isNotEmpty &&
                delivered.any((message) => message.content.trim() == text));
        if (!duplicate) {
          final cardLevel = _clampHintLevel(
            deliveredLevel ??
                level ??
                (view.openAttempt?.maxHintLevel ?? 0) + 1,
          );
          final failed = _helpFailed(outcome);
          widgets.add(
            QuizHintCard(
              level: cardLevel,
              text: text,
              status: failed || !outcome.fromModel ? '这次未计入提示等级' : null,
            ),
          );
        }
      } else if (outcome != null && mode == BuddyMode.check) {
        final text = outcome.text.trim();
        widgets.add(
          QuizCheckCard(
            title: _checkTitle(),
            child: text.isEmpty ? null : MarkdownText(text, large: false),
          ),
        );
      }
    }
    if (streaming) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: quizButton(
              key: const ValueKey('learning-stop-help'),
              label: '停止生成',
              variant: forui.FButtonVariant.ghost,
              prefix: const Icon(FLucideIcons.square, size: 16),
              onPress: _stopHelp,
            ),
          ),
        ),
      );
    }
    final helpFailure = !streaming && _failureIsHelp ? _failure : null;
    final helpNotice = !streaming ? _lastHelpNotice : null;
    final noticeOutcome = !streaming ? outcome : null;
    final needsRecovery =
        !streaming && (helpFailure != null || _helpNeedsModel(noticeOutcome));
    if (helpFailure != null || helpNotice != null) {
      final failed =
          helpFailure != null ||
          (noticeOutcome != null &&
              (noticeOutcome.modelFailed || !noticeOutcome.fromModel));
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: InlineNotice(
            message: helpFailure ?? helpNotice!,
            tone: failed ? NoticeTone.failure : NoticeTone.info,
            margin: EdgeInsets.zero,
            actions: [if (needsRecovery) _recoveryButtons(noticeOutcome)],
          ),
        ),
      );
    } else if (needsRecovery) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _recoveryButtons(noticeOutcome),
        ),
      );
    } else if (helpFailure != null) {
      widgets.add(
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: _failureNotice(),
        ),
      );
    }
    return widgets;
  }

  Widget _broughtSourcesRow(ZhixinTheme theme) {
    final count = AppScope.of(context).broughtSources.length;
    return Row(
      children: [
        Icon(FLucideIcons.listChecks, size: 16, color: theme.colors.primary),
        SizedBox(width: theme.space.xs),
        Expanded(
          child: Text('已加入 $count 条来源，本次回答后清除。', style: theme.text.bodySmall),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          mainAxisSize: MainAxisSize.min,
          onPress: () =>
              setState(() => AppScope.of(context).broughtSources.clear()),
          child: const Text('不带入'),
        ),
      ],
    );
  }

  Widget _arrangeReviewRow(ZhixinTheme theme, QuestionView view) {
    return Align(
      alignment: Alignment.centerRight,
      child: SectionLink(
        label: '安排复习',
        icon: FLucideIcons.calendarPlus,
        onPressed: _busy ? null : () => unawaited(_arrangeReview(view)),
      ),
    );
  }

  /// 底部操作条：草稿聚焦时先显示符号栏；确认后先显示回执条。
  Widget _bottomArea(BuildContext context, QuestionView view) {
    final editing = !_submittedView;
    final children = <Widget>[];
    if (editing && _draftFocused) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: QuizSymbolBar(onSymbol: _insertSymbol),
        ),
      );
    }
    if (!editing && _confirmed && _receiptId != null) {
      children.add(
        QuizReceiptBar(
          onUndo: () => unawaited(_undoConfirm()),
          enabled: !_busy,
        ),
      );
    }
    final Widget bar;
    if (editing) {
      bar = _editActionBar(context);
    } else if (_confirmed) {
      bar = quizButton(
        key: const ValueKey('learning-primary-action'),
        label: _postConfirmLabel,
        onPress: _busy ? null : () => unawaited(_postConfirmAction()),
        expand: true,
      );
    } else {
      bar = quizButton(
        key: const ValueKey('learning-confirm-button'),
        label: '确认',
        onPress: _busy || (_form?.grading ?? false)
            ? null
            : () => unawaited(_confirmSubmit()),
        expand: true,
      );
    }
    // 操作条排在正文下方、不压在内容上，不再套一层玻璃底座：按钮自己就是
    // 实底，外面再包一圈玻璃只是多一道框。左右边距由两种排法各自给，
    // 与上方正文的左右边缘对齐。
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [...children, bar],
      ),
    );
  }

  Widget _editActionBar(BuildContext context) {
    final busy = _busy;
    final maxHint = _maxHint;
    final hintLabel = maxHint >= maxHintLevelLimit
        ? '已看完整讲解'
        : maxHint >= maxHintLevelLimit - 1
        ? '看完整讲解'
        : '要提示 L${maxHint + 1}';
    final hint = quizButton(
      key: const ValueKey('learning-hint-button'),
      label: hintLabel,
      variant: forui.FButtonVariant.outline,
      onPress: busy || maxHint >= maxHintLevelLimit
          ? null
          : () => unawaited(_onHintButton()),
      expand: true,
    );
    final check = quizButton(
      key: const ValueKey('learning-check-button'),
      label: '检查这一步',
      variant: forui.FButtonVariant.outline,
      onPress: busy ? null : () => unawaited(_startCheck()),
      expand: true,
    );
    final submit = quizButton(
      key: const ValueKey('learning-submit-button'),
      label: '提交作答',
      onPress: busy ? null : () => unawaited(_beginCorrection()),
      expand: true,
    );
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    // 大字号或窄浮窗下，三键同排会把“检查这一步”“提交作答”省略成残词。
    // 以操作条实际可用宽度判断，不足一排放完整标签时把提交键整行放到第二排。
    return LayoutBuilder(
      builder: (context, constraints) {
        if (scale > 1.1 || constraints.maxWidth < 300) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: hint),
                  const SizedBox(width: 8),
                  Expanded(child: check),
                ],
              ),
              const SizedBox(height: 8),
              submit,
            ],
          );
        }
        return Row(
          children: [
            Expanded(flex: 4, child: hint),
            const SizedBox(width: 8),
            Expanded(flex: 4, child: check),
            const SizedBox(width: 8),
            Expanded(flex: 3, child: submit),
          ],
        );
      },
    );
  }

  /// 帮助里的记忆建议要用户点“记下”才写入，与讨论的确认卡片一致。
  Future<void> _acceptMemory(MemoryItemView item) async {
    final messageId = item.messageId;
    final convId = _recentMessages
        .where((m) => m.id == messageId)
        .firstOrNull
        ?.conversationId;
    if (convId == null || messageId == null || messageId.isEmpty) return;
    await acceptMemoryCard(
      context: context,
      accept: () => AppScope.of(context).chat.discussion.acceptMemoryItem(
        conversationId: convId,
        messageId: messageId,
        itemId: item.itemId,
      ),
      scope: 'learning',
      showNotice: (notice) => setState(() => _failure = notice),
    );
  }

  Future<void> _dismissMemory(MemoryItemView item) async {
    final messageId = item.messageId;
    final convId = _recentMessages
        .where((m) => m.id == messageId)
        .firstOrNull
        ?.conversationId;
    if (convId == null || messageId == null || messageId.isEmpty) return;
    await dismissMemoryCard(
      context: context,
      dismiss: () => AppScope.of(context).chat.discussion.dismissMemoryItem(
        conversationId: convId,
        messageId: messageId,
        itemId: item.itemId,
      ),
      scope: 'learning',
      showNotice: (notice) => setState(() => _failure = notice),
    );
  }

  Future<void> _undoMemory(MemoryItemView item) async {
    final receiptId = item.receiptId;
    if (receiptId == null || receiptId.isEmpty) return;
    await undoMemoryCard(
      context: context,
      receiptId: receiptId,
      scope: 'learning',
      showNotice: (notice) => setState(() => _failure = notice),
    );
  }

  List<ChatMessage> get _recentMessages =>
      _view?.recentMessages ?? const <ChatMessage>[];
}
