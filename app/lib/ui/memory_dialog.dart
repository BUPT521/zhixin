import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import '../app_scope.dart';
import '../domain/models/memory.dart';
import '../domain/models/memory_draft.dart' show memoryContentLimit;
import 'date_time_dialogs.dart';
import 'format.dart';
import 'zhixin_dialog.dart';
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
    // 写入上限在步骤 5 之前保持 200 字，与工具写入和提示词的单条截断同一个
    // 常量；表的 CHECK 放到 2000 字是为步骤 5 的总预算预留（ADR-0051）。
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
                if (_contentError != null) {
                  setState(() => _contentError = null);
                }
                _scheduleSimilar();
              },
            ),
            minLines: 2,
            maxLines: 4,
            label: const Text('内容'),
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
          if (_contentError != null)
            Padding(
              padding: EdgeInsets.only(top: theme.space.xs),
              child: Text(
                _contentError!,
                style: theme.text.bodySmall.copyWith(color: theme.colors.error),
              ),
            ),
          SizedBox(height: theme.space.gap),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '有效期',
                style: theme.text.labelMedium.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
              SizedBox(height: theme.space.xs),
              Wrap(
                spacing: theme.space.xs,
                runSpacing: theme.space.xs,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  forui.FButton(
                    variant: forui.FButtonVariant.outline,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: _pickUntil,
                    prefix: const Icon(FLucideIcons.calendarDays, size: 16),
                    child: Text(
                      _until == null ? '长期有效' : '有效至 ${dateText(_until)}',
                    ),
                  ),
                  if (_until != null)
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      size: forui.FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => setState(() => _until = null),
                      child: const Text('改回长期'),
                    ),
                ],
              ),
            ],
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
