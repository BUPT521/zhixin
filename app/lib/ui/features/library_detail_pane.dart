import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_header.dart';
import '../shared/space_switch_guard.dart';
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

  // 窗口收窄只改变布局，保留当前导航及其上所有页面。重新变宽时让当前页
  // 继续占满窗口，返回列表后再恢复左右分栏。
  bool _canSplit = false;
  bool get split => _canSplit && !_fullPage;
  bool _fullPage = false;
  bool get fullPage => _fullPage;

  void updateLayout({required bool canSplit}) {
    if (_canSplit == canSplit) return;
    _canSplit = canSplit;
    if (!canSplit && _current != null) _fullPage = true;
    notifyListeners();
  }

  final _navigator = GlobalKey<NavigatorState>(debugLabel: 'library-pane');
  Completer<void>? _closing;
  int _showSequence = 0;

  /// 等当前页离开的最长时间；超过说明它选择留下（例如退回编辑订正）。
  static const Duration leaveTimeout = Duration(seconds: 2);

  Future<void> show(LibraryDetail next) async {
    if (_current == next) return;
    final sequence = ++_showSequence;
    _finishClosing();
    final navigator = _navigator.currentState;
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
    _fullPage = !_canSplit;
    notifyListeners();
  }

  /// 列表中已确认删除当前材料，关闭相应的详情。
  void clear() {
    _showSequence++;
    if (_current case final detail?) _removed(detail);
  }

  void _finishClosing() {
    final closing = _closing;
    _closing = null;
    if (closing != null && !closing.isCompleted) closing.complete();
  }

  void _removed(LibraryDetail detail) {
    if (_current != detail) return;
    _current = null;
    _fullPage = false;
    _finishClosing();
    notifyListeners();
  }

  @override
  void dispose() {
    // 切换学习空间时，等待旧作答保存的换页请求也随之作废。
    _showSequence++;
    _finishClosing();
    super.dispose();
  }
}

/// 宽屏学习库的右栏：自己的一层导航，第一层是空白说明，选中一项时叠上对应
/// 页面；页面里继续打开的内容也留在右栏（界面重设计方案第 6 节）。
///
/// 右栏页面与整页打开时是同一个组件。共享元素转场只属于根导航，右栏关闭
/// [HeroMode]，列表行与右栏标题用同一个标签时不会互相冲突。
class LibraryDetailPane extends StatelessWidget {
  const LibraryDetailPane({
    super.key,
    required this.controller,
    required this.activeTab,
    required this.tabIndex,
  });

  final LibraryPaneController controller;
  final ValueListenable<int> activeTab;
  final int tabIndex;

  @override
  Widget build(BuildContext context) {
    final detail = controller.current;
    return ValueListenableBuilder<int>(
      valueListenable: activeTab,
      builder: (context, tab, child) {
        final active =
            tab == tabIndex && detail != null && !SpaceSwitchScope.of(context);
        return PopScope<Object?>(
          canPop: !active,
          onPopInvokedWithResult: (didPop, _) {
            // 即便其他返回拦截器阻止了根路由退出，后台学习库也不能跟着返回。
            if (didPop || !active) return;
            unawaited(controller._navigator.currentState?.maybePop());
          },
          child: child!,
        );
      },
      child: HeroMode(
        enabled: false,
        child: Navigator(
          key: controller._navigator,
          pages: [
            const _PaneEmptyPage(),
            if (detail != null) _PaneDetailPage(detail, controller),
          ],
          onDidRemovePage: (page) {
            if (page is _PaneDetailPage) controller._removed(page.detail);
          },
        ),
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
  Widget buildChild(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, child) =>
        ZhixinPaneRoot(split: controller.split, child: child!),
    child: switch (detail.kind) {
      LibraryDetailKind.question => questionDetailPane(
        detail.id,
        freshAttempt: detail.freshAttempt,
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
