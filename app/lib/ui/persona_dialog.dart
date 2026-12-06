import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../domain/rules/text.dart';
import '../plugins/persona/builtin_personas.dart';
import '../plugins/persona/persona.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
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

  /// 各字段的校验问题分别写在对应字段下方；[_notice] 只留给标识这类没法挂到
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
      _nameError = candidate.name.isEmpty ? '人格名称不能为空' : null;
      _descriptionError = candidate.description.isEmpty ? '人格说明不能为空' : null;
      _authorError = candidate.author.isEmpty ? '人格作者不能为空' : null;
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
      title: Text(_isEditing ? '编辑人格' : '导入人格'),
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
              label: const Text('粘贴分享文本（可选）'),
              hint: '粘贴别人分享的“知新人格”纯文本，点下方识别即可自动填入。',
              minLines: 2,
              maxLines: 4,
              error: _rawImportError == null ? null : Text(_rawImportError!),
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
              onChange: (_) => setState(() => _nameError = null),
            ),
            label: const Text('名称'),
            hint: '例如：严谨审题',
            error: _nameError == null ? null : Text(_nameError!),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _description,
              onChange: (_) => setState(() => _descriptionError = null),
            ),
            label: const Text('说明'),
            hint: '一句话说明适用场景或风格',
            error: _descriptionError == null ? null : Text(_descriptionError!),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _author,
              onChange: (_) => setState(() => _authorError = null),
            ),
            label: const Text('作者'),
            hint: '署名或来源',
            error: _authorError == null ? null : Text(_authorError!),
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField.multiline(
            control: .managed(
              controller: _text,
              onChange: (_) => setState(() => _textError = null),
            ),
            label: const Text('设定文本'),
            hint: '描述搭子的语气、称呼、讲解方式与篇幅倾向',
            minLines: 4,
            maxLines: 8,
            error: _textError == null ? null : Text(_textError!),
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
          if (_notice case final notice?) ...[
            SizedBox(height: theme.space.sm),
            InlineNotice(message: notice, margin: EdgeInsets.zero),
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
