import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import '../../app_scope.dart';
import '../../domain/models/memory.dart';
import '../shared/copy.dart';
import '../shared/failure_feedback.dart';
import '../shared/live_view.dart';
import 'memory_actions.dart';
import 'memory_origins.dart';
import '../shared/search_page_frame.dart';
import 'navigation.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';

/// 记忆：搭子记得什么，可改、可删、可补一条。
///
/// 记忆是扁平自由文本条目，按置顶常驻、其他记忆与过期记忆分组。
/// 过期后可以延长有效期或删除。已删除的条目不在这里出现，可从
/// 右上角查找里筛选并恢复。
class MemoryPage extends StatefulWidget {
  const MemoryPage({super.key});

  @override
  State<MemoryPage> createState() => _MemoryPageState();
}

class _MemoryPageState extends State<MemoryPage>
    with FailureReporting<MemoryPage> {
  /// 记忆页一屏的订阅：记忆条目。
  ///
  /// 保存、删除与撤销之后的重新读取都由数据层完成，页面不再自己重读。
  Stream<List<Memory>>? _stream;

  /// 读取失败时就地说明；有内容时仍显示上一份结果。
  String? _notice;

  final ScrollController _scroll = ScrollController();
  bool _telemetryRecorded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 页面要读应用根上的仓库，等依赖就绪之后再订阅。
    final scope = AppScope.of(context);
    if (!_telemetryRecorded) {
      _telemetryRecorded = true;
      scope.recordTelemetryFeature('memory');
    }
    _stream ??= scope.memory.edit.watchMemories();
  }

  void _onReadError(Object error, StackTrace stack) => reportFailure(
    error,
    stack,
    action: '读取记忆',
    kind: 'memory_read',
    next: retryInline,
    show: (message) => _notice = message,
  );

  /// 读取失败后的重试：换一条新流，读到结果之前保留已经显示的条目。
  void _reload() {
    setState(() {
      _notice = null;
      _stream = AppScope.of(context).memory.edit.watchMemories();
    });
  }

  void _clearNotice() => clearNotice(_notice, () => _notice = null);

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: AppScope.of(context).dataVersion,
    builder: (context, version, _) => _memoryPage(context, version),
  );

  Widget _memoryPage(BuildContext context, int version) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: const Text('记忆'),
        showBack: true,
        actions: [
          ZhixinHeaderAction(
            icon: FLucideIcons.search,
            tooltip: '查找记忆',
            onPressed: () => openSearchPage(context, range: SearchRange.memory),
          ),
          ZhixinHeaderAction(
            icon: FLucideIcons.plus,
            tooltip: '添加记忆',
            onPressed: () => addMemory(context),
          ),
        ],
      ),
      child: LiveView<List<Memory>>(
        key: ValueKey(version),
        stream: _stream,
        onError: _onReadError,
        onData: (_) => _clearNotice(),
        builder: (context, memories, loading) => MemoryOriginsView(
          memories: memories ?? const [],
          builder: (source, sourceNotice, retrySources) {
            final entries = loading
                ? <Widget Function(BuildContext)>[
                    if (_notice == null) (_) => const DelayedListSkeleton(),
                  ]
                : _entries(
                    theme,
                    memories!,
                    AppScope.of(context).timePolicy.now,
                    source,
                  );
            final notice = _notice ?? sourceNotice;
            final itemCount = (notice != null ? 1 : 0) + entries.length;
            return ListView.builder(
              controller: _scroll,
              dragStartBehavior: pageDragStartBehavior,
              padding: theme.space.scrollInsets(context),
              itemCount: itemCount,
              itemBuilder: (context, index) {
                var cursor = index;
                if (notice != null) {
                  if (cursor == 0) {
                    return InlineNotice(
                      message: notice,
                      onRetry: _notice != null ? _reload : retrySources,
                    );
                  }
                  cursor--;
                }
                return entries[cursor](context);
              },
            );
          },
        ),
      ),
    );
  }

  /// 过期的置顶记忆保留用户的置顶选择，但不再列为常驻。
  List<Widget Function(BuildContext)> _entries(
    ZhixinTheme theme,
    List<Memory> memories,
    DateTime now,
    MemorySourceLine source,
  ) {
    final active = memories.where((memory) => memory.active).toList();
    if (active.isEmpty) {
      return [
        (_) => EmptyCard(
          icon: FLucideIcons.brain,
          title: emptyMemory,
          description: memoryEmptyDescription,
          action: forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: () => addMemory(context),
            prefix: const Icon(FLucideIcons.plus),
            child: const Text('添加记忆'),
          ),
        ),
      ];
    }

    final pinned = <Memory>[];
    final normal = <Memory>[];
    final expired = <Memory>[];
    for (final memory in active) {
      if (!memory.isValidAt(now)) {
        expired.add(memory);
      } else if (memory.isPinned) {
        pinned.add(memory);
      } else {
        normal.add(memory);
      }
    }
    final sections = <(String title, List<Memory> items)>[
      if (pinned.isNotEmpty) ('置顶常驻', pinned),
      if (normal.isNotEmpty) (pinned.isEmpty ? '有效记忆' : '其他记忆', normal),
      if (expired.isNotEmpty) ('过期记忆', expired),
    ];

    final builders = <Widget Function(BuildContext)>[];
    var first = true;
    for (final (title, ordered) in sections) {
      final isFirstSection = first;
      if (sections.length > 1 || normal.isEmpty) {
        builders.add(
          (_) => SectionHeading(title: title, first: isFirstSection),
        );
      }
      if (ordered.length <= 6) {
        builders.add(
          (context) => GroupCard(
            children: [
              for (final memory in ordered)
                memoryRow(context, memory, sourceLine: source(memory)),
            ],
          ),
        );
      } else {
        for (var i = 0; i < ordered.length; i++) {
          final memory = ordered[i];
          final sliceIndex = i;
          final sliceCount = ordered.length;
          builders.add(
            (context) => GroupCardSlice(
              index: sliceIndex,
              count: sliceCount,
              child: memoryRow(context, memory, sourceLine: source(memory)),
            ),
          );
        }
      }
      first = false;
    }

    return builders;
  }
}
