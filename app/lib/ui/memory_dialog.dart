import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../domain/models/memory.dart';
import '../domain/models/memory_draft.dart' show memoryContentLimit;
import 'date_time_dialogs.dart';
import 'format.dart';
import 'zhixin_dialog.dart';
import 'zhixin_form.dart';
import 'zhixin_select.dart';

/// 记忆编辑框返回的草稿：类型、正文与有效期。
class MemoryDraft {
  const MemoryDraft({
    required this.kind,
    required this.content,
    this.validUntil,
  });

  final MemoryKind kind;
  final String content;
  final DateTime? validUntil;
}

/// 记忆弹窗的结果：保存这一条，或改为编辑一条已有的相似记忆。
class MemoryDialogResult {
  const MemoryDialogResult.confirm(this.draft) : edit = null;

  const MemoryDialogResult.edit(this.edit) : draft = null;

  final MemoryDraft? draft;

  /// 用户点了“改这条”：关掉弹窗之后转到那条记忆的编辑框。
  final Memory? edit;
}

/// 记一条或修改一条记忆的弹窗；记忆页与记忆查找页共用这一份。
///
/// 类别只有情景、语义、程序三项（ADR-0051 决定第 1 条）：情景是发生过的一件事，
/// 语义是稳定的事实与限制，程序是该怎么做的做法。用户手写不从内容推断程序类，
/// 新建时默认语义。新建时边写边查相似的已有条目，用户可以转去改那一条，保存
/// 本身不被拦截（长期记忆整理方案第 3 节）。
class MemoryDialog extends StatefulWidget {
  const MemoryDialog({super.key, this.memory});

  /// 为空时是新建；有值时按原有内容填好，保存后走修改。
  final Memory? memory;

  @override
  State<MemoryDialog> createState() => _MemoryDialogState();
}

class _MemoryDialogState extends State<MemoryDialog> {
  /// 新建时默认语义：用户手写的偏好与限制按内容归语义（ADR-0051 第 1 条）。
  late MemoryKind _kind = widget.memory?.kind ?? MemoryKind.semantic;
  late final TextEditingController _content = TextEditingController(
    text: widget.memory?.content ?? '',
  );
  DateTime? _until;
  String? _contentError;

  /// 新建时查到的相似条目；修改时不再提示，避免与正在改的这一条重复。
  List<Memory> _similar = const [];
  Timer? _similarTimer;
  var _similarRequest = 0;

  @override
  void initState() {
    super.initState();
    _until = widget.memory?.validUntil;
  }

  @override
  void dispose() {
    _similarTimer?.cancel();
    _content.dispose();
    super.dispose();
  }

  /// 输入停下之后再查相似条目，避免每敲一个字都读一次记忆表。
  void _scheduleSimilar() {
    _similarTimer?.cancel();
    if (widget.memory != null) return;
    final content = _content.text.trim();
    if (content.runes.length < 2) {
      if (_similar.isNotEmpty) setState(() => _similar = const []);
      return;
    }
    _similarTimer = Timer(const Duration(milliseconds: 300), () async {
      final request = ++_similarRequest;
      try {
        final found = await AppScope.of(context).memory.edit.similar(content);
        if (!mounted || request != _similarRequest) return;
        setState(() => _similar = found);
      } catch (_) {
        // 相似条目只是提示，读不到时照常保存。
      }
    });
  }

  Future<void> _pickUntil() async {
    final now = AppScope.of(context).timePolicy.now;
    final picked = await showZhixinDatePicker(
      context: context,
      initialDate: _until != null && _until!.isBefore(now)
          ? now
          : _until ?? now,
      firstDate: now,
      lastDate: DateTime(now.year + 10, now.month, now.day),
    );
    if (mounted && picked != null) setState(() => _until = picked);
  }

  void _save() {
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(() => _contentError = '先写一句要记住的内容再保存。');
      return;
    }
    // 写入上限与工具写入、表的 CHECK 使用同一个常量；超过时不截半句，直接
    // 拒绝并说明怎么办（ADR-0051 决定第 6 条）。字段问题写在内容字段下方。
    if (content.runes.length > memoryContentLimit) {
      setState(() => _contentError = '一条记忆最多 $memoryContentLimit 字，长内容请拆成几条。');
      return;
    }
    Navigator.of(context).pop(
      MemoryDialogResult.confirm(
        MemoryDraft(kind: _kind, content: content, validUntil: _until),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinDialogLayout(
      title: Text(widget.memory == null ? '记一条' : '修改记忆'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ZhixinSelect<MemoryKind>(
            value: _kind,
            label: '类型',
            options: {
              for (final kind in MemoryKind.values)
                if (kind != MemoryKind.unknown) kind: kind.label,
            },
            onChange: (value) {
              if (value != null) setState(() => _kind = value);
            },
          ),
          SizedBox(height: theme.space.gap),
          forui.FTextField(
            control: .managed(
              controller: _content,
              onChange: (_) {
                setState(() => _contentError = null);
                _scheduleSimilar();
              },
            ),
            minLines: 2,
            maxLines: 4,
            label: const Text('内容'),
            error: _contentError == null ? null : Text(_contentError!),
          ),
          if (_similar.isNotEmpty) ...[
            SizedBox(height: theme.space.sm),
            Text(
              '已有相似的记忆，可以改这一条：',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            for (final memory in _similar)
              Padding(
                padding: EdgeInsets.only(top: theme.space.xs),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        memory.content,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.bodySmall,
                      ),
                    ),
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      size: forui.FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () =>
                          Navigator.of(context)
                              .pop(MemoryDialogResult.edit(memory)),
                      child: const Text('改这条'),
                    ),
                  ],
                ),
              ),
          ],
          SizedBox(height: theme.space.gap),
          // 有效期与截止日期共用同一套日期字段写法：没选时是长期有效，选过之后
          // 回显日期，可以改回长期。
          ZhixinDateField(
            label: '有效期',
            text: _until == null ? '长期有效' : '有效至 ${dateText(_until)}',
            onPressed: _pickUntil,
            onCleared: _until == null
                ? null
                : () => setState(() => _until = null),
            clearLabel: '改回长期',
          ),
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
