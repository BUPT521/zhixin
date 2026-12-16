import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;

import 'dart:async' show unawaited;
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../ai/llm_client.dart';
import '../app_scope.dart';
import '../application/answer_outcome.dart';
import '../domain/models/buddy_protocol.dart';
import '../application/learning_service.dart';
import '../application/memory_view.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/question.dart';
import '../domain/rules/notices.dart';
import '../domain/rules/text.dart';
import 'answer_notice.dart';
import 'buddy_flows.dart';
import 'buddy_timeline.dart';
import 'discussion_message.dart';
import 'failure_feedback.dart';
import 'format.dart';
import 'haptics.dart';
import 'live_view.dart';
import 'navigation.dart';
import 'plan_actions.dart';
import 'streaming_reply.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_header.dart';
import 'zhixin_menu.dart';
import 'zhixin_segmented.dart';
import 'zhixin_toast.dart';

/// 学习中：原题、历次尝试、提示与讲解，以及这次的结果。
class LearningPage extends StatefulWidget {
  const LearningPage({
    super.key,
    required this.questionId,
    this.reviewMode = false,
    this.startRedo = false,
    this.planItemId,
    this.reviewQueue,
  });

  final String questionId;
  final bool reviewMode;
  final String? planItemId;

  /// 从记录页的复查入口进入时直接进入独立重做，不再让用户先点一次。
  final bool startRedo;

  /// 主动复习这一轮的题号，第一项就是当前题；为空或只有一题时不显示下一题。
  final List<String>? reviewQueue;

  @override
  State<LearningPage> createState() => _LearningPageState();
}

class _LearningPageState extends State<LearningPage>
    with FailureReporting<LearningPage>, WidgetsBindingObserver {
  /// 这道题的一屏订阅：原题、历次尝试、最近消息、判断与记忆建议都从它读
  /// （ADR-0014），保存、求助、接受记忆与提交之后的重读由数据层完成。
  Stream<QuestionView>? _stream;

  QuestionView? _view;

  /// 首读失败的原因；页面据此在骨架屏位置显示说明，不再一直转圈。
  String? _readError;

  bool _busy = false;

  /// 失败说明：用错误样式，按状态带恢复入口。
  String? _failure;

  /// 一次回答的收尾说明：写明保留了什么与下一步，不画错误样式。
  String? _result;

  /// 页面引导，例如提交前提示先写答案；只说明怎么做，不表示失败。
  String? _hint;

  bool _started = false;
  bool _leaving = false;
  bool _dirty = false;
  bool _savingOnPause = false;

  /// 生成中的帮助只重建结果卡片，不带着整页题目与历次尝试一起重建。
  late final StreamingReplyBuffer _helpStream = StreamingReplyBuffer(
    onSettled: () {
      if (mounted) setState(() {});
    },
  );
  LlmCancelToken? _cancelToken;

  /// 模型是否可用（已经登录）；求助的模式和收尾状态随帮助记录读取。
  bool _configured = false;

  /// 作答草稿留在学习页上，检查与提交都读这一份；未提交的尝试是它的保存处。
  final _answerDraft = TextEditingController();
  final _solutionDraft = TextEditingController();
  final _feedbackDraft = TextEditingController();
  final _checkableDraft = TextEditingController();
  final ScrollController _scroll = ScrollController();
  bool? _correct;
  String? _draftAttemptId;

  /// 最近一次本轮求助的交付结果（流式结束后展示卡片与恢复入口）。
  AnswerOutcome? _lastHelpOutcome;
  BuddyMode? _lastHelpMode;

  /// 复习模式下默认防剧透；用户显式点“查看上次作答与参考解法”时放开。
  bool _revealHistoryInReview = false;

  /// 用户选择先不看上次答案重做时，隐藏历次尝试，求助不带入旧讨论回答与困难。
  bool _independentRedo = false;

  /// 从记录页复查入口进入时，第一次读取之后自动进入独立重做。
  bool _autoRedoStarted = false;
  bool _autoRedoPending = false;

  /// 时间线只向页面取当前帮助、记忆与回执，排列与失败说明由共用组件负责。
  late final BuddyTimelineAdapter _timelineAdapter = _LearningTimeline(this);

  /// 当前未提交尝试上的记忆建议：待确认的可以「记下」，已写入的可以撤销。
  List<MemoryItemView> get _memoryItems =>
      _view?.memoryItems ?? const <MemoryItemView>[];

  /// 同一条记录最近几条讨论消息；学习页把讨论与作答放在一起，完整讨论另开。
  List<ChatMessage> get _recentMessages =>
      _view?.recentMessages ?? const <ChatMessage>[];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _answerDraft.addListener(_onDraftChanged);
    _solutionDraft.addListener(_onDraftChanged);
    _feedbackDraft.addListener(_onDraftChanged);
    _checkableDraft.addListener(_onDraftChanged);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _helpStream.dispose();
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
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      unawaited(_saveDraftOnPause());
    }
  }

  Future<void> _saveDraftOnPause() async {
    if (!mounted ||
        _view == null ||
        _busy ||
        _leaving ||
        _savingOnPause ||
        !_hasPendingDraft) {
      return;
    }
    _savingOnPause = true;
    try {
      await _saveDraft(notify: false);
    } finally {
      _savingOnPause = false;
    }
  }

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

  /// 模型配置决定帮助下方的恢复入口；它不随这些表写入变化，只读一次。
  /// 模型只有知新服务一种来源，登录之后才算可用（ADR-0050）。
  Future<void> _readConfigured() async {
    try {
      final ready = await AppScope.of(context).modelReady();
      if (!mounted) return;
      setState(() => _configured = ready);
    } catch (_) {
      // 配置读不到时按未配置显示，不打断题目与作答本身的读取。
    }
  }

  /// 订阅回填一屏结果：换掉题目与尝试，并把草稿、独立重做状态与自动进入
  /// 复查这几件事一次处理完。
  void _onQuestion(QuestionView view) {
    _view = view;
    _readError = null;
    final open = view.openAttempt;
    // 独立重做只在存在未提交尝试时由它决定；提交之后尝试结束，页面自己复位。
    if (open != null) _independentRedo = open.redoOfAttemptId != null;
    if (open != null && _lastHelpOutcome == null) {
      for (final message in view.recentMessages.reversed) {
        if (message.attemptId != open.id || message.helpKind == null) continue;
        final payload = message.payload;
        final notices = payload?.notices ?? const <Notice>[];
        if (notices.contains(Notice.answerTruncated) ||
            notices.contains(Notice.modelCallFailed) ||
            notices.contains(Notice.generationInterrupted) ||
            notices.contains(Notice.userStopped)) {
          _lastHelpMode = switch (message.helpKind!) {
            MessageHelpKind.hint => BuddyMode.hint,
            MessageHelpKind.explain => BuddyMode.explain,
            MessageHelpKind.check => BuddyMode.check,
            MessageHelpKind.grade => BuddyMode.grade,
            MessageHelpKind.unknown => BuddyMode.hint,
          };
          _lastHelpOutcome = AnswerOutcome(
            text: message.content,
            fromModel: payload?.fromModel ?? true,
            stopped: payload?.stopped ?? false,
            interrupted: payload?.interrupted ?? false,
            modelFailed: payload?.modelFailed ?? false,
            notices: notices,
          );
        }
        break;
      }
    }
    _applyDraft(open);
    if (widget.startRedo && open != null) _autoRedoStarted = true;
    if (widget.startRedo &&
        !_autoRedoStarted &&
        open == null &&
        view.hasSubmittedAttempt) {
      _autoRedoStarted = true;
      _autoRedoPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        if (!mounted) return;
        await _startRedo();
        if (mounted) setState(() => _autoRedoPending = false);
      });
    }
  }

  /// 读取失败时保留已经显示的内容并就地说明一次；首读失败不再停在骨架屏。
  ///
  /// 有就地说明时不再另外弹一条相同的 toast；重试入口只在首读失败时给出，
  /// 重新订阅这道题之后再读到结果就收起。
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
    if (!force && attempt?.id == _draftAttemptId) {
      return;
    }
    _draftAttemptId = attempt?.id;
    final draft = _AnswerDraft.from(attempt);
    _answerDraft.text = draft.answer;
    _solutionDraft.text = draft.solution;
    _feedbackDraft.text = draft.feedback;
    _checkableDraft.text = draft.checkable;
    _correct = draft.correct;
  }

  void _onDraftChanged() {
    final dirty = _hasPendingDraft;
    if (dirty != _dirty && mounted) {
      setState(() => _dirty = dirty);
    }
  }

  bool get _hasPendingDraft {
    final open = _view?.openAttempt;
    final draft = _draft;
    final saved = _AnswerDraft.from(open);
    return (draft.hasContent || saved.hasContent) && draft != saved;
  }

  /// 页面当前这一份草稿；文本与自评只在值对象上比较一次。
  _AnswerDraft get _draft => _AnswerDraft(
    answer: _answerDraft.text,
    solution: _solutionDraft.text,
    feedback: _feedbackDraft.text,
    checkable: _checkableDraft.text,
    correct: _correct,
  );

  /// 保存整份草稿；检查、提示、批改、提交与离开学习页之前都先调用它。
  Future<bool> _saveDraft({bool notify = true}) async {
    final open = _view?.openAttempt;
    final draft = _draft;
    final saved = _AnswerDraft.from(open);
    if (!draft.hasContent && !saved.hasContent) {
      if (notify && mounted) {
        showToast(context, '还没有写下草稿');
      }
      return true;
    }
    if (draft == saved) {
      if (notify && mounted) {
        showToast(context, '草稿已保存，可继续补充');
      }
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
      _draftAttemptId = attempt.id;
      if (_failure != null) setState(() => _failure = null);
      if (notify) {
        showToast(context, '草稿已保存，可继续补充');
      }
      return true;
    } catch (error, stack) {
      if (!mounted) return false;
      setState(
        () => _failure = describeFailure(
          context,
          error,
          stack,
          action: '保存草稿',
          kind: 'learning_draft_save',
          kept: '已经写下的内容还在页面上',
          next: '可以再点一次保存',
        ),
      );
      return false;
    }
  }

  Future<void> _saveDraftFromButton() async {
    if (_busy) return;
    await _saveDraft();
  }

  Future<void> _ask(BuddyMode mode, {int? hintLevel}) async {
    if (_busy) return;
    final app = AppScope.of(context);
    final service = app.chat.learning;
    final progress = AnswerProgress();
    final cancel = LlmCancelToken(progress: progress);
    _cancelToken = cancel;
    _helpStream.begin(progress);
    setState(() {
      _busy = true;
      _failure = null;
      _result = null;
      _hint = null;
    });
    // 检查、提示、讲解与批改都先落草稿再发请求。
    final saved = await _saveDraft(notify: false);
    if (!saved || cancel.isCancelled) {
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      if (mounted) setState(() => _busy = false);
      return;
    }
    try {
      final brought = app.broughtSources.identities;
      final result = await service.help(
        questionId: widget.questionId,
        mode: mode,
        hintLevel: hintLevel,
        reviewMode: widget.reviewMode || _independentRedo || _autoRedoPending,
        revealHistoryInReview: _revealHistoryInReview,
        draftInput: _answerDraft.text,
        broughtIdentities: brought,
        cancelToken: cancel,
        onText: (text) {
          if (!mounted || !_helpStream.active) return;
          _helpStream.showPartial(text);
        },
      );
      app.broughtSources.clear();
      if (!mounted) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.requestSettle(immediate: context.reduceMotion);
      setState(() {
        _lastHelpOutcome = result.outcome;
        _lastHelpMode = mode;
        _result = mergeAnswerNotice(
          answerNoticeText(result.outcome),
          result.skipped,
        );
      });
    } catch (error, stack) {
      if (!mounted) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      setState(() {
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
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 停止本次生成。
  void _stopHelp() {
    _helpStream.markStopped();
    _cancelToken?.cancel();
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

  Future<void> _openModelAccount() async {
    await openAccount(context);
    if (mounted) await _readConfigured();
  }

  /// 进入独立重做：新建一条未提交尝试，先隐藏以前的答案与帮助，再把空白草稿
  /// 放到页面上；提交后恢复显示历次尝试。
  Future<void> _startRedo() async {
    if (_busy) return;
    final service = AppScope.of(context).chat.learning;
    setState(() {
      _busy = true;
      _failure = null;
      _result = null;
      _hint = null;
    });
    try {
      await service.openAttempt(widget.questionId, independentRedo: true);
      if (!mounted) return;
      setState(() {
        _independentRedo = true;
        _lastHelpOutcome = null;
        _lastHelpMode = null;
        _answerDraft.clear();
        _solutionDraft.clear();
        _feedbackDraft.clear();
        _checkableDraft.clear();
        _correct = null;
        _draftAttemptId = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(
        () => _failure = describeFailure(
          context,
          error,
          stack,
          action: '开始独立重做',
          kind: 'learning_redo_start',
          kept: '原来的草稿与历次尝试没有改动',
          next: '可以返回记录页再打开这道题',
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _submit() async {
    if (_busy) return;
    final answer = _answerDraft.text.trim();
    if (answer.isEmpty) {
      setState(() {
        _failure = null;
        _result = null;
        _hint = '先写下答案或关键步骤，草稿会留在记录里。';
      });
      return;
    }
    final scope = AppScope.of(context);
    setState(() {
      _busy = true;
      _failure = null;
      _result = null;
      _hint = null;
    });
    try {
      final attempt = await scope.chat.learning.openAttempt(widget.questionId);
      await scope.chat.learning.submit(
        attemptId: attempt.id,
        answerText: answer,
        solutionNote: _solutionDraft.text,
        isCorrect: _correct,
        userBasis: nullableText(_checkableDraft.text),
        feedback: _feedbackDraft.text.trim(),
      );
      ZhixinHaptics.medium();
      if (!mounted) return;
      setState(() {
        _independentRedo = false;
        _lastHelpOutcome = null;
        _lastHelpMode = null;
        // 复习模式下提交之后不再屏蔽：参考解法与历次作答随本次提交展开。
        if (widget.reviewMode) _revealHistoryInReview = true;
      });
      if (widget.reviewMode) _retryRead();
      showToast(context, '这次作答已经记下');
    } catch (error, stack) {
      await _saveDraft(notify: false);
      if (!mounted) return;
      setState(
        () => _failure = describeFailure(
          context,
          error,
          stack,
          action: '记录这次作答',
          kind: 'learning_submit',
          kept: '答案还留在页面上',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setMastery(QuestionMastery mastery) async {
    if (_busy) return;
    try {
      await AppScope.of(context).chat.learning
          .setMastery(widget.questionId, mastery);
      if (mounted) showToast(context, '掌握度已改为 ${mastery.label}');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '修改掌握度',
          kind: 'learning_mastery',
          kept: '掌握度保持原样',
          next: retryNext,
        ),
      );
    }
  }

  Future<void> _skipReview() async {
    if (_busy) return;
    try {
      await AppScope.of(context).chat.learning.skipReview(widget.questionId);
      if (mounted) showToast(context, '已推迟到明天复习');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '推迟复习',
          kind: 'learning_skip_review',
          kept: '复习时间保持原样',
          next: retryNext,
        ),
      );
    }
  }

  Future<void> _editTags(Question question) async {
    final controller = TextEditingController(
      text: question.tags.map((tag) => tag.name).join('、'),
    );
    final raw = await showZhixinDialog<String>(
      context: context,
      builder: (dialogContext) => ZhixinDialogLayout(
        title: const Text('编辑知识点标签'),
        content: forui.FTextField(
          control: .managed(controller: controller),
          label: const Text('标签名（逗号或空格分隔）'),
          hint: '例如：极限、洛必达法则',
        ),
        actions: [
          cancelZhixinButton(dialogContext),
          confirmZhixinButton(
            dialogContext,
            label: '保存',
            onPress: () => Navigator.of(dialogContext).pop(controller.text),
          ),
        ],
      ),
    );
    controller.dispose();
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

  /// 打开这道题所属的连续讨论。
  Future<void> _openDiscussion() async {
    final conversationId = _view?.question.conversationId;
    if (conversationId == null || _busy) return;
    setState(() => _busy = true);
    final saved = await _saveDraft(notify: false);
    if (mounted) setState(() => _busy = false);
    if (!saved || !mounted) return;
    await openDiscussion(
      context,
      conversationId,
      planItemId: widget.planItemId,
    );
  }

  /// 返回时先落下草稿，落不下就留在页面。
  Future<void> _leave() async {
    if (_leaving) return;
    _leaving = true;
    final saved = await _saveDraft(notify: false);
    if (!saved) {
      _leaving = false;
      return;
    }
    if (mounted) Navigator.of(context).pop();
  }

  /// 主动复习的下一题：先落下草稿，再替换当前页；本轮题号沿用开始时固定的那组。
  Future<void> _nextReviewQuestion() async {
    final queue = widget.reviewQueue;
    if (_leaving || _busy || queue == null || queue.length < 2) return;
    _leaving = true;
    final saved = await _saveDraft(notify: false);
    if (!saved || !mounted) {
      _leaving = false;
      return;
    }
    await replaceReviewQuestion(context, queue.sublist(1));
  }

  @override
  Widget build(BuildContext context) {
    return LiveView<QuestionView>(
      stream: _stream,
      onData: _onQuestion,
      onError: _onQuestionError,
      builder: (context, data, loading) {
        // 只用订阅传进来的这一份：页面字段只给回调读，不参与这次渲染。
        final view = data;
        // 首读与正文共用同一个 PopScope -> DetailScaffold 骨架，数据回填时只替换内容区，
        // 避免整棵重建顶栏、BackdropGroup 与液态玻璃按钮。
        return PopScope<void>(
          canPop: view == null || !_hasPendingDraft,
          onPopInvokedWithResult: (didPop, _) {
            if (didPop) return;
            _leave();
          },
          child: DetailScaffold(
            primaryScrollController: _scroll,
            header: ZhixinHeader(
              title: ZhixinHero(
                tag: ZhixinHeroTags.continueEntry(widget.questionId),
                child: const Text('学习中'),
              ),
              showBack: true,
              onBack: view == null ? null : _leave,
              actions: [
                if (view != null &&
                    !view.hideSpoilers &&
                    !_independentRedo &&
                    !_autoRedoPending &&
                    view.question.conversationId != null)
                  ZhixinHeaderButton(
                    label: '讨论',
                    onPressed: _busy ? null : _openDiscussion,
                  ),
                if ((widget.reviewQueue?.length ?? 0) > 1)
                  ZhixinHeaderButton(
                    label: '下一题',
                    onPressed: view == null || _busy
                        ? null
                        : _nextReviewQuestion,
                  ),
                if (view != null)
                  moreMenu(
                    items: [
                      for (final mastery in QuestionMastery.values)
                        if (mastery != QuestionMastery.unknown)
                          ZhixinMenuItem(
                            label: '掌握度：${mastery.label}',
                            onSelected: () => _setMastery(mastery),
                          ),
                      ZhixinMenuItem(label: '推迟到明天复习', onSelected: _skipReview),
                    ],
                  ),
              ],
            ),
            child: view == null
                ? Builder(
                    builder: (context) => _readError == null
                        ? Padding(
                            padding: context.zhixin.space.scrollInsets(context),
                            child: const ListSkeleton(rows: 3),
                          )
                        : Padding(
                            padding: context.zhixin.space.scrollInsets(context),
                            child: InlineNotice(
                              message: _readError!,
                              onRetry: _retryRead,
                            ),
                          ),
                  )
                : _questionBody(context, view),
          ),
        );
      },
    );
  }

  Widget _questionBody(BuildContext context, QuestionView view) {
    final theme = context.zhixin;
    final attempts = view.attempts;
    final timeline = _timelineAdapter.entries;
    final hasSources = AppScope.of(context).broughtSources.length > 0;
    final hidden = view.hideSpoilers || _independentRedo || _autoRedoPending;
    final sections = <Widget Function(BuildContext)>[
      (context) => _questionCard(context, view),
      (_) => SizedBox(height: theme.space.md),
      (_) => _draftCard(theme, view),
      if (hasSources) ...[
        (_) => SizedBox(height: theme.space.gap),
        (_) => _broughtSourcesRow(theme),
      ],
      (_) => SizedBox(height: theme.space.md),
      (_) => _helpRow(theme, view),
      if (_busy)
        (_) =>
            BusyLine(padding: EdgeInsets.symmetric(vertical: theme.space.md)),
      for (final entry in timeline)
        (_) => BuddyTimelineEntryView(adapter: _timelineAdapter, entry: entry),
      (_) => _submitSection(theme, view),
      (_) => Align(
        alignment: Alignment.centerRight,
        child: SectionLink(
          label: '安排复习',
          icon: FLucideIcons.calendarPlus,
          onPressed: _busy
              ? null
              : () => PlanActions.createItem(
                  context,
                  conversationId: view.question.conversationId,
                  questionId: widget.questionId,
                  materialId: view.question.materialId,
                  pageNo: view.question.pageNo,
                  suggestedTitle:
                      '复习：${plainSummary(view.question.displayStem, max: 32)}',
                ),
        ),
      ),
      if (view.hideSpoilers && !_independentRedo && !_autoRedoPending) ...[
        (_) => Padding(
          padding: EdgeInsets.only(top: theme.space.md),
          child: forui.FCard(
            child: Padding(
              padding: EdgeInsets.all(theme.space.md),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '复习模式已隐藏参考答案与历次作答，避免剧透。',
                      style: theme.text.bodySmall,
                    ),
                  ),
                  forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () {
                      setState(() => _revealHistoryInReview = true);
                      _retryRead();
                    },
                    child: const Text('查看历史'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ] else if (!hidden) ...[
        (_) => SectionHeading(
          title: '历次尝试',
          action: attempts.isNotEmpty && _view?.openAttempt == null
              ? SectionLink(
                  label: '复查（先不看上次）',
                  icon: FLucideIcons.refreshCw,
                  onPressed: _busy ? null : _startRedo,
                )
              : null,
        ),
        if (attempts.isEmpty)
          (_) => const EmptyHint(message: '提交答案后，这里会显示作答记录。'),
        for (final attempt in attempts) (_) => _attemptTile(theme, attempt),
      ] else
        (_) => Padding(
          padding: EdgeInsets.only(top: theme.space.md),
          child: Text('独立重做：这次不显示以前的答案，提交后恢复显示。', style: theme.text.bodySmall),
        ),
      if ((!hidden || view.hideSpoilers) && _recentMessages.isNotEmpty) ...[
        (_) => SectionHeading(
          title: hidden ? '本次提示' : '关联讨论记录',
          action: hidden || view.question.conversationId == null
              ? null
              : SectionLink(
                  label: '打开完整讨论',
                  onPressed: _busy ? null : _openDiscussion,
                ),
        ),
        for (final message in _timelineMessages)
          (_) => ChatMessagePreview(message: message),
      ],
    ];
    return Builder(
      builder: (context) => ListView.builder(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.scrollInsets(context),
        itemCount: sections.length,
        itemBuilder: (context, index) => sections[index](context),
      ),
    );
  }

  /// 原题卡：题干、掌握度与知识点标签、材料位置、参考解法（非屏蔽态）及原图。
  Widget _questionCard(BuildContext context, QuestionView view) {
    final theme = context.zhixin;
    final question = view.question;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TagRow(
              children: [
                StatusTag(
                  question.mastery.label,
                  tone: question.mastery == QuestionMastery.mastered
                      ? TagTone.muted
                      : TagTone.accent,
                ),
                if (question.nextReviewAt case final due?)
                  StatusTag('下次复习 ${shortTime(due)}'),
                for (final tag in question.tags)
                  StatusTag(tag.name, animated: false),
                GestureDetector(
                  onTap: _busy ? null : () => _editTags(question),
                  child: const StatusTag(
                    '+ 标签',
                    tone: TagTone.neutral,
                    animated: false,
                  ),
                ),
              ],
            ),
            SizedBox(height: theme.space.sm),
            Text(question.displayStem, style: theme.text.titleMedium),
            if (question.pageNo != null) ...[
              SizedBox(height: theme.space.tight),
              Text('关联材料第 ${question.pageNo} 页', style: theme.text.bodySmall),
            ],
            if (!view.hideSpoilers &&
                !_independentRedo &&
                !_autoRedoPending &&
                question.referenceSolution.trim().isNotEmpty) ...[
              SizedBox(height: theme.space.sm),
              forui.FAccordion(
                style: .delta(
                  titlePadding: .value(
                    EdgeInsets.symmetric(vertical: theme.space.xs),
                  ),
                  childPadding: .value(EdgeInsets.only(bottom: theme.space.xs)),
                  dividerStyle: .delta(color: Colors.transparent),
                ),
                children: [
                  forui.FAccordionItem(
                    title: Text('参考思路与解答', style: theme.text.bodySmall),
                    child: Text(
                      question.referenceSolution.trim(),
                      style: theme.text.bodySmall,
                    ),
                  ),
                ],
              ),
            ],
            if (question.imageHashes.isNotEmpty) ...[
              SizedBox(height: theme.space.sm),
              Wrap(
                spacing: theme.space.sm,
                runSpacing: theme.space.sm,
                children: [
                  for (final path in question.imageHashes)
                    Semantics(
                      button: true,
                      image: true,
                      label: '查看原图',
                      child: PressFeedback.scale(
                        scale: 0.96,
                        child: GestureDetector(
                          onTap: () => showImagePreview(
                            context,
                            AppScope.of(context).paths.resolveImage(path),
                          ),
                          child: ZhixinHero(
                            tag: ZhixinHeroTags.image(
                              AppScope.of(context).paths.resolveImage(path),
                            ),
                            child: ClipRSuperellipse(
                              borderRadius: theme.radius.tag,
                              child: Image.file(
                                File(
                                  AppScope.of(context).paths.resolveImage(path),
                                ),
                                width: 150,
                                height: 120,
                                cacheWidth:
                                    (150 *
                                            MediaQuery.devicePixelRatioOf(
                                              context,
                                            ))
                                        .round(),
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) => ColoredBox(
                                  color: theme.colors.surfaceContainerHigh,
                                  child: SizedBox(
                                    width: 150,
                                    height: 120,
                                    child: Center(
                                      child: Text(
                                        '本机没有这张原图',
                                        style: theme.text.bodySmall.copyWith(
                                          color: theme.colors.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// 从查找结果带入的来源只用于下一次回答，发送后清空。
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

  /// 分级提示（L1–L5）、讲解、检查与批改四个入口。
  Widget _helpRow(ZhixinTheme theme, QuestionView view) {
    final maxHint = view.openAttempt?.maxHintLevel ?? 0;
    final nextHint = maxHint < maxHintLevelLimit
        ? maxHint + 1
        : maxHintLevelLimit;
    Widget button(String label, BuddyMode mode, {int? hintLevel}) =>
        forui.FButton(
          variant: forui.FButtonVariant.outline,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: _busy ? null : () => _ask(mode, hintLevel: hintLevel),
          child: Text(label),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: theme.space.xs,
          runSpacing: theme.space.xs,
          children: [
            button('提示 L$nextHint', BuddyMode.hint, hintLevel: nextHint),
            button('讲解', BuddyMode.explain),
            button('检查', BuddyMode.check),
            button('批改', BuddyMode.grade),
          ],
        ),
        ExpandReveal(
          visible: _cancelToken != null,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.sm),
              child: forui.FButton(
                variant: forui.FButtonVariant.outline,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: _stopHelp,
                prefix: const Icon(FLucideIcons.square),
                child: const Text('停止生成'),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 自评与提交：看完帮助再判断这次做得怎样，提交按钮占满整行。
  Widget _submitSection(ZhixinTheme theme, QuestionView view) {
    final maxHint = view.openAttempt?.maxHintLevel ?? 0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(height: theme.space.sectionTop),
        Text('这次做对了吗', style: theme.text.bodyMedium),
        SizedBox(height: theme.space.xs),
        IgnorePointer(
          ignoring: _busy,
          child: ZhixinSegmented<bool?>(
            segments: const [
              ZhixinSegment(value: true, label: '做对了'),
              ZhixinSegment(value: false, label: '做错了'),
              ZhixinSegment(value: null, label: '暂不判断'),
            ],
            selected: _correct,
            onChanged: (value) => setState(() => _correct = value),
          ),
        ),
        ExpandReveal(
          visible: maxHint > 0,
          animateOnInit: true,
          child: Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: Text(
              '本次最高已使用 L$maxHint 级提示，提交后将自动调整下次复习间隔。',
              style: theme.text.bodySmall,
            ),
          ),
        ),
        SizedBox(height: theme.space.md),
        forui.FButton(
          mainAxisSize: MainAxisSize.max,
          onPress: _busy ? null : _submit,
          child: const Text('提交作答'),
        ),
      ],
    );
  }

  /// 学习页底部只带最近三条讨论，完整历史仍打开讨论页。
  List<ChatMessage> get _timelineMessages {
    if (_recentMessages.length <= 3) return _recentMessages;
    return _recentMessages.sublist(_recentMessages.length - 3);
  }

  /// 作答草稿放在原题下面：先写几步，再点检查或批改；提交前都可以继续改。
  Widget _draftCard(ZhixinTheme theme, QuestionView view) {
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          theme.space.lg,
          theme.space.sm,
          theme.space.lg,
          theme.space.md,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text('作答草稿', style: theme.text.titleSmall)),
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: _busy ? null : _saveDraftFromButton,
                  child: const Text('保存草稿'),
                ),
              ],
            ),
            forui.FTextField(
              control: .managed(controller: _answerDraft),
              enabled: !_busy,
              minLines: 2,
              maxLines: 8,
              label: const Text('答案或关键步骤'),
              hint: '先写已知条件与推到的步骤，再点「检查」或「批改」',
            ),
            SizedBox(height: theme.space.gap),
            forui.FTextField(
              control: .managed(controller: _solutionDraft),
              enabled: !_busy,
              minLines: 1,
              maxLines: 6,
              label: const Text('思路与笔记（可选）'),
              hint: '整理思路与卡点，提交后一并保留',
            ),
            SizedBox(height: theme.space.gap),
            forui.FAccordion(
              style: .delta(
                titlePadding: .value(
                  EdgeInsets.symmetric(vertical: theme.space.sm),
                ),
                childPadding: .value(EdgeInsets.only(bottom: theme.space.xs)),
                dividerStyle: .delta(color: Colors.transparent),
              ),
              children: [
                forui.FAccordionItem(
                  title: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('补充依据（可选）', style: theme.text.titleSmall),
                      SizedBox(height: theme.space.xs / 2),
                      Text('困难点与核对依据', style: theme.text.bodySmall),
                    ],
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      forui.FTextField(
                        control: .managed(controller: _feedbackDraft),
                        enabled: !_busy,
                        label: const Text('遇到的困难（可选）'),
                      ),
                      SizedBox(height: theme.space.xs),
                      forui.FTextField(
                        control: .managed(controller: _checkableDraft),
                        enabled: !_busy,
                        label: const Text('核对依据（可选）'),
                        hint: '标准答案或验算结论；只作为你的依据保存',
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _attemptTile(ZhixinTheme theme, Attempt attempt) {
    return Padding(
      padding: EdgeInsets.only(top: theme.space.sm),
      child: forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: TagRow(
                      children: [
                        if (attempt.submitted)
                          StatusTag(
                            attempt.judgmentLabel,
                            tone: switch (attempt.isCorrect) {
                              true => TagTone.accent,
                              false => TagTone.attention,
                              null => TagTone.muted,
                            },
                          )
                        else
                          const StatusTag(
                            '未提交草稿',
                            tone: TagTone.attention,
                            animated: false,
                          ),
                        if (attempt.modelResult != null &&
                            attempt.modelResult != AttemptModelResult.unknown)
                          StatusTag('批改：${attempt.modelResult!.label}'),
                      ],
                    ),
                  ),
                  SizedBox(width: theme.space.sm),
                  Text(
                    attempt.submittedAt == null
                        ? ''
                        : shortTime(attempt.submittedAt!),
                    style: theme.text.bodySmall,
                  ),
                ],
              ),
              if (attempt.answerText.trim().isNotEmpty) ...[
                SizedBox(height: theme.space.tight),
                Text(
                  '作答：${attempt.answerText.trim()}',
                  style: theme.text.bodyMedium,
                ),
              ],
              if (attempt.solutionNote.trim().isNotEmpty) ...[
                SizedBox(height: theme.space.tight),
                Text(
                  '思路：${attempt.solutionNote.trim()}',
                  style: theme.text.bodyMedium,
                ),
              ],
              if (attempt.feedback.trim().isNotEmpty) ...[
                SizedBox(height: theme.space.tight),
                Text(
                  '困难/反馈：${attempt.feedback.trim()}',
                  style: theme.text.bodyMedium,
                ),
              ],
              if (attempt.submitted &&
                  (attempt.userBasis?.trim().isNotEmpty ?? false)) ...[
                SizedBox(height: theme.space.gap),
                const CardDivider(gap: 0),
                Padding(
                  padding: EdgeInsets.only(top: theme.space.xs),
                  child: Text(
                    '核对依据：${attempt.userBasis!.trim()}',
                    style: theme.text.bodySmall,
                  ),
                ),
              ],
              if (attempt.modelBasis?.trim().isNotEmpty ?? false)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.xs),
                  child: Text(
                    '模型批改依据：${attempt.modelBasis!.trim()}',
                    style: theme.text.bodySmall,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 学习页时间线的取数：帮助、记忆、说明与回执都从当前页面状态读取。
class _LearningTimeline extends BuddyTimelineAdapter {
  _LearningTimeline(this._state);

  final _LearningPageState _state;

  @override
  List<BuddyTimelineEntry> get entries {
    final state = _state;
    final streamingActive = state._helpStream.active;
    final outcome = streamingActive ? null : state._lastHelpOutcome;
    final mode = state._lastHelpMode;
    final notices = outcome?.notices ?? const [];
    final retry =
        notices.contains(Notice.modelCallFailed) ||
        notices.contains(Notice.generationInterrupted) ||
        notices.contains(Notice.answerTruncated) ||
        notices.contains(Notice.userStopped);
    final saved = SavedAnswerStatus(
      notices: notices,
      failure: outcome?.failure,
      quotaReason: outcome?.quotaReason,
    );
    final failure = state._failure;
    final notice = streamingActive
        ? null
        : (failure ??
              state._result ??
              state._hint ??
              savedAnswerNoticeText(
                saved,
                keptPartial: outcome?.fromModel == true,
              ));
    return [
      if (outcome != null || streamingActive)
        BuddyHelpEntry(
          text: outcome?.text,
          generating: streamingActive,
          streaming: state._helpStream.text,
          phase: state._helpStream.phase,
          settling: state._helpStream.settling,
        ),
      if (!streamingActive)
        for (final item in state._memoryItems) BuddyMemoryEntry(item),
      if (notice != null)
        BuddyNoticeEntry(
          message: notice,
          failed: failure != null,
          actions: [
            if (mode != null && (retry || outcome?.fromModel == false))
              ModelRecoveryButtons(
                signedIn: state._configured,
                loginRequired:
                    saved.failure == LlmFailure.notConfigured ||
                    saved.notices.contains(Notice.modelNotConfigured),
                primaryLabel: retry ? '重试这次回答' : '用模型重新获取',
                onPrimary: () => state._ask(mode),
                onSignIn: state._openModelAccount,
                onPurchasePoints:
                    saved.failure == LlmFailure.quotaExhausted &&
                        (saved.quotaReason == QuotaExhaustedReason.account ||
                            saved.quotaReason == QuotaExhaustedReason.points)
                    ? () => openAccount(state.context)
                    : null,
                enabled: !state._busy,
              ),
          ],
        ),
    ];
  }

  @override
  String imagePath(String stored) =>
      AppScope.of(_state.context).paths.resolveImage(stored);

  @override
  void acceptMemory(MemoryItemView item) => _state._acceptMemory(item);

  @override
  void dismissMemory(MemoryItemView item) => _state._dismissMemory(item);

  @override
  void undoMemory(MemoryItemView item) => _state._undoMemory(item);
}

/// 作答草稿的五项内容：四段文字与自评。
class _AnswerDraft {
  const _AnswerDraft({
    this.answer = '',
    this.solution = '',
    this.feedback = '',
    this.checkable = '',
    this.correct,
  });

  factory _AnswerDraft.from(Attempt? attempt) {
    if (attempt == null) return const _AnswerDraft();
    return _AnswerDraft(
      answer: attempt.draftText,
      solution: attempt.solutionNote,
      feedback: attempt.feedback,
      checkable: attempt.userBasis ?? '',
      correct: attempt.isCorrect,
    );
  }

  final String answer;
  final String solution;
  final String feedback;
  final String checkable;
  final bool? correct;

  bool get hasContent =>
      answer.trim().isNotEmpty ||
      solution.trim().isNotEmpty ||
      feedback.trim().isNotEmpty ||
      checkable.trim().isNotEmpty ||
      correct != null;

  @override
  bool operator ==(Object other) =>
      other is _AnswerDraft &&
      other.answer.trim() == answer.trim() &&
      other.solution.trim() == solution.trim() &&
      other.feedback.trim() == feedback.trim() &&
      other.checkable.trim() == checkable.trim() &&
      other.correct == correct;

  @override
  int get hashCode => Object.hash(
    answer.trim(),
    solution.trim(),
    feedback.trim(),
    checkable.trim(),
    correct,
  );
}
