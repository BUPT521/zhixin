import 'package:flutter/animation.dart';

/// 只用来计数监听的动画替身：父动画由用例持有，据此核对派生动画有没有向它登记监听。
///
/// `Animation` 本身不暴露监听数量，而 `CurvedAnimation` 在构造时就向父动画登记一个
/// 状态监听，只有 `dispose` 才会移除。把父动画换成这个替身之后，每挂一次监听计数就
/// 加一，因此可以直接断言「反复构建之后仍然是零」，不必依赖实现细节或者截图。
class CountingAnimation extends Animation<double> {
  final List<VoidCallback> _listeners = <VoidCallback>[];
  final List<AnimationStatusListener> _statusListeners =
      <AnimationStatusListener>[];

  double _value = 0;
  AnimationStatus _status = AnimationStatus.forward;

  /// 累计挂上的值监听数。
  int listenerAdds = 0;

  /// 累计挂上的状态监听数。
  int statusListenerAdds = 0;

  /// 累计摘掉的状态监听数。
  int statusListenerRemoves = 0;

  @override
  double get value => _value;

  set value(double next) {
    _value = next;
    for (final listener in List<VoidCallback>.of(_listeners)) {
      listener();
    }
  }

  @override
  AnimationStatus get status => _status;

  set status(AnimationStatus next) {
    _status = next;
    for (final listener in List<AnimationStatusListener>.of(_statusListeners)) {
      listener(next);
    }
  }

  @override
  void addListener(VoidCallback listener) {
    listenerAdds += 1;
    _listeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }

  @override
  void addStatusListener(AnimationStatusListener listener) {
    statusListenerAdds += 1;
    _statusListeners.add(listener);
  }

  @override
  void removeStatusListener(AnimationStatusListener listener) {
    statusListenerRemoves += 1;
    _statusListeners.remove(listener);
  }
}
