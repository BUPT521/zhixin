import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// 一级栏目的活动与预读监听：切栏或预读放行时回调，页面销毁时自动退订。
///
/// “现在、记录、安排、我的”四页原先各自订阅 `activeTab` 与 `preload` 并
/// 在 `didUpdateWidget` 与 `dispose` 里维护监听；这里统一订阅与判断，页面只
/// 声明监听对象并实现收到变化后的动作。
mixin TabAwareState<T extends StatefulWidget> on State<T> {
  ValueListenable<int>? _watchedTab;
  ValueListenable<bool>? _watchedPreload;

  /// 底栏当前下标；二级详情入口脱离底栏时返回空，按常驻活动处理。
  ValueListenable<int>? get tabActiveListenable;

  /// 当前页面在底栏中的下标。
  int get tabIndex;

  /// 底栏放行预读的开关；不需要预读的首页返回空。
  ValueListenable<bool>? get tabPreloadListenable => null;

  /// 当前栏目是否处于前台显示。
  bool get isTabActive =>
      tabActiveListenable == null || tabActiveListenable!.value == tabIndex;

  /// 处于前台或者底栏已经放行预读时为真，可以开始首读或订阅。
  bool get shouldReadTab =>
      isTabActive || (tabPreloadListenable?.value ?? false);

  /// 切到当前栏目时触发。
  void onTabBecameActive() {}

  /// 生成开始或结束时重画当前栏目；不在前台时不重建。
  ///
  /// 首页与记录页原先各写一份同样的 mounted 与前台判断，这里只留一处；两页
  /// 把它直接登记为 `DiscussionActivity.generating` 的监听器。
  void repaintOnGeneratingChanged() {
    if (!mounted || !isTabActive) return;
    setState(() {});
  }

  /// 预读开关通知时触发；默认转发到 [onTabBecameActive]。
  void onTabPreloadReady() => onTabBecameActive();

  void _syncTabListeners() {
    final active = tabActiveListenable;
    if (!identical(active, _watchedTab)) {
      _watchedTab?.removeListener(_handleTabChanged);
      _watchedTab = active;
      active?.addListener(_handleTabChanged);
    }
    final preload = tabPreloadListenable;
    if (!identical(preload, _watchedPreload)) {
      _watchedPreload?.removeListener(_handlePreloadChanged);
      _watchedPreload = preload;
      preload?.addListener(_handlePreloadChanged);
    }
  }

  void _handleTabChanged() {
    if (!mounted || !isTabActive) return;
    onTabBecameActive();
  }

  void _handlePreloadChanged() {
    if (!mounted) return;
    onTabPreloadReady();
  }

  @override
  void initState() {
    super.initState();
    _syncTabListeners();
  }

  @override
  void didUpdateWidget(covariant T oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncTabListeners();
  }

  @override
  void dispose() {
    _watchedTab?.removeListener(_handleTabChanged);
    _watchedPreload?.removeListener(_handlePreloadChanged);
    super.dispose();
  }
}
