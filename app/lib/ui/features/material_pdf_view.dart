import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../shared/workspace_widgets.dart';

/// A4 纸张默认宽高比，在 PDF 尚未完成首帧读取前保持稳定占位高度。
const double _defaultPdfAspectRatio = 1 / 1.414;

/// 在阅读页内渲染单页 PDF 原件；翻页时复用同一个 [PdfDocumentRefFile]，避免
/// 每切一页都重新打开或解析整份文档。
class MaterialPdfPageView extends StatefulWidget {
  const MaterialPdfPageView({
    super.key,
    required this.filePath,
    required this.pageNo,
    this.onTap,
    this.onPageCount,
  });

  final String filePath;
  final int pageNo;
  final VoidCallback? onTap;

  /// 原件真实页数就绪后回调，便于页面在数据库尚未补全页数时同步总页数。
  final ValueChanged<int>? onPageCount;

  @override
  State<MaterialPdfPageView> createState() => _MaterialPdfPageViewState();
}

class _MaterialPdfPageViewState extends State<MaterialPdfPageView> {
  late PdfDocumentRefFile _documentRef = _createRef(widget.filePath);
  int? _reportedPageCount;

  PdfDocumentRefFile _createRef(String filePath) => PdfDocumentRefFile(
    filePath,
    useProgressiveLoading: true,
    autoDispose: true,
  );

  @override
  void didUpdateWidget(covariant MaterialPdfPageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filePath != widget.filePath) {
      _reportedPageCount = null;
      _documentRef = _createRef(widget.filePath);
    }
  }

  void _reportPageCount(int count) {
    if (count < 1 || _reportedPageCount == count) return;
    _reportedPageCount = count;
    final callback = widget.onPageCount;
    if (callback == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) callback(count);
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return PdfDocumentViewBuilder(
      documentRef: _documentRef,
      loadingBuilder: (context) => _placeholder(
        theme,
        child: const CircularProgressIndicator(strokeWidth: 2),
      ),
      errorBuilder: (context, error, stack) => _messageBox(
        theme,
        icon: FLucideIcons.fileText,
        title: '无法渲染这份 PDF 原件',
        subtitle: '文件可能已损坏或未完整保存，仍可切换到正文查看已提取的内容。',
      ),
      builder: (context, document) {
        if (document == null) {
          return _placeholder(
            theme,
            child: const CircularProgressIndicator(strokeWidth: 2),
          );
        }
        final total = document.pages.length;
        _reportPageCount(total);
        if (widget.pageNo < 1 || widget.pageNo > total) {
          return _messageBox(
            theme,
            icon: FLucideIcons.fileText,
            title: '原件中没有第 ${widget.pageNo} 页',
            subtitle: '这份 PDF 共有 $total 页。',
          );
        }
        final page = document.pages[widget.pageNo - 1];
        final swap = page.rotation.index.isOdd;
        final width = swap ? page.height : page.width;
        final height = swap ? page.width : page.height;
        final aspectRatio = width > 0 && height > 0
            ? width / height
            : _defaultPdfAspectRatio;
        // 滚动视图纵轴无界；先按原页宽高比锁定尺寸，确保 PdfPageView 拿到有限约束。
        final onTap = widget.onTap;
        final sheet = RepaintBoundary(
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: Colors.white,
              shape: RoundedSuperellipseBorder(
                borderRadius: theme.radius.control,
              ),
              shadows: [theme.pdfPageShadow],
            ),
            child: ClipRSuperellipse(
              borderRadius: theme.radius.control,
              child: Stack(
                children: [
                  AspectRatio(
                    aspectRatio: aspectRatio,
                    child: PdfPageView(
                      document: document,
                      pageNumber: widget.pageNo,
                      maximumDpi: 240,
                      backgroundColor: Colors.white,
                      decoration: const BoxDecoration(color: Colors.white),
                    ),
                  ),
                  if (onTap != null)
                    Positioned(
                      top: theme.space.sm,
                      right: theme.space.sm,
                      child: ExcludeSemantics(
                        child: DecoratedBox(
                          key: const ValueKey('material-pdf-expand-badge'),
                          decoration: ShapeDecoration(
                            color: Colors.black.withValues(alpha: 0.52),
                            shape: RoundedSuperellipseBorder(
                              borderRadius: theme.radius.inline,
                            ),
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(theme.space.tight),
                            child: const Icon(
                              FLucideIcons.maximize2,
                              size: 15,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
        return Semantics(
          key: const ValueKey('material-pdf-original-view'),
          image: true,
          button: onTap != null,
          label: onTap == null
              ? 'PDF 原件第 ${widget.pageNo} 页'
              : 'PDF 原件第 ${widget.pageNo} 页，点按全屏缩放阅读',
          child: onTap == null
              ? sheet
              : GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: sheet,
                ),
        );
      },
    );
  }

  Widget _placeholder(ZhixinTheme theme, {required Widget child}) =>
      DecoratedBox(
        decoration: ShapeDecoration(
          color: theme.colors.surfaceContainerHigh,
          shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
        ),
        child: AspectRatio(
          aspectRatio: _defaultPdfAspectRatio,
          child: Center(child: child),
        ),
      );

  Widget _messageBox(
    ZhixinTheme theme, {
    required IconData icon,
    required String title,
    required String subtitle,
  }) => DecoratedBox(
    decoration: ShapeDecoration(
      color: theme.colors.surfaceContainerHigh,
      shape: RoundedSuperellipseBorder(borderRadius: theme.radius.control),
    ),
    child: Padding(
      padding: EdgeInsets.all(theme.space.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 22, color: theme.colors.onSurfaceVariant),
          SizedBox(height: theme.space.sm),
          Text(
            title,
            style: theme.text.titleSmall.copyWith(
              color: theme.colors.onSurface,
            ),
          ),
          SizedBox(height: theme.space.xs),
          Text(
            subtitle,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    ),
  );
}

class MaterialPdfFullscreenPage extends StatefulWidget {
  const MaterialPdfFullscreenPage({
    super.key,
    required this.filePath,
    required this.title,
    required this.initialPage,
  });

  final String filePath;
  final String title;
  final int initialPage;

  @override
  State<MaterialPdfFullscreenPage> createState() =>
      _MaterialPdfFullscreenPageState();
}

class _MaterialPdfFullscreenPageState extends State<MaterialPdfFullscreenPage> {
  final PdfViewerController _controller = PdfViewerController();
  late final ValueNotifier<int> _currentPage = ValueNotifier<int>(
    widget.initialPage,
  );
  final ValueNotifier<int?> _totalPages = ValueNotifier<int?>(null);

  @override
  void dispose() {
    _currentPage.dispose();
    _totalPages.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final pageTextStyle = theme.text.figureSmall.copyWith(
      color: colors.onSurfaceVariant,
    );
    return PopScope<int>(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Navigator.of(context).pop(_currentPage.value);
      },
      child: DetailScaffold(
        safeBottom: false,
        header: ZhixinHeader(
          title: Text(widget.title),
          showBack: true,
          onBack: () => Navigator.of(context).pop(_currentPage.value),
          actions: [
            Center(
              child: Padding(
                padding: EdgeInsets.only(right: theme.space.sm),
                child: ValueListenableBuilder<int>(
                  valueListenable: _currentPage,
                  builder: (context, currentPage, _) =>
                      ValueListenableBuilder<int?>(
                        valueListenable: _totalPages,
                        builder: (context, totalPages, _) => Text(
                          totalPages == null
                              ? '第 $currentPage 页'
                              : '$currentPage / $totalPages 页',
                          style: pageTextStyle,
                        ),
                      ),
                ),
              ),
            ),
          ],
        ),
        child: PdfViewer.file(
          widget.filePath,
          controller: _controller,
          initialPageNumber: widget.initialPage,
          params: PdfViewerParams(
            backgroundColor: colors.surface,
            pageDropShadow: theme.pdfPageShadow,
            onDocumentChanged: (document) {
              if (!mounted) return;
              final count = document?.pages.length;
              if (count != null && count != _totalPages.value) {
                _totalPages.value = count;
              }
            },
            onPageChanged: (pageNumber) {
              if (!mounted ||
                  pageNumber == null ||
                  pageNumber == _currentPage.value) {
                return;
              }
              _currentPage.value = pageNumber;
            },
            errorBannerBuilder: (context, error, stackTrace, documentRef) =>
                Center(
                  child: Padding(
                    padding: EdgeInsets.all(theme.space.page),
                    child: EmptyCard(
                      icon: FLucideIcons.fileText,
                      title: '无法打开 PDF 原件',
                      description: '文件可能已损坏或未完整保存，可以返回继续查看正文。',
                    ),
                  ),
                ),
          ),
        ),
      ),
    );
  }
}
