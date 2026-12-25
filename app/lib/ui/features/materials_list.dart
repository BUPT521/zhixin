import 'package:file_picker/file_picker.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material, MaterialPage;

import '../../domain/models/user_format_exception.dart';
import '../../app_scope.dart';
import '../../application/docx_import.dart';
import '../../application/pdf_import.dart';
import '../../application/pptx_import.dart';
import '../../application/user_failure.dart';
import '../../domain/models/material.dart';
import '../../domain/rules/text.dart';
import '../shared/copy.dart';
import 'docx_review_dialog.dart';
import '../shared/failure_feedback.dart';
import '../shared/goal_picker.dart';
import 'tag_picker.dart';
import '../shared/live_view.dart';
import '../shared/undo_feedback.dart';
import 'navigation.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_list_actions.dart';
import '../design/zhixin_menu.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_toast.dart';

/// 删除材料：材料与页码一起进入回收站，提示条提供撤销。
Future<bool> deleteLibraryMaterial(
  BuildContext context,
  Material material,
) async {
  final confirmed = await confirmZhixin(
    context: context,
    title: '删除「${material.title}」',
    content: const Text('将移入回收站保留 14 天，可在“我的 → 回收站”还原。'),
    confirmLabel: '删除',
    destructive: true,
  );
  if (!confirmed || !context.mounted) return false;
  try {
    final result = await AppScope.of(context).library.material
        .delete(material.id);
    if (!context.mounted) return false;
    final receiptId = result.receiptId;
    if (receiptId != null) {
      showUndoToast(context, '已把材料移入回收站', receiptId);
    } else {
      showToast(context, result.skippedReason ?? '这份材料已经删除');
    }
    return true;
  } catch (error, stack) {
    if (!context.mounted) return false;
    showFailureToast(
      context,
      error,
      stack,
      action: '删除这份材料',
      kind: 'material_delete',
    );
    return false;
  }
}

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
      next: retryNext,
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
      next: retryNext,
    );
    showToast(context, message);
  }
}

/// 改一份材料的标签：多选、写入并留回执；列表行与详情页共用这一条。
///
/// 两处原先各写一遍同样的读取、选择与写入，诊断分类和保留说明已经分叉；现在只
/// 留一处，失败时两处给同一句说明，标签保持修改前的选择。
Future<void> changeMaterialGoal(
  BuildContext context,
  Material material, {
  VoidCallback? onChanged,
}) async {
  final scope = AppScope.of(context);
  final picked = await showTagPickerFor(
    context,
    selected: material.tags,
    title: '这份材料的标签',
  );
  if (picked == null || !context.mounted) return;
  final before = {for (final tag in material.tags) tag.id};
  final after = {for (final tag in picked) tag.id};
  if (before.length == after.length && before.containsAll(after)) return;
  try {
    final result = await scope.library.material.setTags(material.id, picked);
    if (!context.mounted) return;
    if (!result.changed) {
      showToast(context, result.skippedReason ?? '标签没有变化');
      return;
    }
    final receiptId = result.receiptId;
    if (receiptId == null) {
      showToast(context, '已更新材料标签');
    } else {
      showUndoToast(context, '已更新材料标签', receiptId, onUndone: onChanged);
    }
    onChanged?.call();
  } catch (error, stack) {
    if (!context.mounted) return;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '调整这份材料的标签',
        kind: 'material_set_tags',
        next: retryNext,
      ),
    );
  }
}

/// 记录页的材料分组：按材料查看页码，导入新的一份或补充一页。
class MaterialList extends StatefulWidget {
  const MaterialList({super.key, this.controller});

  /// 材料页签的滚动控制器，由记录页交给 [TabScaffold]；为空时列表跟随所在页
  /// 面的主滚动控制器。
  final ScrollController? controller;

  @override
  State<MaterialList> createState() => MaterialListState();
}

class MaterialListState extends State<MaterialList>
    with FailureReporting<MaterialList> {
  /// 材料列表的订阅：材料、页码与标签任一被写入之后由数据层整份重读。
  ///
  /// 导入、加页、更正与从详情返回之后不再由页面重读，刷新按钮与切回材料页签
  /// 只是换一条新流（ADR-0014）。
  Stream<List<Material>>? _stream;
  bool _started = false;
  bool _importingDocument = false;
  bool _importingPaste = false;

  /// 读取失败时就地说明；有内容时仍显示上一次读到的列表。
  String? _notice;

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

  /// 换一条新流重新订阅材料列表；首读失败之后就地点重试走这里。
  ///
  /// 切回材料页签不再调用它：页签常驻，列表按写入推送更新。
  void reload() {
    if (!mounted) return;
    setState(() {
      _notice = null;
      _stream = _createStream();
    });
  }

  void _reportReadFailure(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取材料列表',
    kind: 'materials_read',
    next: retryInline,
    show: (message) => _notice = message,
  );

  void _clearNotice() => clearNotice(_notice, () => _notice = null);

  /// 打开导入对话框之前读一次标签列表；归属选项只在打开对话框时用得到。
  Future<List<({String id, String title, bool active})>?> _loadGoals() =>
      loadMaterialGoalChoices(context);

  Future<void> _importPdf() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: '选择 PDF 文件',
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
      );
      if (picked == null || !mounted) return;
      final size = await picked.length();
      if (!mounted) return;
      if (size != null && size > maxPdfBytes) {
        showToast(context, 'PDF 文件超过 512 MB 限制');
        return;
      }

      if (!mounted) return;
      final goals = await scope.study.plan.goals();
      if (!mounted) return;
      final choice = await showGoalChoice(
        context,
        goals: goals,
        title: '这份 PDF 属于哪个标签',
        note: '将在本机逐页提取文本，不上传、不扣积分；扫描页保留为空。',
      );
      if (choice == null || !mounted) return;
      final task = PdfImportTask();
      showActionToast(
        context,
        '正在本机解析 PDF…',
        label: '取消',
        onPressed: task.cancel,
      );
      setState(() => _importingDocument = true);
      final parsed = await service.importPdf(
        fileName: picked.name,
        stream: picked.readAsByteStream(),
        goalId: choice.goalId,
        expectedEpoch: service.dataEpoch,
        task: task,
      );
      if (!mounted) return;
      showToast(context, '已导入 ${parsed.pageCount} 页 PDF');
      await _openImportedMaterial(parsed.materialId);
    } on UserFailure catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on PdfImportCancelled {
      if (!mounted) return;
      showToast(context, '已取消 PDF 导入');
    } on UserFormatException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '导入 PDF 材料',
          kind: 'materials_import_pdf',
          next: '请检查文件完整性后重试',
        ),
      );
    } finally {
      if (mounted) setState(() => _importingDocument = false);
    }
  }

  /// 从节标题发起导入：支持粘贴原文、Word 或 PDF 文件，导入成功之后打开新的一份。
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
            (
              pageNo: draft.pageNo,
              content: draft.content,
              label: draft.label,
              imageHash: null,
              semanticBlocks: null,
            ),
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
      setState(() => _importingDocument = true);
      final id = await service.importDocx(
        document: document,
        title: selection.title,
        goalId: selection.goalId,
        expectedEpoch: expectedEpoch,
      );
      await _openImportedMaterial(id);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(context, describeDocxImportFailure(context, error, stack));
    } finally {
      if (mounted) setState(() => _importingDocument = false);
    }
  }

  Future<void> _importPptx() async {
    final scope = AppScope.of(context);
    final service = scope.library.material;
    final expectedEpoch = service.dataEpoch;
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: '选择 PPT 文件',
        type: FileType.custom,
        allowedExtensions: const ['pptx'],
      );
      if (picked == null || !mounted) return;
      final size = await picked.length();
      if (!mounted) return;
      if (size != null && size > maxPptxBytes) {
        showToast(context, 'PPT 文件超过 16 MB');
        return;
      }
      final document = await PptxImport.read(
        picked.name,
        picked.readAsByteStream(),
      );
      if (!mounted) return;
      final goals = await scope.study.plan.goals();
      if (!mounted) return;
      final choice = await showGoalChoice(
        context,
        goals: goals,
        title: '这份 PPT 属于哪个标签',
        note: '每张幻灯片算一页，在本机提取正文、表格与备注。',
      );
      if (choice == null || !mounted) return;
      setState(() => _importingDocument = true);
      final title = picked.name
          .replaceAll(RegExp(r'\.pptx$', caseSensitive: false), '')
          .trim();
      final id = await service.importPptx(
        document: document,
        title: title.isEmpty ? 'PPT 演示文稿' : title,
        goalId: choice.goalId,
        expectedEpoch: expectedEpoch,
      );
      if (!mounted) return;
      showToast(context, '已导入 ${document.pages.length} 页 PPT');
      await _openImportedMaterial(id);
    } on UserFailure catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } on UserFormatException catch (error) {
      if (!mounted) return;
      showToast(context, error.message);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '导入 PPT 材料',
          kind: 'materials_import_pptx',
          next: '请检查文件后重试',
        ),
      );
    } finally {
      if (mounted) setState(() => _importingDocument = false);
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
            ZhixinMenuItem(label: '从 PDF 导入', onSelected: _importPdf),
            ZhixinMenuItem(label: '从 PPT 导入', onSelected: _importPptx),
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

  /// 一条材料：左侧类型图标，标题下用标签写清类型、出处与页数，与学习记录、
  /// 事项的列表行同一套写法；行尾的菜单放低频的“添加一页”。
  Widget _materialTile(Material material) {
    final isDocx = material.sourceKind == MaterialSourceKind.docx;
    final unit = isDocx ? '个片段' : '页';
    final subtitle = [
      material.kindLabel,
      ?material.sourceFileName,
      '${material.pageCount} $unit',
    ].join(' · ');
    return ZhixinInteractiveRow(
      rowKey: ValueKey('material-row-${material.id}'),
      previewTitle: material.title,
      previewSubtitle: subtitle,
      clipRadius: BorderRadius.zero,
      leadingSwipe: ZhixinSwipeAction(
        label: '打开材料',
        icon: FLucideIcons.bookOpen,
        onTriggered: () => openMaterial(context, material.id),
      ),
      trailingSwipe: ZhixinSwipeAction(
        label: '改标签',
        icon: FLucideIcons.folderInput,
        backgroundColor: context.zhixin.colors.onSurfaceVariant,
        onTriggered: () => changeMaterialGoal(context, material),
      ),
      contextActions: [
        ZhixinContextAction(
          label: '打开材料',
          icon: FLucideIcons.bookOpen,
          onSelected: () => openMaterial(context, material.id),
        ),
        ZhixinContextAction(
          label: '改标签',
          icon: FLucideIcons.folderInput,
          onSelected: () => changeMaterialGoal(context, material),
        ),
        if (!isDocx)
          ZhixinContextAction(
            label: '添加一页',
            icon: FLucideIcons.filePlus,
            onSelected: () => addMaterialPage(context, material),
          ),
      ],
      child: GroupRow(
        leading: const LeadingIcon(FLucideIcons.bookOpen, tone: TagTone.muted),
        title: material.title,
        titleWidget: ZhixinHero(
          tag: ZhixinHeroTags.materialTitle(material.id),
          child: Text(
            material.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        subtitleWidget: TagRow(
          children: [
            StatusTag(material.kindLabel, animated: false),
            if (material.sourceFileName case final source?)
              StatusTag(source, icon: FLucideIcons.bookmark, animated: false),
            StatusTag('${material.pageCount} $unit'),
            for (final tag in material.tags.take(2))
              StatusTag(tag.title, icon: FLucideIcons.tag, animated: false),
            if (material.tags.length > 2)
              StatusTag('等 ${material.tags.length} 个', animated: false),
          ],
        ),
        suffix: isDocx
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
        final canImport = !loading && !_importingDocument && !_importingPaste;
        return Column(
          children: [
            _heading(theme, canImport: canImport),
            BusyLine(visible: _importingDocument || _importingPaste),
            if (_notice != null)
              Padding(
                padding: EdgeInsets.symmetric(horizontal: theme.space.page),
                child: InlineNotice(message: _notice!, onRetry: reload),
              ),
            Expanded(
              child: FadeIn(
                trigger: (loading, list.isEmpty),
                playOnInit: false,
                child: loading && _notice != null
                    ? const SizedBox.shrink()
                    : loading
                    ? SingleChildScrollView(
                        child: DelayedListSkeleton(
                          rows: 3,
                          padding: theme.space.pageInsets(
                            top: theme.space.xs,
                            bottom:
                                theme.space.page +
                                MediaQuery.paddingOf(context).bottom,
                          ),
                        ),
                      )
                    : list.isEmpty
                    ? SingleChildScrollView(
                        padding: theme.space.pageInsets(
                          top: theme.space.xs,
                          bottom:
                              theme.space.page +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        child: EmptyCard(
                          icon: FLucideIcons.bookOpenText,
                          title: '还没有材料',
                          description: '导入粘贴文本、Word、PDF 或 PPT。',
                        ),
                      )
                    : ListView.builder(
                        controller: widget.controller,
                        keyboardDismissBehavior:
                            ScrollViewKeyboardDismissBehavior.onDrag,
                        padding: theme.space.pageInsets(
                          top: theme.space.xs,
                          bottom:
                              theme.space.page +
                              MediaQuery.paddingOf(context).bottom,
                        ),
                        itemCount: list.length,
                        itemBuilder: (context, index) => GroupCardSlice(
                          index: index,
                          count: list.length,
                          dividerIndent: LeadingIcon.indentOf(context),
                          child: _materialTile(list[index]),
                        ),
                      ),
              ),
            ),
          ],
        );
      },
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
  final MaterialSourceKind kind;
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
  MaterialSourceKind _kind = MaterialSourceKind.text;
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
            label: ZhixinFieldLabel('材料名称', error: _titleError),
            hint: '概率论第 12 讲课件',
            error: fieldErrorMarker(_titleError),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinSelect<MaterialSourceKind>(
            value: _kind,
            label: '类型',
            options: const {
              MaterialSourceKind.text: '纯文本',
              MaterialSourceKind.markdown: 'Markdown',
              MaterialSourceKind.manual: '笔记',
            },
            onChange: (value) =>
                setState(() => _kind = value ?? MaterialSourceKind.text),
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
                width: 104,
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
            label: ZhixinFieldLabel('页面原文', error: _contentError),
            hint: '粘贴本页原文',
            error: fieldErrorMarker(_contentError),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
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
                width: 104,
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
                  // 错误描边留在页码框上，说明放在整行下面，避免窄列里挤成竖排。
                  error: fieldErrorMarker(_pageNoError),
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
          if (_pageNoError != null) ...[
            SizedBox(height: theme.space.xs),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FormMessage(error: _pageNoError),
            ),
          ],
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
            label: ZhixinFieldLabel('页面原文', error: _contentError),
            error: fieldErrorMarker(_contentError),
          ),
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _save),
      ],
    );
  }
}
