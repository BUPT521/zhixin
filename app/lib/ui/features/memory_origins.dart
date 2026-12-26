import 'package:flutter/foundation.dart' show setEquals;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/learning_service.dart' show QuestionView;
import '../../application/memory_service.dart';
import '../../domain/models/memory.dart';
import '../../domain/models/zhixin_link.dart';
import '../design/theme.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import 'learning_question_parts.dart' show attemptSummary;
import 'learning_question_widgets.dart' show QuizAttemptImages;
import 'navigation.dart';

typedef MemorySourceLine = Widget? Function(Memory memory);

/// 记忆页和查找页各订阅一次当前列表的来源。来源读取失败不影响正文或编辑。
class MemoryOriginsView extends StatefulWidget {
  const MemoryOriginsView({
    super.key,
    required this.memories,
    required this.builder,
  });

  final List<Memory> memories;
  final Widget Function(
    MemorySourceLine source,
    String? notice,
    VoidCallback retry,
  )
  builder;

  @override
  State<MemoryOriginsView> createState() => _MemoryOriginsViewState();
}

class _MemoryOriginsViewState extends State<MemoryOriginsView>
    with FailureReporting<MemoryOriginsView> {
  Set<String> _ids = const {};
  Stream<MemoryOrigins>? _stream;
  String? _notice;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _subscribe();
  }

  @override
  void didUpdateWidget(MemoryOriginsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _subscribe();
  }

  void _subscribe({bool retry = false}) {
    final ids = {
      for (final m in widget.memories)
        if (m.hasLink) m.id,
    };
    if (!retry && setEquals(ids, _ids)) return;
    _ids = ids;
    // 重试期间也不恢复上次显示过的旧摘录，等当前来源确认后再显示。
    if (!retry) _notice = null;
    _stream = ids.isEmpty
        ? null
        : AppScope.of(context).memory.edit.watchOrigins(ids);
  }

  void _failed(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取记忆来源',
    kind: 'memory_source_read',
    kept: '记忆正文仍可查看',
    next: retryInline,
    show: (message) => _notice = message,
  );

  @override
  Widget build(BuildContext context) => LiveView<MemoryOrigins>(
    stream: _stream,
    onData: (_) => clearNotice(_notice, () => _notice = null),
    onError: _failed,
    builder: (context, data, _) => widget.builder(
      (memory) {
        if (!memory.hasLink) return null;
        if (_notice != null) return const Text('来源暂时无法读取');
        final sources = data?[memory.id];
        if (sources == null || sources.isEmpty) return null;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final source in sources)
              if (source.target == null)
                Text(source.label, style: context.zhixin.text.bodySmall)
              else
                _link(context, memory.id, source),
          ],
        );
      },
      _notice,
      () => setState(() => _subscribe(retry: true)),
    ),
  );

  Widget _link(BuildContext context, String memoryId, MemoryOrigin source) {
    final theme = context.zhixin;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: ValueKey('memory-origin-${source.id}'),
        onTap: () => _open(memoryId, source),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Icon(FLucideIcons.link2, size: 16, color: theme.colors.primary),
              SizedBox(width: theme.space.xs),
              Expanded(
                child: Text(
                  source.label,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _open(String memoryId, MemoryOrigin source) async {
    // 同步或回收站可能已更改目标，点按时核对这条关联，不改用另一条消息。
    final scope = AppScope.of(context);
    final version = scope.dataVersion.value;
    final MemoryOrigin? current;
    try {
      final sources = await scope.memory.edit.origins({memoryId});
      current = sources[memoryId]
          ?.where((item) => item.id == source.id)
          .firstOrNull;
    } catch (error, stack) {
      if (!mounted || scope.dataVersion.value != version) return;
      _failed(error, stack);
      return;
    }
    if (!mounted ||
        scope.dataVersion.value != version ||
        !_ids.contains(memoryId)) {
      return;
    }
    final target = current?.target;
    if (target == null ||
        source.target != target ||
        source.pageNo != current?.pageNo) {
      showToast(
        context,
        target == null ? current?.label ?? '来源已失效' : '来源已变化，请重新查看',
      );
      setState(() => _subscribe(retry: true));
      return;
    }
    switch (target.kind) {
      case ZhixinLinkKind.conversation:
        await openDiscussion(
          context,
          target.id,
          initialMessageId: target.messageId,
        );
      case ZhixinLinkKind.material:
        await openMaterial(context, target.id, pageNo: current?.pageNo);
      case ZhixinLinkKind.question:
        if (current?.attemptId case final attemptId?) {
          final goToQuestion = await _showAttempt(
            context,
            target.id,
            attemptId,
          );
          if (!mounted || scope.dataVersion.value != version || !goToQuestion) {
            return;
          }
        }
        await openLearning(context, target.id);
      default:
        showToast(context, '来源暂时无法打开');
    }
  }
}

/// 一道题可能做过多次，先看来源指向的那次提交。返回或查看原题都不新建作答。
Future<bool> _showAttempt(
  BuildContext context,
  String questionId,
  String attemptId,
) async {
  final stream = AppScope.of(context).chat.learning.watchQuestion(questionId);
  return await showZhixinSheet<bool>(
        context: context,
        title: '当时的作答',
        builder: (context) => StreamBuilder<QuestionView>(
          stream: stream,
          builder: (context, snapshot) {
            if (snapshot.hasError) return const Text('暂时无法读取这次作答，请稍后再试。');
            final view = snapshot.data;
            if (view == null) return const forui.FCircularProgress();
            final attempt = view.attempts
                .where((a) => a.id == attemptId && a.submitted)
                .firstOrNull;
            if (attempt == null) return const Text('来源已删除');
            final theme = context.zhixin;
            return ZhixinSheetList(
              children: [
                Text(view.question.displayTitle, style: theme.text.labelLarge),
                if (attempt.fullAnswerText.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.space.sm),
                    child: SelectableText(attempt.fullAnswerText),
                  ),
                if (attempt.imageHashes.isNotEmpty)
                  QuizAttemptImages(hashes: attempt.imageHashes),
                Text('当时的判断 · ${attemptSummary(attempt)}'),
                if (attempt.modelResult case final result?)
                  Text('AI 批改建议 · ${result.label}'),
                if (attempt.modelBasis case final basis? when basis.isNotEmpty)
                  Text(basis),
                SizedBox(height: theme.space.md),
                forui.FButton(
                  onPress: () => Navigator.of(context).pop(true),
                  child: const Text('查看原题'),
                ),
              ],
            );
          },
        ),
      ) ??
      false;
}
