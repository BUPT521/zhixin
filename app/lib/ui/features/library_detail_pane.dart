import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_header.dart';
import 'navigation.dart';

/// 学习库右栏里打开的一项：一道题（可直接开始新作答）、一份材料或一条讨论。
@immutable
class LibraryDetail {
  const LibraryDetail.question(this.id, {this.freshAttempt = false})
    : kind = LibraryDetailKind.question;
  const LibraryDetail.material(this.id)
    : kind = LibraryDetailKind.material,
      freshAttempt = false;
  const LibraryDetail.discussion(this.id)
    : kind = LibraryDetailKind.discussion,
      freshAttempt = false;

  final LibraryDetailKind kind;
  final String id;
  final bool freshAttempt;

  @override
  bool operator ==(Object other) =>
      other is LibraryDetail &&
      other.kind == kind &&
      other.id == id &&
      other.freshAttempt == freshAttempt;

  @override
  int get hashCode => Object.hash(kind, id, freshAttempt);
}

enum LibraryDetailKind { question, material, discussion }

/// 右栏当前打开的一项，以及换一项之前先让当前页按自己的规则离开。
///
/// 列表点按只调 [show]；右栏里的页面被返回或关闭时由 [LibraryDetailPane] 清空
/// [current]。换项之前先请当前页离开：题目页会先落下草稿，订正视图未确认时
/// 留在原页，这时不换，避免一次点按把没保存的内容丢掉。
class LibraryPaneController extends ChangeNotifier {
  LibraryDetail? _current;
  LibraryDetail? get current => _current;

  // 缩窄时题目页先卸载，随后列表在同一帧末尾接走草稿。关闭或换题时无需保留。
  QuestionPaneHandoff? _questionHandoff;
  QuestionPaneHandoff? get questionHandoff => _questionHandoff;

  GlobalKey<NavigatorState>? _navigator;
  Completer<void>? _closing;
  int _showSequence = 0;

  /// 等当前页离开的最长时间；超过说明它选择留下（例如退回编辑订正）。
  static const Duration leaveTimeout = Duration(seconds: 2);

  Future<void> show(LibraryDetail next) async {
    if (_current == next) return;
    final sequence = ++_showSequence;
    final previousClosing = _closing;
    _closing = null;
    if (previousClosing != null && !previousClosing.isCompleted) {
      previousClosing.complete();
    }
    final navigator = _navigator?.currentState;
    if (_current != null && navigator != null) {
      // 右栏里从详情继续打开的页面先收起，再请详情本身离开。
      navigator.popUntil(
        (route) => route.settings is _PaneDetailPage || route.isFirst,
      );
      final closing = _closing = Completer<void>();
      await navigator.maybePop();
      if (sequence != _showSequence) return;
      try {
        await closing.future.timeout(leaveTimeout);
      } on TimeoutException {
        if (identical(_closing, closing)) _closing = null;
        return;
      }
      if (sequence != _showSequence) return;
    }
    _current = next;
    _questionHandoff = null;
    notifyListeners();
  }

  /// 不经过页面自己的离开规则直接清空；用于窗口变窄、详情改为整页打开。
  LibraryDetail? take() {
    _showSequence++;
    final closing = _closing;
    _closing = null;
    if (closing != null && !closing.isCompleted) closing.complete();
    final detail = _current;
    if (detail == null) return null;
    _current = null;
    _questionHandoff = null;
    notifyListeners();
    return detail;
  }

  void _removed(LibraryDetail detail) {
    if (_current != detail) return;
    _current = null;
    _questionHandoff = null;
    final closing = _closing;
    _closing = null;
    if (closing != null && !closing.isCompleted) closing.complete();
    notifyListeners();
  }
}

/// 宽屏学习库的右栏：自己的一层导航，第一层是空白说明，选中一项时叠上对应
/// 页面；页面里继续打开的内容也留在右栏（界面重设计方案第 6 节）。
///
/// 右栏页面与整页打开时是同一个组件。共享元素转场只属于根导航，右栏关闭
/// [HeroMode]，列表行与右栏标题用同一个标签时不会互相冲突。
class LibraryDetailPane extends StatefulWidget {
  const LibraryDetailPane({super.key, required this.controller});

  final LibraryPaneController controller;

  @override
  State<LibraryDetailPane> createState() => _LibraryDetailPaneState();
}

class _LibraryDetailPaneState extends State<LibraryDetailPane> {
  final GlobalKey<NavigatorState> _navigator = GlobalKey<NavigatorState>(
    debugLabel: 'library-pane',
  );

  @override
  void initState() {
    super.initState();
    widget.controller._navigator = _navigator;
    widget.controller.addListener(_changed);
  }

  @override
  void didUpdateWidget(covariant LibraryDetailPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    oldWidget.controller.removeListener(_changed);
    oldWidget.controller._navigator = null;
    widget.controller._navigator = _navigator;
    widget.controller.addListener(_changed);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_changed);
    if (widget.controller._navigator == _navigator) {
      widget.controller._navigator = null;
    }
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final detail = widget.controller.current;
    return HeroMode(
      enabled: false,
      child: Navigator(
        key: _navigator,
        pages: [
          const _PaneEmptyPage(),
          if (detail != null) _PaneDetailPage(detail, widget.controller),
        ],
        onDidRemovePage: (page) {
          if (page is _PaneDetailPage) widget.controller._removed(page.detail);
        },
      ),
    );
  }
}

/// 右栏页面推入与退回时的淡入动画。
///
/// 曲线用 [CurveTween] 现推一条派生动画，不构造 `CurvedAnimation`：后者在构造
/// 时向父动画登记一个状态监听，只有 `dispose` 才能移除，而过渡构建器在过渡期间
/// 每帧执行一次，每次构建都会多留一个监听。派生动画不登记监听，反复构建不会累积。
@visibleForTesting
Animation<double> paneFadeAnimation(Animation<double> parent) =>
    parent.drive(CurveTween(curve: const ZhixinMotion().enter));

/// 右栏的两种页面都用同一种短淡入，换一项时不做整页横移。
abstract class _PaneFadePage extends Page<void> {
  const _PaneFadePage({super.key});

  Widget buildChild(BuildContext context);

  @override
  Route<void> createRoute(BuildContext context) {
    final duration = context.motionOf(const ZhixinMotion().standard);
    return PageRouteBuilder<void>(
      settings: this,
      transitionDuration: duration,
      reverseTransitionDuration: duration,
      pageBuilder: (context, _, _) => buildChild(context),
      transitionsBuilder: (context, animation, _, child) =>
          FadeTransition(opacity: paneFadeAnimation(animation), child: child),
    );
  }
}

class _PaneEmptyPage extends _PaneFadePage {
  const _PaneEmptyPage() : super(key: const ValueKey('library-pane-empty'));

  @override
  Widget buildChild(BuildContext context) => const LibraryPaneEmpty();
}

class _PaneDetailPage extends _PaneFadePage {
  _PaneDetailPage(this.detail, this.controller) : super(key: ValueKey(detail));

  final LibraryDetail detail;
  final LibraryPaneController controller;

  @override
  Widget buildChild(BuildContext context) => ZhixinPaneRoot(
    child: switch (detail.kind) {
      LibraryDetailKind.question => questionDetailPane(
        detail.id,
        freshAttempt: detail.freshAttempt,
        onPaneHandoff: (handoff) {
          if (identical(controller.current, detail)) {
            controller._questionHandoff = handoff;
          }
        },
      ),
      LibraryDetailKind.material => materialDetailPane(detail.id),
      LibraryDetailKind.discussion => discussionDetailPane(detail.id),
    },
  );
}

/// 右栏还没有选中任何一项时的说明。
class LibraryPaneEmpty extends StatelessWidget {
  const LibraryPaneEmpty({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ColoredBox(
      color: theme.colors.surface,
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(theme.space.page),
          child: Column(
            key: const ValueKey('library-pane-empty'),
            mainAxisSize: MainAxisSize.min,
            children: [Text('选一道题、一份材料或一条讨论', style: theme.text.titleMedium)],
          ),
        ),
      ),
    );
  }
}
