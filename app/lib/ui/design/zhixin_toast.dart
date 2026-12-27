import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';
import 'zhixin_glass.dart';

class _ToastClearanceEntry {
  _ToastClearanceEntry({required this.order, required this.ridesAboveKeyboard});

  final int order;
  final bool ridesAboveKeyboard;
  bool isCurrent = true;
  double clearanceAboveSafe = 0.0;
}

/// 当前生效的底部控制层：是否随键盘一起上移、在安全区之上占用的净高度。
///
/// 宿主不重建 `FToaster`，只把这份数据换算成它内部 `SafeArea` 的底部内边距；
/// 这里的相等判断用来避免高度没变时通知提示层。
class _ToastClearance {
  const _ToastClearance({
    required this.ridesAboveKeyboard,
    required this.clearanceAboveSafe,
  });

  final bool ridesAboveKeyboard;
  final double clearanceAboveSafe;

  @override
  bool operator ==(Object other) =>
      other is _ToastClearance &&
      other.ridesAboveKeyboard == ridesAboveKeyboard &&
      other.clearanceAboveSafe == clearanceAboveSafe;

  @override
  int get hashCode => Object.hash(ridesAboveKeyboard, clearanceAboveSafe);
}

/// 场景感知的短提示宿主：根据当前可见路由是否带悬浮底栏或悬浮输入条、以及
/// 软键盘高度，把根部短提示抬到它们上方，避免二级页悬空、被键盘遮挡或压在
/// 讨论输入胶囊之上。
///
/// `FToaster` 的样式固定为基础间距，避让高度都换算成它内部 `SafeArea` 的底部
/// 内边距；键盘与底部控制层变化时 `FToaster` 本身不重建，其 `Overlay.wrap`
/// 不会触发 `_entry.markNeedsBuild()`，页面子树因此不跟着重建。
class ZhixinToaster extends StatefulWidget {
  const ZhixinToaster({required this.child, super.key});

  final Widget child;

  static _ZhixinToasterState? _maybeOf(BuildContext context) =>
      context.findAncestorStateOfType<_ZhixinToasterState>();

  @override
  State<ZhixinToaster> createState() => _ZhixinToasterState();
}

class _ZhixinToasterState extends State<ZhixinToaster> {
  final List<_ToastClearanceEntry> _entries = [];
  final ValueNotifier<_ToastClearance?> _clearance = ValueNotifier(null);
  int _nextOrder = 0;
  bool _refreshScheduled = false;

  _ToastClearanceEntry register({required bool ridesAboveKeyboard}) {
    final entry = _ToastClearanceEntry(
      order: _nextOrder++,
      ridesAboveKeyboard: ridesAboveKeyboard,
    );
    _entries.add(entry);
    _scheduleRefresh();
    return entry;
  }

  void unregister(_ToastClearanceEntry entry) {
    if (_entries.remove(entry)) {
      _scheduleRefresh();
    }
  }

  void updateEntry(
    _ToastClearanceEntry entry, {
    required bool isCurrent,
    required double clearanceAboveSafe,
  }) {
    if (!mounted || !_entries.contains(entry)) return;
    if (entry.isCurrent == isCurrent &&
        (entry.clearanceAboveSafe - clearanceAboveSafe).abs() <= 0.5) {
      return;
    }
    entry.isCurrent = isCurrent;
    entry.clearanceAboveSafe = clearanceAboveSafe;
    _scheduleRefresh();
  }

  void _scheduleRefresh() {
    if (!mounted) return;
    final scheduler = SchedulerBinding.instance;
    if (scheduler.schedulerPhase == SchedulerPhase.postFrameCallbacks) {
      _publishClearance();
      return;
    }
    if (_refreshScheduled) return;
    _refreshScheduled = true;
    scheduler.addPostFrameCallback((_) {
      _refreshScheduled = false;
      if (mounted) _publishClearance();
    });
    if (scheduler.schedulerPhase == SchedulerPhase.idle) {
      scheduler.ensureVisualUpdate();
    }
  }

  /// 把当前生效的控制层发布给提示层。控制层在构建期登记时这里只排到帧后，
  /// 避免在构建过程中触发监听方重建；帧后回调期间直接发布，不再多等一帧。
  void _publishClearance() {
    final active = _activeEntry;
    final next = active == null
        ? null
        : _ToastClearance(
            ridesAboveKeyboard: active.ridesAboveKeyboard,
            clearanceAboveSafe: active.clearanceAboveSafe,
          );
    if (next == _clearance.value) return;
    _clearance.value = next;
  }

  _ToastClearanceEntry? get _activeEntry {
    _ToastClearanceEntry? best;
    for (final entry in _entries) {
      if (!entry.isCurrent) continue;
      if (best == null ||
          entry.clearanceAboveSafe > best.clearanceAboveSafe ||
          (entry.clearanceAboveSafe == best.clearanceAboveSafe &&
              entry.order >= best.order)) {
        best = entry;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) => _ToastHostScope(
    clearance: _clearance,
    child: forui.FToaster(
      style: zhixinToasterStyle,
      child: _ToastAppMedia(child: widget.child),
    ),
  );

  @override
  void dispose() {
    _clearance.dispose();
    super.dispose();
  }
}

/// 根部 `FToaster` 的固定底边距：与 [zhixinToasterStyle] 的底部留白同取
/// `ZhixinSpace.lg`；键盘与底部控制层的避让都加在 `SafeArea` 的底部内边距上。
double get _toastBaseGap => const ZhixinSpace().lg;

/// 提示底边到屏幕底需要让出的总高度。与原先按动态间距算出的位置逐项相同，
/// 只是减掉固定底边距后交给 `FToaster` 内部的 `SafeArea` 去消耗。
double _toasterBottomInset(MediaQueryData media, _ToastClearance? active) {
  final safeBottom = media.padding.bottom;
  final keyboardAboveSafe = math.max(0.0, media.viewInsets.bottom - safeBottom);
  final baseGap = _toastBaseGap;
  final bottomPadding = switch (active) {
    null => keyboardAboveSafe + baseGap,
    final entry when entry.ridesAboveKeyboard =>
      keyboardAboveSafe + math.max(baseGap, entry.clearanceAboveSafe),
    final entry => math.max(
      entry.clearanceAboveSafe,
      keyboardAboveSafe + baseGap,
    ),
  };
  return safeBottom + bottomPadding - baseGap;
}

/// 键盘与底部控制层的变化只改这一层：`FToaster` 的样式保持固定，避让高度写进
/// 它内部 `SafeArea` 读取的底部内边距，提示层只重新布局；`FToaster` 仍是同一个
/// widget 实例，`Overlay.wrap` 不会把根部子节点标成需要重建。
class _ToastHostScope extends StatelessWidget {
  const _ToastHostScope({required this.clearance, required this.child});

  final ValueListenable<_ToastClearance?> clearance;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.maybeOf(context);
    if (media == null) return child;
    return ValueListenableBuilder<_ToastClearance?>(
      valueListenable: clearance,
      child: child,
      builder: (context, active, child) => _ToastRootMedia(
        media: media,
        child: MediaQuery(
          data: media.copyWith(
            padding: media.padding.copyWith(
              bottom: _toasterBottomInset(media, active),
            ),
          ),
          child: child!,
        ),
      ),
    );
  }
}

/// 根部原本的 `MediaQuery`：页面子树在避让用的 `MediaQuery` 下面，靠这一层把
/// 键盘与安全区数据原样还回去，页面看到的内边距不因提示避让而改变。
class _ToastRootMedia extends InheritedWidget {
  const _ToastRootMedia({required this.media, required super.child});

  final MediaQueryData media;

  static MediaQueryData? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ToastRootMedia>()?.media;

  @override
  bool updateShouldNotify(_ToastRootMedia oldWidget) =>
      media != oldWidget.media;
}

/// `FToaster` 的子节点就是导航树与页面；把根部原始 `MediaQuery` 还给它们，
/// 提示避让用的底部内边距只作用于 `FToaster` 的提示层。
class _ToastAppMedia extends StatelessWidget {
  const _ToastAppMedia({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = _ToastRootMedia.maybeOf(context);
    return media == null ? child : MediaQuery(data: media, child: child);
  }
}

/// 悬浮控制层给滚动内容让位的高度。
///
/// 底部输入条每次布局都会上报一次高度；差值不足半像素时不更新，避免列表为
/// 亚像素抖动反复重建。首页与讨论页原先各写一份同样的判断，这里只留一处。
class ClearanceNotifier extends ValueNotifier<double> {
  ClearanceNotifier(super.value);

  /// 采纳一次高度上报；变化不超过半像素时保持原值。
  void report(double height) {
    if ((height - value).abs() <= 0.5) return;
    value = height;
  }
}

/// 为当前路由底部的悬浮控制层（如底栏或讨论输入条）向最近的 [ZhixinToaster]
/// 登记实际占用的净高度；当页面随路由切换退居后台或弹出层遮挡时自动失效。
class ZhixinToastClearance extends StatefulWidget {
  const ZhixinToastClearance({
    required this.child,
    this.gap = 12.0,
    this.ridesAboveKeyboard = false,
    this.active = true,
    this.includesBottomPadding = true,
    this.extraClearanceAboveSafe = 0.0,
    this.onHeightChanged,
    super.key,
  });

  final Widget child;
  final double gap;

  /// 控制层是否在键盘弹出时随内容区一起抬升到键盘上方；输入条为真，
  /// 停在键盘背后的首页底栏为假。
  final bool ridesAboveKeyboard;

  /// 同一路由内存在多个常驻页签时，由外层标出当前是否处于前台。
  final bool active;

  /// 被测量的子树本身是否已经包含 `MediaQuery.padding.bottom`。
  final bool includesBottomPadding;

  /// 叠加在系统底部安全区与键盘之上的额外起点偏移（如底栏高度）。
  final double extraClearanceAboveSafe;

  /// 可选的高度变化回调，供外部（如列表留白）复用同一次布局测量。
  final ValueChanged<double>? onHeightChanged;

  @override
  State<ZhixinToastClearance> createState() => _ZhixinToastClearanceState();
}

class _ZhixinToastClearanceState extends State<ZhixinToastClearance> {
  _ZhixinToasterState? _host;
  _ToastClearanceEntry? _entry;
  bool _isCurrent = true;
  double _safeBottom = 0.0;
  double? _lastHeight;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextHost = ZhixinToaster._maybeOf(context);
    if (nextHost != _host) {
      if (_entry case final oldEntry?) {
        _host?.unregister(oldEntry);
        _entry = null;
      }
      _host = nextHost;
      if (nextHost != null) {
        _entry = nextHost.register(
          ridesAboveKeyboard: widget.ridesAboveKeyboard,
        );
      }
    }
    _isCurrent = widget.active && (ModalRoute.of(context)?.isCurrent ?? true);
    // 这里要的是系统安全区，不是被键盘吃掉之后剩下的 padding：被测量的子树
    // 里包含的那段底部留白是 Home Indicator，与键盘无关。
    _safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    _sync();
  }

  @override
  void didUpdateWidget(covariant ZhixinToastClearance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.ridesAboveKeyboard != widget.ridesAboveKeyboard &&
        _host != null) {
      if (_entry case final oldEntry?) {
        _host!.unregister(oldEntry);
      }
      _entry = _host!.register(ridesAboveKeyboard: widget.ridesAboveKeyboard);
    }
    _isCurrent = widget.active && (ModalRoute.of(context)?.isCurrent ?? true);
    _sync();
  }

  @override
  void dispose() {
    if (_entry case final entry?) {
      _host?.unregister(entry);
    }
    super.dispose();
  }

  void _handleHeight(double height) {
    if (!mounted) return;
    _lastHeight = height;
    widget.onHeightChanged?.call(height);
    _sync();
  }

  void _sync() {
    final host = _host;
    final entry = _entry;
    if (host == null || entry == null) return;
    final height = _lastHeight;
    final baseHeight = height == null
        ? 0.0
        : widget.includesBottomPadding
        ? math.max(0.0, height - _safeBottom)
        : height;
    final clearance = height == null
        ? 0.0
        : baseHeight + widget.extraClearanceAboveSafe + widget.gap;
    host.updateEntry(
      entry,
      isCurrent: _isCurrent,
      clearanceAboveSafe: clearance,
    );
  }

  @override
  Widget build(BuildContext context) =>
      _HeightObserver(onHeightChanged: _handleHeight, child: widget.child);
}

class _HeightObserver extends SingleChildRenderObjectWidget {
  const _HeightObserver({required this.onHeightChanged, required super.child});

  final ValueChanged<double> onHeightChanged;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHeightObserver(onHeightChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderHeightObserver renderObject,
  ) {
    renderObject.onHeightChanged = onHeightChanged;
  }
}

class _RenderHeightObserver extends RenderProxyBox {
  _RenderHeightObserver(this.onHeightChanged);

  ValueChanged<double> onHeightChanged;
  double? _lastHeight;

  @override
  void performLayout() {
    super.performLayout();
    final height = size.height;
    if (_lastHeight == null || (height - _lastHeight!).abs() > 0.5) {
      _lastHeight = height;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        onHeightChanged(height);
      });
    }
  }
}

/// 页面底部的短提示统一走 Forui 的 FToaster，外形为悬浮液态玻璃胶囊。
///
/// 原来各页直接调 ScaffoldMessenger.showSnackBar，提示随 Material 的 SnackBar
/// 样式走；由 [ZhixinToaster] 动态对齐当前页面底部悬浮控制层或软键盘上方，
/// 与底栏共用同一套高圆角、背景模糊、切面高光描边与纯净外投影；系统开启
/// “减少透明度”或“高对比度”时退回不透明实色胶囊。测试里单独构建页面时
/// 可包 [ZhixinToaster] 或 `FToaster`。
void showToast(BuildContext context, String message) {
  _showGlassToast(
    context,
    message: message,
    verticalInset: _textToastInset,
    duration: toastDuration(context),
  );
}

/// 纯文字提示的上下内边距：一行文字 16 高，加上两边各 16，提示高 48。
const double _textToastInset = 16;

/// 带按钮提示的上下内边距：按钮本身 44 高，上下各留 2，提示与文字那条同为 48。
///
/// Forui 默认的上下内边距是 14，纯文字提示 44 高，带按钮的会被按钮撑到 72，
/// 同一页先后出现的两条提示一高一矮，所以这里只改上下内边距，左右配合胶囊曲率留白。
/// 提示里的按钮不跟表单控件一起长高：提示的高度按一行文字与这条内边距算，
/// 按钮跟着控件变成 48 会把胶囊撑到 52，与纯文字那条又对不齐。
const double _actionToastInset = 2;

/// 提示里操作按钮的最小可点区域；与提示自身的 48 高对齐。
const double _toastActionHeight = 44;

void _showGlassToast(
  BuildContext context, {
  required String message,
  required double verticalInset,
  required Duration duration,
  Widget Function(BuildContext context, forui.FToasterEntry entry)?
  suffixBuilder,
}) {
  // 提示可能含有换行，先合成一段，再按按钮以外的可用宽度折行。
  final text = message.trim().replaceAll(RegExp(r'\s+'), ' ');
  final reduceTransparency = context.reduceTransparency;
  final styleDelta = _toastStyle(
    context,
    vertical: verticalInset,
    hasSuffix: suffixBuilder != null,
    reduceTransparency: reduceTransparency,
  );
  forui.showRawFToast(
    context: context,
    style: styleDelta,
    duration: duration,
    builder: (toastContext, entry) => ZhixinLiquidGlass(
      subtleShadow: true,
      child: forui.FToast(
        title: Text(
          text,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          semanticsLabel: message,
        ),
        style: styleDelta,
        suffix: suffixBuilder?.call(toastContext, entry),
      ),
    ),
  );
}

forui.FToastStyleDelta _toastStyle(
  BuildContext context, {
  required double vertical,
  required bool hasSuffix,
  required bool reduceTransparency,
}) {
  return forui.FToastStyleDelta.delta(
    decoration: const forui.DecorationDelta.value(BoxDecoration()),
    padding: forui.EdgeInsetsGeometryDelta.value(
      EdgeInsets.fromLTRB(20, vertical, hasSuffix ? 10 : 20, vertical),
    ),
    motion: reduceTransparency
        ? const forui.FToastMotionDelta.context()
        : const forui.FToastMotionDelta.delta(
            // 进出场保持合成层不透明度为 1，避免 Opacity SaveLayer 在入场末帧触发毛玻璃闪烁。
            entranceDismissFadeTween: forui.FImmutableTween(
              begin: 1.0,
              end: 1.0,
            ),
          ),
  );
}

forui.FButtonStyleDelta _actionButtonStyle(BuildContext context) {
  final theme = context.zhixin;
  final pressedBg = theme.colors.pressed;
  final pillShape = RoundedSuperellipseBorder(borderRadius: theme.radius.pill);
  return forui.FButtonStyleDelta.delta(
    decoration: .delta([
      .base(forui.DecorationDelta.value(ShapeDecoration(shape: pillShape))),
      .exact({.hovered, .pressed}, .shapeDelta(color: pressedBg)),
    ]),
    contentStyle: const .delta(
      constraints: BoxConstraints(
        minWidth: _toastActionHeight,
        minHeight: _toastActionHeight,
      ),
    ),
  );
}

/// 短提示自动收起的时长：手机上 3 秒，桌面上 5 秒。
///
/// 提示落在下方之后挡住的内容少，手机上读完一句用不了几秒，收起得早一些；
/// 桌面上鼠标可以移到提示上展开再看，保留 Forui 默认的 5 秒。带按钮的提示
/// 不按这个时长，见 [showActionToast]。
Duration toastDuration(BuildContext context) =>
    switch (Theme.of(context).platform) {
      TargetPlatform.android ||
      TargetPlatform.iOS ||
      TargetPlatform.fuchsia => const Duration(seconds: 3),
      _ => const Duration(seconds: 5),
    };

/// 带一个操作按钮的提示，用在可以撤销的提交与需要补一步配置的失败上。
///
/// 按钮放在提示的尾部；点过之后先收起提示，再执行原来的动作。带按钮的提示
/// 要留出看清提示再点按钮的时间，手机上同样按 Forui 默认的 5 秒收起。
void showActionToast(
  BuildContext context,
  String message, {
  required String label,
  required VoidCallback onPressed,
}) {
  _showGlassToast(
    context,
    message: message,
    verticalInset: _actionToastInset,
    duration: const Duration(seconds: 5),
    suffixBuilder: (toastContext, entry) => forui.FButton(
      variant: forui.FButtonVariant.ghost,
      size: forui.FButtonSizeVariant.sm,
      mainAxisSize: MainAxisSize.min,
      style: _actionButtonStyle(toastContext),
      onPress: () {
        entry.dismiss();
        onPressed();
      },
      child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
    ),
  );
}
