import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/persona_catalog.dart';
import '../../domain/models/persona.dart';
import '../../domain/rules/builtin_personas.dart';
import '../../domain/rules/text.dart';
import '../../platform/system_share_channel.dart';
import '../shared/copy.dart';
import '../shared/failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import 'navigation.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../design/zhixin_toast.dart';

/// 在“设置 / 现在”里选择、停用或自定义对话与学习风格（ADR-0124）。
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
    subtitle: '仅影响提问、引导与语气。',
    builder: (sheetContext) => _PersonaStyleSheet(catalog: catalog),
  );
}

class _PersonaStyleSheet extends StatefulWidget {
  const _PersonaStyleSheet({required this.catalog});

  final PersonaCatalog catalog;

  @override
  State<_PersonaStyleSheet> createState() => _PersonaStyleSheetState();
}

class _PersonaStyleSheetState extends State<_PersonaStyleSheet> {
  Future<void> _select(String? id) async {
    try {
      await widget.catalog.setActive(id);
      if (mounted) setState(() {});
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '切换对话风格',
          kind: 'persona_switch',
          next: error is PersonaNotFound ? '请重新打开面板后重新选择' : retryNext,
        ),
      );
    }
  }

  Future<void> _addOrEdit([Persona? editing]) async {
    final saved = await showPersonaDialog(
      context,
      editing: editing,
      existing: widget.catalog.items,
    );
    if (saved == null || !mounted) return;
    try {
      await widget.catalog.save(saved);
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '保存自定义风格',
          kind: 'persona_save',
          next: error is PersonaValidationException ? '请按提示修改后重新保存' : retryNext,
        ),
      );
      return;
    }
    try {
      await widget.catalog.setActive(saved.id);
      if (mounted) setState(() {});
    } catch (error, stack) {
      if (!mounted) return;
      // 自定义风格已经写入，只是启用项没有改成功：先刷新列表，让用户能重新选择。
      setState(() {});
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '启用自定义风格',
          kind: 'persona_switch',
          kept: '已保存，但尚未启用',
          next: '可以在列表里重新选择这条风格',
        ),
      );
    }
  }

  Future<void> _delete(Persona item) async {
    try {
      await widget.catalog.delete(item.id);
      if (mounted) setState(() {});
    } catch (error, stack) {
      if (!mounted) return;
      final untouched =
          error is PersonaValidationException || error is PersonaNotFound;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '删除自定义风格',
          kind: 'persona_delete',
          kept: untouched ? null : '删除可能未完成，请重新打开面板核对',
          next: error is PersonaNotFound
              ? '请重新打开面板后核对列表'
              : error is PersonaValidationException
              ? '请重新打开面板后选择自定义风格'
              : retryNext,
        ),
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
        showToast(context, '当前设备无法打开系统分享面板');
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
          next: '可以检查系统是否禁用分享服务后重试',
        ),
      );
    }
  }

  Future<void> _resetToBuiltins() async {
    try {
      await widget.catalog.resetToBuiltins();
      if (!mounted) return;
      setState(() {});
      showToast(context, '已恢复为内置风格，当前使用默认语气');
    } catch (error, stack) {
      if (!mounted) return;
      showToast(
        context,
        describeFailure(
          context,
          error,
          stack,
          action: '重置对话风格',
          kind: 'persona_reset',
          kept: '重置可能未完成，请重新打开面板核对',
          next: retryNext,
        ),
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
              subtitle: personaDefaultTone,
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
                  : GroupRow(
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
                          IconButton(
                            tooltip: '分享风格',
                            icon: const Icon(FLucideIcons.share2, size: 16),
                            onPressed: () => _share(item),
                          ),
                          IconButton(
                            tooltip: '编辑',
                            icon: const Icon(FLucideIcons.pencil, size: 16),
                            onPressed: () => _addOrEdit(item),
                          ),
                          IconButton(
                            tooltip: '删除',
                            icon: const Icon(FLucideIcons.trash2, size: 16),
                            onPressed: () => _delete(item),
                          ),
                        ],
                      ),
                      onPress: () => _select(item.id),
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
/// 返回校验通过的 [Persona]，取消时返回 `null`。
Future<Persona?> showPersonaDialog(
  BuildContext context, {
  Persona? editing,
  PersonaPlainTextDraft? seed,
  required Iterable<Persona> existing,
}) {
  return showZhixinDialog<Persona>(
    context: context,
    builder: (_) =>
        _PersonaDialog(editing: editing, seed: seed, existing: existing),
  );
}

class _PersonaDialog extends StatefulWidget {
  const _PersonaDialog({this.editing, this.seed, required this.existing});

  final Persona? editing;
  final PersonaPlainTextDraft? seed;
  final Iterable<Persona> existing;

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

  /// 各字段的校验问题分别写在对应字段标题旁；[_notice] 只留给标识这类没法挂到
  /// 单个字段上的整份配置问题。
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
      setState(() => _rawImportError = '请先粘贴要导入的纯文本内容');
      return;
    }
    setState(() {
      _rawImportError = null;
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

  void _submit() {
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
      _textError = validatePersonaText(candidate.text);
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
    Navigator.of(context).pop(candidate);
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final runesCount = _text.text.runes.length;
    final overLimit = runesCount > personaTextLimit;
    return ZhixinDialogLayout(
      title: Text(_isEditing ? '编辑自定义风格' : '新增或导入风格'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_isEditing) ...[
            forui.FTextField.multiline(
              control: .managed(
                controller: _rawImport,
                onChange: (_) => setState(() => _rawImportError = null),
              ),
              label: ZhixinFieldLabel('粘贴分享文本（可选）', error: _rawImportError),
              hint: '粘贴“知新人格”分享文本后点击识别。',
              minLines: 2,
              maxLines: 4,
              error: fieldErrorMarker(_rawImportError),
            ),
            SizedBox(height: theme.space.xs),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: forui.FButton(
                variant: forui.FButtonVariant.secondary,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: _parseRawText,
                child: const Text('识别内容'),
              ),
            ),
            SizedBox(height: theme.space.md),
          ],
          forui.FTextField(
            control: .managed(
              controller: _name,
              onChange: (_) => setState(() => _nameError = null),
            ),
            label: ZhixinFieldLabel('名称', error: _nameError),
            hint: '例如：严谨审题',
            error: fieldErrorMarker(_nameError),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _description,
              onChange: (_) => setState(() => _descriptionError = null),
            ),
            label: ZhixinFieldLabel('说明', error: _descriptionError),
            hint: '一句话说明适用场景或风格',
            error: fieldErrorMarker(_descriptionError),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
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
            control: .managed(
              controller: _text,
              onChange: (_) => setState(() => _textError = null),
            ),
            label: ZhixinFieldLabel('设定文本', error: _textError),
            hint: '描述搭子的语气、称呼、讲解方式与篇幅倾向',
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
        cancelZhixinButton(context),
        confirmZhixinButton(context, label: '保存', onPress: _submit),
      ],
    );
  }
}
