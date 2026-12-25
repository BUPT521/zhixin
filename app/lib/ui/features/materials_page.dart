import 'dart:async';

import 'learning_question_widgets.dart' show QuizAttemptImages;

import 'dart:io';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../design/theme.dart';
import '../design/zhixin_form.dart';

import '../../app_scope.dart';
import '../../application/user_failure.dart';
import '../../application/material_service.dart';
import '../../domain/models/material.dart';
import '../../domain/models/server_models.dart' show ServerProblem;
import '../../domain/models/write_result.dart';
import '../../domain/rules/pdf_page_state.dart';
import '../../domain/rules/search_terms.dart';
import '../shared/failure_feedback.dart';
import '../shared/format.dart';
import '../shared/image_preview.dart' show CachedImageFile;
import '../shared/live_view.dart';
import '../shared/refine_notice.dart';
import 'material_find_controller.dart';
import 'material_page_widgets.dart';
import 'material_pdf_view.dart';
import 'materials_list.dart';
import 'navigation.dart';
import '../shared/undo_feedback.dart';
import '../design/zhixin_dialog.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 底部页码滑条为正文与提问输入条让出的高度。
///
/// 常规字号下滑条本体约 106；大字号时页码、核对状态与提问按钮会折成两行，
/// 这里按两行加滑条与间距留足 200，正文最后几行不会被悬浮条盖住。
const double _scrubReserve = 200;

/// 一份材料的阅读页：逐页查看原文、补充与纠正，并从当前页直接提问。
///
/// 正文字号 17、行高 1.75，页首用大号页码；底部悬浮条是页码滑条与“就这一页
/// 提问”，点按在当前页下方展开输入条，发送后进入与这一页关联的讨论。从引用
/// 跳转过来时，页首写核对状态，被引文字用主色浅底与下划线标出。
class MaterialDetailPage extends StatefulWidget {
  const MaterialDetailPage({
    super.key,
    required this.materialId,
    this.pageFrom,
    this.pageTo,
    this.stepTitle,
    this.planItemId,
    this.citationQuote,
    this.citationVerified,
    this.onPage,
    this.draft,
  });

  final String materialId;

  /// 本次覆盖的页码；为空时从上次读到的页开始。
  final int? pageFrom;
  final int? pageTo;
  final String? stepTitle;

  /// 从待办事项打开时记下条目标识，便于关联讨论。
  final String? planItemId;

  /// 从引用跳转过来时带上的被引文字与核对结论：找到时在正文高亮，页首写
  /// “原文已核对”或“待核实”。
  final String? citationQuote;
  final bool? citationVerified;
  final ValueChanged<int>? onPage;
  final TextEditingController? draft;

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
  late final TextEditingController _askField =
      widget.draft ?? TextEditingController();
  final FocusNode _askFocus = FocusNode();

  /// 当前显示的页码；首读后按显式定位、上次读到哪一页、第一页的顺序确定。
  int? _pageNo;

  /// 最近一次读到的页面，供菜单里的“更正这一页”与滑条读取。
  List<MaterialPage> _pages = const [];

  /// 笔记来源：`origin` 关联解析出的讨论、消息、题目与材料页。
  ///
  /// 只有笔记需要来源，读到笔记与页码之后各读一次；来源查询走一次独立读取，
  /// 不在页面订阅的共享读取里再开写事务。
  List<NoteOrigin> _origins = const [];
  String? _originsNotice;
  bool _originsLoading = false;

  bool _findOpen = false;
  bool _askOpen = false;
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

  @override
  void initState() {
    super.initState();
    _find.onJumpRequested = _jumpToMatch;
    _find.addListener(_onFindChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
    if (widget.draft == null) _askField.dispose();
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

  /// 生效这次查询，并把当前一处定位到第一处命中。
  void _applyFind(String text) => _find.apply(text);

  /// 打开页内查找并聚焦输入框；已经打开时只把焦点放回输入框。
  void _openFind() {
    if (!_findOpen) setState(() => _findOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _findFocus.requestFocus();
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
    if (match.pageNo == _pageNo) return;
    _commitPage(match.pageNo);
  }

  /// 读取失败后的重试：换两条新流，读到结果之前保留已经显示的内容。
  void _reload() {
    setState(() {
      _materialNotice = null;
      _pagesNotice = null;
      _originsNotice = null;
      _checkedPdfHash = null;
      _subscribe();
    });
    _loadOrigins();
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
    kept: '材料与页面没有改动',
    next: retryInline,
    show: (message) => _materialNotice = message,
  );

  void _reportPagesFailure(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取这份材料的页码',
    kind: 'material_pages_read',
    kept: '材料没有改动',
    next: retryInline,
    show: (message) => _pagesNotice = message,
  );

  void _reportOriginsFailure(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取这份笔记的来源',
    kind: 'material_note_origins_read',
    kept: '笔记与来源没有改动',
    next: retryInline,
    show: (message) => _originsNotice = message,
  );

  /// 读这份笔记的全部来源；已经有一次读取在跑时不重复发起。
  void _loadOrigins() {
    if (_originsLoading) return;
    _originsLoading = true;
    final service = AppScope.of(context).library.material;
    unawaited(() async {
      try {
        final origins = await service.noteOrigins(widget.materialId);
        if (!mounted) return;
        setState(() {
          _origins = origins;
          _originsNotice = null;
        });
      } catch (error, stack) {
        _reportOriginsFailure(error, stack);
      } finally {
        _originsLoading = false;
      }
    }());
  }

  /// 订阅读到页面之后确定当前页并写一次阅读进度。
  void _onPages(List<MaterialPage> pages, Material? material) {
    _pages = pages;
    // 命中按订阅读到的页面重算，不在排版时改状态。
    _find.updatePages(pages);
    _clearPagesNotice();
    _ensurePage(pages, material);
    if (material?.sourceKind == MaterialSourceKind.manual) _loadOrigins();
  }

  /// 首次打开按显式定位、上次读到的页、第一页的顺序选页；之后保持当前页。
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
      final wanted = widget.pageFrom ?? material?.lastReadPage ?? 1;
      next = wanted.clamp(1, total);
    }
    final changed = next != _pageNo;
    if (changed) setState(() => _pageNo = next);
    _markRead(next);
    if (changed) _scrollToTop();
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
    if (!_askOpen) setState(() => _askOpen = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _askFocus.requestFocus();
    });
  }

  /// 收起输入条；草稿保留在输入框里，再次展开可以接着写。
  void _collapseAsk() {
    _askFocus.unfocus();
    if (_askOpen) setState(() => _askOpen = false);
  }

  /// 发送这一页的问题：进入新建的讨论并自动发出，首条消息带当前材料与页码。
  Future<void> _sendAsk(Material material, int pageNo) async {
    final draft = _askField.text;
    final text = draft.trim();
    if (text.isEmpty || !mounted) return;
    _askFocus.unfocus();
    await openNewDiscussion(
      Navigator.of(context, rootNavigator: true).context,
      initialText: text,
      autoSend: true,
      materialId: material.id,
      pageNo: pageNo,
      planItemId: widget.planItemId,
      onSubmitted: () {
        if (!mounted || _askField.text != draft) return;
        _askField.clear();
        _collapseAsk();
      },
    );
  }

  Future<void> _editContent(Material material, MaterialPage page) async {
    final result = await showZhixinDialog<WriteResult>(
      context: context,
      builder: (_) => _EditContentDialog(material: material, page: page),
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

  /// 把当前页交给云端精细解析。轻量正文先留在本机，确认后才上传原 PDF。
  Future<void> _refinePage(Material material, MaterialPage page) async {
    if (_refiningPage) return;
    final confirmed = await confirmZhixin(
      context: context,
      title: '精细解析第 ${page.pageNo} 页',
      content: Text(
        '将上传原 PDF。持有相同文件的账号可复用本页已生成的识别结果，命中免费，新识别成功的页扣积分。'
        '未登录、未联网、积分不足或解析失败时，当前的轻量正文不会被改动。',
      ),
      confirmLabel: '开始精细解析',
    );
    if (!confirmed || !mounted) return;
    final service = AppScope.of(context).library.material;
    setState(() => _refiningPage = true);
    try {
      final result = await service.refinePdfPage(
        materialId: material.id,
        pageNo: page.pageNo,
        expectedEpoch: service.dataEpoch,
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
        kept: '这一页仍是轻量解析的正文',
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
      await showZhixinSheet<void>(
        context: context,
        title: '${material.position(page.pageNo)}的更正记录',
        builder: (sheetContext) => ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.only(bottom: theme.space.xs),
            child: pageReceipts.isEmpty
                ? Text('这一页暂无可撤销的近期更正。', style: theme.text.bodyMedium)
                : GroupCard(
                    children: [
                      for (final receipt in pageReceipts)
                        GroupRow(
                          icon: FLucideIcons.penLine,
                          title: timeText(receipt.createdAt),
                          subtitle: receipt.summary,
                          suffix: forui.FButton(
                            variant: forui.FButtonVariant.ghost,
                            mainAxisSize: MainAxisSize.min,
                            onPress: () => _undoCorrection(
                              receipt.id,
                              closeSheet: sheetContext,
                            ),
                            child: const Text('撤销'),
                          ),
                          onPress: null,
                          mutedWhenDisabled: false,
                        ),
                    ],
                  ),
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
        kept: '材料没有改动',
        next: retryReopen,
      );
      showToast(context, message);
    }
  }

  /// 删除材料：材料与页码一起进入回收站，提示条提供撤销。
  Future<void> _delete(Material material) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除「${material.title}」',
      content: const Text('材料与它的页码会移入回收站，保留 14 天，可以在“我的 → 回收站”还原。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    try {
      final result = await AppScope.of(context).library.material
          .delete(material.id);
      if (!mounted) return;
      final receiptId = result.receiptId;
      if (receiptId != null) {
        showUndoToast(context, '已把材料移入回收站', receiptId);
      } else {
        showToast(context, result.skippedReason ?? '这份材料已经删除');
      }
      Navigator.maybePop(context);
    } catch (error, stack) {
      if (!mounted) return;
      showFailureToast(
        context,
        error,
        stack,
        action: '删除这份材料',
        kind: 'material_delete',
        kept: '这份材料还在',
      );
    }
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

  Future<void> _pageQuestions(String id, int page) async {
    try {
      final all = await AppScope.of(context).chat.learning
          .listQuestions(materialId: id);
      if (!mounted) return;
      final matches = all.where((q) => q.pageNo == page).toList();
      if (matches.isEmpty) {
        showToast(context, '第 $page 页暂无关联题目');
        return;
      }
      final selected = await showZhixinSheet<String>(
        context: context,
        title: '第 $page 页的题目',
        builder: (sheet) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final q in matches)
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                onPress: () => Navigator.pop(sheet, q.id),
                child: Flexible(
                  child: Text(
                    q.stem.isEmpty ? '图片题' : q.stem,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
          ],
        ),
      );
      if (mounted && selected != null) {
        await openLearning(
          Navigator.of(context, rootNavigator: true).context,
          selected,
        );
      }
    } catch (_) {
      if (mounted) showToast(context, '读取本页题目失败，请稍后重试');
    }
  }

  /// 顶栏更多菜单：页内查找、编辑笔记或更正这一页、更正记录、归属与删除都收在这里。
  List<ZhixinMenuItem> _menuItems(Material material) {
    final page = _currentPage;
    final isNote = material.sourceKind == MaterialSourceKind.manual;
    return [
      ZhixinMenuItem(
        label: '本页题目',
        enabled: page != null,
        onSelected: () {
          if (page != null) _pageQuestions(material.id, page.pageNo);
        },
      ),
      ZhixinMenuItem(
        label: '页内查找',
        enabled: _pages.isNotEmpty,
        onSelected: _openFind,
      ),
      if (material.sourceKind == MaterialSourceKind.pdf)
        ZhixinMenuItem(
          label: '精细解析这一页',
          enabled: page != null && !_refiningPage,
          onSelected: () {
            if (page != null) _refinePage(material, page);
          },
        ),
      if (material.sourceKind == MaterialSourceKind.pdf)
        ZhixinMenuItem(
          label: '按范围精细解析与进度',
          enabled: !_refiningPage,
          onSelected: () => _showRange(material),
        ),
      ZhixinMenuItem(
        label: isNote ? '编辑笔记' : '更正这一页',
        enabled: page != null,
        onSelected: () {
          if (page != null) _editContent(material, page);
        },
      ),
      ZhixinMenuItem(
        label: '更正记录',
        enabled: page != null,
        onSelected: () {
          if (page != null) _showCorrections(material, page);
        },
      ),
      ZhixinMenuItem(
        label: '归属',
        onSelected: () => changeMaterialGoal(context, material),
      ),
      ZhixinMenuItem(label: '删除材料', onSelected: () => _delete(material)),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return LiveView<Material?>(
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
            if (material != null)
              moreMenu(label: '更多', items: _menuItems(material)),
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
        description: '它可能已经被删除，可以返回材料列表重新选择。',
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
            description: isDocx
                ? 'Word 材料的片段随导入写入，这里不逐段添加；可以重新导入一份。'
                : '补充这一页的原文之后，可以引用原文或从这一页开始讨论。',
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
    return LayoutBuilder(
      builder: (context, constraints) {
        final reserve =
            constraints.maxWidth - 24 >= MaterialPageScrubber.rowWidth
            ? MaterialPageScrubber.rowReserve
            : _scrubReserve;
        // 键盘或分屏压缩阅读区后，优先留出页首、两行正文与提问框的高度。
        // 收起输入条或可用高度恢复之后，仍可用原来的滑条翻页。
        final available = constraints.maxHeight - topInset - bottomInset;
        final hideScrubber =
            _askOpen && (total == 1 || available - reserve < 320);
        // 窄屏单页没有滑条，仍为大字号下折行的页码和提问按钮留出位置。
        final closedReserve = total == 1 && reserve == _scrubReserve
            ? _scrubReserve - 48
            : reserve;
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
          scrubReserve: hideScrubber
              ? 0
              : _askOpen
              ? MaterialPageScrubber.rowReserve
              : closedReserve,
        );
      },
    );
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
    required double scrubReserve,
  }) {
    return Stack(
      children: [
        Padding(
          padding: EdgeInsets.only(bottom: scrubReserve + bottomInset),
          child: Column(
            children: [
              if (_findOpen) _findBar(theme, topInset),
              Expanded(
                child: SingleChildScrollView(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    theme.space.page,
                    _findOpen ? theme.space.xs : topInset + theme.space.xs,
                    theme.space.page,
                    24,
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
                MaterialAskComposer(
                  controller: _askField,
                  focusNode: _askFocus,
                  source: (title: material.title, pageNo: pageNo),
                  onSend: () => _sendAsk(material, pageNo),
                  onCollapse: _collapseAsk,
                ),
            ],
          ),
        ),
        if (scrubReserve > 0)
          Positioned(
            left: 12,
            right: 12,
            bottom: 14 + bottomInset,
            child: MaterialPageScrubber(
              totalPages: total,
              currentPageNo: pageNo,
              citationVerified: widget.citationVerified,
              unit: unit,
              onPreviewPage: _previewPage,
              onCommitPage: _commitPage,
              onAsk: _askOpen ? null : _expandAsk,
              hasDraft: _askField.text.trim().isNotEmpty,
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
        material.sourceKind == MaterialSourceKind.manual;
    final localPdfPath = isPdf ? _localPdfPath : null;
    final hasLocalPdf = localPdfPath != null;
    final missingLocalPdf =
        isPdf &&
        !hasLocalPdf &&
        (material.sourceFileHash?.trim().isNotEmpty ?? false);
    final assessment = isPdf ? assessPdfPageText(content) : null;
    final citationRange = _citationRange(content, widget.citationQuote);
    final needsCitationNotice =
        widget.citationVerified == false && citationRange == null;
    final needsSpans = citationRange != null || _find.hasQuery;
    final contentSpans = needsSpans
        ? _spansFor(theme, pageNo, content, citationRange)
        : null;
    final effectivePdfMode = !hasLocalPdf
        ? PdfReadMode.text
        : _pdfModeOverride ??
              ((citationRange != null ||
                      widget.citationVerified != null ||
                      _find.hasQuery)
                  ? PdfReadMode.text
                  : ((assessment?.isEmpty ?? true)
                        ? PdfReadMode.original
                        : PdfReadMode.text));
    final showingOriginal =
        hasLocalPdf && effectivePdfMode == PdfReadMode.original;
    final unit = material.sourceKind == MaterialSourceKind.docx ? '个片段' : '页';
    final onRefine = page == null ? null : () => _refinePage(material, page);
    final onRefineRange = total > 1 ? () => _showRange(material) : null;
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
          citationVerified: widget.citationVerified,
          trailing: assessment == null ? null : pdfPageStatusTag(assessment),
          // 笔记也是材料的一种来源：页首写明类型，正文仍按页码定位与引用。
          caption:
              widget.stepTitle ??
              (material.sourceKind == MaterialSourceKind.manual ? '笔记' : null),
          unit: unit,
        ),
        if (page != null && page.label.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: Text(
              page.label.trim(),
              style: theme.text.materialBody.copyWith(
                height: 1.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        if (hasLocalPdf)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: PdfModeBar(mode: effectivePdfMode, onChanged: _setPdfMode),
          ),
        if (isPdf && assessment != null && !assessment.isNormal)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: PdfPageStateBanner(
              assessment: assessment,
              hasLocalPdf: hasLocalPdf,
              missingLocalPdf: missingLocalPdf,
              showingOriginal: showingOriginal,
              refining: _refiningPage,
              onRefine: onRefine,
              onRefineRange: onRefineRange,
              onViewOriginal: hasLocalPdf
                  ? () => _setPdfMode(PdfReadMode.original)
                  : null,
            ),
          ),
        if (needsCitationNotice)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              '这段引文与当前页原文对不上，未能标出位置；可以逐字核对。',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ),
        if (showingOriginal) ...[
          const SizedBox(height: 12),
          MaterialPdfPageView(
            filePath: localPdfPath,
            pageNo: pageNo,
            onPageCount: _onPdfPageCount,
            onTap: () =>
                _openPdfFullscreen(material, localPdfPath, pageNo, total),
          ),
          const SizedBox(height: 8),
          Text(
            '点按原件可全屏缩放阅读',
            textAlign: TextAlign.center,
            style: theme.text.caption.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ] else ...[
          if (material.sourceKind == MaterialSourceKind.manual &&
              page != null &&
              page.imageHashes.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: QuizAttemptImages(
                hashes: page.imageHashes,
                label: '查看笔记图片',
              ),
            )
          else if (imageHash.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: _pageImage(context, theme, pageNo, imageHash),
            ),
          if (hasContent) ...[
            const SizedBox(height: 12),
            if (isMarkdownSource && !needsSpans)
              MaterialMarkdownBody(
                content,
                key: ValueKey('material-page-markdown-$pageNo'),
                onOpenOriginal: hasLocalPdf
                    ? () => _setPdfMode(PdfReadMode.original)
                    : null,
              )
            else
              SelectionArea(
                child: _pageText(theme, pageNo, content, spans: contentSpans),
              ),
          ] else if (isPdf) ...[
            if (hasLocalPdf)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '切换回“原件”可直接浏览这一页的 PDF 内容。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ),
          ] else if (imageHash.isEmpty) ...[
            const SizedBox(height: 12),
            Text(
              '这一页还没有原文。',
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            if (material.sourceKind != MaterialSourceKind.docx) ...[
              const SizedBox(height: 8),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: forui.FButton(
                  variant: forui.FButtonVariant.secondary,
                  mainAxisSize: MainAxisSize.min,
                  onPress: () => addMaterialPage(context, material),
                  prefix: const Icon(FLucideIcons.filePlus),
                  child: const Text('添加一页'),
                ),
              ),
            ],
          ],
        ],
        if (isPdf && assessment != null && assessment.isNormal) ...[
          const SizedBox(height: 24),
          PdfNormalFooter(
            assessment: assessment,
            refining: _refiningPage,
            onRefine: onRefine,
            onRefineRange: onRefineRange,
          ),
        ],
        if (material.sourceKind == MaterialSourceKind.manual && pageNo == 1)
          _noteOrigins(theme),
      ],
    );
  }

  /// 笔记详情列出全部来源：讨论里的回答、题目、材料页或讨论本身。
  ///
  /// 点按跳回原处；来源已被删除时只写“来源已删除”且不提供跳转，与题目页的
  /// 来源入口保持一致（清单 B4、B12）。
  Widget _noteOrigins(ZhixinTheme theme) {
    final items = _origins;
    if (items.isEmpty) {
      return _originsNotice == null
          ? const SizedBox.shrink()
          : Padding(
              padding: const EdgeInsets.only(top: 28),
              child: InlineNotice(message: _originsNotice!, onRetry: _reload),
            );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_originsNotice != null)
            Padding(
              padding: EdgeInsets.only(bottom: theme.space.sm),
              child: InlineNotice(message: _originsNotice!, onRetry: _reload),
            ),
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
              for (final origin in items)
                GroupRow(
                  key: ValueKey('note-origin-${origin.table}-${origin.id}'),
                  icon: _originIcon(origin),
                  title: _originTitle(origin),
                  subtitle: origin.deleted
                      ? '这条来源已经删除'
                      : _originSubtitle(origin),
                  onPress: origin.deleted
                      ? null
                      : () => _openOrigin(context, origin),
                ),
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
    return switch (origin.table) {
      'message' => '讨论《${origin.title}》里的一条回答',
      'conversation' => '讨论《${origin.title}》',
      'material_page' =>
        '《${origin.title}》${origin.pageNo == null ? '' : '第 ${origin.pageNo} 页'}',
      _ => origin.title,
    };
  }

  static String _originSubtitle(NoteOrigin origin) => switch (origin.table) {
    'message' => '这条回答转存进这份笔记',
    'conversation' => '这份笔记来自这条讨论',
    'material_page' => '这段内容取自这一页',
    _ => '这道题转存进这份笔记',
  };

  /// 点按来源跳回原处：消息进它所在的讨论，题目进题目页，材料页进材料详情。
  void _openOrigin(BuildContext context, NoteOrigin origin) {
    switch (origin.table) {
      case 'message':
        final conversationId = origin.conversationId;
        if (conversationId == null) return;
        unawaited(openDiscussion(context, conversationId));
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
    String hash,
  ) {
    final path = AppScope.of(context).paths.resolveAsset(hash);
    return Semantics(
      image: true,
      label: '第 $pageNo 页的图片',
      child: ClipRSuperellipse(
        borderRadius: theme.radius.control,
        child: CachedImageFile(
          path: path,
          builder: (context, revision) => Image.file(
            File(path),
            key: ValueKey('$path#$revision'),
            width: double.infinity,
            fit: BoxFit.fitWidth,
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
    );
  }

  /// 材料内查找：输入框、命中计数与上一处、下一处；没有命中时保留查询并给清除。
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
                  onCleared: _find.clear,
                  clearTooltip: '清除查找',
                ),
              ),
              ZhixinIconButton(
                tooltip: '关闭查找',
                onPressed: _closeFind,
                icon: FLucideIcons.x,
                size: forui.FButtonSizeVariant.sm,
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
                  if (matches.isEmpty)
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      size: forui.FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: _closeFind,
                      child: const Text('清除查找'),
                    )
                  else ...[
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
    int pageNo,
    String content,
    (int, int)? citation,
  ) {
    final colors = theme.colors;
    final query = _find.query;
    final positions = _find.hasQuery
        ? literalOccurrences(content, query)
        : const <int>[];
    final current = _find.current;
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
    for (var i = 0; i < points.length - 1; i++) {
      final start = points[i];
      final end = points[i + 1];
      if (end <= start) continue;
      TextStyle? style;
      int? findStart;
      for (final position in positions) {
        if (position <= start && start < position + query.length) {
          findStart = position;
          break;
        }
      }
      if (findStart != null) {
        final isCurrent =
            current != null &&
            current.pageNo == pageNo &&
            current.start == findStart;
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
      spans.add(TextSpan(text: content.substring(start, end), style: style));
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
  String? _contentError;
  String? _failure;
  bool _saving = false;

  bool get _isNote => widget.material.sourceKind == MaterialSourceKind.manual;

  @override
  void dispose() {
    _content.dispose();
    super.dispose();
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
          .correctPage(page: widget.page, corrected: content);
      if (mounted) Navigator.of(context).pop(result);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: _isNote ? '保存笔记正文' : '保存这一页的更正',
        kind: _isNote ? 'material_note_edit' : 'material_page_correct',
        kept: '编辑内容仍在输入框中',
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
      canPop: !_saving,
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
            Text(
              _isNote
                  ? '《${widget.material.title}》'
                  : '更正内容保存后，后续引用会使用新文字；重新提问可获取更新后的引用。',
            ),
            SizedBox(height: theme.space.gap),
            forui.FTextField(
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
          cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving ? null : _save,
            child: Text(
              _saving
                  ? '保存中…'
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
        content: const Text('原进度将被替换，重叠页未命中缓存时会重新解析并计费。'),
        confirmLabel: '替换进度',
      );
      if (!ok || !mounted) return;
    }
    setState(() => error = null);
    await job.run(a, b);
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<void>(
    stream: job.changes,
    builder: (context, _) => ZhixinDialogLayout(
      title: const Text('按范围精细解析'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            '上传原 PDF，逐页更新正文。持有相同文件的账号可复用已生成的识别结果，命中免费，新识别成功的页扣积分。关闭窗口后继续，取消后不再提交下一组，已返回的页面可继续写入。',
          ),
          const SizedBox(height: 12),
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
                const SizedBox(width: 12),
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
            const SizedBox(height: 12),
            Text(
              refineRangeProgressText(
                from: job.from,
                to: job.to,
                completed: job.completed,
                total: job.total,
                chargedPoints: job.cost,
              ),
            ),
            if (job.reused > 0) Text(refineRangeReuseText(job.reused)),
            if (job.running)
              Text(
                job.cancelling
                    ? '正在取消'
                    : job.uploadTotal > 0 && job.uploadSent < job.uploadTotal
                    ? '正在上传原件 ${(job.uploadSent * 100 ~/ job.uploadTotal)}%（${formatBytes(job.uploadSent)} / ${formatBytes(job.uploadTotal)}）'
                    : job.current > 0
                    ? '正在解析第 ${job.current} 页'
                    : '正在准备',
              ),
            if (!job.pending && !job.running)
              const Text('已完成，再次解析时仅对未命中且识别成功的页计费'),
          ],
          if (job.notice != null) Text(job.notice!),
          if (job.canPurchasePoints)
            forui.FButton(
              onPress: () => openAccount(context),
              child: const Text('购买积分'),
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
    ),
  );
}
