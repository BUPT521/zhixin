import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../shared/voice_input.dart';
import '../design/theme.dart';

import '../../app_scope.dart';
import '../../application/memory_service.dart' show MemoryEditConflict;
import '../../domain/models/memory.dart';
import '../../domain/models/memory_draft.dart';
import '../../domain/models/write_result.dart';
import '../../application/user_failure.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart' show InlineNotice;
import '../design/date_time_dialogs.dart';
import '../shared/format.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_switch.dart';

/// 选日器返回本地零点，今天零点已经过期。新建、修改和恢复共用选日范围。
Future<DateTime?> pickMemoryExpiry(BuildContext context, {DateTime? current}) {
  final policy = AppScope.of(context).timePolicy;
  final now = policy.now.toLocal();
  final first = policy.naturalDayRange(now).endExclusive;
  final last = DateUtils.dateOnly(latestMemoryExpiry(now).toLocal());
  final selected = current == null
      ? null
      : DateUtils.dateOnly(current.toLocal());
  return showZhixinDatePicker(
    context: context,
    firstDate: first,
    lastDate: last,
    initialDate:
        selected == null || selected.isBefore(first) || selected.isAfter(last)
        ? first
        : selected,
  );
}

/// 记忆弹窗的结果：保存这一条，或改为编辑一条已有的相似记忆。
class MemoryDialogResult {
  const MemoryDialogResult.confirm(this.writeResult) : edit = null;

  const MemoryDialogResult.edit(this.edit) : writeResult = null;

  final WriteResult? writeResult;

  /// 用户点了“改这条”：关掉弹窗之后转到那条记忆的编辑框。
  final Memory? edit;
}

/// 记一条或修改一条记忆的弹窗；记忆页与记忆查找页共用这一份。
///
/// 记忆是扁平自由文本条目，只维护正文、置顶常驻标记与可选有效期。新建时边写
/// 边查相似的已有条目，用户可以转去改那一条，保存本身不被拦截。
class MemoryDialog extends StatefulWidget {
  const MemoryDialog({
    super.key,
    this.memory,
    this.suggestion,
    required this.onSave,
  });

  final Future<WriteResult> Function(Memory? current, MemoryDraft draft) onSave;

  /// 为空时是新建；有值时按原有内容填好，保存后走修改。
  final Memory? memory;

  /// 从对话或作答校正建议。合并时 [memory] 是用户选中的旧条目。
  final MemoryDraft? suggestion;

  @override
  State<MemoryDialog> createState() => _MemoryDialogState();
}

class _MemoryDialogState extends State<MemoryDialog> {
  late Memory? _current = widget.memory;
  late bool _isPinned =
      widget.suggestion?.isPinned == true || widget.memory?.isPinned == true;
  late final TextEditingController _content = TextEditingController(
    text: widget.suggestion?.content ?? widget.memory?.content ?? '',
  );
  DateTime? _until;
  String? _contentError;
  String? _untilError;
  String? _failure;
  bool _saving = false;

  /// 新建时查到的相似条目；修改时不再提示，避免与正在改的这一条重复。
  List<Memory> _similar = const [];
  Timer? _similarTimer;
  var _similarRequest = 0;

  @override
  void initState() {
    super.initState();
    _until = widget.suggestion?.validUntil ?? widget.memory?.validUntil;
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
    if (widget.memory != null || widget.suggestion != null) return;
    // 输入变化时立即撤下旧的编辑入口，清空或等待防抖时也不接收上一次的查询结果。
    final request = ++_similarRequest;
    if (_similar.isNotEmpty) setState(() => _similar = const []);
    final content = _content.text.trim();
    if (content.runes.length < 2) return;
    _similarTimer = Timer(const Duration(milliseconds: 300), () async {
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
    final picked = await pickMemoryExpiry(context, current: _until);
    if (mounted && picked != null) _setUntil(picked);
  }

  void _setUntil(DateTime? value) {
    setState(() {
      _until = value;
      _untilError = null;
    });
  }

  /// 手动整理可以延长旧记录的期限。过期的建议或它所依据的记忆不能借编辑续期。
  bool get _suggestionExpired {
    final suggestion = widget.suggestion;
    if (suggestion == null) return false;
    final now = AppScope.of(context).timePolicy.now;
    return suggestion.validUntil?.isAfter(now) == false ||
        suggestion.previous?.validUntil?.isAfter(now) == false ||
        widget.memory?.isValidAt(now) == false;
  }

  Future<void> _save() async {
    if (_saving) return;
    if (_suggestionExpired) {
      setState(() => _failure = null);
      return;
    }
    final content = _content.text.trim();
    if (content.isEmpty) {
      setState(() => _contentError = '先写一句要记住的内容再保存。');
      return;
    }
    // 写入上限与工具写入、表的 CHECK 使用同一个常量；超过时不截半句，直接
    // 拒绝并说明怎么办（ADR-0051 决定第 6 条）。字段问题写在内容字段标题旁。
    if (content.runes.length > memoryContentLimit) {
      setState(() => _contentError = '一条记忆最多 $memoryContentLimit 字，长内容请拆成几条。');
      return;
    }
    if (_until != null && _until != _current?.validUntil) {
      final problem = memoryValidUntilProblem(
        _until,
        AppScope.of(context).timePolicy.now,
      );
      if (problem != null) {
        setState(() => _untilError = problem);
        return;
      }
    }
    setState(() {
      _saving = true;
      _failure = null;
    });
    try {
      final result = await widget.onSave(
        _current,
        MemoryDraft(
          content: content,
          isPinned: _isPinned,
          validUntil: _until,
          source: MemorySource.user,
        ),
      );
      if (mounted) {
        Navigator.of(context).pop(MemoryDialogResult.confirm(result));
      }
    } on MemoryEditConflict catch (error) {
      if (!mounted) return;
      final latest = error.current;
      setState(() {
        if (content == _current?.content) _content.text = latest.content;
        if (_isPinned == _current?.isPinned) _isPinned = latest.isPinned;
        if (_until == _current?.validUntil) _until = latest.validUntil;
        _current = latest;
        _saving = false;
      });
    } catch (error, stack) {
      if (!mounted) return;
      final adding = widget.memory == null;
      final message = error is UserFailure
          ? error.message
          : describeFailure(
              context,
              error,
              stack,
              action: adding ? '保存这条记忆' : '修改这条记忆',
              kind: adding ? 'memory_add' : 'memory_edit',
              next: retryNext,
            );
      setState(() {
        _saving = false;
        _failure = message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final latest = _current != widget.memory ? _current : null;
    final suggestion = widget.suggestion;
    final merging = suggestion != null && widget.memory != null;
    final previous = merging
        ? MemoryDraftSnapshot.of(widget.memory!)
        : suggestion?.previous;
    final expired =
        _until != null && !_until!.isAfter(AppScope.of(context).timePolicy.now);
    final suggestionExpired = _suggestionExpired;
    return PopScope<MemoryDialogResult>(
      canPop: !_saving,
      child: ZhixinDialogLayout(
        title: Text(
          merging
              ? '合并到已有记忆'
              : suggestion != null
              ? '修改记忆建议'
              : widget.memory == null
              ? '记一条'
              : '修改记忆',
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (previous != null) ...[
              Text('原文：${previous.content}'),
              Text(
                '${previous.isPinned ? '已置顶' : '未置顶'} · ${formatMemoryValidUntil(previous.validUntil)}',
              ),
              SizedBox(height: theme.space.gap),
            ],
            if (latest != null) ...[
              const Text('这条记忆已在别处修改。请核对最新内容，确认后保存表单中的内容。'),
              Text('最新记录：${latest.content}'),
              Text('${latest.isPinned ? '已置顶' : '未置顶'} · ${latest.validLabel}'),
              SizedBox(height: theme.space.gap),
            ],
            forui.FTextField(
              suffixBuilder: voiceSuffix(_content, enabled: !_saving),
              enabled: !_saving,
              control: .managed(
                controller: _content,
                onChange: (_) {
                  setState(() => _contentError = null);
                  _scheduleSimilar();
                },
              ),
              minLines: 2,
              maxLines: 4,
              label: ZhixinFieldLabel('内容', error: _contentError),
              error: fieldErrorMarker(_contentError),
            ),
            SizedBox(height: theme.space.gap),
            ZhixinSwitch(
              label: const Text('置顶为常驻记忆'),
              description: const Text('在有效期内优先参考，以你当次的要求为准。'),
              value: _isPinned,
              onChange: _saving
                  ? null
                  : (value) => setState(() => _isPinned = value),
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
                        onPress: _saving
                            ? null
                            : () =>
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
              error: _untilError,
              text: _until == null ? '长期有效' : '有效至 ${dateText(_until)}',
              onPressed: _saving ? null : _pickUntil,
              onCleared: _saving || _until == null
                  ? null
                  : () => _setUntil(null),
              clearLabel: '改回长期',
            ),
            if (suggestionExpired)
              Text(
                '建议或原记忆已经过期，未保存。需要重新启用原记忆时，请到学习记忆中修改。',
                style: theme.text.bodySmall,
              )
            else if (expired && suggestion == null)
              Text(
                '这条记忆已过期，搭子不会再参考。延长有效期或改回长期后才会重新生效。',
                style: theme.text.bodySmall,
              ),
            if (_failure != null) InlineNotice(message: _failure!),
          ],
        ),
        actions: [
          cancelZhixinButton(context, enabled: !_saving),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: _saving || suggestionExpired ? null : _save,
            child: Text(
              _saving
                  ? '保存中…'
                  : latest != null
                  ? '确认修改'
                  : _failure != null
                  ? '重试保存'
                  : merging
                  ? '保存合并'
                  : suggestion != null
                  ? '保存并记下'
                  : '保存',
            ),
          ),
        ],
      ),
    );
  }
}
