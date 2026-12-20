import 'package:flutter/widgets.dart';

/// 键盘动画期间向底部输入条提供当帧键盘高度与静息停靠位。
///
/// 根 `MediaQuery` 随键盘每一帧变化，而页面拿到的 `MediaQuery` 已由首页外层把
/// `viewInsets` 归零，页面本身因此不逐帧重建。需要跟随键盘的输入条从这里读取
/// 当帧高度，只让自己的定位外框随通知重建。
class KeyboardInsetScope extends InheritedWidget {
  const KeyboardInsetScope({
    super.key,
    required this.height,
    required this.restingBottom,
    required super.child,
  });

  /// 当帧软键盘的高度，键盘收起时为零。
  final double height;

  /// 键盘收起时输入条底边离页面底边的距离，取当前布局的静息底部留白。
  final double restingBottom;

  static KeyboardInsetScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<KeyboardInsetScope>();

  @override
  bool updateShouldNotify(KeyboardInsetScope oldWidget) =>
      oldWidget.height != height || oldWidget.restingBottom != restingBottom;
}
