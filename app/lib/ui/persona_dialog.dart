import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../domain/rules/text.dart';
import '../plugins/persona/builtin_personas.dart';
import '../plugins/persona/persona.dart';
import 'theme.dart';
import 'zhixin_dialog.dart';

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
  String? _error;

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
      setState(() => _error = '请先粘贴要导入的纯文本内容');
      return;
    }
    setState(() {
      _error = null;
      if (draft.id != null) _preferredId = draft.id;
      if (draft.name.isNotEmpty) _name.text = draft.name;
      if (draft.description.isNotEmpty) _description.text = draft.description;
      if (draft.author.isNotEmpty) _author.text = draft.author;
      if (draft.text.isNotEmpty) _text.text = draft.text;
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
    final validationError = validatePersona(candidate);
    if (validationError != null) {
      setState(() => _error = validationError);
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
      title: Text(_isEditing ? '编辑人格' : '导入人格'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!_isEditing) ...[
            forui.FTextField.multiline(
              control: .managed(controller: _rawImport),
              label: const Text('粘贴分享文本（可选）'),
              hint: '粘贴别人分享的“知新人格”纯文本，点下方识别即可自动填入。',
              minLines: 2,
              maxLines: 4,
            ),
            SizedBox(height: theme.space.xs),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: forui.FButton(
                variant: forui.FButtonVariant.outline,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: _parseRawText,
                child: const Text('识别纯文本'),
              ),
            ),
            SizedBox(height: theme.space.md),
          ],
          forui.FTextField(
            control: .managed(
              controller: _name,
              onChange: (_) => setState(() => _error = null),
            ),
            label: const Text('名称'),
            hint: '例如：严谨审题',
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _description,
              onChange: (_) => setState(() => _error = null),
            ),
            label: const Text('说明'),
            hint: '一句话说明适用场景或风格',
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _author,
              onChange: (_) => setState(() => _error = null),
            ),
            label: const Text('作者'),
            hint: '署名或来源',
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField.multiline(
            control: .managed(
              controller: _text,
              onChange: (_) => setState(() => _error = null),
            ),
            label: const Text('设定文本'),
            hint: '描述搭子的语气、称呼、讲解方式与篇幅倾向',
            minLines: 4,
            maxLines: 8,
          ),
          SizedBox(height: theme.space.xs),
          Text(
            '当前 $runesCount / $personaTextLimit 字（按码位计数）',
            style: theme.text.bodySmall.copyWith(
              color: overLimit
                  ? theme.colors.error
                  : theme.colors.onSurfaceVariant,
            ),
          ),
          if (_error != null) ...[
            SizedBox(height: theme.space.xs),
            Text(
              _error!,
              style: theme.text.bodySmall.copyWith(color: theme.colors.error),
            ),
          ],
        ],
      ),
      actions: [
        cancelZhixinButton(context),
        forui.FButton(
          mainAxisSize: MainAxisSize.min,
          onPress: _submit,
          child: const Text('保存'),
        ),
      ],
    );
  }
}
