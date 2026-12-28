import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/persona_catalog.dart';
import '../../domain/models/persona.dart';
import '../../domain/rules/builtin_personas.dart';
import '../../domain/rules/text.dart';
import '../../platform/system_share_channel.dart';
import '../design/zhixin_list_actions.dart';
import '../shared/failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import 'navigation.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';

/// 从“我的”选择、停用或自定义对话与学习风格（ADR-0124）。
Future<void> showPersonaStyleSheet(BuildContext context) async {
  final catalog = AppScope.of(context).settings.personas;
  try {
    await catalog.load();
  } catch (error, stack) {
    if (!context.mounted) return;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取对话风格',
        kind: 'persona_load',
        next: retryNext,
      ),
    );
    return;
  }
  if (!context.mounted) return;
  await showTaskPage<void>(
    context: context,
    title: '对话与学习风格',
    builder: (sheetContext) => _PersonaStyleSheet(catalog: catalog),
  );
}

class _PersonaStyleSheet extends StatefulWidget {
  const _PersonaStyleSheet({required this.catalog});

  final PersonaCatalog catalog;

  @override
  State<_PersonaStyleSheet> createState() => _PersonaStyleSheetState();
}

class _PersonaStyleSheetState extends State<_PersonaStyleSheet>
    with FailureReporting<_PersonaStyleSheet> {
  String? _failure;

  Future<void> _select(String? id) async {
    try {
      await widget.catalog.setActive(id);
      if (mounted) setState(() => _failure = null);
    } catch (error, stack) {
      if (!mounted) return;
      reportFailure(
        error,
        stack,
        show: (message) => _failure = message,
        action: '切换对话风格',
        kind: 'persona_switch',
        next: error is PersonaNotFound ? '请重新打开面板后重新选择' : retryNext,
      );
    }
  }

  Future<void> _addOrEdit([Persona? editing]) async {
    final saved = await showPersonaDialog(
      context,
      editing: editing,
      existing: widget.catalog.items,
      onSave: widget.catalog.save,
    );
    if (saved == null || !mounted) return;
    try {
      await widget.catalog.setActive(saved.id);
      if (mounted) setState(() => _failure = null);
    } catch (error, stack) {
      if (!mounted) return;
      reportFailure(
        error,
        stack,
        show: (message) => _failure = message,
        action: '启用自定义风格',
        kind: 'persona_switch',
        kept: '已保存，但尚未启用',
        next: '可以在列表里重新选择这条风格',
      );
    }
  }

  Future<void> _delete(Persona item) async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除“${item.name}”？',
      content: Text(
        widget.catalog.activeId == item.id ? '删除后将使用默认语气。此操作无法撤销。' : '删除后无法撤销。',
      ),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    try {
      await widget.catalog.delete(item.id);
      if (mounted) setState(() => _failure = null);
    } catch (error, stack) {
      if (!mounted) return;
      final untouched =
          error is PersonaValidationException || error is PersonaNotFound;
      reportFailure(
        error,
        stack,
        show: (message) => _failure = message,
        action: '删除自定义风格',
        kind: 'persona_delete',
        kept: untouched ? null : '删除可能未完成，请重新打开面板核对',
        next: error is PersonaNotFound
            ? '请重新打开面板后核对列表'
            : error is PersonaValidationException
            ? '请重新打开面板后选择自定义风格'
            : retryNext,
      );
    }
  }

  Future<void> _share(Persona item) async {
    final text = encodePersonaPlainText(item);
    try {
      final opened = await const SystemShareChannel().sharePlainText(
        text: text,
        subject: '知新人格：${item.name}',
      );
      if (!opened && mounted) {
        showToast(context, '无法打开分享面板');
      }
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '分享对话风格',
          kind: 'persona_share',
          next: '请检查系统分享设置',
        ),
      );
    }
  }

  Future<void> _resetToBuiltins() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '恢复内置风格？',
      content: const Text('所有自定义风格都会删除，之后使用默认语气。此操作无法撤销。'),
      confirmLabel: '删除并恢复',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    try {
      await widget.catalog.resetToBuiltins();
      if (!mounted) return;
      setState(() => _failure = null);
      showToast(context, '已恢复默认对话风格');
    } catch (error, stack) {
      if (!mounted) return;
      reportFailure(
        error,
        stack,
        show: (message) => _failure = message,
        action: '重置对话风格',
        kind: 'persona_reset',
        kept: '重置可能未完成，请重新打开面板核对',
        next: retryNext,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final catalog = widget.catalog;
    final items = catalog.items;
    final activeId = catalog.activeId;
    return ZhixinSheetList(
      children: [
        if (_failure case final message?) ...[
          InlineNotice(message: message),
          SizedBox(height: theme.space.sm),
        ],
        if (catalog.problem case final problem?) ...[
          InlineNotice(message: problem),
          SizedBox(height: theme.space.sm),
          forui.FButton(
            variant: forui.FButtonVariant.secondary,
            mainAxisSize: MainAxisSize.max,
            onPress: _resetToBuiltins,
            child: const Text('恢复内置风格'),
          ),
          SizedBox(height: theme.space.sm),
        ],
        GroupCard(
          dividerIndent: theme.space.lg,
          children: [
            ZhixinSheetOption(
              title: '默认语气',
              selected: activeId == null,
              onPress: () => _select(null),
            ),
            for (final item in items)
              isBuiltinPersonaId(item.id)
                  ? ZhixinSheetOption(
                      title: item.name,
                      subtitle: item.description,
                      selected: item.id == activeId,
                      onPress: () => _select(item.id),
                    )
                  : ZhixinInteractiveRow(
                      rowKey: ValueKey('persona-${item.id}'),
                      previewTitle: item.name,
                      previewSubtitle: item.author,
                      contextActions: [
                        ZhixinContextAction(
                          label: '编辑风格',
                          icon: FLucideIcons.pencil,
                          onSelected: () => _addOrEdit(item),
                        ),
                        ZhixinContextAction(
                          label: '分享风格',
                          icon: FLucideIcons.share2,
                          onSelected: () => _share(item),
                        ),
                        ZhixinContextAction(
                          label: '删除风格',
                          icon: FLucideIcons.trash2,
                          destructive: true,
                          onSelected: () => _delete(item),
                        ),
                      ],
                      child: Semantics(
                        selected: item.id == activeId,
                        child: GroupRow(
                          title: item.name,
                          subtitle: item.description,
                          suffix: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (item.id == activeId)
                                Icon(
                                  FLucideIcons.check,
                                  size: 16,
                                  color: theme.colors.primary,
                                ),
                              ZhixinRowMenuButton(label: '更多风格操作，${item.name}'),
                            ],
                          ),
                          onPress: () => _select(item.id),
                        ),
                      ),
                    ),
          ],
        ),
        SizedBox(height: theme.space.md),
        forui.FButton(
          variant: forui.FButtonVariant.secondary,
          mainAxisSize: MainAxisSize.max,
          onPress: () => _addOrEdit(),
          prefix: const Icon(FLucideIcons.plus),
          child: const Text('新增或导入自定义风格'),
        ),
      ],
    );
  }
}

/// 弹出导入、新建或编辑人格对话框。
///
/// [editing] 非空时保留原标识并只编辑字段；[seed] 非空时用外部传入的草案预填。
/// 写入成功后返回 [Persona]，取消时返回 `null`。
Future<Persona?> showPersonaDialog(
  BuildContext context, {
  Persona? editing,
  PersonaPlainTextDraft? seed,
  required Iterable<Persona> existing,
  required Future<void> Function(Persona) onSave,
}) {
  return showZhixinDialog<Persona>(
    context: context,
    builder: (_) => _PersonaDialog(
      editing: editing,
      seed: seed,
      existing: existing,
      onSave: onSave,
    ),
  );
}

class _PersonaDialog extends StatefulWidget {
  const _PersonaDialog({
    this.editing,
    this.seed,
    required this.existing,
    required this.onSave,
  });

  final Persona? editing;
  final PersonaPlainTextDraft? seed;
  final Iterable<Persona> existing;
  final Future<void> Function(Persona) onSave;

  @override
  State<_PersonaDialog> createState() => _PersonaDialogState();
}

class _PersonaDialogState extends State<_PersonaDialog> {
  final _rawImport = TextEditingController();
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _author = TextEditingController();
  final _text = TextEditingController();
  String? _preferredId;
  bool _importing = false;
  bool _saving = false;

  /// 字段问题写在对应标题旁，整份风格的保存错误由 [_notice] 显示。
  String? _rawImportError;
  String? _nameError;
  String? _descriptionError;
  String? _authorError;
  String? _textError;
  String? _notice;

  bool get _isEditing => widget.editing != null;

  @override
  void initState() {
    super.initState();
    final editing = widget.editing;
    if (editing != null) {
      _preferredId = editing.id;
      _name.text = editing.name;
      _description.text = editing.description;
      _author.text = editing.author;
      _text.text = editing.text;
      return;
    }
    final seed = widget.seed;
    if (seed != null) {
      _preferredId = seed.id;
      _name.text = seed.name;
      _description.text = seed.description;
      _author.text = seed.author;
      _text.text = seed.text;
    }
  }

  @override
  void dispose() {
    _rawImport.dispose();
    _name.dispose();
    _description.dispose();
    _author.dispose();
    _text.dispose();
    super.dispose();
  }

  void _parseRawText() {
    final draft = tryDecodePersonaPlainText(_rawImport.text);
    if (draft == null) {
      setState(() => _rawImportError = '请粘贴分享文本');
      return;
    }
    setState(() {
      _rawImportError = null;
      _importing = false;
      // 识别出的内容填进哪一项，就把那一项上次的校验提示清掉。
      if (draft.id != null) _preferredId = draft.id;
      if (draft.name.isNotEmpty) {
        _name.text = draft.name;
        _nameError = null;
      }
      if (draft.description.isNotEmpty) {
        _description.text = draft.description;
        _descriptionError = null;
      }
      if (draft.author.isNotEmpty) {
        _author.text = draft.author;
        _authorError = null;
      }
      if (draft.text.isNotEmpty) {
        _text.text = draft.text;
        _textError = null;
      }
      _notice = null;
    });
  }

  Future<void> _submit() async {
    if (_saving) return;
    final id =
        widget.editing?.id ??
        allocateCustomPersonaId(
          preferredId: _preferredId,
          existing: widget.existing,
          reservedIds: builtinPersonaIds,
        );
    final candidate = Persona(
      id: id,
      name: _name.text.trim(),
      description: _description.text.trim(),
      author: _author.text.trim(),
      text: _text.text.trim(),
    );
    setState(() {
      _nameError = candidate.name.isEmpty ? '请填写名称' : null;
      _descriptionError = candidate.description.isEmpty ? '请填写说明' : null;
      _authorError = candidate.author.isEmpty ? '请填写作者' : null;
      final extra = candidate.text.runes.length - personaTextLimit;
      _textError = candidate.text.isEmpty
          ? '请填写讲解方式'
          : extra > 0
          ? '请删减 $extra 字'
          : null;
      // 名称、说明、作者与设定都逐项写在字段旁；标识由本机按已有清单生成，
      // 只有它不合格时才需要一条整份配置的说明。
      _notice =
          _nameError == null &&
              _descriptionError == null &&
              _authorError == null &&
              _textError == null
          ? validatePersona(candidate)
          : null;
    });
    if (_nameError != null ||
        _descriptionError != null ||
        _authorError != null ||
        _textError != null ||
        _notice != null) {
      return;
    }
    setState(() => _saving = true);
    try {
      await widget.onSave(candidate);
      if (mounted) Navigator.of(context).pop(candidate);
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '保存自定义风格',
        kind: 'persona_save',
        next: error is PersonaValidationException ? '请按提示修改后重新保存' : retryNext,
      );
      setState(() {
        _saving = false;
        _notice = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final runesCount = _text.text.runes.length;
    final overLimit = runesCount > personaTextLimit;
    if (_importing) {
      return PopScope<Persona>(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) setState(() => _importing = false);
        },
        child: ZhixinDialogLayout(
          title: const Text('导入风格'),
          content: forui.FTextField.multiline(
            control: .managed(
              controller: _rawImport,
              onChange: (_) => setState(() => _rawImportError = null),
            ),
            label: ZhixinFieldLabel('分享文本', error: _rawImportError),
            hint: '粘贴收到的风格或一段讲解要求',
            minLines: 4,
            maxLines: 8,
            error: fieldErrorMarker(_rawImportError),
          ),
          actions: [
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: () => setState(() => _importing = false),
              child: const Text('返回'),
            ),
            confirmZhixinButton(context, label: '填入风格', onPress: _parseRawText),
          ],
        ),
      );
    }
    return PopScope<Persona>(
      canPop: !_saving,
      child: ZhixinDialogLayout(
        title: Text(_isEditing ? '编辑自定义风格' : '新增或导入风格'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!_isEditing) ...[
              forui.FButton(
                variant: forui.FButtonVariant.secondary,
                onPress: _saving
                    ? null
                    : () => setState(() => _importing = true),
                child: const Text('从分享文本导入'),
              ),
              SizedBox(height: theme.space.md),
            ],
            forui.FTextField(
              enabled: !_saving,
              control: .managed(
                controller: _name,
                onChange: (_) => setState(() => _nameError = null),
              ),
              label: ZhixinFieldLabel('名称', error: _nameError),
              hint: '例如，严谨审题',
              error: fieldErrorMarker(_nameError),
            ),
            SizedBox(height: theme.space.gap),
            forui.FTextField(
              enabled: !_saving,
              control: .managed(
                controller: _description,
                onChange: (_) => setState(() => _descriptionError = null),
              ),
              label: ZhixinFieldLabel('说明', error: _descriptionError),
              hint: '适合核对解题步骤',
              error: fieldErrorMarker(_descriptionError),
            ),
            SizedBox(height: theme.space.gap),
            forui.FTextField(
              enabled: !_saving,
              control: .managed(
                controller: _author,
                onChange: (_) => setState(() => _authorError = null),
              ),
              label: ZhixinFieldLabel('作者', error: _authorError),
              hint: '署名或来源',
              error: fieldErrorMarker(_authorError),
            ),
            SizedBox(height: theme.space.gap),
            forui.FTextField.multiline(
              enabled: !_saving,
              control: .managed(
                controller: _text,
                onChange: (_) => setState(() => _textError = null),
              ),
              label: ZhixinFieldLabel('讲解方式', error: _textError),
              hint: '例如，先指出第一处错误，再解释原因。',
              minLines: 4,
              maxLines: 8,
              error: fieldErrorMarker(_textError),
            ),
            SizedBox(height: theme.space.xs),
            Text(
              '$runesCount / $personaTextLimit 字',
              style: theme.text.bodySmall.copyWith(
                color: overLimit
                    ? theme.colors.error
                    : theme.colors.onSurfaceVariant,
              ),
            ),
            if (_notice case final notice?) ...[
              SizedBox(height: theme.space.sm),
              InlineNotice(message: notice, margin: EdgeInsets.zero),
            ],
          ],
        ),
        actions: [
          cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving ? null : _submit,
            child: Text(_saving ? '保存中…' : '保存并启用'),
          ),
        ],
      ),
    );
  }
}
