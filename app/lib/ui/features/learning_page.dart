import 'selected_sources.dart';
import 'source_panes.dart';

import 'dart:async' show Timer, unawaited;

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart' show ImageSource, XFile;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../ai/llm_client.dart';
import '../../app_scope.dart';
import '../../application/answer_outcome.dart';
import '../../application/learning_service.dart';
import '../../application/memory_view.dart';
import '../../domain/models/buddy_protocol.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/memory.dart' show Memory;
import '../../domain/models/question.dart';
import '../../domain/models/study.dart' show Tag;
import '../../domain/rules/notices.dart';
import '../../domain/rules/text.dart';
import '../../domain/rules/time_format.dart' show shortTime;
import '../design/haptics.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';
import '../shared/answer_notice.dart';
import '../shared/buddy_flows.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import '../shared/streaming_reply.dart';
import '../shared/undo_feedback.dart';
import 'tag_picker.dart';
import '../shared/workspace_widgets.dart';
import 'image_text_controller.dart';
import 'capture_entry.dart'
    show
        CropSubject,
        captureErrorText,
        deleteTemporaryCapture,
        kAnswerImageLimit,
        pickCaptureWithinLimit;
import 'discussion_cards.dart' show MemoryCard;
import 'memory_actions.dart' show editMemorySuggestion;
import 'learning_question_parts.dart';
import 'learning_question_widgets.dart';
import 'material_picker.dart';
import 'navigation.dart';
import 'note_actions.dart';
import 'question_material_sources.dart';
import 'records_filter_sheet.dart' show showRecordsMasterySheet;

/// 题目页按左右两栏排的宽度门槛（界面重设计方案第 6 节），按页面自己拿到的
/// 宽度判断：宽屏学习库右栏较窄时仍是一列。
const double learningWideBreakpoint = 740;

/// 题目页两栏时正文与标题栏的最大宽度：每栏仍接近单栏的阅读宽度。
const double learningMaxWidth = 1120;

/// 可以直接记录做对或做错，也可以先添加文字和照片。
/// 只有点“请 AI 批改”才请求批改，收到建议后仍由用户确认。
class LearningPage extends StatefulWidget {
  const LearningPage({
    super.key,
    required this.questionId,
    this.sourcePageId,
    this.startFreshAttempt = false,
    this.planItemId,
    this.fromConversationId,
    this.answerImagePicker,
  });

  final String questionId;

  /// 从“本页讨论与题目”进入时，左栏先显示来处；求助仍以题卡标明的出处为准。
  final String? sourcePageId;
  final String? planItemId;

  /// 从“重做”进入时，已有草稿就继续作答，没有草稿才新建。
  final bool startFreshAttempt;

  /// 入页前的讨论可能是本次作答的求助记录，也可能是出题时的讨论。
  final String? fromConversationId;

  /// 产出作答图片的取图动作；为空时走应用内相机与框选（`capture_entry.dart`）。
  ///
  /// 组件用例用它替换真实取图，其余流程（框选之后的入库、草稿保存与缩略图）
  /// 仍走页面上的同一条路径。
  final Future<XFile?> Function(BuildContext context, ImageSource source)?
  answerImagePicker;

  @override
  State<LearningPage> createState() => _LearningPageState();
}

class _LearningPageState extends State<LearningPage>
    with FailureReporting<LearningPage>, WidgetsBindingObserver {
  /// 这道题的一屏订阅：原题、历次尝试、本次帮助与记忆建议都从它读。
  Stream<QuestionView>? _stream;
  QuestionView? _view;
  final _panes = GlobalKey<SourcePanesState>();
  bool _deletingQuestion = false;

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

  /// 一次求助的流式正文；只重建帮助卡，不带着整页一起重建。
  late final StreamingReplyBuffer _helpStream = StreamingReplyBuffer(
    onSettled: () {
      if (mounted) setState(() {});
    },
  );
  LlmCancelToken? _cancelToken;
  int _helpToken = 0;
  late final ValueNotifier<int> _dataVersion;
  bool _dataReplaced = false;

  /// 模型是否可用（已经登录）；失败时据此决定给登录入口还是重试入口。
  bool? _configured;

  /// 草稿留在页面上，检查与提交都读这一份；未提交尝试是它的保存处。
  final _answerDraft = ImageTextController();
  final _draftFocus = FocusNode();
  final _draftEditor = GlobalKey();
  final ScrollController _scroll = ScrollController();

  /// 宽屏右栏（草稿与订正）的滚动；窄屏时不挂在任何列表上。
  final ScrollController _workScroll = ScrollController();

  /// 草稿的保存状态：最近一次落库的草稿、是否正在保存、是否失败。
  AnswerDraft _lastSavedDraft = const AnswerDraft();
  Future<bool>? _savingDraft;
  DraftSaveStatus _draftSaveState = DraftSaveStatus.idle;
  String? _draftSaveFailure;
  bool _applyingDraft = false;
  bool _draftFocused = false;
  bool _answerExpanded = false;
  Timer? _autoSaveTimer;
  String? _draftAttemptId;

  /// 草稿里的作答图片（内容哈希）；随草稿一起保存与清空（清单 B6）。
  List<String> _draftImageHashes = const [];
  bool _addingDraftImage = false;

  /// 最近一次本轮求助的交付结果（流式结束后展示卡片与恢复入口）。
  AnswerOutcome? _lastHelpOutcome;
  BuddyMode? _lastHelpMode;
  String? _lastHelpNotice;

  /// 只在首次读到题目时处理“重做”，后续刷新不再自动新建草稿。
  bool _freshAttemptScheduled = false;

  /// 来源讨论的标题；在题卡上显示“来自讨论：…”。
  String? _originConversationId;
  String? _originTitle;

  /// 提交作答后同一页切换为订正视图；此时草稿锁定，确认后才落库。
  bool _submittedView = false;
  bool _confirming = false;
  bool _confirmed = false;
  CorrectionForm? _form;
  String? _receiptId;
  bool? _verdict;
  QuestionMastery? _manualMastery;
  ({bool? verdict, QuestionMastery? manualMastery})? _formBeforeConfirm;
  int _gradeToken = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _answerDraft.addListener(_onDraftChanged);
    _draftFocus.addListener(_onDraftFocusChanged);
  }

  @override
  void dispose() {
    _dataVersion.removeListener(_onDataReplaced);
    WidgetsBinding.instance.removeObserver(this);
    _autoSaveTimer?.cancel();
    _helpStream.dispose();
    _draftFocus
      ..removeListener(_onDraftFocusChanged)
      ..dispose();
    _answerDraft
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
      AppScope.of(context).chat.learning.watchQuestion(widget.questionId);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _dataVersion = AppScope.of(context).dataVersion
      ..addListener(_onDataReplaced);
    _stream = _createQuestionStream();
    _readConfigured();
  }

  // 整库恢复、接收云端或清空数据会替换当前记录。同一编号也可能已是另一份作答。
  void _onDataReplaced() {
    if (!mounted || _dataReplaced) return;
    setState(() => _dataReplaced = true);
    _helpToken++;
    _gradeToken++;
    _autoSaveTimer?.cancel();
    _cancelToken?.cancel();
    _helpStream.fail();
  }

  /// 配置未读回时只展示自判，以免用户按下“手动订正”时入口变为“请 AI 批改”。
  Future<void> _readConfigured() async {
    var ready = false;
    try {
      ready = await AppScope.of(context).modelReady();
    } catch (_) {
      // 读取失败仍可手动订正。
    }
    if (mounted) setState(() => _configured = ready);
  }

  /// 订阅回填一屏结果：换掉题目与尝试，并把草稿与新作答的起始状态一次处理完。
  void _onQuestion(QuestionView view) {
    if (_dataReplaced) return;
    _view = view;
    _readError = null;
    final open = view.openAttempt;
    if (!_submittedView) {
      _applyDraft(open);
      _recoverLastHelp(view, open);
    }
    _loadOriginTitle(_originDiscussionOf(view));
    if (widget.startFreshAttempt && !_freshAttemptScheduled) {
      _freshAttemptScheduled = true;
      if (open == null && view.hasSubmittedAttempt) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _view?.openAttempt != null || _hasPendingDraft) {
            return;
          }
          unawaited(_startFreshAnswer());
        });
      }
    }
  }

  /// 题目已显示时只提示刷新失败，保留作答、保存和批改各自的恢复入口。
  void _onQuestionError(Object error, StackTrace stack) {
    // 本页删除会触发订阅重读，删除结果和撤销入口由删除操作统一提示。
    if (_deletingQuestion) return;
    if (_view != null) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '更新题目与作答记录',
        kind: 'learning_read',
        next: retryReopen,
      );
      return;
    }
    reportFailure(
      error,
      stack,
      action: '读取这道题与作答记录',
      kind: 'learning_read',
      next: retryInline,
      show: (message) => _readError = message,
    );
  }

  /// 首读失败之后重新订阅这道题；已经显示的内容留到新结果到达。
  void _retryRead() {
    setState(() {
      _readError = null;
      _stream = _createQuestionStream();
    });
  }

  /// 用户有未保存的修改时保留输入，否则同一条草稿同步来的正文和照片也要显示。
  void _applyDraft(Attempt? attempt) {
    if (_hasPendingDraft) return;
    final draft = AnswerDraft.forEditing(attempt);
    if (attempt?.id == _draftAttemptId && draft == _lastSavedDraft) return;
    _autoSaveTimer?.cancel();
    _answerDraft.clearImages();
    _draftAttemptId = attempt?.id;
    _lastSavedDraft = draft;
    _fillDraft(_lastSavedDraft);
    _markDraftSynced();
  }

  void _fillDraft(AnswerDraft draft) {
    _applyingDraft = true;
    try {
      _answerDraft.text = draft.answer;
      _draftImageHashes = [...draft.images];
      if (draft.hasContent) _answerExpanded = true;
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
        MessageHelpKind.grade => BuddyMode.grade,
        MessageHelpKind.unknown => BuddyMode.hint,
      };
      final recovered = AnswerOutcome(
        text: message.content,
        fromModel: message.payload?.fromModel == true,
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

  AnswerDraft get _draft =>
      AnswerDraft(answer: _answerDraft.text, images: _draftImageHashes);

  List<String> get _draftImagePaths {
    final paths = AppScope.of(context).paths;
    return [for (final hash in _draftImageHashes) paths.resolveImage(hash)];
  }

  bool get _hasPendingDraft =>
      _savingDraft != null || _draft != _lastSavedDraft;

  void _onDraftFocusChanged() {
    final focused = _draftFocus.hasFocus;
    if (focused == _draftFocused || !mounted) return;
    setState(() => _draftFocused = focused);
  }

  /// 写入成功或用户撤回未保存的修改时，只清除草稿本身的失败提示。
  void _markDraftSynced() {
    _draftSaveState = _lastSavedDraft.hasContent
        ? DraftSaveStatus.saved
        : DraftSaveStatus.idle;
    if (_draftSaveFailure != null && _failure == _draftSaveFailure) {
      _failure = null;
      _failureRetry = null;
      _failureRetryLabel = null;
    }
    _draftSaveFailure = null;
  }

  void _onDraftChanged() {
    if (_dataReplaced || _applyingDraft || _submittedView) return;
    _autoSaveTimer?.cancel();
    final dirty = _hasPendingDraft;
    if (mounted) {
      setState(() {
        if (dirty) {
          _draftSaveState = DraftSaveStatus.saving;
        } else {
          _markDraftSynced();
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
  Future<bool> _saveDraft({bool notify = false}) {
    if (_dataReplaced) return Future.value(false);
    // 返回和提交必须等正在进行的自动保存结束，避免旧内容最后才写入。
    return _savingDraft ??= _writeDraft(notify).whenComplete(() {
      _savingDraft = null;
    });
  }

  Future<bool> _writeDraft(bool notify) async {
    if (_draft == _lastSavedDraft) {
      if (mounted &&
          (_draftSaveFailure != null ||
              _draftSaveState == DraftSaveStatus.saving)) {
        setState(_markDraftSynced);
      }
      if (notify && mounted) showToast(context, '作答已保存');
      return true;
    }
    final service = AppScope.of(context).chat.learning;
    try {
      // 编辑期间别的设备可能新建了另一份草稿。已开始修改的内容只写入原作答。
      final attemptId = _draftAttemptId ??= (await service.openAttempt(
        widget.questionId,
      )).id;
      // 写入期间用户仍可修改或清空草稿，按每次实际写入的快照核对最新内容。
      while (mounted && !_dataReplaced && _draft != _lastSavedDraft) {
        final draft = _draft;
        final conflict = await service.saveDraft(
          expectedDraft: _lastSavedDraft,
          attemptId: attemptId,
          draftText: draft.answer,
          imageHashes: draft.images,
        );
        if (conflict != null) {
          if (!mounted) return false;
          setState(() {
            _draftSaveState = DraftSaveStatus.failed;
            _failureIsHelp = false;
            _failure = '别处也修改了这次作答，这里的修改尚未保存。';
            _draftSaveFailure = _failure;
            _failureRetry = () => unawaited(_resolveDraft(conflict));
            _failureRetryLabel = '核对两份作答';
          });
          return false;
        }
        _lastSavedDraft = draft;
      }
      if (!mounted) return true;
      setState(_markDraftSynced);
      if (notify) showToast(context, '作答已保存');
      return true;
    } catch (error, stack) {
      if (!mounted) return false;
      setState(() {
        _draftSaveState = DraftSaveStatus.failed;
        _failureIsHelp = false;
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '保存作答',
          kind: 'learning_draft_save',
          next: '可以再点一次保存',
        );
        _draftSaveFailure = _failure;
        _failureRetry = () => unawaited(_retrySave());
        _failureRetryLabel = '重试保存';
      });
      return false;
    }
  }

  /// 只有两边都修改了作答才需要选择。取消时保留输入，再次保存仍会核对库内内容。
  Future<void> _resolveDraft(AnswerDraft saved) async {
    if (_busy || _submittedView || _savingDraft != null || _addingDraftImage) {
      return;
    }
    _autoSaveTimer?.cancel();
    final local = _draft;
    final keepLocal = await showZhixinDialog<bool>(
      context: context,
      builder: (dialog) => ZhixinDialogLayout(
        title: const Text('保留哪份作答？'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (name, draft) in [
              ('这里的作答', local),
              ('已保存的作答', saved),
            ]) ...[
              Text(name, style: context.zhixin.text.titleMedium),
              if (!draft.hasContent) const Text('内容已清空'),
              if (draft.answer.isNotEmpty) SelectableText(draft.answer),
              if (draft.images.isNotEmpty)
                QuizAttemptImages(hashes: draft.images),
              SizedBox(height: context.zhixin.space.md),
            ],
          ],
        ),
        actions: [
          cancelZhixinButton(dialog),
          quizButton(
            label: '用已保存的',
            onPress: () => Navigator.of(dialog).pop(false),
            variant: forui.FButtonVariant.secondary,
          ),
          quizButton(
            label: '用这里的',
            onPress: () => Navigator.of(dialog).pop(true),
          ),
        ],
      ),
    );
    if (!mounted || keepLocal == null || local != _draft) return;
    _lastSavedDraft = saved;
    if (keepLocal) {
      await _retrySave();
    } else {
      _fillDraft(saved);
      _markDraftSynced();
      _retryRead();
    }
  }

  Future<void> _retrySave() async {
    if (_busy || _submittedView) return;
    _autoSaveTimer?.cancel();
    setState(() => _draftSaveState = DraftSaveStatus.saving);
    await _saveDraft(notify: false);
  }

  /// 等待取图和写入时仍可编辑文字，提交和求助要等照片加入草稿。
  Future<void> _addDraftImage(ImageSource source) async {
    if (_busy || _submittedView || _addingDraftImage) return;
    if (_draftImageHashes.length >= kAnswerImageLimit) {
      showToast(context, '最多 $kAnswerImageLimit 张图，请先移除一张');
      return;
    }
    final scope = AppScope.of(context);
    final picker = widget.answerImagePicker;
    final attemptId = _draftAttemptId;
    XFile? photo;
    setState(() => _addingDraftImage = true);
    try {
      photo = picker != null
          ? await picker(context, source)
          : await pickCaptureWithinLimit(
              context,
              source,
              subject: CropSubject.answer,
              current: _draftImageHashes.length,
              limit: kAnswerImageLimit,
            );
      if (photo == null || !mounted || _dataReplaced || _leaving) return;
      final hashes = await scope.chat.learning.storeAnswerImages([photo.path]);
      if (!mounted) return;
      final added = [
        for (final hash in hashes)
          if (!_draftImageHashes.contains(hash)) hash,
      ];
      if (added.isEmpty) {
        showToast(context, hashes.isEmpty ? '图片读取失败，请换一张' : '这张照片已在作答中。');
        return;
      }
      if (!mounted ||
          _dataReplaced ||
          _submittedView ||
          _leaving ||
          attemptId != _draftAttemptId) {
        return;
      }
      setState(() {
        _draftImageHashes = [..._draftImageHashes, ...added];
        _draftSaveState = DraftSaveStatus.saving;
      });
      _autoSaveTimer?.cancel();
      await _saveDraft(notify: false);
      if (!mounted ||
          _dataReplaced ||
          _leaving ||
          !_draftImageHashes.contains(added.single)) {
        return;
      }
      await _readDraftImage(added.single);
    } catch (error) {
      if (mounted) showToast(context, captureErrorText(error));
    } finally {
      if (mounted) setState(() => _addingDraftImage = false);
      if (photo != null) await deleteTemporaryCapture(photo.path);
    }
  }

  Future<void> _retryDraftImage(String hash) async {
    if (_busy ||
        _addingDraftImage ||
        _submittedView ||
        _dataReplaced ||
        _leaving ||
        !_draftImageHashes.contains(hash)) {
      return;
    }
    setState(() => _addingDraftImage = true);
    try {
      await _readDraftImage(hash);
    } finally {
      if (mounted) setState(() => _addingDraftImage = false);
    }
  }

  Future<void> _readDraftImage(String hash) async {
    final reading = _answerDraft.readImage(
      context,
      AppScope.of(context).paths.resolveImage(hash),
      imageId: hash,
    );
    setState(() {});
    // 缩略图与识别稿会依次撑高作答区。只跟随本次添加，等候时用户翻回题干就不再滚动。
    final scroll = _workScroll.hasClients ? _workScroll : _scroll;
    double? revealedAt;
    _revealDraft(
      onRevealed: () {
        if (scroll.hasClients) revealedAt = scroll.offset;
      },
    );
    await reading;
    if (!mounted || _dataReplaced || _leaving || !_hasPendingDraft) return;
    if (revealedAt != null &&
        scroll.hasClients &&
        scroll.offset == revealedAt) {
      _revealDraft();
    }
    _autoSaveTimer?.cancel();
    await _saveDraft(notify: false);
  }

  /// 移除草稿里的一张作答图片；图片文件按内容哈希共用，这里只改草稿。
  void _removeDraftImage(int index) {
    if (_submittedView || _busy) return;
    if (index < 0 || index >= _draftImageHashes.length) return;
    _answerDraft.remove(_draftImageHashes[index]);
    setState(() {
      _draftImageHashes = [
        for (var i = 0; i < _draftImageHashes.length; i++)
          if (i != index) _draftImageHashes[i],
      ];
    });
    _onDraftChanged();
  }

  // ───────────────────────── 提示、讲解与失败恢复 ─────────────────────────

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

  /// 请求简要提示。服务仅在实际交付有效正文后才标记 used_hint。
  Future<void> _onHintButton() async {
    if (_busy || _submittedView) return;
    await _askHelp(BuddyMode.hint);
  }

  /// 查看完整讲解：直接请求分步讲解，取消 L1–L5 阶梯与防剧透确认。
  Future<void> _requestFullExplanation() async {
    if (_busy || _submittedView) return;
    await _askHelp(BuddyMode.explain);
  }

  /// 提示与讲解共用一次求助：先落草稿，再调 help。
  Future<void> _askHelp(BuddyMode mode) async {
    if (_busy || _submittedView || _addingDraftImage) return;
    final source = _view?.helpSource;
    final app = AppScope.of(context);
    final service = app.chat.learning;
    final progress = AnswerProgress();
    final cancel = LlmCancelToken(progress: progress);
    final token = ++_helpToken;
    final version = app.dataVersion.value;
    final brought = app.broughtSources.beginSend();
    bool currentSpace() => app.mounted && app.dataVersion.value == version;
    _cancelToken = cancel;
    _helpStream.begin(progress);
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _lastHelpOutcome = null;
      _lastHelpNotice = null;
      _lastHelpMode = mode;
    });
    final saved = await _saveDraft(notify: false);
    if (!saved ||
        !mounted ||
        !currentSpace() ||
        cancel.isCancelled ||
        token != _helpToken) {
      if (currentSpace()) brought.restoreIfUnsent();
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      if (mounted && token == _helpToken) setState(() => _busy = false);
      return;
    }
    try {
      final result = await service.help(
        questionId: widget.questionId,
        mode: mode,
        expectedSource: source,
        draftInput: _answerDraft.text,
        selectedSources: brought.sources,
        cancelToken: cancel,
        onText: (text) {
          if (!mounted ||
              !currentSpace() ||
              !_helpStream.active ||
              token != _helpToken) {
            return;
          }
          _helpStream.showPartial(text);
        },
      );
      if (!mounted || !currentSpace() || token != _helpToken) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.requestSettle(immediate: context.reduceMotion);
      setState(() {
        _lastHelpOutcome = result.outcome;
        _lastHelpMode = mode;
        _lastHelpNotice = mergeAnswerNotice(
          answerNoticeText(result.outcome),
          result.skipped,
        );
      });
    } catch (error, stack) {
      if (!mounted || !currentSpace() || token != _helpToken) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      _helpStream.fail();
      setState(() {
        _lastHelpOutcome = null;
        _lastHelpNotice = null;
        _failureIsHelp = true;
        _failureRetry = () => unawaited(_retryLastHelp());
        _failureRetryLabel = '重试';
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '获取帮助',
          kind: 'learning_help',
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

  /// 用同一个模式重试上一次求助。
  Future<void> _retryLastHelp() async {
    if (_busy || _submittedView) return;
    final mode = _lastHelpMode;
    if (mode == null) return;
    if (mode == BuddyMode.grade) {
      final form = _form;
      if (form != null) await _grade(form);
    } else if (mode == BuddyMode.explain || mode == BuddyMode.chat) {
      await _askHelp(mode);
    } else if (mode == BuddyMode.hint) {
      await _askHelp(BuddyMode.hint);
    }
  }

  /// 求助因未登录而中止时，登录后在原处提供重试。
  Widget _recoveryButtons(AnswerOutcome? outcome) {
    final status = outcome == null
        ? const SavedAnswerStatus()
        : SavedAnswerStatus(
            notices: outcome.notices,
            failure: outcome.failure,
            quotaReason: outcome.quotaReason,
          );
    final retry = outcome == null || _helpFailed(outcome) || !outcome.fromModel;
    return ModelRecoveryButtons(
      signedIn: _configured == true,
      loginRequired: status.loginRequired,
      primaryLabel: retry ? '重试' : '重新获取',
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

  /// 直接判定也走同一份作答、复习调度和撤销回执，不要求填写内容或请求模型。
  Future<void> _beginCorrection({
    bool? selfVerdict,
    bool requestGrade = false,
  }) async {
    if (_busy || _submittedView || _addingDraftImage || _leaving) return;
    final selfRated = selfVerdict != null;
    final requested = _draft;
    final requestedId = _draftAttemptId;
    final source = _view?.helpSource;
    if (!selfRated && !requested.hasContent) return;
    _autoSaveTimer?.cancel();
    _draftFocus.unfocus();
    final scope = AppScope.of(context);
    final service = scope.chat.learning;
    setState(() {
      _busy = true;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _confirming = selfRated;
    });
    try {
      final saved = await _saveDraft(notify: false);
      if (!saved) {
        if (mounted) {
          setState(() {
            _busy = false;
            _confirming = false;
          });
        }
        return;
      }
      if (!mounted) return;
      final attempt = await service.openAttempt(widget.questionId);
      final revealed = await service.loadQuestion(widget.questionId);
      if (!mounted) return;
      if ((requestedId != null && requestedId != attempt.id) ||
          revealed.openAttempt?.id != attempt.id ||
          AnswerDraft.forEditing(revealed.openAttempt) != requested) {
        setState(() {
          _busy = false;
          _confirming = false;
        });
        _retryRead();
        showToast(context, '作答已更新，请核对后再确认');
        return;
      }
      final prior = revealed.attempts
          .where((item) => item.submitted && item.id != attempt.id)
          .toList(growable: false);
      final form = CorrectionForm(
        attemptId: attempt.id,
        answer: requested.answer.trim(),
        approach: '',
        selfRated: selfRated,
        images: requested.images,
        usedHint: attempt.usedHint,
        masteryBefore: revealed.question.mastery,
        intervalBefore: revealed.question.intervalDays,
        history: prior,
        reviewBefore: revealed.question.nextReviewAt,
        referenceSolution: revealed.question.referenceSolution.trim(),
        conversationId: _originConversationId,
      );
      form.grading = !selfRated && requestGrade;
      setState(() {
        _form = form;
        _submittedView = true;
        _confirmed = false;
        _receiptId = null;
        _verdict = selfVerdict;
        _busy = false;
        _manualMastery = null;
        _formBeforeConfirm = null;
      });
      if (selfRated) {
        await _confirmSubmit();
        return;
      }
      _retryRead();
      _scrollToTop();
      if (requestGrade) await _grade(form, source: source);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _confirming = false;
        _failureIsHelp = false;
        _failure = describeFailure(
          context,
          error,
          stack,
          action: selfRated ? '记录这次作答' : '读取作答',
          kind: 'learning_correction',
          next: retryNext,
        );
        _failureRetry = () => unawaited(
          _beginCorrection(
            selfVerdict: selfVerdict,
            requestGrade: requestGrade,
          ),
        );
        _failureRetryLabel = '重试';
      });
    }
  }

  /// 对开放中的尝试发起模型批改；结论只是建议，用户确认后才随 submit 落库。
  Future<void> _grade(CorrectionForm form, {QuestionHelpSource? source}) async {
    // 确认之后不再重试批改：新结论没有进入这次提交，却会改写模型列、让提交回执
    // 失效，界面还会把未落库的判定显示成已选中。
    if (_confirmed || !_submittedView || _form != form) return;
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
      form.suggestedMastery = null;
      form.gradeText = '';
      form.gradeFeedback = '';
      form.modelBasis = '';
      form.errorLine = null;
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
        draftInput: form.answer,
        expectedGrade: (id: form.attemptId, draft: form.draft),
        expectedSource: source ?? _view?.helpSource,
        cancelToken: cancel,
        onText: (text) {
          if (!mounted || token != _gradeToken) return;
          _helpStream.showPartial(text);
        },
      );
      if (!mounted || token != _gradeToken || _form != form) return;
      if (identical(_cancelToken, cancel)) _cancelToken = null;
      if (result.attempt.submitted ||
          result.attempt.id != form.attemptId ||
          AnswerDraft.forEditing(result.attempt) != form.draft) {
        _exitCorrection();
        showToast(context, '作答已更新，未采用旧作答的批改结果');
        return;
      }
      _helpStream.requestSettle(immediate: context.reduceMotion);
      final grade = result.gradeResult;
      final outcome = result.outcome;
      final feedback = (grade?.feedback ?? '').trim();
      final notice = mergeAnswerNotice(
        answerNoticeText(outcome),
        result.skipped,
      );
      setState(() {
        form.grading = false;
        form.graded = grade != null;
        form.modelResult = grade?.modelResult;
        form.modelBasis = (grade?.modelBasis ?? '').trim();
        form.suggestedMastery = grade?.suggestedMastery;
        form.errorLine = grade?.errorLine;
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
        if (outcome.omittedImages.isNotEmpty) {
          form.gradeNotice = '${notice ?? '有图片没有发送。'}本次未批改，可以重试或直接保存作答。';
        } else {
          form.gradeNotice = grade == null
              ? notice ?? '批改未完成。可以重试，或直接保存作答。'
              : notice;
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

  Future<void> _openGradeAccount(CorrectionForm form) async {
    await _openModelAccount();
    if (!mounted || _dataReplaced || _form != form || _configured != true) {
      return;
    }
    // 返回时只恢复重试入口。作答和照片须由用户再次点按后才发送。
    final status = form.gradeStatus;
    if (status == null || !status.loginRequired) return;
    final hasMissingImage =
        status.notices.contains(Notice.imagesUnavailable) ||
        status.notices.contains(Notice.noSendableContent);
    setState(() {
      form.gradeStatus = null;
      form.gradeNotice = hasMissingImage ? '有图片未发送，本次未批改。' : '本次未批改。';
    });
  }

  Widget? _gradeActions(CorrectionForm form) {
    if (_confirmed ||
        _busy ||
        !form.gradeAttempted ||
        form.graded ||
        form.grading) {
      return null;
    }
    final status = form.gradeStatus;
    return ModelRecoveryButtons(
      signedIn: _configured == true && status?.loginRequired != true,
      loginRequired: status?.loginRequired ?? false,
      primaryLabel: '重试批改',
      onPrimary: () => unawaited(_grade(form)),
      onSignIn: () => unawaited(_openGradeAccount(form)),
      onPurchasePoints: status?.canPurchasePoints == true
          ? () => unawaited(openAccount(context))
          : null,
      enabled: !_busy,
    );
  }

  /// 再次点按可取消判定。对错与掌握度各自独立。
  void _onSelectVerdict(bool verdict) {
    if (_busy || _confirmed || _form?.grading == true) return;
    setState(() {
      _verdict = _verdict == verdict ? null : verdict;
    });
  }

  void _onSelectMastery(QuestionMastery mastery) {
    if (_busy || _confirmed || _form?.grading == true) return;
    if (mastery == QuestionMastery.unknown) return;
    setState(() {
      _manualMastery = mastery == _form?.masteryBefore ? null : mastery;
    });
  }

  void _onClearMasteryOverride() {
    if (_busy || _confirmed || _form?.grading == true) return;
    setState(() => _manualMastery = null);
  }

  /// 确认提交：把改判的对错与手改档位一起交给 submit，成功后出现回执与“撤销”。
  Future<void> _confirmSubmit({bool? adoptVerdict}) async {
    final form = _form;
    if (_busy || form == null || _confirmed || _submittedView == false) return;
    final scope = AppScope.of(context);
    setState(() {
      if (adoptVerdict != null) _verdict = adoptVerdict;
      _confirming = true;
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
        approach: form.approach,
        imageHashes: form.images,
        isCorrect: _verdict,
        masteryOverride: _manualMastery,
        expectedDraft: form.draft,
      );
      if (!result.changed) {
        if (!mounted) return;
        _confirming = false;
        _exitCorrection();
        showToast(context, result.skippedReason ?? '作答已更新，请核对后再确认');
        return;
      }
      ZhixinHaptics.medium();
      if (!mounted) return;
      setState(() {
        _confirmed = true;
        _confirming = false;
        _receiptId = result.receiptId;
        _formBeforeConfirm = (verdict: _verdict, manualMastery: _manualMastery);
        _busy = false;
        _lastHelpOutcome = null;
        _lastHelpMode = null;
        _lastHelpNotice = null;
      });
      _retryRead();
      _scrollToTop();
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _confirming = false;
        _busy = false;
        _failureIsHelp = false;
        _failure = describeFailure(
          context,
          error,
          stack,
          action: '记录这次作答',
          kind: 'learning_submit',
          next: retryNext,
        );
        if (form.selfRated) {
          final verdict = _verdict;
          _submittedView = false;
          _form = null;
          _verdict = null;
          _failureRetry = () =>
              unawaited(_beginCorrection(selfVerdict: verdict));
          _failureRetryLabel = '重试记录';
        } else {
          _failureRetry = () => unawaited(_confirmSubmit());
          _failureRetryLabel = '重试确认';
        }
      });
    }
  }

  /// 撤销本次提交：撤回记录与调度，并恢复确认前的改判、手改档位与确认按钮。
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
          _failure = null;
          _failureIsHelp = false;
          _failureRetry = null;
          _failureRetryLabel = null;
          if (_form?.selfRated == true) {
            _submittedView = false;
            _form = null;
            _verdict = null;
            _manualMastery = null;
          } else {
            _verdict = snapshot?.verdict;
            _manualMastery = snapshot?.manualMastery;
          }
          _formBeforeConfirm = null;
          _busy = false;
        });
        _retryRead();
      },
    );
    if (mounted) setState(() => _busy = false);
  }

  /// 退出订正视图回草稿：不提交、不改掌握度；草稿还留在开放尝试里。
  void _exitCorrection() {
    // 批改可以取消，确认写入不能取消。此时返回草稿会丢失回执或失败后的重试入口。
    if (!_submittedView || _confirmed || _confirming) return;
    _gradeToken++;
    _cancelToken?.cancel();
    _helpStream.fail();
    _autoSaveTimer?.cancel();
    setState(() {
      _submittedView = false;
      _confirmed = false;
      _receiptId = null;
      _form = null;
      _verdict = null;
      _manualMastery = null;
      _formBeforeConfirm = null;
      _busy = false;
      _failure = null;
      _failureIsHelp = false;
      _failureRetry = null;
      _failureRetryLabel = null;
      _lastHelpOutcome = null;
      _lastHelpMode = null;
      _lastHelpNotice = null;
    });
    _retryRead();
  }

  // ───────────────────────── 确认之后与离开 ─────────────────────────

  String get _postConfirmLabel {
    final conversationId = _form?.conversationId;
    if (conversationId != null) return '回到讨论';
    return '完成';
  }

  void _finish() {
    if (mounted) Navigator.of(context).maybePop();
  }

  Future<void> _postConfirmAction() async {
    if (_busy) return;
    final conversationId = _form?.conversationId;
    if (conversationId != null) {
      await _returnToDiscussion(conversationId);
      return;
    }
    _finish();
  }

  /// 提交后优先回到来处。从学习库进入时，打开来源讨论。
  Future<void> _returnToDiscussion(String conversationId) async {
    final navigator = Navigator.of(context);
    if (widget.fromConversationId != null && navigator.canPop()) {
      navigator.pop();
      return;
    }
    if (navigator.canPop()) navigator.pop();
    await openDiscussion(
      navigator.context,
      conversationId,
      initialMessageId: _originMessageFor(conversationId),
      planItemId: widget.planItemId,
    );
  }

  /// 打开菜单到实际写入之间可能已有别处保存的作答，事务内再查一次并沿用它。
  Future<void> _startFreshAnswer() async {
    if (_busy || _submittedView) return;
    final service = AppScope.of(context).chat.learning;
    setState(() => _busy = true);
    try {
      await service.openAttempt(widget.questionId);
      if (mounted) _retryRead();
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '开始一次新作答',
          kind: 'learning_redo_start',
          next: '可以返回学习库再打开这道题',
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _manageSources({QuestionView? fromCard}) async {
    final view = fromCard ?? _view;
    if (view == null || _busy || _dataReplaced) return;
    final id = view.question.id;
    final learning = AppScope.of(context).chat.learning;
    final sources = view.materialSources.available;
    if (fromCard != null && sources.isEmpty) return;
    final action = sources.isEmpty
        ? const AddQuestionSource()
        : fromCard != null && sources.length == 1
        ? OpenQuestionSource(sources.single)
        : await showQuestionSources(context, sources);
    if (!mounted || _dataReplaced || action == null || _busy) return;
    if (action case OpenQuestionSource(:final source)) {
      try {
        final current = await learning.questionSourceCurrent(id, source);
        if (!mounted || _dataReplaced) return;
        if (!current) {
          showToast(context, '材料出处已变化，请重新选择');
          return;
        }
      } catch (error, stack) {
        if (mounted && !_dataReplaced) {
          showFailureToast(
            context,
            error,
            stack,
            action: '读取材料出处',
            kind: 'learning_material_source',
            next: retryReopen,
          );
        }
        return;
      }
      final page = source.pageNo;
      if (page == null ||
          _panes.currentState?.locate(source.materialId, page) != true) {
        await openMaterial(context, source.materialId, pageNo: page);
      }
      return;
    }
    final MaterialSelection? selected;
    if (action is AddQuestionSource) {
      selected = await showMaterialPicker(
        context,
        selectionHint: '选中的页面会添加到题目出处。',
      );
      if (!mounted || _dataReplaced || selected == null || _busy) return;
    } else {
      selected = null;
    }
    setState(() => _busy = true);
    try {
      final result = selected != null
          ? await learning.addQuestionMaterialPage(
              id,
              materialId: selected.materialId,
              pageNo: selected.pageNo,
              pageId: selected.pageId,
            )
          : await learning.removeQuestionMaterialSource(
              id,
              (action as RemoveQuestionSource).source,
            );
      if (!mounted || _dataReplaced) return;
      final receiptId = result.receiptId;
      if (receiptId == null) {
        showToast(context, result.skippedReason ?? '材料出处没有变化');
      } else {
        showUndoToast(
          context,
          selected == null ? '已移除出处，材料仍保留' : '已添加材料出处',
          receiptId,
        );
      }
    } catch (error, stack) {
      if (!mounted || _dataReplaced) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '修改材料出处',
        kind: 'learning_material_source',
        next: retryReopen,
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
      // 编辑前读取完整题目，避免只改题干时把参考解法写回空串。
      question = (await learning.loadQuestion(widget.questionId)).question;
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
          next: retryNext,
        ),
      );
      return;
    }
    if (!mounted || _dataReplaced) return;
    setState(() => _busy = false);
    final result = await showZhixinDialog<QuestionEditResult>(
      context: context,
      builder: (_) => QuestionEditorDialog(
        initialTitle: question.title,
        imageHashes: question.imageHashes,
        initialStem: question.stem,
        initialSolution: question.referenceSolution,
      ),
    );
    if (result == null || !mounted || _dataReplaced) return;
    setState(() => _busy = true);
    try {
      // 编辑题目写入前后像回执，提示条上可以撤销（清单 B14）。
      final update = await learning.updateQuestionContent(
        question.id,
        // 未改动的字段沿用事务读到的最新值，避免旧表单覆盖编辑期间同步的内容。
        title: result.title == question.title ? null : result.title,
        stem: result.stem == question.stem.trim() ? null : result.stem,
        referenceSolution:
            result.referenceSolution == question.referenceSolution.trim()
            ? null
            : result.referenceSolution,
      );
      if (!mounted) return;
      final receiptId = update.receiptId;
      if (receiptId == null) {
        showToast(context, update.skippedReason ?? '题目已更新');
        return;
      }
      showUndoToast(context, '题目已更新', receiptId);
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
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 改这道题的标签：多选写入，成功之后留一条可撤销提示。
  Future<void> _editTags(Question question) async {
    if (_busy) return;
    final picked = await showTagPickerFor(
      context,
      selected: question.tags,
      title: '这道题的标签',
    );
    if (picked == null || !mounted) return;
    final before = {for (final tag in question.tags) tag.id};
    final after = {for (final tag in picked) tag.id};
    if (before.length == after.length && before.containsAll(after)) return;
    setState(() => _busy = true);
    try {
      final result = await AppScope.of(context).chat.learning
          .setQuestionTagList(question.id, picked);
      if (!mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) {
        showToast(context, '已更新题目标签');
        return;
      }
      showUndoToast(context, '已更新题目标签', receiptId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '修改题目标签',
          kind: 'learning_question_tags',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 从题卡上移除一个标签；其它标签与题目内容不动。
  Future<void> _removeTag(Question question, Tag tag) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final result = await AppScope.of(context).chat.learning
          .removeQuestionTag(question.id, tag.id);
      if (!mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) return;
      showUndoToast(context, '已移除标签「${tag.title}」', receiptId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '移除题目标签',
          kind: 'learning_question_tag_remove',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 批改给出的建议标签紧贴题卡标签栏展示为可点的浅色胶囊，不再单独成卡。
  Widget _questionCardTags(
    BuildContext context,
    QuestionView view, {
    required List<String> images,
    List<Attempt> history = const [],
    required bool showReference,
  }) => QuizQuestionCard(
    question: view.question,
    imagePaths: images,
    originConversationId: _originConversationId,
    originTitle: _originTitle,
    originDeleted: view.originDeleted,
    helpThreadId: view.helpThreadId,
    onOpenHelpThread: () => unawaited(_openHelpThread()),
    materialSources: view.materialSources,
    onOpenMaterialSources: _busy
        ? null
        : () => unawaited(_manageSources(fromCard: view)),
    history: history,
    otherDrafts: view.otherDrafts,
    showReference: showReference,
    similar: view.similar,
    onOpenDiscussion: () => unawaited(_openDiscussion()),
    onEditTags: () => unawaited(_editTags(view.question)),
    onRemoveTag: (tag) => unawaited(_removeTag(view.question, tag)),
    // 本地已修改但尚未自动保存时，旧批改的建议也不能套用到新答案。
    suggestedTagProposals: !_submittedView && _hasPendingDraft
        ? view.tagProposals
              .where((proposal) => proposal.proposalId != _draftAttemptId)
              .toList(growable: false)
        : view.tagProposals,
    onAcceptSuggestedTags: (proposal) =>
        unawaited(_acceptSuggestedTags(proposal)),
    onDismissSuggestedTags: (proposal) =>
        unawaited(_dismissSuggestedTags(proposal)),
    tagActionsEnabled: !_busy,
  );

  /// 采用建议标签：加标签、写回执，并把提案标为已采用。
  Future<void> _acceptSuggestedTags(SuggestedTagProposal proposal) async {
    if (_busy) return;
    final service = AppScope.of(context).chat.learning;
    setState(() => _busy = true);
    try {
      final result = await service.acceptSuggestedTags(
        questionId: widget.questionId,
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
        tags: proposal.tags,
      );
      if (!mounted) return;
      final receiptId = result.receiptId;
      if (receiptId == null) {
        showToast(context, '已采用建议标签');
        return;
      }
      showUndoToast(context, '已采用建议标签', receiptId);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '采用建议标签',
          kind: 'learning_tag_proposal_accept',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 忽略建议标签：只改提案状态，不动题目。
  Future<void> _dismissSuggestedTags(SuggestedTagProposal proposal) async {
    if (_busy) return;
    final service = AppScope.of(context).chat.learning;
    setState(() => _busy = true);
    try {
      await service.dismissSuggestedTags(
        messageId: proposal.messageId,
        proposalId: proposal.proposalId,
      );
      if (mounted) showToast(context, '已忽略这条建议标签');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '忽略建议标签',
          kind: 'learning_tag_proposal_dismiss',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 来源只记到讨论时不推断是哪一条消息。求助线程与来源讨论分开。
  String? _originMessageFor(String conversationId) {
    final question = _view?.question;
    if (question == null || question.conversationId != conversationId) {
      return null;
    }
    return question.originMessageId;
  }

  Future<void> _openDiscussion() => _visitDiscussion(_originConversationId);

  /// 只有目标就是来处时才直接返回。订正中打开出处仍保留待确认的选择。
  Future<void> _visitDiscussion(String? conversationId) async {
    if (conversationId == null || _busy || _confirming || _leaving) return;
    FocusScope.of(context).unfocus();
    if (!_submittedView) {
      final saved = await _saveDraft(notify: false);
      if (!saved || !mounted) return;
    }
    if (ModalRoute.of(context)?.isCurrent == false) return;
    final navigator = Navigator.of(context);
    if (widget.fromConversationId == conversationId &&
        (!_submittedView || _confirmed) &&
        navigator.canPop()) {
      navigator.pop();
      return;
    }
    await openDiscussion(
      context,
      conversationId,
      initialMessageId: _originMessageFor(conversationId),
      planItemId: widget.planItemId,
    );
  }

  /// 同一道题可能有多次求助。只有一条有内容的讨论时直接打开。
  Future<void> _openHelpThread() async {
    final threads = _view?.helpThreadPreviews;
    if (threads == null || threads.isEmpty || _busy) return;
    FocusScope.of(context).unfocus();
    final threadId = threads.length == 1
        ? threads.single.conversationId
        : await showZhixinSheet<String>(
            context: context,
            title: '求助记录',
            builder: (sheet) => ZhixinSheetList(
              children: [
                GroupCard(
                  children: [
                    for (final message in threads)
                      ZhixinSheetOption(
                        key: ValueKey(
                          'learning-help-${message.conversationId}',
                        ),
                        title: [
                          message.helpKind?.label ?? '讨论',
                          if (message.createdAt case final time?)
                            shortTime(time),
                        ].join(' · '),
                        subtitle: message.content.trim().isEmpty
                            ? '图片'
                            : truncateCodePoints(
                                message.content.trim().replaceAll(
                                  RegExp(r'\s+'),
                                  ' ',
                                ),
                                72,
                              ),
                        onPress: () =>
                            Navigator.of(sheet).pop(message.conversationId),
                      ),
                  ],
                ),
              ],
            ),
          );
    if (!mounted || threadId == null) return;
    if (_view?.helpThreadPreviews.any((m) => m.conversationId == threadId) !=
        true) {
      showToast(context, '这条求助记录已删除');
      return;
    }
    await _visitDiscussion(threadId);
  }

  /// 删除这道题：题目移入回收站，历史作答保留；提示条可撤销。
  Future<void> _deleteQuestion() async {
    if (_busy) return;
    final stem = _view?.question.stem.trim() ?? '';
    final label = stem.isEmpty ? '这道题' : truncateCodePoints(stem, 20);
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除「$label」',
      content: const Text('题目和历次作答将一并移入回收站，14 天内可以还原。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    // 提示条挂在返回后的页面上：题目页马上被弹出，撤销回调改用导航器自己的
    // 上下文，不能再用即将被卸载的页面上下文。
    final navigator = Navigator.of(context);
    final toastContext = navigator.context;
    _deletingQuestion = true;
    setState(() => _busy = true);
    try {
      final result = await AppScope.of(context).chat.learning
          .deleteQuestion(widget.questionId);
      if (!mounted) return;
      navigator.pop();
      final receiptId = result.receiptId;
      if (!toastContext.mounted) return;
      if (receiptId != null) {
        showUndoToast(toastContext, '已把题目移入回收站', receiptId);
      } else {
        showToast(toastContext, result.skippedReason ?? '这道题已经删除');
      }
    } catch (error, stack) {
      _deletingQuestion = false;
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '删除这道题',
          kind: 'question_delete',
          next: retryNext,
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 返回：编辑时先落草稿再退出；订正未确认时回到草稿；已确认时直接离开。
  Future<void> _handleBack() async {
    if (_leaving || _confirming) return;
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
    if (_confirming) return false;
    if (_submittedView) return _confirmed;
    if (view == null) return true;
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
              duration: context.zhixin.motion.standard,
              curve: context.zhixin.motion.move,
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
    if (_dataReplaced) {
      return const DetailScaffold(
        header: ZhixinHeader(title: Text('题目'), showBack: true),
        child: InlineNotice(
          message: '数据已恢复或清空，请重新打开这条记录后再试。',
          tone: NoticeTone.info,
        ),
      );
    }
    return LiveView<QuestionView>(
      stream: _stream,
      onData: _onQuestion,
      onError: _onQuestionError,
      builder: (context, data, loading) {
        // 只用订阅传进来的这一份：页面字段只给回调读，不参与这次渲染。
        final view = data;
        final sources = view?.materialSources.available;
        final fromPage = widget.sourcePageId == null
            ? null
            : sources
                  ?.where((s) => s.pageId == widget.sourcePageId)
                  .firstOrNull;
        final initialSource = fromPage ?? sources?.firstOrNull;
        return SourcePanes(
          key: _panes,
          materialId: initialSource?.materialId,
          page: initialSource?.pageNo,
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
                  child: const Text('题目'),
                ),
                showBack: true,
                onBack: view == null ? null : () => unawaited(_handleBack()),
                actions: [if (view != null) moreMenu(itemsBuilder: _menuItems)],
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
        child: const DelayedListSkeleton(rows: 3),
      );
    }
    return SingleChildScrollView(
      padding: theme.space.scrollInsets(context),
      child: InlineNotice(message: _readError!, onRetry: _retryRead),
    );
  }

  Future<void> _adjustMastery() async {
    final question = _view?.question;
    if (question == null || _busy) return;
    QuestionMastery? picked;
    await showRecordsMasterySheet(
      context,
      selected: question.mastery,
      editing: true,
      onSelected: (value) => picked = value,
    );
    if (!mounted || _busy || picked == null || picked == question.mastery) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await AppScope.of(context).chat.learning
          .setMastery(question.id, picked!);
      if (!mounted) return;
      _retryRead();
      final id = result.receiptId;
      if (id == null) {
        showToast(context, result.skippedReason ?? '已更新掌握度');
        return;
      }
      showUndoToast(context, picked!.isRated ? '已更新掌握度' : '已清除掌握度', id);
    } catch (error, stack) {
      if (mounted) {
        showToast(
          context,
          describeFailure(
            context,
            error,
            stack,
            action: '调整掌握度',
            kind: 'learning_mastery',
            next: retryNext,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<ZhixinMenuItem> _menuItems() {
    return [
      ZhixinMenuItem(
        label: '编辑题目',
        enabled: !_busy,
        onSelected: () => unawaited(_editQuestion()),
      ),
      ZhixinMenuItem(
        label: _view?.materialSources.available.isNotEmpty == true
            ? '管理材料出处'
            : '添加材料出处',
        enabled: !_busy,
        onSelected: () => unawaited(_manageSources()),
      ),
      if (!_submittedView || _confirmed)
        ZhixinMenuItem(
          label: _view?.question.mastery.isRated == true ? '调整掌握度' : '添加掌握度',
          enabled: !_busy,
          onSelected: () => unawaited(_adjustMastery()),
        ),
      ZhixinMenuItem(
        label: '存为笔记',
        enabled: !_busy,
        onSelected: () async {
          if (!_submittedView && _hasPendingDraft && !await _saveDraft()) {
            return;
          }
          if (mounted) await openSaveQuestionAsNote(context, widget.questionId);
        },
      ),
      ZhixinMenuItem(
        label: '删除题目',
        enabled: !_busy,
        onSelected: () => unawaited(_deleteQuestion()),
      ),
    ];
  }

  Widget _questionBody(BuildContext context, QuestionView view) {
    final theme = context.zhixin;
    final editing =
        !_submittedView || (_form?.selfRated == true && !_confirmed);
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
      card.add(
        _questionCardTags(
          context,
          view,
          images: images,
          history: view.attempts
              .where((attempt) => attempt.submitted)
              .toList(growable: false),
          showReference: true,
        ),
      );
      final sources = AppScope.of(context).broughtSources;
      card.add(
        ListenableBuilder(
          listenable: sources,
          builder: (context, _) => sources.isEmpty
              ? const SizedBox.shrink()
              : Padding(
                  padding: EdgeInsets.only(top: theme.space.gap),
                  child: _broughtSourcesRow(theme),
                ),
        ),
      );
      work.add(_helpButtons(context));
      work.add(SizedBox(height: theme.space.sm));
      work.add(
        QuizDraftEditor(
          key: _draftEditor,
          addingImage: _addingDraftImage,
          onRetryImage: _retryDraftImage,
          controller: _answerDraft,
          focusNode: _draftFocus,
          enabled: !_busy,
          status: _draftSaveState,
          expanded: _answerExpanded,
          onToggle: _toggleAnswer,
          images: _draftImagePaths,
          onRemoveImage: _removeDraftImage,
          onPickImage: _addDraftImage,
        ),
      );
      // 没有模型时底栏已有手动订正。能在线批改时，仍可在作答后自行核对，
      // 不必先发送答案或给出对错。
      if (_configured == true && _draft.hasContent) {
        work.add(
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: quizButton(
              label: '手动订正',
              variant: forui.FButtonVariant.ghost,
              onPress: _busy || _addingDraftImage
                  ? null
                  : () => unawaited(_beginCorrection()),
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
                onEdit: () => unawaited(_editAndAcceptMemory(item)),
                onMerge: (target) =>
                    unawaited(_editAndAcceptMemory(item, target)),
              ),
            ),
          );
        }
      }
      study.add(const SizedBox(height: 16));
    } else {
      card.add(
        _questionCardTags(context, view, images: images, showReference: false),
      );
      work.add(_correctionBody(context, view));
      work.add(const SizedBox(height: 24));
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final header = MediaQuery.paddingOf(context).top;
        // 单栏和两栏共用操作区。回执、换行后的按钮一起计入提示避让；
        // DetailScaffold 已消费底部安全区，键盘弹出时整栏随正文上移。
        final bottom = ZhixinToastClearance(
          ridesAboveKeyboard: true,
          includesBottomPadding: false,
          child: _bottomArea(context),
        );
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
        final reserveHeader = _draftFocused;
        final children = editing
            ? [
                // 题干和作答保留在同一段，旋转屏幕时长题的输入焦点也能保留。
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ...card,
                    SizedBox(height: theme.space.section),
                    ...work,
                  ],
                ),
                SizedBox(height: theme.space.section),
                ...study,
              ]
            : [...card, SizedBox(height: theme.space.section), ...work];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              // 编辑时悬浮顶栏不参与滚动视区，系统定位光标时才不会被顶栏遮挡。
              child: Padding(
                padding: EdgeInsets.only(top: reserveHeader ? header : 0),
                child: ListView(
                  key: const ValueKey('learning-scroll'),
                  controller: _scroll,
                  dragStartBehavior: pageDragStartBehavior,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: theme.space.scrollInsets(
                    context,
                    bottom: 16,
                    includeTop: !reserveHeader,
                  ),
                  children: children,
                ),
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
            dragStartBehavior: pageDragStartBehavior,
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
                  dragStartBehavior: pageDragStartBehavior,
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
            variant: forui.FButtonVariant.secondary,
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
            variant: forui.FButtonVariant.secondary,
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
      verdict: _verdict,
      manualOverride: _manualMastery,
      now: now,
    );
    return QuizCorrectionView(
      form: form,
      verdict: _verdict,
      manualMastery: _manualMastery,
      plan: plan,
      now: now,
      confirmed: _confirmed,
      enabled: !_busy,
      onSelectVerdict: _onSelectVerdict,
      onSelectMastery: _onSelectMastery,
      onClearMasteryOverride: _onClearMasteryOverride,
      onContinueEditing: _exitCorrection,
      gradingBody: QuizReplyBody(buffer: _helpStream, showWaiting: false),
      gradeActions: _gradeActions(form),
      notice: _failure == null ? null : _correctionNotice(),
    );
  }

  /// 帮助卡的类型标签：提示、讲解与批改各写各的。
  static String _helpModeLabel(BuddyMode? mode) => switch (mode) {
    BuddyMode.explain => '讲解',
    BuddyMode.grade => '批改',
    _ => '提示',
  };

  /// 帮助卡：已交付的提示与讲解卡、正在生成的那一条、说明与恢复入口。
  List<Widget> _helpCards(BuildContext context, QuestionView view) {
    final widgets = <Widget>[];
    final openId = view.openAttempt?.id;
    final delivered = <ChatMessage>[];
    for (final message in view.recentMessages) {
      if (message.helpKind != MessageHelpKind.hint &&
          message.helpKind != MessageHelpKind.explain) {
        continue;
      }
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
    final deliveredText = {
      for (final message in delivered) message.content.trim(),
    };
    for (final message in delivered) {
      widgets.add(
        QuizHintCard(
          label: message.helpKind == MessageHelpKind.explain ? '讲解' : '提示',
          text: message.content.trim(),
        ),
      );
    }
    if (streaming) {
      widgets.add(
        QuizHintCard(
          label: _helpModeLabel(mode),
          status: '正在生成',
          child: QuizReplyBody(buffer: _helpStream),
        ),
      );
    } else if (outcome != null &&
        (mode == BuddyMode.hint || mode == BuddyMode.explain)) {
      final text = outcome.text.trim();
      final duplicate = text.isNotEmpty && deliveredText.contains(text);
      if (!duplicate) {
        final failed = _helpFailed(outcome);
        widgets.add(
          QuizHintCard(
            label: _helpModeLabel(mode),
            text: text,
            status: failed || !outcome.fromModel ? '未计入本次作答' : null,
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
    }
    return widgets;
  }

  Widget _broughtSourcesRow(ZhixinTheme theme) {
    final count = AppScope.of(context).broughtSources.length;
    return Row(
      children: [
        Expanded(
          child: SelectedSourcesLabel(
            '已加入 $count 条来源，提示或讲解时带入一次。',
            onReview: () => reviewSelectedSources(context),
          ),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          mainAxisSize: MainAxisSize.min,
          onPress: () => clearSelectedSources(context),
          child: const Text('不带入'),
        ),
      ],
    );
  }

  void _toggleAnswer() {
    if (_answerExpanded) _draftFocus.unfocus();
    setState(() => _answerExpanded = !_answerExpanded);
    if (_answerExpanded) _revealDraft();
  }

  void _revealDraft({VoidCallback? onRevealed}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_answerExpanded || _leaving || _submittedView) return;
      final editor = _draftEditor.currentContext;
      if (editor != null) {
        unawaited(
          Scrollable.ensureVisible(
            editor,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ),
        );
        onRevealed?.call();
      }
    });
  }

  /// 底部操作条保留同等大小的两个判定，确认后在按钮上方显示回执。
  Widget _bottomArea(BuildContext context) {
    final editing =
        !_submittedView || (_form?.selfRated == true && !_confirmed);
    final children = <Widget>[];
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
      bar = _confirmActions(context);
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

  /// 明确采纳批改结论时一次提交；模型结论、对错与掌握度均可分别保留。
  Widget _confirmActions(BuildContext context) {
    final form = _form!;
    final disabled = _busy || form.grading;
    String label(bool? verdict) => switch (verdict) {
      true => '按正确记录',
      false => '按错误记录',
      null => '按未判定记录',
    };
    final confirm = quizButton(
      key: const ValueKey('learning-confirm-button'),
      label: _confirming ? '正在确认' : label(_verdict),
      onPress: disabled ? null : () => unawaited(_confirmSubmit()),
      expand: true,
    );
    if (!form.graded || _verdict != null) return confirm;
    final suggested = switch (form.modelResult) {
      AttemptModelResult.correct => true,
      AttemptModelResult.wrong => false,
      _ => null,
    };
    if (suggested == null) return confirm;
    final adopt = quizButton(
      key: const ValueKey('learning-adopt-verdict'),
      label: label(suggested),
      onPress: disabled
          ? null
          : () => unawaited(_confirmSubmit(adoptVerdict: suggested)),
      expand: true,
    );
    final labelSize = MediaQuery.textScalerOf(context).scale(14);
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 2 * (6 * labelSize + 40) + 8) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [adopt, const SizedBox(height: 8), confirm],
          );
        }
        return Row(
          children: [
            Expanded(child: adopt),
            const SizedBox(width: 8),
            Expanded(child: confirm),
          ],
        );
      },
    );
  }

  Widget _helpButtons(BuildContext context) {
    final busy = _busy || _addingDraftImage;
    // 简要提示只有一档，再要一次仍是同一档提示；不等同于 L1–L5 的逐级推进。
    final hint = quizButton(
      key: const ValueKey('learning-hint-button'),
      label: '要提示',
      variant: forui.FButtonVariant.ghost,
      onPress: busy ? null : () => unawaited(_onHintButton()),
      expand: true,
    );
    final labelSize = MediaQuery.textScalerOf(context).scale(14);
    final explain = LayoutBuilder(
      builder: (context, constraints) {
        const label = '查看完整讲解';
        final width = label.length * labelSize + context.zhixin.space.md * 2;
        return quizButton(
          key: const ValueKey('learning-explain-button'),
          label: constraints.maxWidth >= width ? label : '看讲解',
          variant: forui.FButtonVariant.ghost,
          onPress: busy ? null : () => unawaited(_requestFullExplanation()),
          expand: true,
        );
      },
    );
    return Row(
      children: [
        Expanded(child: hint),
        const SizedBox(width: 8),
        Expanded(child: explain),
      ],
    );
  }

  Widget _editActionBar(BuildContext context) {
    final busy = _busy || _addingDraftImage;
    Widget result(bool correct) => quizButton(
      key: ValueKey(
        correct ? 'learning-verdict-correct' : 'learning-verdict-wrong',
      ),
      label: correct ? '做对了' : '做错了',
      onPress: busy
          ? null
          : () => unawaited(_beginCorrection(selfVerdict: correct)),
      expand: true,
    );
    final verdicts = Row(
      children: [
        Expanded(child: result(true)),
        const SizedBox(width: 8),
        Expanded(child: result(false)),
      ],
    );
    // 按钮按下时沿用其显示的用途，配置稍后读到也不能把本地记录变为模型请求。
    final requestGrade = _configured;
    if (requestGrade == null || !_draft.hasContent) return verdicts;
    final review = quizButton(
      key: const ValueKey('learning-submit-button'),
      label: requestGrade ? '请 AI 批改' : '手动订正',
      variant: forui.FButtonVariant.secondary,
      onPress: busy
          ? null
          : () => unawaited(_beginCorrection(requestGrade: requestGrade)),
      expand: true,
    );
    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 310 * scale) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [review, const SizedBox(height: 8), verdicts],
          );
        }
        return Row(
          children: [
            Expanded(child: review),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: verdicts),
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
        proposal: item.draft,
      ),
      scope: 'learning',
      showNotice: (notice) => setState(() => _failure = notice),
    );
  }

  Future<void> _editAndAcceptMemory(
    MemoryItemView item, [
    Memory? target,
  ]) async {
    final convId = _recentMessages
        .where((m) => m.id == item.messageId)
        .firstOrNull
        ?.conversationId;
    if (convId == null) return;
    await editMemorySuggestion(context, convId, item, mergeTarget: target);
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
        proposal: item.draft,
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
