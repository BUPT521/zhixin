import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/paged_result.dart';
import '../../application/search_service.dart';
import '../../domain/models/material.dart';
import '../shared/failure_feedback.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_state.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';

/// 一次材料页码选择。
class MaterialSelection {
  const MaterialSelection({
    required this.materialId,
    required this.materialTitle,
    required this.pageNo,
    required this.position,
  });

  final String materialId;
  final String materialTitle;
  final int pageNo;

  /// 这一处在材料里的写法：普通材料是“第 N 页”，Word 材料是“第 N 个片段”。
  final String position;

  String get label => '《$materialTitle》$position';
}

/// 转存笔记的去向：新建一份，或追加到已有笔记（清单 B12）。
enum NoteSaveTarget { create, append }

/// 问一句这次转存是新建笔记还是追加到已有笔记。
///
/// 面板只回答去向；选完“追加”之后再由 [showNotePicker] 选哪一份。没有笔记
/// 时“追加”一行写清原因且不可点，用户仍可从“新建笔记”开始。
Future<NoteSaveTarget?> showNoteSaveTarget(
  BuildContext context, {
  bool hasNotes = true,
}) => showZhixinSheet<NoteSaveTarget>(
  context: context,
  title: '转存为笔记',
  subtitle: '新建一份笔记，或把这段内容接在已有笔记第 1 页的末尾。',
  builder: (context) => ZhixinSheetList(
    children: [
      GroupCard(
        children: [
          ZhixinSheetOption(
            key: const ValueKey('note-target-create'),
            icon: FLucideIcons.filePlus,
            title: '新建笔记',
            subtitle: '写入一份新笔记与第 1 页正文，来源记在这份笔记上',
            onPress: () => Navigator.of(context).pop(NoteSaveTarget.create),
          ),
          ZhixinSheetOption(
            key: const ValueKey('note-target-append'),
            icon: FLucideIcons.notebookPen,
            title: '追加到已有笔记',
            subtitle: hasNotes ? '写进那份笔记第 1 页正文末尾，用分隔线隔开' : '还没有笔记，可以先选“新建笔记”',
            onPress: hasNotes
                ? () => Navigator.of(context).pop(NoteSaveTarget.append)
                : null,
          ),
        ],
      ),
    ],
  ),
);

/// 选一份笔记追加：只列 `source_kind=note` 的材料，按最近改动从新到旧。
///
/// 没有笔记时给一句可行动的说明并返回空；读取失败同样返回空，说明交给提示。
Future<Material?> showNotePicker(
  BuildContext context, {
  String? initialMaterialId,
}) async {
  final List<Material> notes;
  try {
    final all = await AppScope.of(context).library.material.list();
    notes =
        all
            .where((item) => item.sourceKind == MaterialSourceKind.manual)
            .toList()
          ..sort((a, b) {
            final left = a.updatedAt?.millisecondsSinceEpoch ?? 0;
            final right = b.updatedAt?.millisecondsSinceEpoch ?? 0;
            return right.compareTo(left);
          });
  } catch (error, stack) {
    if (!context.mounted) return null;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取笔记列表',
        kind: 'note_picker_read',
        kept: '笔记没有改动',
        next: retryReopen,
      ),
    );
    return null;
  }
  if (!context.mounted) return null;
  if (notes.isEmpty) {
    showToast(context, '还没有可以追加的笔记，可以先选“新建笔记”');
    return null;
  }
  final picked = await showZhixinSheet<Material>(
    context: context,
    title: '追加到哪份笔记',
    subtitle: '只会写进这份笔记第 1 页的末尾，不新建页面。',
    detents: standardSheetDetents,
    builder: (context) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            for (final note in notes)
              ZhixinSheetOption(
                key: ValueKey('note-pick-${note.id}'),
                title: note.title,
                subtitle: '笔记 · ${note.effectiveTotalPages} 页',
                selected: note.id == initialMaterialId,
                onPress: () => Navigator.of(context).pop(note),
              ),
          ],
        ),
      ],
    ),
  );
  return picked;
}

/// 选择材料与页码；没有材料时提示先去记录里导入。
///
/// 第一步按标题、来源和页标签过滤候选材料，第二步选页码。过滤只在本机进行
/// 且不改变返回值：选中哪份材料、哪一页，仍按原来的 [MaterialSelection] 交出。
Future<MaterialSelection?> showMaterialPicker(
  BuildContext context, {
  String? initialMaterialId,
  int? initialPageNo,
}) async {
  final scope = AppScope.of(context);
  final List<Material> materials;
  try {
    materials = await scope.library.material.list();
  } catch (error, stack) {
    if (!context.mounted) return null;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取材料列表',
        kind: 'material_picker_read',
        kept: '材料没有改动',
        next: retryReopen,
      ),
    );
    return null;
  }
  if (!context.mounted) return null;
  if (materials.isEmpty) {
    showToast(context, '还没有材料，前往“记录 → 材料”导入页面');
    return null;
  }
  final material = await showZhixinSheet<Material>(
    context: context,
    title: '查找材料',
    builder: (_) => MaterialPicker(
      materials: materials,
      initialMaterialId: initialMaterialId,
    ),
  );
  if (material == null || !context.mounted) return null;

  final pages = await _readPages(context, material);
  if (pages == null || !context.mounted) return null;
  if (pages.isEmpty) {
    showToast(
      context,
      '这份材料还没有${material.sourceKind == MaterialSourceKind.docx ? '片段' : '页面'}',
    );
    return null;
  }
  final page = await showZhixinSheet<MaterialPage>(
    context: context,
    title:
        '《${material.title}》的${material.sourceKind == MaterialSourceKind.docx ? '哪一个片段' : '哪一页'}',
    subtitle: '请选择一处，材料本身不会改动。',
    detents: standardSheetDetents,
    primaryList: true,
    builder: (context) => ListView.builder(
      primary: true,
      shrinkWrap: true,
      padding: EdgeInsets.only(bottom: context.zhixin.space.lg),
      itemCount: pages.length,
      itemBuilder: (context, index) {
        final page = pages[index];
        return GroupCardSlice(
          index: index,
          count: pages.length,
          child: ZhixinSheetOption(
            title:
                '${material.position(page.pageNo)}'
                '${page.label.isEmpty ? '' : ' · ${page.label}'}',
            subtitle: page.preview,
            selected:
                material.id == initialMaterialId &&
                page.pageNo == initialPageNo,
            onPress: () => Navigator.of(context).pop(page),
          ),
        );
      },
    ),
  );
  if (page == null) return null;
  return MaterialSelection(
    materialId: material.id,
    materialTitle: material.title,
    pageNo: page.pageNo,
    position: material.position(page.pageNo),
  );
}

/// 读一份材料的页码：读取失败时给出与材料列表同一套说明，不把异常留给框架。
///
/// 选中材料之后紧接着就要读页码，这一步与前面读材料列表同样可能失败；失败时
/// 返回空并把原因提示出来，调用方据此结束这次选择。
Future<List<MaterialPage>?> _readPages(
  BuildContext context,
  Material material,
) async {
  try {
    return await AppScope.of(context).library.material.pages(material.id);
  } catch (error, stack) {
    if (!context.mounted) return null;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取这份材料的页码',
        kind: 'material_picker_pages',
        kept: '材料没有改动',
        next: retryReopen,
      ),
    );
    return null;
  }
}

/// 材料候选：按标题、来源和页标签过滤，查询变化后只显示最后一次请求的结果。
///
/// 没有查询时显示打开面板时读到的全部材料；有查询时由本地查找分页返回，超过
/// 一页时继续加载，较早的命中也能翻到。没有命中时保留查询并给出清除操作。
class MaterialPicker extends StatefulWidget {
  const MaterialPicker({
    super.key,
    required this.materials,
    this.initialMaterialId,
  });

  /// 打开面板时读到的全部材料；没有查询时直接列出这一份。
  final List<Material> materials;

  final String? initialMaterialId;

  @override
  State<MaterialPicker> createState() => _MaterialPickerState();
}

class _MaterialPickerState extends State<MaterialPicker> {
  final TextEditingController _query = TextEditingController();

  /// 候选材料的查找状态：输入防抖、请求序号与分页都在这一份里，翻页时按
  /// 材料标识去重。
  final SearchState<MaterialMatch> _matches = SearchState<MaterialMatch>(
    key: (match) => match.material.id,
  );

  /// 已经应用的查询词；空串表示按打开面板时读到的全部材料显示。
  String _appliedQuery = '';

  /// 查找失败的就地说明。
  String? _notice;

  @override
  void initState() {
    super.initState();
    _matches.addListener(_onSearchChanged);
  }

  @override
  void dispose() {
    _matches.removeListener(_onSearchChanged);
    _matches.dispose();
    _query.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  void _onChanged(String text) {
    // 清除按钮跟着输入框里的字出现，不等这一次查找返回。
    setState(() => _appliedQuery = text.trim());
    _notice = null;
    final query = _appliedQuery;
    _matches.onQueryChanged(
      query: query,
      active: query.isNotEmpty,
      fetch: _pageFetcher(query),
    );
  }

  /// 按一个查询取一页：服务直接返回共用的分页结果，失败说明在这里生成。
  SearchPage<MaterialMatch> _pageFetcher(String query) {
    return (offset) async {
      final loadingMore = _matches.loadingMore;
      try {
        return await AppScope.of(context).library.search.searchMaterialsPage(
          query,
          offset: offset,
          pageSize: kSearchPageSize,
        );
      } catch (error, stack) {
        if (mounted && query == _appliedQuery) {
          _notice = describeSearchFailure(
            context,
            error,
            stack,
            action: '查找材料',
            kind: 'material_picker_search',
            kept: loadingMore ? '已经显示的材料没有改动' : '材料没有改动',
            loadingMore: loadingMore,
          );
        }
        rethrow;
      }
    };
  }

  void _search(String text) {
    final query = text.trim();
    setState(() => _appliedQuery = query);
    _notice = null;
    unawaited(
      _matches.refresh(
        active: query.isNotEmpty,
        query: query,
        fetch: _pageFetcher(query),
      ),
    );
  }

  Future<void> _loadMore() async {
    _notice = null;
    await _matches.loadMore();
  }

  void _clear() {
    _query.clear();
    _search('');
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final searching =
        _appliedQuery.isNotEmpty || _matches.phase != SearchPhase.idle;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZhixinSearchField(
          key: const ValueKey('material-picker-search'),
          controller: _query,
          hint: '按标题、来源或页标签查找材料',
          onChanged: _onChanged,
          onSubmitted: _search,
          onCleared: () => _search(''),
        ),
        BusyLine(
          visible: _matches.isLoading && _matches.page != null,
          height: theme.space.gap,
        ),
        Flexible(
          child: AutoLoadMore(
            enabled: _matches.canLoadMore && !_matches.loadMoreFailed,
            onLoadMore: _loadMore,
            child: ListView(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              children: searching
                  ? _searchRows(theme)
                  : [
                      // 候选材料是同一类入口：共用一张卡片，行间由卡片画分隔线。
                      GroupCard(
                        children: [
                          for (final material in widget.materials)
                            _materialRow(
                              theme,
                              material,
                              selected: material.id == widget.initialMaterialId,
                            ),
                        ],
                      ),
                    ],
            ),
          ),
        ),
      ],
    );
  }

  /// 首读失败在内容区重试，翻页失败只替换末行。
  List<Widget> _searchRows(ZhixinTheme theme) {
    // 首查失败会清空这一页；这里若仍按“正在查找”占位，失败说明下面会一直挂着
    // 一句永远不会消失的读取中。
    if (_matches.isFailed && !_matches.refreshFailed) {
      return [
        InlineNotice(
          message: _notice ?? searchFailureText,
          onRetry: () => _search(_appliedQuery),
        ),
      ];
    }
    final page = _matches.page;
    if (page == null) {
      if (_matches.isDebouncing) return const [];
      return [const DelayedListSkeleton()];
    }
    if (page.isEmpty) {
      if (_matches.isLoading) return const [];
      return [
        EmptyState(
          icon: FLucideIcons.searchX,
          title: '没有找到匹配的材料',
          description: '可以换一个标题、来源或页标签再试。',
          action: forui.FButton(
            variant: forui.FButtonVariant.secondary,
            mainAxisSize: MainAxisSize.min,
            onPress: _clear,
            child: const Text('清除查询'),
          ),
        ),
      ];
    }
    return [
      GroupCard(
        children: [
          for (final match in page.items)
            _materialRow(
              theme,
              match.material,
              match: match,
              selected: match.material.id == widget.initialMaterialId,
            ),
        ],
      ),
      if (_matches.refreshFailed)
        InlineNotice(
          message: _notice ?? searchFailureText,
          onRetry: () => _search(_appliedQuery),
        )
      else if (_matches.loadMoreFailed)
        InlineNotice(
          message: _notice ?? searchPageFailureText,
          onRetry: _loadMore,
        )
      else if (page.hasMore)
        LoadMoreFooter(
          label: '加载更多结果',
          loading: _matches.loadingMore,
          onPressed: _loadMore,
        ),
    ];
  }

  /// 一条候选材料；查找命中时先写命中原因，页内正文命中再附一段片段。
  Widget _materialRow(
    ZhixinTheme theme,
    Material material, {
    MaterialMatch? match,
    required bool selected,
  }) {
    final snippet = match?.snippet;
    final unit = material.sourceKind == MaterialSourceKind.docx ? '个片段' : '页';
    final summary =
        '${material.kindLabel} · ${material.pageCount} $unit'
        '${material.sourceFileName == null ? '' : ' · ${material.sourceFileName}'}';
    final title = Text(material.title);
    return GroupRow(
      icon: selected ? FLucideIcons.circleDot : FLucideIcons.bookOpen,
      title: material.title,
      // 查找命中与材料列表共用同一个标题 tag：从选择器点开材料时标题能接上。
      titleWidget: match == null
          ? title
          : ZhixinHero(
              tag: ZhixinHeroTags.materialTitle(material.id),
              child: title,
            ),
      subtitleWidget: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (match != null) ...[
            TagRow(children: [StatusTag(match.reason, tone: TagTone.accent)]),
            SizedBox(height: theme.space.xs),
          ],
          if (snippet != null && snippet.isNotEmpty)
            Padding(
              padding: EdgeInsets.only(bottom: theme.space.xs),
              child: Text(
                snippet,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurface,
                ),
              ),
            ),
          Text(summary),
        ],
      ),
      onPress: () => Navigator.of(context).pop(material),
    );
  }
}
