import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';

/// 新建或修改一条待办时的草稿：只有名称与可选的开始日期。
class ItemDraft {
  const ItemDraft({required this.title, this.startAt});

  final String title;
  final DateTime? startAt;
}

/// 新建或修改一条待办；[initial] 非空时按它预填，保存后由调用方整份写入。
class ItemDialog extends StatefulWidget {
  const ItemDialog({super.key, this.initial, this.suggestedTitle});

  /// 要修改的待办；为空表示新建。
  final PlanItem? initial;
  final String? suggestedTitle;

  @override
  State<ItemDialog> createState() => _ItemDialogState();
}

class _ItemDialogState extends State<ItemDialog> {
  final _title = TextEditingController();
  DateTime? _startAt;
  String? _titleError;

  bool get _editing => widget.initial != null;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _title.text = initial?.title ?? widget.suggestedTitle ?? '';
    _startAt = initial?.startAt;
  }

  @override
  void dispose() {
    _title.dispose();
    super.dispose();
  }

  /// 保存按钮保持可点，点按之后统一校验；名称没写时把问题写在字段下方。
  void _save() {
    final title = _title.text.trim();
    setState(() {
      _titleError = title.isEmpty ? '先写一个待办名称再保存。' : null;
    });
    if (_titleError != null) return;
    Navigator.of(context).pop(ItemDraft(title: title, startAt: _startAt));
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(_editing ? '修改待办' : '新建待办'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          forui.FTextField(
            control: .managed(
              controller: _title,
              onChange: (_) => setState(() => _titleError = null),
            ),
            label: const Text('待办名称'),
            error: _titleError == null ? null : Text(_titleError!),
          ),
          SizedBox(height: theme.space.gap),
          ZhixinDueDateField(
            value: _startAt,
            label: '开始日期（可选）',
            onChanged: (value) => setState(() => _startAt = value),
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
