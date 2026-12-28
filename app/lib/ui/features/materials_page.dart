import 'dart:async';

import 'dart:io';

import 'package:flutter/rendering.dart' show RenderObject, RenderProxyBox;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../shared/voice_input.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';

import '../../app_scope.dart';
import '../../application/user_failure.dart';
import '../../application/material_service.dart';
import '../../domain/models/chat_message.dart' show MessageRole;
import '../../domain/models/conversation.dart' show RelatedRecord;
import '../../domain/models/material.dart';
import '../../domain/models/question.dart' show Question;
import '../../domain/models/server_models.dart' show ServerProblem;
import '../../domain/models/write_result.dart';
import '../../domain/rules/pdf_page_state.dart';
import '../../domain/rules/search_terms.dart';
import '../../domain/rules/time_format.dart' show sourceTime;
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../shared/image_preview.dart' show CachedImageFile, showImagePreview;
import '../shared/live_view.dart';
import '../shared/refine_notice.dart';
import 'discussion_draft.dart';
import 'discussion_message.dart' show CitationStrip;
import 'material_find_controller.dart';
import 'material_markdown_highlight.dart';
import '../design/zhixin_composer.dart'
    show QuestionComposer, requestComposerKeyboard;
import 'material_page_widgets.dart';
import 'material_pdf_view.dart';
import 'materials_list.dart';
import 'navigation.dart';
import 'selected_sources.dart';
import '../shared/undo_feedback.dart';
import '../design/zhixin_dialog.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_toast.dart';

/// 一份材料的阅读页：逐页查看原文、补充与纠正，并从当前页直接提问。
///
/// 正文字号 17、行高 1.75，页首用大号页码；底部悬浮条是页码滑条与“就这一页
/// 提问”，点按在当前页下方展开输入条，发送后进入与这一页关联的讨论。从引用
/// 跳转过来时，页首写核对状态，被引文字用主色浅底与下划线标出。
class MaterialDetailPage extends StatefulWidget {
  const MaterialDetailPage({
    super.key,
    required this.materialId,
    this.fromMessageId,
    this.pageFrom,
    this.pageTo,
    this.stepTitle,
    this.searchText,
    this.planItemId,
    this.citationQuote,
    this.citationVerified,
    this.onPage,
    this.draft,
  });

  final String materialId;

  /// 从讨论的“查看笔记”进入时，点同一条来源即可回到原来的阅读位置。
  final String? fromMessageId;

  /// 本次覆盖的页码；为空时从上次读到的页开始。
  final int? pageFrom;
  final int? pageTo;
  final String? stepTitle;

  /// 全库查找只标出当前正文中的原句，不附加引文核对结论。
  final String? searchText;

  /// 从待办事项打开时记下条目标识，便于关联讨论。
  final String? planItemId;

  /// 从引用跳转过来时带上的被引文字与核对结论：找到时在正文高亮，页首写
  /// “原文已核对”或“待核实”。
  final String? citationQuote;
  final bool? citationVerified;
  final ValueChanged<int>? onPage;
  final QuestionEntryDraft? draft;

  @override
  State<MaterialDetailPage> createState() => _MaterialDetailPageState();
}

class _MaterialDetailPageState extends State<MaterialDetailPage>
    with FailureReporting<MaterialDetailPage> {
  /// 材料行与页码两条订阅：任一表被写入之后由数据层重读（ADR-0014）。
  ///
  /// 更正一页、补充一页、撤销与改归属之后不再由页面重读；从讨论返回时保持
  /// 当前内容，不另起一次读取。
  Stream<Material?>? _materialStream;
  Stream<List<MaterialPage>>? _pagesStream;
  bool _started = false;

  /// 两条订阅各自的读取失败说明：任一条的数据到达只清自己那一条，不抢着清。
  String? _materialNotice;
  String? _pagesNotice;

  /// 在材料内查找正文：输入框、命中的位置、当前这一处与翻页。
  ///
  /// 命中计算与序号由 [MaterialFindController] 持有，页面只给输入、订阅读到的
  /// 页面与上一处、下一处，并在命中变化之后切到对应页。
  final TextEditingController _findField = TextEditingController();
  final FocusNode _findFocus = FocusNode();
  final MaterialFindController _find = MaterialFindController();
  final ScrollController _scroll = ScrollController();

  /// 就这一页提问的输入框；展开时聚焦，问题写入讨论后清空并收起。
  late final _ask = widget.draft ?? QuestionEntryDraft();
  final FocusNode _askFocus = FocusNode();

  /// 当前显示的页码；首读后按显式定位、上次读到哪一页、第一页的顺序确定。
  int? _pageNo;

  /// 最近一次读到的页面，供菜单里的“更正这一页”与滑条读取。
  List<MaterialPage> _pages = const [];

  /// 只在笔记页订阅一次全部来源，原消息的删除和恢复也会更新摘录。
  Stream<List<NoteOrigin>>? _originStream;
  String? _originsNotice;

  bool _findOpen = false;
  bool _askOpen = false;
  bool _openingDiscussion = false;
  bool _refiningPage = false;

  /// 本机 PDF 原件可用状态；按内容哈希异步检查，不阻塞首帧构建。
  String? _checkedPdfHash;
  String? _localPdfPath;
  int? _pdfOriginalPageCount;

  /// 用户手动切换过的 PDF 阅读模式；为空时按当前页文字状态自动选择。
  PdfReadMode? _pdfModeOverride;

  /// 已经写进 `material.last_read_page` 的页码，避免同一页反复写。
  String? _markedMaterialId;
  int? _markedPageNo;

  /// 底部悬浮页码条的实测高度；首次测量前按字号与是否展开提问估算。
  double? _measuredScrubberHeight;

  @override
  void initState() {
    super.initState();
    _find.onJumpRequested = _jumpToMatch;
    _find.addListener(_onFindChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _ask.bindSpace(AppScope.of(context).dataVersion);
    if (_started) return;
    _started = true;
    AppScope.of(context).recordTelemetryFeature('materials');
    _subscribe();
  }

  void _subscribe() {
    final service = AppScope.of(context).library.material;
    _materialStream = service.watchMaterial(widget.materialId);
    _pagesStream = service.watchPages(widget.materialId);
  }

  @override
  void dispose() {
    _find.removeListener(_onFindChanged);
    _find.dispose();
    _findField.dispose();
    _findFocus.dispose();
    if (widget.draft == null) _ask.dispose();
    _askFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFindChanged() {
    if (mounted) setState(() {});
  }

  /// 输入停下之后再在材料内找一次，免得每敲一个字都把全部页面扫一遍。
  void _onFindInput(String text) {
    _find.onInputChanged(text);
  }

  /// 提交同一个词时回到当前命中。
  void _applyFind(String text) => _find.apply(text);

  /// 打开页内查找并聚焦输入框；已经打开时只把焦点放回输入框。
  void _openFind() {
    if (_askOpen) _collapseAsk();
    if (!_findOpen) setState(() => _findOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _findOpen) _findFocus.requestFocus();
    });
  }

  /// 收起材料内查找；查询与高亮一起撤掉，页面回到原来的样子。
  void _closeFind() {
    _findField.clear();
    _find.clear();
    _findFocus.unfocus();
    if (_findOpen) setState(() => _findOpen = false);
  }

  /// 上一处、下一处；到头之后从另一头继续，按键始终可用。
  void _stepFind(int delta) => _find.step(delta);

  /// 命中变化之后切到当前这一处所在的页。
  ///
  /// 单页阅读一次只排版一页，命中在别的页时整页换过去；同一页上的其他命中
  /// 继续按键即可高亮当前一处。
  void _jumpToMatch() {
    if (!mounted) return;
    final match = _find.current;
    if (match == null) return;
    if (_pdfModeOverride == PdfReadMode.original) {
      setState(() => _pdfModeOverride = PdfReadMode.text);
    }
    if (match.pageNo != _pageNo) _commitPage(match.pageNo);
    _revealMatch();
  }

  /// 同一页可能有多屏内容。先排完正文，再以实际命中行的位置决定是否滚动。
  void _revealMatch() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      final position = _scroll.position;
      final viewport = position.context.notificationContext?.findRenderObject();
      if (viewport == null || !viewport.attached) return;
      final y = currentMatchTop(viewport, viewport: viewport);
      final height = position.viewportDimension;
      if (y == null || (y >= 0 && y <= height * .7)) return;
      _scroll.jumpTo(
        (position.pixels + y - height * .3)
            .clamp(position.minScrollExtent, position.maxScrollExtent)
            .toDouble(),
      );
    });
  }

  /// 读取失败后的重试：换两条新流，读到结果之前保留已经显示的内容。
  void _reload() {
    setState(() {
      _materialNotice = null;
      _pagesNotice = null;
      _checkedPdfHash = null;
      _subscribe();
    });
  }

  void _checkLocalPdf(Material? material) {
    final hash = material?.sourceKind == MaterialSourceKind.pdf
        ? material?.sourceFileHash?.trim()
        : null;
    if (hash == null || hash.isEmpty) {
      if (_checkedPdfHash != null || _localPdfPath != null) {
        _checkedPdfHash = null;
        _localPdfPath = null;
        _pdfOriginalPageCount = null;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(() {});
        });
      }
      return;
    }
    if (_checkedPdfHash == hash) return;
    _checkedPdfHash = hash;
    final resolved = AppScope.of(context).paths.resolveAsset(hash);
    unawaited(() async {
      final exists = await File(resolved).exists();
      if (!mounted || _checkedPdfHash != hash) return;
      final nextPath = exists ? resolved : null;
      if (nextPath != _localPdfPath) {
        setState(() => _localPdfPath = nextPath);
      }
    }());
  }

  void _setPdfMode(PdfReadMode mode) {
    if (_pdfModeOverride == mode) return;
    setState(() => _pdfModeOverride = mode);
    _scrollToTop();
  }

  void _onPdfPageCount(int count) {
    if (count < 1 || _pdfOriginalPageCount == count) return;
    setState(() => _pdfOriginalPageCount = count);
  }

  Future<void> _openPdfFullscreen(
    Material material,
    String filePath,
    int pageNo,
    int total,
  ) async {
    final returned = await showMaterialPdfViewer(
      context,
      filePath: filePath,
      title: material.title,
      initialPage: pageNo,
    );
    if (!mounted || returned == null) return;
    final next = returned.clamp(1, total);
    if (next != _pageNo) _commitPage(next);
  }

  void _clearMaterialNotice() =>
      clearNotice(_materialNotice, () => _materialNotice = null);

  void _clearPagesNotice() =>
      clearNotice(_pagesNotice, () => _pagesNotice = null);

  void _reportMaterialFailure(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取这份材料',
    kind: 'material_detail_read',
    next: retryInline,
    show: (message) => _materialNotice = message,
  );

  void _reportPagesFailure(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取这份材料的页码',
    kind: 'material_pages_read',
    next: retryInline,
    show: (message) => _pagesNotice = message,
  );

  void _reportOriginsFailure(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取这份笔记的来源',
    kind: 'material_note_origins_read',
    next: retryInline,
    show: (message) => _originsNotice = message,
  );

  /// 订阅读到页面之后确定当前页并写一次阅读进度。
  void _onPages(List<MaterialPage> pages, Material? material) {
    _pages = pages;
    // 命中按订阅读到的页面重算，不在排版时改状态。
    _find.updatePages(pages);
    _clearPagesNotice();
    _ensurePage(pages, material);
  }

  /// 首次打开优先显式定位与阅读进度。手动材料可能从中间一页开始，默认打开有内容的首页。
  void _ensurePage(List<MaterialPage> pages, Material? material) {
    if (pages.isEmpty) {
      if (_pageNo != null) setState(() => _pageNo = null);
      return;
    }
    final total = _totalPages(pages, material);
    final current = _pageNo;
    final int next;
    if (current != null && current >= 1 && current <= total) {
      next = current;
    } else {
      final first = material?.sourceKind == MaterialSourceKind.pdf
          ? 1
          : pages.first.pageNo;
      final saved = material?.lastReadPage ?? 1;
      final wanted = widget.pageFrom ?? (saved < first ? first : saved);
      next = wanted.clamp(1, total);
    }
    final changed = next != _pageNo;
    if (changed) setState(() => _pageNo = next);
    _markRead(next);
    if (changed) {
      _scrollToTop();
      if (widget.searchText != null && next == widget.pageFrom) _revealMatch();
    }
  }

  /// 滑条拖动过程中的即时页码：只换正文，不写进度，也不提前把滚动归位。
  void _previewPage(int pageNo) {
    if (pageNo == _pageNo) return;
    setState(() => _pageNo = pageNo);
  }

  /// 确认当前页：写一次 `last_read_page`，并把正文滚回页首。
  void _commitPage(int pageNo) {
    if (pageNo != _pageNo) setState(() => _pageNo = pageNo);
    _markRead(pageNo);
    widget.onPage?.call(pageNo);
    _scrollToTop();
  }

  void _scrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) return;
      _scroll.jumpTo(0);
    });
  }

  /// 写一次阅读进度；同一页只写一次，写失败不打断阅读。
  void _markRead(int? pageNo) {
    if (pageNo == null || pageNo < 1) return;
    final id = widget.materialId;
    if (_markedMaterialId == id && _markedPageNo == pageNo) return;
    _markedMaterialId = id;
    _markedPageNo = pageNo;
    unawaited(_writeReadPage(id, pageNo));
  }

  Future<void> _writeReadPage(String id, int pageNo) async {
    try {
      await AppScope.of(context).library.material.markRead(id, pageNo);
    } catch (_) {
      // 阅读进度写不进去不打断阅读；下一页或重开时会再写。
      if (_markedMaterialId == id && _markedPageNo == pageNo) {
        _markedMaterialId = null;
        _markedPageNo = null;
      }
    }
  }

  /// 展开本页下方的输入条并聚焦；已经展开时只把焦点放回输入框。
  void _expandAsk() {
    if (_findOpen) _closeFind();
    if (!_askOpen) setState(() => _askOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _askOpen) requestComposerKeyboard(_askFocus);
    });
  }

  /// 收起输入条；草稿保留在输入框里，再次展开可以接着写。
  void _collapseAsk() {
    _askFocus.unfocus();
    if (_askOpen) setState(() => _askOpen = false);
  }

  /// 只问本页时直接发送。另有摘录、附件或改选的材料时先进入讨论核对。
  Future<void> _sendAsk(Material material, int pageNo) async {
    if (_openingDiscussion || !mounted) return;
    if (_ask.input.text.trim().isEmpty && _ask.selected == null) return;
    final sources = AppScope.of(context).broughtSources;
    _openingDiscussion = true;
    _askFocus.unfocus();
    try {
      await openNewDiscussion(
        Navigator.of(context, rootNavigator: true).context,
        draft: _ask,
        autoSend: sources.isEmpty,
        materialId: material.id,
        pageNo: pageNo,
        planItemId: widget.planItemId,
        onSubmitted: () {
          if (mounted) _collapseAsk();
        },
      );
    } finally {
      _openingDiscussion = false;
    }
  }

  Future<void> _editContent(Material material, MaterialPage page) async {
    final result = await showZhixinDialog<WriteResult>(
      context: context,
      // Forui 的遮罩会直接 pop。点到编辑框外时也走返回检查，选字工具栏仍算框内。
      barrierDismissible: false,
      builder: (context) => TapRegion(
        groupId: EditableText,
        behavior: HitTestBehavior.opaque,
        consumeOutsideTaps: true,
        onTapUpOutside: (_) => Navigator.of(context).maybePop(),
        child: _EditContentDialog(material: material, page: page),
      ),
    );
    if (result == null || !mounted) return;
    final isNote = material.sourceKind == MaterialSourceKind.manual;
    if (!result.changed) {
      showToast(
        context,
        result.skippedReason ?? (isNote ? '笔记正文没有变化' : '这一页的内容没有变化'),
      );
      return;
    }
    final message = isNote ? '已保存笔记' : '已更正${material.position(page.pageNo)}';
    final receiptId = result.receiptId;
    if (receiptId == null) {
      showToast(context, message);
    } else {
      showActionToast(
        context,
        message,
        label: '撤销',
        onPressed: () => _undoCorrection(receiptId),
      );
    }
  }

  /// 用户确认后发起精细解析，账号中已有原件时无需重复上传。
  Future<void> _refinePage(Material material, MaterialPage page) async {
    if (_refiningPage) return;
    final service = AppScope.of(context).library.material;
    final epoch = service.dataEpoch;
    final identity = service.account?.identityEpoch;
    final confirmed = await confirmZhixin(
      context: context,
      title: '精细解析第 ${page.pageNo} 页',
      content: const Text(
        '当前账号没有原件时会上传整份 PDF。只解析这一页，复用已有结果不扣积分，新识别成功才扣积分。成功后会替换本页正文，可在“更正记录”中撤销。',
      ),
      confirmLabel: '开始精细解析',
    );
    if (!confirmed || !mounted) return;
    if (service != AppScope.of(context).library.material ||
        identity != service.account?.identityEpoch ||
        epoch != service.dataEpoch) {
      showToast(context, '账号或学习空间已变更，请重新打开材料');
      return;
    }
    setState(() => _refiningPage = true);
    try {
      final result = await service.refinePdfPage(
        materialId: material.id,
        pageNo: page.pageNo,
        expectedEpoch: epoch,
        confirmed: (hash: material.sourceFileHash, page: page),
      );
      if (!mounted) return;
      final changed =
          result.page.content != page.content ||
          result.page.label != page.label ||
          result.page.imageHash != page.imageHash;
      final message = refinePageNotice(
        pageNo: page.pageNo,
        changed: changed,
        chargedPoints: result.chargedPoints,
        reusedPoints: result.reusedPoints,
      );
      final receiptId = result.receiptId;
      if (receiptId != null) {
        showActionToast(
          context,
          message,
          label: '撤销',
          onPressed: () => _undoCorrection(receiptId),
        );
      } else {
        showToast(context, message);
      }
    } on UserFailure catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } catch (error, stack) {
      if (!mounted) return;
      if (error is ServerProblem && error.code == 'quota_exceeded') {
        showActionToast(
          context,
          error.userMessage,
          label: error.canPurchasePoints ? '购买积分' : '重试',
          onPressed: () => error.canPurchasePoints
              ? openAccount(context)
              : _refinePage(material, page),
        );
        return;
      }
      showFailureToast(
        context,
        error,
        stack,
        action: '精细解析这一页',
        kind: 'material_page_refine',
      );
    } finally {
      if (mounted) setState(() => _refiningPage = false);
    }
  }

  Future<void> _undoCorrection(String receiptId, {BuildContext? closeSheet}) {
    return undoCommitWithFeedback(
      context,
      receiptId,
      // 撤销写入之后的重读由订阅完成（ADR-0014），这里不再另起一次读取。

      onUndone: () {
        if (closeSheet != null && closeSheet.mounted) {
          Navigator.of(closeSheet).pop();
        }
      },
    );
  }

  Future<void> _showCorrections(Material material, MaterialPage page) async {
    final scope = AppScope.of(context);
    final theme = context.zhixin;
    try {
      final pageReceipts = await scope.data.activeReceiptsFor(
        table: 'material_page',
        rowId: page.id,
        actionKind: 'correct_material_page',
      );
      if (!mounted) return;
      if (pageReceipts.isEmpty) {
        showToast(context, '${material.position(page.pageNo)}暂无可撤销的更正');
        return;
      }
      await showTaskPage<void>(
        context: context,
        title: '${material.position(page.pageNo)}的更正记录',
        builder: (sheetContext) => SingleChildScrollView(
          padding: EdgeInsets.only(bottom: theme.space.xs),
          child: GroupCard(
            children: [
              for (final receipt in pageReceipts)
                GroupRow(
                  icon: FLucideIcons.penLine,
                  title: timeText(receipt.createdAt),
                  subtitle: receipt.summary,
                  suffix: forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () =>
                        _undoCorrection(receipt.id, closeSheet: sheetContext),
                    child: const Text('撤销'),
                  ),
                  onPress: null,
                  mutedWhenDisabled: false,
                ),
            ],
          ),
        ),
      );
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '读取更正记录',
        kind: 'material_corrections_read',
        next: retryReopen,
      );
      showToast(context, message);
    }
  }

  Future<void> _delete(Material material) async {
    final deleted = await deleteLibraryMaterial(context, material);
    if (mounted && deleted) Navigator.maybePop(context);
  }

  /// 当前显示的页；还没读到页面时为空。
  MaterialPage? get _currentPage {
    final pageNo = _pageNo;
    if (pageNo == null) return null;
    for (final page in _pages) {
      if (page.pageNo == pageNo) return page;
    }
    return null;
  }

  Future<void> _showRange(Material material) async {
    try {
      final job = await AppScope.of(context).library.material
          .pdfJob(material.id);
      if (!mounted) return;
      await showZhixinDialog<void>(
        context: context,
        builder: (_) => _RangeDialog(job, _pageNo ?? 1),
      );
    } on UserFailure catch (e) {
      if (mounted) showToast(context, e.message);
    } catch (_) {
      if (mounted) showToast(context, '读取解析进度失败，请检查本机存储');
    }
  }

  Future<void> _pageRecords(MaterialPage source) async {
    try {
      final page = source.pageNo;
      final chat = AppScope.of(context).chat;
      final (discussions, questions) = await (
        chat.discussion.discussionsForPage(source.id),
        chat.learning.questionsForMaterialPage(source.id),
      ).wait;
      if (!mounted || _currentPage?.id != source.id) return;
      if (discussions.isEmpty && questions.isEmpty) {
        showToast(context, '第 $page 页暂无关联的讨论或题目');
        return;
      }
      final theme = context.zhixin;
      final now = DateTime.now();
      final kinds = [
        if (discussions.isNotEmpty) '讨论',
        if (questions.isNotEmpty) '题目',
      ].join('与');
      final items = <Object>[...discussions, ...questions];
      final selected = items.length == 1
          ? items.single
          : await showTaskPage<Object>(
              context: context,
              title: '第 $page 页的$kinds',
              builder: (sheet) => SingleChildScrollView(
                padding: EdgeInsets.only(bottom: theme.space.xs),
                child: GroupCard(
                  children: [
                    for (final record in discussions)
                      GroupRow(
                        icon: FLucideIcons.messageSquare,
                        title: record.content.trim().isNotEmpty
                            ? record.content.trim()
                            : (record.title?.trim().isNotEmpty ?? false)
                            ? record.title!
                            : '未命名讨论',
                        subtitle: [
                          '讨论',
                          if (record.createdAt case final time?)
                            sourceTime(time, now: now),
                        ].join(' · '),
                        onPress: () => Navigator.pop(sheet, record),
                      ),
                    for (final q in questions)
                      GroupRow(
                        icon: FLucideIcons.circleDot,
                        title: q.displayTitle,
                        subtitle: discussions.isEmpty && !q.mastery.isRated
                            ? null
                            : [
                                if (discussions.isNotEmpty) '题目',
                                if (q.mastery.isRated) q.mastery.label,
                              ].join(' · '),
                        onPress: () => Navigator.pop(sheet, q),
                      ),
                  ],
                ),
              ),
            );
      if (!mounted || selected == null || _currentPage?.id != source.id) return;
      final root = Navigator.of(context, rootNavigator: true).context;
      if (!root.mounted) return;
      switch (selected) {
        case RelatedRecord():
          await openDiscussion(
            root,
            selected.conversationId,
            initialMessageId: selected.messageId,
          );
        case Question():
          await openLearning(root, selected.id, sourcePageId: source.id);
      }
    } catch (_) {
      if (mounted) showToast(context, '读取本页讨论与题目失败，请稍后重试');
    }
  }

  /// 顶栏更多菜单：按导航、解析、编辑与记录、标签和删除分组。
  List<ZhixinMenuItem> _menuItems(Material material) {
    final page = _currentPage;
    final isNote = material.sourceKind == MaterialSourceKind.manual;
    final isPdf = material.sourceKind == MaterialSourceKind.pdf;
    return [
      ZhixinMenuItem(
        label: '本页讨论与题目',
        icon: FLucideIcons.fileQuestion,
        enabled: page != null,
        onSelected: () {
          if (page != null) _pageRecords(page);
        },
      ),
      if (isPdf) ...[
        ZhixinMenuItem(
          label: '精细解析这一页',
          icon: FLucideIcons.scanText,
          dividerBefore: true,
          enabled: page != null && !_refiningPage,
          onSelected: () {
            if (page != null) _refinePage(material, page);
          },
        ),
        ZhixinMenuItem(
          label: '按范围精细解析与进度',
          icon: FLucideIcons.slidersHorizontal,
          enabled: !_refiningPage,
          onSelected: () => _showRange(material),
        ),
      ],
      ZhixinMenuItem(
        label: isNote ? '编辑笔记' : '更正这一页',
        icon: FLucideIcons.penLine,
        dividerBefore: true,
        enabled: page != null,
        onSelected: () {
          if (page != null) _editContent(material, page);
        },
      ),
      if (material.sourceFileHash case final hash?)
        ZhixinMenuItem(
          label: '原件传输',
          icon: FLucideIcons.arrowLeftRight,
          onSelected: () =>
              openTransfers(context, hash: hash, name: material.title),
        ),
      ZhixinMenuItem(
        label: '更正记录',
        icon: FLucideIcons.history,
        enabled: page != null,
        onSelected: () {
          if (page != null) _showCorrections(material, page);
        },
      ),
      ZhixinMenuItem(
        label: '改标签',
        icon: FLucideIcons.tag,
        dividerBefore: true,
        onSelected: () => changeMaterialGoal(context, material),
      ),
      ZhixinMenuItem(
        label: '删除材料',
        icon: FLucideIcons.trash2,
        destructive: true,
        dividerBefore: true,
        onSelected: () => _delete(material),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final reader = ValueListenableBuilder<int>(
      valueListenable: AppScope.of(context).dataVersion,
      builder: (context, version, _) => _reader(context, version),
    );
    // 宽屏左栏附属于讨论或题目，不能拦下右栏的返回。
    if (widget.onPage != null) return reader;
    return PopScope<Object?>(
      canPop: !_findOpen,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _findOpen) _closeFind();
      },
      child: reader,
    );
  }

  Widget _reader(BuildContext context, int version) {
    final theme = context.zhixin;
    return LiveView<Material?>(
      key: ValueKey(version),
      stream: _materialStream,
      onError: _reportMaterialFailure,
      onData: (material) {
        _clearMaterialNotice();
        _checkLocalPdf(material);
      },
      builder: (context, material, loading) => DetailScaffold(
        safeBottom: false,
        primaryScrollController: _scroll,
        header: ZhixinHeader(
          title: material == null
              ? const Text('材料')
              : ZhixinHero(
                  tag: ZhixinHeroTags.materialTitle(material.id),
                  child: Text(material.title),
                ),
          showBack: widget.onPage == null,
          actions: [
            if (material != null) ...[
              ZhixinHeaderAction(
                icon: FLucideIcons.search,
                tooltip: '页内查找',
                active: _findOpen,
                onPressed: _pages.isEmpty
                    ? null
                    : (_findOpen ? _closeFind : _openFind),
              ),
              moreMenu(label: '更多', items: _menuItems(material)),
            ],
          ],
        ),
        child: Builder(
          builder: (context) => loading
              ? _loadingBody(context, theme)
              : material == null
              ? _missingBody(context, theme)
              : LiveView<List<MaterialPage>>(
                  stream: _pagesStream,
                  onError: _reportPagesFailure,
                  onData: (pages) => _onPages(pages, material),
                  builder: (context, pages, pagesLoading) =>
                      _body(context, theme, material, pages, pagesLoading),
                ),
        ),
      ),
    );
  }

  EdgeInsets _topInsets(BuildContext context, ZhixinTheme theme) =>
      EdgeInsets.fromLTRB(
        theme.space.page,
        MediaQuery.paddingOf(context).top + theme.space.xs,
        theme.space.page,
        theme.space.xl + MediaQuery.paddingOf(context).bottom,
      );

  Widget _loadingBody(BuildContext context, ZhixinTheme theme) => ListView(
    padding: _topInsets(context, theme),
    children: [
      if (_materialNotice != null)
        InlineNotice(message: _materialNotice!, onRetry: _reload)
      else
        const DelayedListSkeleton(),
    ],
  );

  Widget _missingBody(BuildContext context, ZhixinTheme theme) => ListView(
    padding: _topInsets(context, theme),
    children: [
      if (_materialNotice != null)
        InlineNotice(message: _materialNotice!, onRetry: _reload),
      EmptyCard(
        icon: FLucideIcons.fileText,
        title: '未找到这份材料',
        description: '如果误删，可在“我的 → 回收站”中查找。',
        action: forui.FButton(
          variant: forui.FButtonVariant.secondary,
          mainAxisSize: MainAxisSize.min,
          onPress: () => Navigator.maybePop(context),
          child: const Text('返回'),
        ),
      ),
    ],
  );

  /// 阅读页主体：一页原文、页内查找条、本页提问输入条与底部页码滑条。
  Widget _body(
    BuildContext context,
    ZhixinTheme theme,
    Material material,
    List<MaterialPage>? pages,
    bool loading,
  ) {
    final all = pages ?? const <MaterialPage>[];
    AppScope.of(context).accountServices.sync.prioritizeAssets([
      ?material.sourceFileHash,
      ...?_currentPage?.imageHashes,
    ]);
    if (loading && all.isEmpty) {
      return ListView(
        padding: _topInsets(context, theme),
        children: [
          if (_materialNotice != null)
            InlineNotice(message: _materialNotice!, onRetry: _reload),
          if (_pagesNotice != null)
            InlineNotice(message: _pagesNotice!, onRetry: _reload)
          else
            const DelayedListSkeleton(),
        ],
      );
    }
    final isPdf = material.sourceKind == MaterialSourceKind.pdf;
    final hasLocalPdf = isPdf && _localPdfPath != null;
    if (all.isEmpty && !hasLocalPdf) {
      final isDocx = material.sourceKind == MaterialSourceKind.docx;
      return ListView(
        padding: _topInsets(context, theme),
        children: [
          if (_materialNotice != null)
            InlineNotice(message: _materialNotice!, onRetry: _reload),
          if (_pagesNotice != null)
            InlineNotice(message: _pagesNotice!, onRetry: _reload),
          EmptyCard(
            icon: FLucideIcons.fileText,
            title: '这份材料还没有原文',
            description: isDocx ? '请重新导入 Word 文件。' : null,
            action: isDocx
                ? null
                : forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => addMaterialPage(context, material),
                    prefix: const Icon(FLucideIcons.filePlus),
                    child: const Text('添加一页'),
                  ),
          ),
        ],
      );
    }
    final total = _totalPages(
      all,
      material,
      pdfPageCount: _pdfOriginalPageCount,
    );
    final pageNo = (_pageNo ?? 1).clamp(1, total);
    final page = all.where((item) => item.pageNo == pageNo).firstOrNull;
    final unit = material.sourceKind == MaterialSourceKind.docx ? '个片段' : '页';
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final bottomGap = bottomInset > 0 ? theme.space.md : theme.space.lg;
    final textScale = MediaQuery.textScalerOf(context).scale(13) / 13;
    return LayoutBuilder(
      builder: (context, constraints) {
        final barWidth = constraints.maxWidth - theme.space.lg * 2;
        final isRowLayout =
            _askOpen || barWidth >= MaterialPageScrubber.rowWidth;
        final estimatedHeight = isRowLayout
            ? (_askOpen ? 48.0 : 52.0) + (textScale - 1.0).clamp(0, 1.5) * 16
            : (total > 1 ? 88.0 : 48.0) + (textScale - 1.0).clamp(0, 1.5) * 28;
        final scrubberHeight = _measuredScrubberHeight ?? estimatedHeight;
        final scrubberOccupancy = scrubberHeight + bottomGap + bottomInset;
        // 键盘或分屏压缩阅读区后，优先留出页首、两行正文与提问框的高度。
        // 收起输入条或可用高度恢复之后，仍可用原来的滑条翻页。
        final available = constraints.maxHeight - topInset - bottomInset;
        final hideScrubber =
            _askOpen &&
            (total == 1 || available - (estimatedHeight + bottomGap) < 320);
        return _pageStack(
          context,
          theme,
          material,
          page,
          pageNo,
          total,
          unit,
          topInset: topInset,
          bottomInset: bottomInset,
          bottomGap: bottomGap,
          showScrubber: !hideScrubber,
          scrubberOccupancy: hideScrubber ? bottomInset : scrubberOccupancy,
        );
      },
    );
  }

  void _updateScrubberHeight(Size size) {
    final next = size.height;
    final current = _measuredScrubberHeight;
    if (current != null && (next - current).abs() < 0.5) return;
    setState(() => _measuredScrubberHeight = next);
  }

  Widget _pageStack(
    BuildContext context,
    ZhixinTheme theme,
    Material material,
    MaterialPage? page,
    int pageNo,
    int total,
    String unit, {
    required double topInset,
    required double bottomInset,
    required double bottomGap,
    required bool showScrubber,
    required double scrubberOccupancy,
  }) {
    final scrollBottomPadding = _askOpen
        ? theme.space.xl
        : scrubberOccupancy + theme.space.md;
    final sources = AppScope.of(context).broughtSources;
    return Stack(
      children: [
        Padding(
          // 标题在正文上方悬浮。顶部留白放在滚动区外，长页定位后文字不会透到书名后面。
          padding: EdgeInsets.only(
            top: _findOpen ? 0 : topInset,
            bottom: _askOpen ? scrubberOccupancy : 0,
          ),
          child: Column(
            children: [
              if (_findOpen) _findBar(theme, topInset),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scroll,
                  dragStartBehavior: pageDragStartBehavior,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    theme.space.page,
                    theme.space.xs,
                    theme.space.page,
                    scrollBottomPadding,
                  ),
                  child: _pageView(
                    context,
                    theme,
                    material,
                    page,
                    pageNo,
                    total,
                  ),
                ),
              ),
              if (_askOpen)
                ListenableBuilder(
                  listenable: Listenable.merge([sources, _ask]),
                  builder: (context, _) => MaterialAskComposer(
                    controller: _ask.input,
                    focusNode: _askFocus,
                    source: (title: material.title, pageNo: pageNo),
                    selections: _ask.selected?.selectionLabel,
                    onClearSelections: _ask.clearSelections,
                    sourceReview: sources.isEmpty
                        ? null
                        : SelectedSourcesLabel(
                            '${sources.length} 条来源',
                            key: const ValueKey('material-review-sources'),
                            onReview: () => reviewSelectedSources(context),
                            compactCount: sources.length,
                          ),
                    onSend: () => _sendAsk(material, pageNo),
                    onCollapse: _collapseAsk,
                  ),
                ),
            ],
          ),
        ),
        if (showScrubber)
          Positioned(
            left: QuestionComposer.horizontalInset,
            right: QuestionComposer.horizontalInset,
            bottom: bottomGap + bottomInset,
            child: _MeasuredSize(
              onChange: _updateScrubberHeight,
              child: MaterialPageScrubber(
                totalPages: total,
                currentPageNo: pageNo,
                unit: unit,
                onPreviewPage: _previewPage,
                onCommitPage: _commitPage,
                onAsk: _askOpen ? null : _expandAsk,
                hasDraft:
                    _ask.input.text.trim().isNotEmpty || _ask.selected != null,
              ),
            ),
          ),
      ],
    );
  }

  /// 一页正文：页首大号页码与状态标签，PDF 支持原件/正文切换与三类文字状态区分。
  Widget _pageView(
    BuildContext context,
    ZhixinTheme theme,
    Material material,
    MaterialPage? page,
    int pageNo,
    int total,
  ) {
    final content = page?.content ?? '';
    final hasContent = content.trim().isNotEmpty;
    final imageHash = page?.imageHash?.trim() ?? '';
    final isPdf = material.sourceKind == MaterialSourceKind.pdf;
    final isMarkdownSource =
        isPdf ||
        material.sourceKind == MaterialSourceKind.markdown ||
        material.sourceKind == MaterialSourceKind.image ||
        material.sourceKind == MaterialSourceKind.manual;
    final localPdfPath = isPdf ? _localPdfPath : null;
    final hasLocalPdf = localPdfPath != null;
    final missingLocalPdf =
        isPdf &&
        !hasLocalPdf &&
        (material.sourceFileHash?.trim().isNotEmpty ?? false);
    final assessment = isPdf ? assessPdfPageText(content) : null;
    // 同一句话可能出现在多页。只在被引页标注，并按当前正文重查已核对的引文。
    final onCitationPage = pageNo == widget.pageFrom;
    final citationQuote = onCitationPage ? widget.citationQuote : null;
    final citationRange = _citationRange(content, citationQuote);
    final citationVerified = switch (onCitationPage
        ? widget.citationVerified
        : null) {
      true => citationRange != null,
      final other => other,
    };
    final needsCitationNotice =
        citationVerified == false && citationRange == null;
    final stepTitle = onCitationPage || widget.citationQuote == null
        ? widget.stepTitle
        : null;
    final searchText = onCitationPage && !_findOpen ? widget.searchText : null;
    final searchOffset = searchText == null
        ? -1
        : literalMatchIndex(content, searchText);
    final findQuery = searchOffset >= 0 ? searchText! : _find.query;
    final currentOffset = searchOffset >= 0
        ? searchOffset
        : _find.current?.pageNo == pageNo
        ? _find.current?.start
        : null;
    final needsSpans = citationRange != null || findQuery.isNotEmpty;
    final hasPageFindMatch =
        currentOffset != null ||
        (_find.hasQuery && _find.matches.any((m) => m.pageNo == pageNo));
    final mdHighlight = (isMarkdownSource && needsSpans && hasContent)
        ? annotateMaterialMarkdown(
            content,
            findQuery: findQuery,
            currentMatchOffset: currentOffset,
            requireBoundary: searchOffset >= 0,
            citationQuote: citationQuote,
          )
        : null;
    final useHighlightedMarkdown =
        mdHighlight != null &&
        (currentOffset == null || mdHighlight.currentMatchHighlighted) &&
        ((hasPageFindMatch && mdHighlight.findMatchCount > 0) ||
            (!hasPageFindMatch &&
                citationRange != null &&
                mdHighlight.citationHighlighted));
    final contentSpans =
        (needsSpans && (!isMarkdownSource || !useHighlightedMarkdown))
        ? _spansFor(
            theme,
            content,
            citationRange,
            findQuery,
            currentOffset,
            requireBoundary: searchOffset >= 0,
          )
        : null;
    final effectivePdfMode = !hasLocalPdf
        ? PdfReadMode.text
        : _pdfModeOverride ??
              ((needsSpans || citationVerified != null)
                  ? PdfReadMode.text
                  : ((assessment?.isEmpty ?? true)
                        ? PdfReadMode.original
                        : PdfReadMode.text));
    final showingOriginal =
        hasLocalPdf && effectivePdfMode == PdfReadMode.original;
    final unit = material.sourceKind == MaterialSourceKind.docx ? '个片段' : '页';
    final onRefine = page == null ? null : () => _refinePage(material, page);
    final inlinePdfMode =
        hasLocalPdf &&
        citationVerified == null &&
        (assessment?.isNormal ?? false) &&
        MediaQuery.textScalerOf(context).scale(14) <= 18;
    final pageLabel = page?.label.trim() ?? '';
    final pdfModeBar = hasLocalPdf
        ? PdfModeBar(mode: effectivePdfMode, onChanged: _setPdfMode)
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_materialNotice != null)
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.sm),
            child: InlineNotice(message: _materialNotice!, onRetry: _reload),
          ),
        if (_pagesNotice != null)
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.sm),
            child: InlineNotice(message: _pagesNotice!, onRetry: _reload),
          ),
        BusyLine(visible: _refiningPage),
        MaterialPageHeading(
          pageNo: pageNo,
          totalPages: total,
          citationVerified: citationVerified,
          trailing: inlinePdfMode ? pdfModeBar : null,
          // 笔记也是材料的一种来源：页首写明类型，正文仍按页码定位与引用。
          caption:
              (searchText != null && searchOffset < 0
                  ? '当前正文里已找不到这句话'
                  : stepTitle) ??
              (material.sourceKind == MaterialSourceKind.manual ? '笔记' : null),
          unit: unit,
        ),
        if (!inlinePdfMode && pdfModeBar != null)
          Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: Wrap(
              alignment: pageLabel.isEmpty
                  ? WrapAlignment.end
                  : WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: theme.space.sm,
              runSpacing: theme.space.xs,
              children: [
                if (pageLabel.isNotEmpty)
                  Text(
                    pageLabel,
                    style: theme.text.labelLarge.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                pdfModeBar,
              ],
            ),
          )
        else if (pageLabel.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: Text(
              pageLabel,
              style: theme.text.labelLarge.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        if (!showingOriginal && assessment != null && !assessment.isNormal)
          Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: PdfPageStateBanner(
              assessment: assessment,
              missingLocalPdf: missingLocalPdf,
              refining: _refiningPage,
              onRefine: onRefine,
            ),
          ),
        if (needsCitationNotice)
          Padding(
            padding: EdgeInsets.only(top: theme.space.sm),
            child: Text(
              '未在本页找到匹配引文',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        if (showingOriginal) ...[
          SizedBox(height: theme.space.md),
          MaterialPdfPageView(
            filePath: localPdfPath,
            pageNo: pageNo,
            onPageCount: _onPdfPageCount,
            onTap: () =>
                _openPdfFullscreen(material, localPdfPath, pageNo, total),
          ),
        ] else ...[
          if (hasContent) ...[
            SizedBox(height: theme.space.md),
            if (isMarkdownSource && (!needsSpans || useHighlightedMarkdown))
              MaterialMarkdownBody(
                useHighlightedMarkdown ? mdHighlight.markdown : content,
                key: ValueKey('material-page-markdown-$pageNo'),
                inlinePatterns: useHighlightedMarkdown
                    ? zhixinMaterialHighlightPatterns
                    : null,
                onOpenOriginal: hasLocalPdf
                    ? () => _setPdfMode(PdfReadMode.original)
                    : null,
              )
            else
              SelectionArea(
                child: _pageText(theme, pageNo, content, spans: contentSpans),
              ),
          ] else if (!isPdf && imageHash.isEmpty) ...[
            SizedBox(height: theme.space.md),
            Text(
              '这一页还没有原文。',
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            if (page != null ||
                material.sourceKind != MaterialSourceKind.docx) ...[
              SizedBox(height: theme.space.sm),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  mainAxisSize: MainAxisSize.min,
                  onPress: page == null
                      ? () => addMaterialPage(
                          context,
                          material,
                          initialPageNo: pageNo,
                        )
                      : () => _editContent(material, page),
                  prefix: Icon(
                    page == null ? FLucideIcons.filePlus : FLucideIcons.penLine,
                  ),
                  child: Text(page == null ? '添加一页' : '补充正文'),
                ),
              ),
            ],
          ],
          if (page != null && page.imageHashes.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(top: theme.space.md),
              child: Wrap(
                spacing: theme.space.sm,
                runSpacing: theme.space.sm,
                children: [
                  for (final hash in page.imageHashes)
                    _pageImage(
                      context,
                      theme,
                      pageNo,
                      hash,
                      compact: hasContent,
                    ),
                ],
              ),
            ),
        ],
        if (material.sourceKind == MaterialSourceKind.manual)
          _noteOrigins(theme),
      ],
    );
  }

  /// 笔记详情列出全部来源，重新读取失败时隐藏上次显示过的摘录。
  ///
  /// 点按跳回原处；来源已被删除时只写“来源已删除”且不提供跳转，与题目页的
  /// 来源入口保持一致（清单 B4、B12）。
  Widget _noteOrigins(ZhixinTheme theme) => LiveView<List<NoteOrigin>>(
    stream: _originStream ??= AppScope.of(context).library.material
        .watchNoteOrigins(widget.materialId),
    onData: (_) => clearNotice(_originsNotice, () => _originsNotice = null),
    onError: _reportOriginsFailure,
    builder: (context, origins, _) {
      if (_originsNotice case final notice?) {
        return Padding(
          padding: EdgeInsets.only(top: theme.space.section),
          child: InlineNotice(
            message: notice,
            onRetry: () => setState(() => _originStream = null),
          ),
        );
      }
      if (origins == null || origins.isEmpty) return const SizedBox.shrink();
      return _originRows(theme, origins);
    },
  );

  Widget _originRows(ZhixinTheme theme, List<NoteOrigin> items) {
    return Padding(
      padding: EdgeInsets.only(top: theme.space.section),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.only(bottom: theme.space.sm),
            child: Text(
              '来源',
              style: theme.text.labelMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
          GroupCard(
            children: [
              for (final origin in items) ...[
                GroupRow(
                  key: ValueKey('note-origin-${origin.table}-${origin.id}'),
                  icon: _originIcon(origin),
                  title: _originTitle(origin),
                  trailingText: origin.messageTime == null
                      ? null
                      : sourceTime(origin.messageTime!, now: DateTime.now()),
                  subtitle: !origin.deleted && origin.detail.isNotEmpty
                      ? origin.detail
                      : null,
                  onPress: origin.deleted
                      ? null
                      : () => _openOrigin(context, origin),
                ),
                for (final (index, citation) in origin.citations.indexed)
                  CitationStrip(
                    key: ValueKey((
                      origin.id,
                      index,
                      citation.materialId,
                      citation.pageNo,
                      citation.quote,
                    )),
                    citation: citation,
                    onOpen: () => openMaterial(
                      context,
                      citation.materialId,
                      pageNo: citation.pageNo,
                      stepTitle: '引用原文',
                      citationQuote: citation.quote,
                      citationVerified: citation.verified,
                    ),
                  ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static IconData _originIcon(NoteOrigin origin) => switch (origin.table) {
    'message' => FLucideIcons.messageSquare,
    'question' => FLucideIcons.circleDot,
    'material_page' => FLucideIcons.bookOpen,
    'conversation' => FLucideIcons.messageCircle,
    _ => FLucideIcons.link2,
  };

  static String _originTitle(NoteOrigin origin) {
    if (origin.deleted) return '来源已删除';
    if (origin.table == 'message') {
      final speaker = switch (origin.messageRole) {
        MessageRole.user => '你的原话',
        MessageRole.assistant => '搭子的回答',
        _ => '讨论消息',
      };
      return origin.title.isEmpty ? speaker : '$speaker · ${origin.title}';
    }
    return switch (origin.table) {
      'conversation' => origin.title.isEmpty ? '未命名讨论' : '讨论《${origin.title}》',
      'material_page' =>
        '《${origin.title}》${origin.pageNo == null ? '' : '第 ${origin.pageNo} 页'}',
      _ => origin.title,
    };
  }

  /// 点按来源跳回原处：消息进它所在的讨论，题目进题目页，材料页进材料详情。
  void _openOrigin(BuildContext context, NoteOrigin origin) {
    if (ModalRoute.isCurrentOf(context) == false) return;
    switch (origin.table) {
      case 'message':
        final conversationId = origin.conversationId;
        if (conversationId == null) return;
        if (origin.id == widget.fromMessageId && Navigator.canPop(context)) {
          Navigator.pop(context);
          return;
        }
        unawaited(
          openDiscussion(context, conversationId, initialMessageId: origin.id),
        );
        return;
      case 'question':
        unawaited(openLearning(context, origin.id));
        return;
      case 'material_page':
        final materialId = origin.materialId;
        if (materialId == null) return;
        unawaited(openMaterial(context, materialId, pageNo: origin.pageNo));
        return;
      case 'conversation':
        unawaited(openDiscussion(context, origin.id));
        return;
    }
  }

  /// 一页的正文：没有查找与引用高亮时按原样显示，有高亮时按区间切成若干段。
  ///
  /// 正文用普通 [Text]，选中与复制交给 [SelectionArea]。
  Widget _pageText(
    ZhixinTheme theme,
    int pageNo,
    String content, {
    List<InlineSpan>? spans,
  }) {
    final style = theme.text.materialBody.copyWith(
      color: theme.colors.onSurface,
    );
    if (spans == null) {
      return Text(
        content,
        key: ValueKey('material-page-content-$pageNo'),
        style: style,
      );
    }
    return Text.rich(
      TextSpan(children: spans),
      key: ValueKey('material-page-content-$pageNo'),
      style: style,
    );
  }

  /// 页面图像：材料页图按内容哈希存在 assets 目录里，下载完成后随缓存事件重载。
  Widget _pageImage(
    BuildContext context,
    ZhixinTheme theme,
    int pageNo,
    String hash, {
    required bool compact,
  }) {
    final path = AppScope.of(context).paths.resolveAsset(hash);
    return Semantics(
      image: true,
      label: '第 $pageNo 页的图片',
      button: true,
      child: GestureDetector(
        onTap: () => showImagePreview(context, path),
        child: ClipRSuperellipse(
          borderRadius: theme.radius.control,
          child: CachedImageFile(
            path: path,
            builder: (context, revision) => Image.file(
              File(path),
              key: ValueKey('$path#$revision'),
              width: compact ? 92 : double.infinity,
              height: compact ? 92 : null,
              fit: compact ? BoxFit.contain : BoxFit.fitWidth,
              errorBuilder: (context, error, stack) => Padding(
                padding: EdgeInsets.symmetric(vertical: theme.space.sm),
                child: Text(
                  '这一页的图片没有保存到本机。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 材料内查找：清空后仍可输入，取消时保留正在看的页。
  Widget _findBar(ZhixinTheme theme, double topInset) {
    final matches = _find.matches;
    final hasQuery = _find.hasQuery;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        topInset + theme.space.xs,
        theme.space.page,
        0,
      ),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: ZhixinSearchField(
                  key: const ValueKey('material-find-entry'),
                  controller: _findField,
                  focusNode: _findFocus,
                  hint: '在本材料内查找正文',
                  onChanged: _onFindInput,
                  onSubmitted: _applyFind,
                  clearButtonKey: const ValueKey('material-find-clear'),
                  onCleared: () {
                    _find.clear();
                    _findFocus.requestFocus();
                  },
                  clearTooltip: '清除查找',
                ),
              ),
              SizedBox(width: theme.space.xs),
              searchCancelButton(
                context,
                key: const ValueKey('material-find-cancel'),
                onCancel: _closeFind,
              ),
            ],
          ),
          ExpandReveal(
            visible: hasQuery,
            child: Padding(
              padding: EdgeInsets.only(top: theme.space.xs),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      matches.isEmpty
                          ? '没有找到匹配的正文'
                          : '第 ${_find.index + 1} 处 / 共 ${matches.length} 处',
                      style: theme.text.bodySmall,
                    ),
                  ),
                  if (matches.isNotEmpty) ...[
                    ZhixinIconButton(
                      tooltip: '上一处',
                      onPressed: () => _stepFind(-1),
                      icon: FLucideIcons.chevronUp,
                      size: forui.FButtonSizeVariant.sm,
                    ),
                    ZhixinIconButton(
                      tooltip: '下一处',
                      onPressed: () => _stepFind(1),
                      icon: FLucideIcons.chevronDown,
                      size: forui.FButtonSizeVariant.sm,
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 页首高亮、查找命中与引用底纹共用的分段：同一段可以同时是查找命中与引用。
  ///
  /// 当前查找命中用提醒色浅底，其余命中用主色浅底；被引文字用主色浅底加主色
  /// 下划线，与查找命中区分开。
  List<InlineSpan> _spansFor(
    ZhixinTheme theme,
    String content,
    (int, int)? citation,
    String query,
    int? currentOffset, {
    required bool requireBoundary,
  }) {
    final colors = theme.colors;
    final positions = query.isNotEmpty
        ? literalOccurrences(content, query, requireBoundary: requireBoundary)
        : const <int>[];
    final marks = <int>{0, content.length};
    for (final start in positions) {
      marks.add(start);
      if (start + query.length <= content.length) {
        marks.add(start + query.length);
      }
    }
    if (citation != null) {
      marks.add(citation.$1);
      marks.add(citation.$2);
    }
    final points = marks.where((p) => p >= 0 && p <= content.length).toList()
      ..sort();
    final spans = <InlineSpan>[];
    var cursor = 0;
    for (var i = 0; i < points.length - 1; i++) {
      final start = points[i];
      final end = points[i + 1];
      if (end <= start) continue;
      TextStyle? style;
      while (cursor < positions.length &&
          positions[cursor] + query.length <= start) {
        cursor++;
      }
      final isMatch = cursor < positions.length && positions[cursor] <= start;
      final isCurrent = isMatch && positions[cursor] == currentOffset;
      if (isMatch) {
        style = TextStyle(
          backgroundColor: isCurrent
              ? colors.attentionContainer
              : colors.primaryContainer,
          color: isCurrent ? colors.onAttentionContainer : null,
        );
      } else if (citation != null &&
          start >= citation.$1 &&
          start < citation.$2) {
        style = TextStyle(
          backgroundColor: colors.primarySoft,
          decoration: TextDecoration.underline,
          decorationColor: colors.primary,
          decorationThickness: 1.5,
        );
      }
      final text = content.substring(start, end);
      spans.add(
        isCurrent
            ? MaterialCurrentMatchSpan(text: text, style: style)
            : TextSpan(text: text, style: style),
      );
    }
    return spans;
  }
}

/// 材料的总页数：材料记录里的页数与已写入页码取较大值，至少一页。
///
/// 导入的 PDF 可以先有总页数、后补正文；笔记与手动补页的材料则每加一页推进
/// `total_pages`，两处都要算进来，滑条与页首才能显示同一份总数。
int _totalPages(
  List<MaterialPage> pages,
  Material? material, {
  int? pdfPageCount,
}) {
  var total = material?.effectiveTotalPages ?? 0;
  if (pdfPageCount != null && pdfPageCount > total) {
    total = pdfPageCount;
  }
  for (final page in pages) {
    if (page.pageNo > total) total = page.pageNo;
  }
  return total < 1 ? 1 : total;
}

/// 把材料原文里一段引文定位到字符区间；原文与引文之间只差空白时也能对上。
///
/// 核对逻辑按去掉全部空白之后的内容判断包含关系，这里做同样的归一化，再把
/// 归一化位置映射回原文，供高亮使用；找不到时返回空。
(int, int)? _citationRange(String content, String? quote) {
  final raw = quote?.trim() ?? '';
  if (raw.isEmpty || content.isEmpty) return null;
  final exact = content.indexOf(raw);
  if (exact >= 0) return (exact, exact + raw.length);
  final target = raw.replaceAll(RegExp(r'\s+'), '');
  if (target.isEmpty) return null;
  final buffer = StringBuffer();
  final origin = <int>[];
  final whitespace = RegExp(r'\s');
  for (var index = 0; index < content.length; index++) {
    final char = content[index];
    if (whitespace.hasMatch(char)) continue;
    buffer.write(char);
    origin.add(index);
  }
  final normalized = buffer.toString();
  final found = normalized.indexOf(target);
  if (found < 0) return null;
  final start = origin[found];
  final end = origin[found + target.length - 1] + 1;
  return (start, end);
}

/// 笔记和材料页都等正文写入成功后再关闭，失败时保留用户输入。
class _EditContentDialog extends StatefulWidget {
  const _EditContentDialog({required this.material, required this.page});

  final Material material;
  final MaterialPage page;

  @override
  State<_EditContentDialog> createState() => _EditContentDialogState();
}

class _EditContentDialogState extends State<_EditContentDialog> {
  late final _content = TextEditingController(text: widget.page.content);
  MaterialPage? _latest;
  String? _contentError;
  String? _failure;
  bool _saving = false;

  bool get _isNote => widget.material.sourceKind == MaterialSourceKind.manual;

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
  }

  Future<void> _cancel() async {
    if (_saving || ModalRoute.of(context)?.isCurrent != true) return;
    if (_content.text.trim() != widget.page.content.trim()) {
      final discard = await showZhixinAlert<bool>(
        context: context,
        title: '放弃这次修改？',
        content: const Text('关闭后，尚未保存的文字将无法找回。'),
        cancelLabel: '继续编辑',
        actions: [
          confirmZhixinButton(context, label: '放弃修改', destructive: true),
        ],
      );
      if (!mounted || discard != true) return;
    }
    Navigator.of(context).pop();
  }

  Future<void> _save() async {
    if (_saving) return;
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(() => _contentError = _isNote ? '写一点正文再保存。' : '先填写更正后的原文再保存。');
      return;
    }
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      final result = await AppScope.of(context).library.material
          .correctPage(page: _latest ?? widget.page, corrected: content);
      if (mounted) Navigator.of(context).pop(result);
    } on MaterialEditConflict catch (conflict) {
      if (!mounted) return;
      setState(() {
        _saving = false;
        _latest = conflict.latest;
      });
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: _isNote ? '保存笔记正文' : '保存这一页的更正',
        kind: _isNote ? 'material_note_edit' : 'material_page_correct',
        next: retryNext,
      );
      setState(() {
        _saving = false;
        _failure = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final saveLabel = _isNote ? '保存' : '保存更正';
    return PopScope<WriteResult>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_cancel());
      },
      child: ZhixinDialogLayout(
        title: Text(
          _isNote
              ? '编辑笔记'
              : '更正${widget.material.position(widget.page.pageNo)}',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_isNote ? '《${widget.material.title}》' : '保存后，后续引用将使用新内容。'),
            SizedBox(height: theme.space.gap),
            if (_latest case final latest?) ...[
              const Text('正文已在别处修改。请核对最新内容，确认后将以输入框中的文字替换正文。'),
              SizedBox(height: theme.space.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  key: ValueKey(latest.updatedAt),
                  primary: false,
                  child: SelectionArea(
                    child: Text(latest.content, style: theme.text.bodySmall),
                  ),
                ),
              ),
              SizedBox(height: theme.space.gap),
            ],
            forui.FTextField(
              suffixBuilder: voiceSuffix(_content, enabled: !_saving),
              key: _isNote ? const ValueKey('note-edit-content') : null,
              enabled: !_saving,
              control: .managed(
                controller: _content,
                onChange: (_) {
                  if (_contentError != null) {
                    setState(() => _contentError = null);
                  }
                },
              ),
              minLines: _isNote ? 8 : 5,
              maxLines: _isNote ? 16 : 12,
              label: ZhixinFieldLabel(
                _isNote ? '笔记正文' : '更正内容',
                error: _contentError,
              ),
              error: fieldErrorMarker(_contentError),
            ),
            if (_failure != null) InlineNotice(message: _failure!),
          ],
        ),
        actions: [
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: _saving ? null : _cancel,
            child: const Text('取消'),
          ),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving ? null : _save,
            child: Text(
              _saving
                  ? '保存中…'
                  : _latest != null
                  ? '确认修改'
                  : _failure != null
                  ? '重试保存'
                  : saveLabel,
            ),
          ),
        ],
      ),
    );
  }
}

class _RangeDialog extends StatefulWidget {
  const _RangeDialog(this.job, this.page);
  final PdfRangeJob job;
  final int page;
  @override
  State<_RangeDialog> createState() => _RangeDialogState();
}

class _RangeDialogState extends State<_RangeDialog> {
  PdfRangeJob get job => widget.job;
  late final first = TextEditingController(
    text: '${job.pending ? job.from : widget.page}',
  );
  late final last = TextEditingController(
    text: '${job.pending ? job.to : widget.page}',
  );
  String? error;
  @override
  void dispose() {
    first.dispose();
    last.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final a = int.tryParse(first.text.trim()) ?? 0;
    final b = int.tryParse(last.text.trim()) ?? 0;
    if (a < 1 || b < a || b > job.limit) {
      setState(() => error = '请输入 1 至 ${job.limit} 之间的起止页码，末页不能早于首页');
      return;
    }
    final resume = job.pending && a == job.from && b == job.to;
    if (job.pending && !resume) {
      final ok = await confirmZhixin(
        context: context,
        title: '改用新范围？',
        content: const Text('原进度将被替换，重叠页如无已有结果将重新解析并计费。'),
        confirmLabel: '替换进度',
      );
      if (!ok || !mounted) return;
    }
    setState(() => error = null);
    await job.run(a, b);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return StreamBuilder<void>(
      stream: job.changes,
      builder: (context, _) {
        final uploading =
            job.uploadTotal > 0 && job.uploadSent < job.uploadTotal;
        final ratio = uploading
            ? (job.uploadSent / job.uploadTotal).clamp(0.0, 1.0)
            : (job.total > 0
                  ? (job.completed / job.total).clamp(0.0, 1.0)
                  : 0.0);
        final notice = job.notice;
        final isInfoNotice =
            notice != null &&
            (notice.startsWith('已取消') || notice == '这份材料正在精细解析');
        return ZhixinDialogLayout(
          title: const Text('按范围精细解析'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '当前账号没有原件时会上传整份 PDF。只替换所选范围内解析成功的正文，可在“更正记录”中逐页撤销。复用已有结果不扣积分，只对新识别成功的页扣积分。关闭窗口后继续解析，取消后不再处理新页。',
                style: theme.text.bodySmall.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
              SizedBox(height: theme.space.md),
              if (!job.running) ...[
                Row(
                  children: [
                    Expanded(
                      child: forui.FTextField(
                        label: const Text('起始页'),
                        keyboardType: TextInputType.number,
                        control: .managed(
                          controller: first,
                          onChange: (_) {
                            if (error != null) setState(() => error = null);
                          },
                        ),
                      ),
                    ),
                    SizedBox(width: theme.space.md),
                    Expanded(
                      child: forui.FTextField(
                        label: const Text('结束页'),
                        keyboardType: TextInputType.number,
                        control: .managed(
                          controller: last,
                          onChange: (_) {
                            if (error != null) setState(() => error = null);
                          },
                        ),
                      ),
                    ),
                  ],
                ),
                FormMessage(error: error, reserveLine: true),
              ],
              if (job.from > 0) ...[
                SizedBox(height: theme.space.md),
                ClipRRect(
                  borderRadius: kCapsuleRadius,
                  child: SizedBox(
                    height: 6,
                    width: double.infinity,
                    child: ColoredBox(
                      color: colors.surfaceContainerHigh,
                      child: Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: FractionallySizedBox(
                          widthFactor: ratio,
                          child: ColoredBox(color: colors.primary),
                        ),
                      ),
                    ),
                  ),
                ),
                SizedBox(height: theme.space.sm),
                Text(
                  refineRangeProgressText(
                    from: job.from,
                    to: job.to,
                    completed: job.completed,
                    total: job.total,
                    chargedPoints: job.cost,
                  ),
                  style: theme.text.figureSmall.copyWith(
                    color: colors.onSurface,
                  ),
                ),
                if (job.reused > 0)
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.xs),
                    child: Text(
                      refineRangeReuseText(job.reused),
                      style: theme.text.bodySmall.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (job.running)
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.xs),
                    child: Text(
                      job.cancelling
                          ? '正在取消'
                          : uploading
                          ? '正在上传原件 ${(job.uploadSent * 100 ~/ job.uploadTotal)}%（${formatBytes(job.uploadSent)} / ${formatBytes(job.uploadTotal)}）'
                          : job.current > 0
                          ? '正在解析第 ${job.current} 页'
                          : '正在准备',
                      style: theme.text.figureSmall.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                if (!job.pending && !job.running)
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.xs),
                    child: Text(
                      '已完成',
                      style: theme.text.bodySmall.copyWith(
                        color: colors.primary,
                      ),
                    ),
                  ),
              ],
              if (notice != null)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.sm),
                  child: Text(
                    notice,
                    style: theme.text.bodySmall.copyWith(
                      color: isInfoNotice
                          ? colors.onSurfaceVariant
                          : colors.error,
                    ),
                  ),
                ),
              if (job.canPurchasePoints)
                Padding(
                  padding: EdgeInsets.only(top: theme.space.sm),
                  child: forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    onPress: () => openAccount(context),
                    child: const Text('购买积分'),
                  ),
                ),
            ],
          ),
          actions: [
            cancelZhixinButton(context, label: '关闭'),
            if (!job.running)
              confirmZhixinButton(
                context,
                label: job.pending ? '继续解析' : '开始解析',
                onPress: _start,
              )
            else if (!job.cancelling)
              confirmZhixinButton(context, label: '取消解析', onPress: job.cancel),
          ],
        );
      },
    );
  }
}

/// 布局后把实际尺寸回调给父级，供悬浮页码条动态让出正文与输入框的底部空间。
class _MeasuredSize extends SingleChildRenderObjectWidget {
  const _MeasuredSize({required this.onChange, required super.child});

  final ValueChanged<Size> onChange;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMeasuredSize(onChange);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMeasuredSize renderObject,
  ) {
    renderObject.onChange = onChange;
  }
}

class _RenderMeasuredSize extends RenderProxyBox {
  _RenderMeasuredSize(this.onChange);

  ValueChanged<Size> onChange;
  Size? _lastSize;

  @override
  void performLayout() {
    super.performLayout();
    final current = size;
    if (_lastSize == current) return;
    _lastSize = current;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (attached) onChange(current);
    });
  }
}
