import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/paged_result.dart';
import '../../application/search_service.dart';
import '../../domain/models/material.dart';
import '../../domain/rules/search_terms.dart'
    show literalMatchIndex, searchSnippet;
import '../../domain/rules/time_format.dart' show sourceTime;
import '../shared/failure_feedback.dart';
import '../shared/search_page_frame.dart';
import '../shared/search_state.dart';
import '../shared/workspace_widgets.dart';
import 'navigation.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';

/// 一次材料页码选择。
class MaterialSelection {
  const MaterialSelection({
    required this.materialId,
    required this.materialTitle,
    required this.pageId,
    required this.pageNo,
    required this.position,
  });

  final String materialId;
  final String materialTitle;
  final String pageId;
  final int pageNo;

  /// 这一处在材料里的写法：普通材料是“第 N 页”，Word 材料是“第 N 个片段”。
  final String position;

  String get label => '《$materialTitle》$position';
}

/// 转存笔记的去向：新建一份，或追加到已有笔记（清单 B12）。
enum NoteSaveTarget { create, append, view }

/// 确认没有笔记可追加时直接新建。预读失败仍给出去向选择，点追加后重新读取。
Future<NoteSaveTarget?> showNoteSaveTarget(
  BuildContext context, {
  bool hasNotes = true,
  String? appendFailure,
  String? savedTitle,
}) async {
  if (!hasNotes && savedTitle == null && appendFailure == null) {
    return NoteSaveTarget.create;
  }
  return showZhixinSheet<NoteSaveTarget>(
    context: context,
    title: '转存为笔记',
    builder: (context) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            if (savedTitle != null)
              ZhixinSheetOption(
                icon: FLucideIcons.notebook,
                title: '查看上次转存的笔记',
                subtitle: savedTitle.isEmpty ? null : savedTitle,
                onPress: () => Navigator.of(context).pop(NoteSaveTarget.view),
              ),
            ZhixinSheetOption(
              key: const ValueKey('note-target-create'),
              icon: FLucideIcons.filePlus,
              title: '新建笔记',
              onPress: () => Navigator.of(context).pop(NoteSaveTarget.create),
            ),
            if (hasNotes || appendFailure != null)
              ZhixinSheetOption(
                key: const ValueKey('note-target-append'),
                icon: FLucideIcons.notebookPen,
                title: '追加到已有笔记',
                subtitle: appendFailure,
                onPress: () => Navigator.of(context).pop(NoteSaveTarget.append),
              ),
          ],
        ),
      ],
    ),
  );
}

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
    showFailureToast(
      context,
      error,
      stack,
      action: '读取笔记列表',
      kind: 'note_picker_read',
      next: retryReopen,
    );
    return null;
  }
  if (!context.mounted) return null;
  if (notes.isEmpty) {
    showToast(context, '暂无笔记，请先选“新建笔记”');
    return null;
  }
  return showTaskPage<Material>(
    context: context,
    title: '追加到哪份笔记',
    builder: (_) => _NotePicker(notes, initialMaterialId),
  );
}

/// 只筛选已经读到的标题和标签。同名笔记可先查看，返回后仍在原来的列表。
class _NotePicker extends StatefulWidget {
  const _NotePicker(this.notes, this.initialMaterialId);

  final List<Material> notes;
  final String? initialMaterialId;

  @override
  State<_NotePicker> createState() => _NotePickerState();
}

class _NotePickerState extends State<_NotePicker> {
  final _query = TextEditingController();
  final _duplicates = <String>{};
  String _filter = '';

  @override
  void initState() {
    super.initState();
    final seen = <String>{};
    for (final note in widget.notes) {
      if (!seen.add(note.title)) _duplicates.add(note.title);
    }
  }

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _apply(String value) =>
      setState(() => _filter = value.trim().toLowerCase());

  @override
  Widget build(BuildContext context) {
    final notes = _filter.isEmpty
        ? widget.notes
        : [
            for (final note in widget.notes)
              if (note.title.toLowerCase().contains(_filter) ||
                  note.tags.any(
                    (tag) => tag.title.toLowerCase().contains(_filter),
                  ))
                note,
          ];
    final now = AppScope.of(context).clock();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.notes.length > 1) ...[
          ZhixinSearchField(
            key: const ValueKey('note-picker-search'),
            controller: _query,
            hint: '按标题或标签查找笔记',
            onChanged: _apply,
            onSubmitted: _apply,
            onCleared: () => _apply(''),
          ),
          SizedBox(height: context.zhixin.space.gap),
        ],
        Expanded(
          child: ListView.builder(
            key: ValueKey(_filter),
            padding: EdgeInsets.zero,
            itemCount: notes.isEmpty ? 1 : notes.length,
            itemBuilder: (context, index) {
              if (notes.isEmpty) {
                return EmptyState(
                  icon: FLucideIcons.searchX,
                  title: '没有找到匹配的笔记',
                  action: forui.FButton(
                    variant: forui.FButtonVariant.secondary,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () {
                      _query.clear();
                      _apply('');
                    },
                    child: const Text('清除查询'),
                  ),
                );
              }
              final note = notes[index];
              final detail = [
                if (note.effectiveTotalPages > 1)
                  '${note.effectiveTotalPages} 页，追加到第 1 页',
                if (note.updatedAt case final time?)
                  '${sourceTime(time, now: now)} 更新',
                if (note.tags.isNotEmpty) note.tagNames.join('、'),
              ].join(' · ');
              return GroupCardSlice(
                index: index,
                count: notes.length,
                child: GroupRow(
                  key: ValueKey('note-pick-${note.id}'),
                  title: note.title,
                  subtitle: detail.isEmpty ? null : detail,
                  icon: note.id == widget.initialMaterialId
                      ? FLucideIcons.check
                      : null,
                  chevron: false,
                  suffix: _duplicates.contains(note.title)
                      ? forui.FButton(
                          variant: forui.FButtonVariant.ghost,
                          mainAxisSize: MainAxisSize.min,
                          onPress: () => openMaterial(context, note.id),
                          child: const Text('查看'),
                        )
                      : null,
                  onPress: () => Navigator.of(context).pop(note),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// 选择材料与页码；没有材料时提示先去记录里导入。
///
/// 在本机按标题、来源、页标签和正文查找，核对具体页面后才交出选择。
Future<MaterialSelection?> showMaterialPicker(
  BuildContext context, {
  String? initialMaterialId,
  int? initialPageNo,
  String? selectionHint,
}) async {
  final scope = AppScope.of(context);
  final List<Material> materials;
  try {
    materials = await scope.library.material.list();
  } catch (error, stack) {
    if (!context.mounted) return null;
    showFailureToast(
      context,
      error,
      stack,
      action: '读取材料列表',
      kind: 'material_picker_read',
      next: retryReopen,
    );
    return null;
  }
  if (!context.mounted) return null;
  if (materials.isEmpty) {
    showToast(context, '还没有材料，请到学习库导入');
    return null;
  }
  return showTaskPage<MaterialSelection>(
    context: context,
    title: '查找材料',
    builder: (_) => MaterialPicker(
      materials: materials,
      initialMaterialId: initialMaterialId,
      initialPageNo: initialPageNo,
      selectionHint: selectionHint,
    ),
  );
}

Future<MaterialSelection?> _choosePage(
  BuildContext context,
  Material material, {
  required String query,
  int? hitPageNo,
  int? initialPageNo,
  String? selectionHint,
}) async {
  final pages = await _readPages(context, material);
  if (pages == null ||
      !context.mounted ||
      ModalRoute.of(context)?.isCurrent != true) {
    return null;
  }
  if (pages.isEmpty) {
    showToast(
      context,
      '这份材料还没有${material.sourceKind == MaterialSourceKind.docx ? '片段' : '页面'}',
    );
    return null;
  }
  // 查找后原页可能已有修改。只把仍能核对的命中页提到首行，摘录也从当前正文取。
  final hit = hitPageNo == null
      ? null
      : pages
            .where(
              (page) =>
                  page.pageNo == hitPageNo &&
                  (literalMatchIndex(page.label, query) >= 0 ||
                      literalMatchIndex(page.content, query) >= 0),
            )
            .firstOrNull;
  final ordered = hit == null || pages.first == hit
      ? pages
      : [hit, ...pages.where((page) => page != hit)];
  final page = await showTaskPage<MaterialPage>(
    context: context,
    subtitle: selectionHint,
    title:
        '《${material.title}》的${material.sourceKind == MaterialSourceKind.docx ? '哪一个片段' : '哪一页'}',
    builder: (context) => ListView.builder(
      primary: true,
      shrinkWrap: true,
      padding: EdgeInsets.only(bottom: context.zhixin.space.lg),
      itemCount: ordered.length,
      itemBuilder: (context, index) {
        final page = ordered[index];
        return GroupCardSlice(
          index: index,
          count: ordered.length,
          child: ZhixinSheetOption(
            icon: page == hit ? FLucideIcons.search : null,
            title:
                '${material.position(page.pageNo)}'
                '${page.label.isEmpty ? '' : ' · ${page.label}'}',
            subtitle: page == hit
                ? searchSnippet(page.content, [query], limit: 42, literal: true)
                : page.preview,
            selected: page.pageNo == initialPageNo,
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
    pageId: page.id,
    pageNo: page.pageNo,
    position: material.position(page.pageNo),
  );
}

/// 读一份材料的页码：读取失败时给出与材料列表同一套说明，不把异常留给框架。
///
/// 读取失败留在查找结果，用户可以再点同一份材料重试。
Future<List<MaterialPage>?> _readPages(
  BuildContext context,
  Material material,
) async {
  try {
    return await AppScope.of(context).library.material.pages(material.id);
  } catch (error, stack) {
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) {
      return null;
    }
    showFailureToast(
      context,
      error,
      stack,
      action: '读取这份材料的页码',
      kind: 'material_picker_pages',
      next: retryReselect,
    );
    return null;
  }
}

/// 材料候选：按标题、来源、页标签和正文过滤，查询变化后只显示最后一次请求的结果。
///
/// 没有查询时显示打开页面时读到的全部材料；有查询时由本地查找分页返回，超过
/// 一页时继续加载，较早的命中也能翻到。没有命中时保留查询并给出清除操作。
class MaterialPicker extends StatefulWidget {
  const MaterialPicker({
    super.key,
    required this.materials,
    this.initialMaterialId,
    this.initialPageNo,
    this.selectionHint,
  });

  /// 打开页面时读到的全部材料；没有查询时直接列出这一份。
  final List<Material> materials;

  final String? initialMaterialId;
  final int? initialPageNo;
  final String? selectionHint;

  @override
  State<MaterialPicker> createState() => _MaterialPickerState();
}

class _MaterialPickerState extends State<MaterialPicker> {
  final TextEditingController _query = TextEditingController();
  bool _choosing = false;

  /// 候选材料的查找状态：输入防抖、请求序号与分页都在这一份里，翻页时按
  /// 材料标识去重。
  final SearchState<MaterialMatch> _matches = SearchState<MaterialMatch>(
    key: (match) => match.material.id,
  );

  /// 已经应用的查询词；空串表示按打开页面时读到的全部材料显示。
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
            kept: loadingMore ? '已保留当前结果' : null,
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

  Future<void> _choose(Material material, MaterialMatch? match) async {
    if (_choosing) return;
    _choosing = true;
    try {
      FocusScope.of(context).unfocus();
      final selection = await _choosePage(
        context,
        material,
        query: _appliedQuery,
        hitPageNo: match?.pageNo,
        initialPageNo: material.id == widget.initialMaterialId
            ? widget.initialPageNo
            : null,
        selectionHint: widget.selectionHint,
      );
      if (mounted &&
          selection != null &&
          ModalRoute.of(context)?.isCurrent == true) {
        Navigator.of(context).pop(selection);
      }
    } finally {
      _choosing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final searching =
        _appliedQuery.isNotEmpty || _matches.phase != SearchPhase.idle;
    final matches = searching ? _matches.items : null;
    final count = matches?.length ?? widget.materials.length;
    final footer = searching ? _searchFooter() : const <Widget>[];
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ZhixinSearchField(
          key: const ValueKey('material-picker-search'),
          controller: _query,
          hint: '查找标题、正文、来源或页标签',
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
            child: ListView.builder(
              key: ValueKey(_appliedQuery),
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: count + footer.length,
              itemBuilder: (context, index) {
                if (index >= count) return footer[index - count];
                final match = matches?[index];
                final material = match?.material ?? widget.materials[index];
                return GroupCardSlice(
                  index: index,
                  count: count,
                  child: _materialRow(
                    theme,
                    material,
                    match: match,
                    selected: material.id == widget.initialMaterialId,
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  /// 首读失败在内容区重试，翻页失败只替换末行。
  List<Widget> _searchFooter() {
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
    final summary = [
      material.kindLabel,
      if (material.pageCount > 0) '${material.pageCount} $unit',
      if (material.sourceFileName case final name? when name.isNotEmpty) name,
    ].join(' · ');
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
      onPress: () => _choose(material, match),
    );
  }
}
