import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../app_scope.dart';
import '../application/docx_import.dart';
import '../application/material_search.dart';
import '../application/paged_result.dart';
import '../domain/models/material.dart';
import '../domain/models/study.dart';
import '../domain/rules/text.dart';
import 'copy.dart';
import 'docx_review_dialog.dart';
import 'failure_feedback.dart';
import 'goal_picker.dart';
import 'live_view.dart';
import 'navigation.dart';
import 'search_state.dart';
import 'study_plan_setup.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_icon_button.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_menu.dart';
import 'zhixin_select.dart';
import 'zhixin_toast.dart';

/// 给一份材料补一页：先读已有页码，再打开加页对话框，保存之后由订阅重读。
///
/// 材料列表行尾的按钮与材料详情的空态都用这一个入口，两处不再各写一遍加页
/// 流程；页码已存在时不覆盖，提示到详情用「更正这一页」。
Future<void> addMaterialPage(BuildContext context, Material material) async {
  final scope = AppScope.of(context);
  final List<MaterialPage> pages;
  try {
    pages = await scope.library.material.pages(material.id);
  } catch (error, stack) {
    if (!context.mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取这份材料的页码',
      kind: 'material_pages_read',
      kept: '材料没有改动',
      next: '可以再试一次',
    );
    showToast(context, message);
    return;
  }
  if (!context.mounted) return;
  final draft = await showZhixinDialog<_PageDraft>(
    context: context,
    builder: (_) => _PageDialog(
      material: material,
      pageNumbers: {for (final page in pages) page.pageNo},
    ),
  );
  if (draft == null || !context.mounted) return;
  try {
    await scope.library.material.addPage(
      materialId: material.id,
      pageNo: draft.pageNo,
      content: draft.content,
      label: draft.label,
    );
  } on PageNumberTaken catch (error) {
    if (!context.mounted) return;
    final message = '$error。要改这一页，请打开材料详情点「更正这一页」。';
    showToast(context, message);
  } catch (error, stack) {
    if (!context.mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '保存这一页',
      kind: 'material_page_save',
      kept: '已有页面没有改动',
      next: '可以再试一次',
    );
    showToast(context, message);
  }
}

/// 记录页的材料分组：按材料查看页码，导入新的一份或补充一页。
class MaterialList extends StatefulWidget {
  const MaterialList({super.key, this.onQueryChanged});

  /// 查找的词变了时调用；记录页据此重建搜索框，清除按钮跟着出现或收起。
  final VoidCallback? onQueryChanged;

  @override
  State<MaterialList> createState() => MaterialListState();
}

class MaterialListState extends State<MaterialList> {
  /// 材料列表的订阅：材料、页码与目标任一被写入之后由数据层整份重读。
  ///
  /// 导入、加页、更正与从详情返回之后不再由页面重读，刷新按钮与切回材料页签
  /// 只是换一条新流（ADR-0014）。
  Stream<List<Material>>? _stream;
  bool _started = false;
  bool _importingWord = false;
  bool _importingPaste = false;

  /// 读取失败时就地说明；有内容时仍显示上一次读到的列表。
  String? _notice;

  /// 材料查找：输入框与查找状态。查找是本地查询，不调用模型；查询变化后只
  /// 显示最后一次请求的结果，翻页按材料标识去重。
  final TextEditingController _searchField = TextEditingController();
  final FocusNode _searchFocus = FocusNode();
  final SearchState<MaterialMatch> _matches = SearchState<MaterialMatch>(
    key: (match) => match.material.id,
  );
  String _appliedQuery = '';
  String? _searchNotice;

  @override
  void initState() {
    super.initState();
    _matches.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 没显示的页签不提前读取；等这一栏第一次建出来再订阅。
    if (_started) return;
    _started = true;
    _stream = _createStream();
  }

  Stream<List<Material>> _createStream() =>
      AppScope.of(context).library.material.watchList();

  /// 重新订阅材料列表；记录页的刷新按钮与切回材料页签都走这里。
  ///
  /// 方法名与原来一致，记录页仍按 `reload()` 调用，实现改成换一条新流。
  void reload() {
    if (!mounted) return;
    setState(() {
      _notice = null;
      _stream = _createStream();
    });
  }

  void _reportReadFailure(Object error, StackTrace stack) {
    if (!mounted) return;
    final message = describeFailure(
      context,
      error,
      stack,
      action: '读取材料列表',
      kind: 'materials_read',
      kept: '已有的材料没有改动',
      next: '可以点重试再读一次',
    );
    setState(() => _notice = message);
  }

  void _clearNotice() {
    if (_notice == null) return;
    setState(() => _notice = null);
  }

  @override
  void dispose() {
    _matches.removeListener(_onSearchChanged);
    _matches.dispose();
    _searchField.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) setState(() {});
  }

  /// 输入停下之后再查一次，免得每敲一个字都读一遍库。
  void _onQueryChanged(String text) {
    // 清除按钮跟着输入框里的字出现，不等这一次查找返回；记录页也据此收起页签。
    setState(() => _appliedQuery = text.trim());
    onQueryChanged?.call();
    _searchNotice = null;
    final query = _appliedQuery;
    _matches.onQueryChanged(
      active: query.isNotEmpty,
      fetch: _pageFetcher(query),
    );
  }

  /// 按一个查询取一页：服务直接返回共用的分页结果，失败说明在这里生成。
  SearchPage<MaterialMatch> _pageFetcher(String query) {
    return (offset) async {
      final loadingMore = _matches.loadingMore;
      try {
        return await AppScope.of(context).library.materialSearch
            .searchPage(query, offset: offset, pageSize: kSearchPageSize);
      } catch (error, stack) {
        if (mounted && query == _appliedQuery) {
          _searchNotice = describeFailure(
            context,
            error,
            stack,
            action: loadingMore ? '继续读取材料查找结果' : '查找材料',
            kind: loadingMore ? 'material_search_page' : 'material_search',
            kept: loadingMore ? '已经显示的结果没有改动' : '已经显示的材料没有改动',
            next: loadingMore ? '可以再点一次“加载更多结果”' : '可以再查一次',
          );
        }
        rethrow;
      }
    };
  }

  /// 立即按当前条件重取第一页：提交、清除与重试都走这里。
  void _search(String text) {
    final query = text.trim();
    setState(() => _appliedQuery = query);
    onQueryChanged?.call();
    _searchNotice = null;
    unawaited(
      _matches.refresh(active: query.isNotEmpty, fetch: _pageFetcher(query)),
    );
  }

  /// 继续向后取一页命中；排序与去重已经在前一页完成，这里只追加。
  Future<void> _loadMore() async {
    _searchNotice = null;
    await _matches.loadMore();
  }

  /// 清空查询，回到原来的材料列表。
  void _clearSearch() {
    _searchField.clear();
    _search('');
  }

  /// 查询词一变就告诉记录页：有词时记录页收起页签，把整块让给查找结果。
  VoidCallback? get onQueryChanged => widget.onQueryChanged;

  /// 记录页顶上那条搜索框在材料页签上的写法：就地输入与过滤，不再另开一页；
  /// 切换页签时记录页把焦点交给它，键盘跟着切过去。
  ///
  /// 学习记录与材料共用记录页的同一个搜索框，材料页里不再放第二条。
  Widget searchField() {
    return forui.FTextField(
      key: const ValueKey('materials-search-entry'),
      focusNode: _searchFocus,
      control: .managed(
        controller: _searchField,
        onChange: (value) => _onQueryChanged(value.text),
      ),
      textInputAction: TextInputAction.search,
      onSubmit: _search,
      hint: '按标题、来源或页标签查找材料',
      prefixBuilder: (context, style, variants) =>
          forui.FTextField.prefixIconBuilder(
            context,
            style,
            variants,
            const Icon(FLucideIcons.search, size: 16),
          ),
      suffixBuilder: (_, style, _) => _searchField.text.isEmpty
          ? const SizedBox.shrink()
          : ZhixinIconButton(
              tooltip: '清除查询',
              onPressed: _clearSearch,
              icon: FLucideIcons.x,
              size: forui.FButtonSizeVariant.sm,
              style: style.clearButtonStyle,
            ),
    );
  }

  /// 打开导入对话框之前读一次目标列表；归属选项只在打开对话框时用得到。
  Future<List<({String id, String title, bool active})>?> _loadGoals() async {
    try {
      final goals = await AppScope.of(context).study.plan.goals();
      return [
        for (final goal in goals)
          (id: goal.id, title: goal.title, active: goal.active),
      ];
    } catch (error, stack) {
      if (!mounted) return null;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '读取目标列表',
        kind: 'materials_goals',
        kept: '材料没有改动',
        next: '可以再试一次',
      );
      showToast(context, message);
      return null;
    }
  }

  /// 从节标题发起导入：按材料页自己的流程选择粘贴原文或 Word 文件，导入成功
  /// 之后打开新的一份。
  Future<void> _importFromHeading({required bool word}) async {
    if (word) {
      await _importWord();
    } else {
      await _import();
    }
  }

  Future<void> _import() async {
    await _importPaste(AppScope.of(context));
  }

  Future<void> _importPaste(AppScopeState scope) async {
    final goals = await _loadGoals();
    if (goals == null || !mounted) return;
    final drafts = await showZhixinDialog<List<_MaterialDraft>>(
      context: context,
      builder: (_) => _ImportMaterialDialog(goals: goals),
    );
    if (drafts == null || drafts.isEmpty || !mounted) return;
    // 进度只在真正写入时出现；对话框还开着时页面停在原样，不在后面转圈。
    setState(() => _importingPaste = true);
    try {
      final first = drafts.first;
      final id = await scope.library.material.importMaterial(
        title: first.title,
        kind: first.kind,
        sourceRef: first.sourceRef,
        goalId: first.goalId,
        pages: [
          for (final draft in drafts)
            (pageNo: draft.pageNo, content: draft.content, label: draft.label),
        ],
      );
      await _openImportedMaterial(id);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '导入材料',
        kind: 'materials_import',
        kept: '材料没有写入',
        next: '可以检查内容后重试',
      );
      showToast(context, message);
    } finally {
      if (mounted) setState(() => _importingPaste = false);
    }
  }

  Future<void> _importWord() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    final expectedEpoch = service.dataEpoch;
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择 Word 文件',
        type: FileType.custom,
        allowedExtensions: const ['docx'],
      );
      if (file == null || !mounted) return;
      final document = await DocxImport.read(
        file.name,
        file.readAsByteStream(),
      );
      if (!mounted) return;
      final goals = await _loadGoals();
      if (goals == null || !mounted) return;
      final selection = await showDocxReview(
        context,
        document: document,
        goals: goals,
      );
      if (selection == null || !mounted) return;
      // 选完文件、确认片段之后才写入，进度只覆盖写入这一段。
      setState(() => _importingWord = true);
      final id = await service.importDocx(
        document: document,
        title: selection.title,
        goalId: selection.goalId,
        expectedEpoch: expectedEpoch,
      );
      await _openImportedMaterial(id);
    } catch (error, stack) {
      if (!mounted) return;
      final message = error is FormatException
          ? error.message
          : describeFailure(
              context,
              error,
              stack,
              action: '导入 Word 材料',
              kind: 'docx_import',
              kept: '已有材料未受影响',
              next: '可以重新选择文件后再试',
            );
      showToast(context, message);
    } finally {
      if (mounted) setState(() => _importingWord = false);
    }
  }

  /// 打开刚导入的材料；列表由订阅刷新，返回之后不再重读。
  Future<void> _openImportedMaterial(String id) async {
    if (!mounted) return;
    await openMaterial(context, id);
  }

  /// 材料页签的节标题：右侧的“导入材料”与安排页的“新建”同一种写法，导入入口
  /// 只放在这一处，空态里不再放按钮。
  Widget _heading(ZhixinTheme theme, {required bool canImport}) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: theme.space.page),
      child: SectionHeading(
        first: true,
        title: recordsTabMaterials,
        subtitle: '按页保存原文，可以查找、引用与建立系统学习',
        action: ZhixinMenu(
          semanticsLabel: '导入材料',
          items: [
            ZhixinMenuItem(
              label: '粘贴原文',
              onSelected: () => _importFromHeading(word: false),
            ),
            ZhixinMenuItem(
              label: '从 Word 导入',
              onSelected: () => _importFromHeading(word: true),
            ),
          ],
          triggerBuilder: (context, controller) => SectionLink(
            label: '导入材料',
            icon: FLucideIcons.upload,
            onPressed: canImport ? controller.toggle : null,
          ),
        ),
      ),
    );
  }

  Future<void> _changeGoal(Material material) async {
    final scope = AppScope.of(context);
    final List<LearningGoal> goals;
    try {
      goals = await scope.study.plan.goals();
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '读取目标列表',
          kind: 'materials_goals',
          kept: '材料的归属没有改动',
          next: '可以再试一次',
        ),
      );
      return;
    }
    if (!mounted) return;
    final choice = await showGoalChoice(
      context,
      goals: goals,
      initialGoalId: material.goalId,
      title: '这份材料属于哪个目标',
      note: '可选择目标，也可将材料用于独立讨论。',
    );
    if (choice == null || !mounted) return;
    try {
      final result = await scope.library.material.setGoal(
        material.id,
        choice.goalId,
      );
      if (!mounted) return;
      if (!result.changed) {
        showToast(context, result.skippedReason ?? '归属没有变化。');
        return;
      }
      final label = choice.goalId == null
          ? goalUnassigned
          : goals.where((g) => g.id == choice.goalId).firstOrNull?.title ??
                goalUnassigned;
      showToast(context, '已改为「$label」');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '调整这份材料的归属',
          kind: 'material_set_goal',
          kept: '材料的归属没有改动',
          next: '可以再试一次',
        ),
      );
    }
  }

  /// 一条材料：左侧类型图标，标题下用标签写清类型、出处与页数，与学习记录、
  /// 事项的列表行同一套写法；行尾的菜单放低频的“添加一页”。
  Widget _materialTile(ZhixinTheme theme, Material material) {
    final subtitle = [
      material.kindLabel,
      ?material.sourceRef,
      '${material.pageCount} ${material.isDocx ? '个片段' : '页'}',
    ].join(' · ');
    return Padding(
      padding: EdgeInsets.only(top: theme.space.tight),
      child: ZhixinInteractiveRow(
        rowKey: ValueKey('material-row-${material.id}'),
        previewTitle: material.title,
        previewSubtitle: subtitle,
        leadingSwipe: ZhixinSwipeAction(
          label: '系统学习',
          icon: FLucideIcons.route,
          onTriggered: () => showStudyPlanSetup(context, material: material),
        ),
        trailingSwipe: ZhixinSwipeAction(
          label: '改归属',
          icon: FLucideIcons.folderInput,
          backgroundColor: theme.colors.onSurfaceVariant,
          onTriggered: () => _changeGoal(material),
        ),
        contextActions: [
          ZhixinContextAction(
            label: '打开材料',
            icon: FLucideIcons.bookOpen,
            onSelected: () => openMaterial(context, material.id),
          ),
          ZhixinContextAction(
            label: '系统学习',
            icon: FLucideIcons.route,
            onSelected: () => showStudyPlanSetup(context, material: material),
          ),
          ZhixinContextAction(
            label: '改归属',
            icon: FLucideIcons.folderInput,
            onSelected: () => _changeGoal(material),
          ),
          if (!material.isDocx)
            ZhixinContextAction(
              label: '添加一页',
              icon: FLucideIcons.filePlus,
              onSelected: () => addMaterialPage(context, material),
            ),
        ],
        child: forui.FTile(
          prefix: const LeadingIcon(FLucideIcons.bookOpen, tone: TagTone.muted),
          title: ZhixinHero(
            tag: ZhixinHeroTags.materialTitle(material.id),
            child: Text(
              material.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(height: theme.space.xs),
              TagRow(
                children: [
                  StatusTag(material.kindLabel),
                  if (material.sourceRef case final source?)
                    StatusTag(source, icon: FLucideIcons.bookmark),
                  StatusTag(
                    '${material.pageCount} ${material.isDocx ? '个片段' : '页'}',
                  ),
                ],
              ),
            ],
          ),
          suffix: material.isDocx
              ? null
              : moreMenu(
                  items: [
                    ZhixinMenuItem(
                      label: '添加一页',
                      onSelected: () => addMaterialPage(context, material),
                    ),
                  ],
                ),
          onPress: () => openMaterial(context, material.id),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return LiveView<List<Material>>(
      stream: _stream,
      onError: _reportReadFailure,
      onData: (_) => _clearNotice(),
      builder: (context, materials, loading) {
        final list = materials ?? const <Material>[];
        final canImport = !loading && !_importingWord && !_importingPaste;
        final showResults =
            _appliedQuery.isNotEmpty || _matches.phase != SearchPhase.idle;
        return Column(
          children: [
            _heading(theme, canImport: canImport),
            if (_importingWord || _importingPaste) const forui.FProgress(),
            if (_matches.isLoading) const forui.FProgress(),
            if (_notice != null)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: theme.space.page),
                child: InlineNotice(message: _notice!, onRetry: reload),
              ),
            if (_searchNotice != null)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: theme.space.page),
                child: InlineNotice(
                  message: _searchNotice!,
                  onRetry: () => _search(
                    _appliedQuery.isEmpty ? _searchField.text : _appliedQuery,
                  ),
                ),
              ),
            Expanded(
              child: FadeIn(
                trigger: (
                  showResults,
                  showResults ? _matches.page == null : loading,
                ),
                playOnInit: false,
                child: showResults
                    ? _searchArea(theme)
                    : loading
                    ? SingleChildScrollView(
                        child: ListSkeleton(
                          rows: 3,
                          padding: theme.space.pageInsets(top: theme.space.xs),
                        ),
                      )
                    : list.isEmpty
                    ? SingleChildScrollView(
                        padding: theme.space.pageInsets(top: theme.space.xs),
                        child: EmptyCard(
                          icon: FLucideIcons.bookOpenText,
                          title: '还没有材料',
                          description: '粘贴原文或选择 .docx 文件，之后可以搜索材料、引用原文或建立学习计划。',
                        ),
                      )
                    : ListView.builder(
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: theme.space.pageInsets(
                          top: theme.space.xs,
                          bottom:
                              theme.space.page +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        itemCount: list.length,
                        itemBuilder: (context, index) =>
                            _materialTile(theme, list[index]),
                      ),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 查找结果：命中的材料按列表顺序排列，写清命中原因与片段，底部继续加载。
  Widget _searchArea(ZhixinTheme theme) {
    final page = _matches.page;
    if (page == null) {
      return SingleChildScrollView(
        child: ListSkeleton(
          rows: 3,
          padding: theme.space.pageInsets(top: theme.space.xs),
        ),
      );
    }
    if (page.isEmpty) {
      return SingleChildScrollView(
        padding: theme.space.pageInsets(top: theme.space.xs),
        child: EmptyCard(
          icon: FLucideIcons.searchX,
          title: '没有找到「$_appliedQuery」',
          description: '可以换一个标题、来源、页标签或正文片段再试。',
          action: forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: _clearSearch,
            child: const Text('清除查询'),
          ),
        ),
      );
    }
    final showEnd = !page.hasMore && page.length >= kSearchPageSize;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: theme.space.pageInsets(
        top: theme.space.xs,
        bottom: theme.space.page + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        for (final match in page.items) _searchResultTile(theme, match),
        if (page.hasMore)
          LoadMoreFooter(
            label: '加载更多结果',
            loading: _matches.loadingMore,
            onPressed: _loadMore,
          )
        else if (showEnd)
          Padding(
            padding: EdgeInsets.only(top: theme.space.md),
            child: Center(child: Text('已经到最后一条', style: theme.text.bodySmall)),
          ),
      ],
    );
  }

  /// 一条查找命中；页内命中打开详情时直接落到那一页。标签与普通材料行同一套，
  /// 命中原因排在最前。
  Widget _searchResultTile(ZhixinTheme theme, MaterialMatch match) {
    final material = match.material;
    final snippet = match.snippet;
    void openHit() => openMaterial(
      context,
      material.id,
      pageFrom: match.pageNo,
      pageTo: match.pageNo,
      stepTitle: match.pageNo == null ? null : '查找命中的原文',
    );
    return Padding(
      padding: EdgeInsets.only(top: theme.space.tight),
      child: ZhixinInteractiveRow(
        rowKey: ValueKey('material-search-row-${material.id}'),
        previewTitle: material.title,
        previewSubtitle: snippet ?? match.reason,
        leadingSwipe: ZhixinSwipeAction(
          label: '打开原文',
          icon: FLucideIcons.bookOpen,
          onTriggered: openHit,
        ),
        trailingSwipe: ZhixinSwipeAction(
          label: '改归属',
          icon: FLucideIcons.folderInput,
          backgroundColor: theme.colors.onSurfaceVariant,
          onTriggered: () => _changeGoal(material),
        ),
        contextActions: [
          ZhixinContextAction(
            label: '打开原文',
            icon: FLucideIcons.bookOpen,
            onSelected: openHit,
          ),
          ZhixinContextAction(
            label: '系统学习',
            icon: FLucideIcons.route,
            onSelected: () => showStudyPlanSetup(context, material: material),
          ),
          ZhixinContextAction(
            label: '改归属',
            icon: FLucideIcons.folderInput,
            onSelected: () => _changeGoal(material),
          ),
        ],
        child: forui.FTile(
          prefix: const LeadingIcon(FLucideIcons.bookOpen, tone: TagTone.muted),
          title: ZhixinHero(
            tag: ZhixinHeroTags.materialTitle(material.id),
            child: Text(
              material.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TagRow(
                children: [
                  StatusTag(match.reason, tone: TagTone.accent),
                  StatusTag(material.kindLabel),
                  if (material.sourceRef case final source?)
                    StatusTag(source, icon: FLucideIcons.bookmark),
                  StatusTag(
                    '${material.pageCount} ${material.isDocx ? '个片段' : '页'}',
                  ),
                ],
              ),
              SizedBox(height: theme.space.xs),
              if (snippet != null && snippet.isNotEmpty)
                Text(
                  snippet,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurface,
                  ),
                ),
            ],
          ),
          suffix: const Icon(FLucideIcons.chevronRight),
          onPress: openHit,
        ),
      ),
    );
  }
}

class _MaterialDraft {
  const _MaterialDraft({
    required this.title,
    required this.kind,
    required this.pageNo,
    required this.content,
    this.sourceRef,
    this.label,
    this.goalId,
  });

  final String title;
  final MaterialKind kind;
  final int pageNo;
  final String content;
  final String? sourceRef;
  final String? label;
  final String? goalId;
}

class _PageDraft {
  const _PageDraft({required this.pageNo, required this.content, this.label});

  final int pageNo;
  final String content;
  final String? label;
}

/// 表单字段的错误就地写红字：错误属于这一项，移到别处用户看不出哪项没通过。
Widget _fieldError(ZhixinTheme theme, String message) {
  return Padding(
    padding: EdgeInsets.only(top: theme.space.xs),
    child: Align(
      alignment: Alignment.centerLeft,
      child: Text(
        message,
        style: theme.text.bodySmall.copyWith(color: theme.colors.error),
      ),
    ),
  );
}

/// 导入一份材料：标题、类型、出处与第一页；也可以先只建材料。
class _ImportMaterialDialog extends StatefulWidget {
  const _ImportMaterialDialog({required this.goals});

  final List<({String id, String title, bool active})> goals;

  @override
  State<_ImportMaterialDialog> createState() => _ImportMaterialDialogState();
}

class _ImportMaterialDialogState extends State<_ImportMaterialDialog> {
  final _title = TextEditingController();
  final _source = TextEditingController();
  final _pageNo = TextEditingController(text: '1');
  final _label = TextEditingController();
  final _content = TextEditingController();
  MaterialKind _kind = MaterialKind.slides;
  GoalChoice _goal = GoalChoice.unassigned;
  String? _titleError;
  String? _contentError;

  @override
  void dispose() {
    _title.dispose();
    _source.dispose();
    _pageNo.dispose();
    _label.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    final title = _title.text.trim();
    final content = _content.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '填一个材料名称再保存。' : null;
      _contentError = content.isEmpty ? '粘贴至少一页原文后保存。' : null;
    });
    if (_titleError != null || _contentError != null) return;
    final pageNo = int.tryParse(_pageNo.text.trim()) ?? 1;
    Navigator.of(context).pop([
      _MaterialDraft(
        title: title,
        kind: _kind,
        pageNo: pageNo <= 0 ? 1 : pageNo,
        content: content,
        sourceRef: nullableText(_source.text),
        label: nullableText(_label.text),
        goalId: _goal.goalId,
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: const Text('导入材料'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) {
                if (_titleError != null) setState(() => _titleError = null);
              },
            ),
            label: const Text('材料名称'),
            hint: '概率论第 12 讲课件',
          ),
          if (_titleError != null) _fieldError(theme, _titleError!),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<MaterialKind>(
            value: _kind,
            label: '类型',
            options: {
              for (final kind in MaterialKind.values)
                if (kind != MaterialKind.unknown) kind: kind.label,
            },
            onChange: (value) =>
                setState(() => _kind = value ?? MaterialKind.slides),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(controller: _source),
            label: const Text('出处（可选）'),
            hint: '教材第 8 章，或文件与页码说明',
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<GoalChoice>(
            value: _goal,
            label: goalSelectLabel,
            options: goalChoiceOptionsFrom(widget.goals),
            onChange: (value) =>
                setState(() => _goal = value ?? GoalChoice.unassigned),
          ),
          SizedBox(height: theme.space.gap),
          Row(
            children: [
              SizedBox(
                width: 80,
                child: forui.FTextField(
                  control: .managed(controller: _pageNo),
                  keyboardType: TextInputType.number,
                  label: const Text('页码'),
                ),
              ),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: forui.FTextField(
                  control: .managed(controller: _label),
                  label: const Text('章节或标题（可选）'),
                ),
              ),
            ],
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _content,
              onChange: (_) {
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
              },
            ),
            minLines: 4,
            maxLines: 10,
            label: const Text('页面原文'),
            hint: '先粘贴当前问题涉及的那一页，其他内容再逐步补充。',
          ),
          if (_contentError != null) _fieldError(theme, _contentError!),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}

class _PageDialog extends StatefulWidget {
  const _PageDialog({required this.material, required this.pageNumbers});

  final Material material;

  /// 这份材料已有的页码；添加时遇到它们就停在这里，不改写原文。
  final Set<int> pageNumbers;

  @override
  State<_PageDialog> createState() => _PageDialogState();
}

class _PageDialogState extends State<_PageDialog> {
  final _pageNo = TextEditingController();
  final _label = TextEditingController();
  final _content = TextEditingController();
  String? _pageNoError;
  String? _contentError;

  @override
  void initState() {
    super.initState();
    _pageNo.text = '${widget.material.pageCount + 1}';
  }

  @override
  void dispose() {
    _pageNo.dispose();
    _label.dispose();
    _content.dispose();
    super.dispose();
  }

  void _save() {
    final content = _content.text.trim();
    final pageNo = int.tryParse(_pageNo.text.trim()) ?? 0;
    setState(() {
      _contentError = content.isEmpty ? '粘贴这一页的原文再保存。' : null;
      if (pageNo <= 0) {
        _pageNoError = '页码从 1 开始。';
      } else if (widget.pageNumbers.contains(pageNo)) {
        _pageNoError = '第 $pageNo 页已有原文。要改这一页，请取消后到材料详情点「更正这一页」。';
      } else {
        _pageNoError = null;
      }
    });
    if (_pageNoError != null || _contentError != null) return;
    Navigator.of(context).pop(
      _PageDraft(
        pageNo: pageNo,
        content: content,
        label: nullableText(_label.text),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text('给《${widget.material.title}》加一页'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              SizedBox(
                width: 80,
                child: forui.FTextField(
                  control: .managed(
                    controller: _pageNo,
                    onChange: (_) {
                      if (_pageNoError != null) {
                        setState(() => _pageNoError = null);
                      }
                    },
                  ),
                  keyboardType: TextInputType.number,
                  label: const Text('页码'),
                ),
              ),
              SizedBox(width: theme.space.sm),
              Expanded(
                child: forui.FTextField(
                  control: .managed(controller: _label),
                  label: const Text('章节或标题（可选）'),
                ),
              ),
            ],
          ),
          // 页码错误属于这一项，就写在字段下方，不挪到 InlineNotice。
          if (_pageNoError != null) _fieldError(theme, _pageNoError!),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _content,
              onChange: (_) {
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
              },
            ),
            minLines: 4,
            maxLines: 10,
            label: const Text('页面原文'),
          ),
          if (_contentError != null) _fieldError(theme, _contentError!),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _save,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
