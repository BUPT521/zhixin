import 'dart:async';

import 'package:flutter/foundation.dart'
    show ValueNotifier, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';

import '../../application/focus_timer.dart';

/// 专注计时的系统通知入口，以及系统不可用时的降级。
///
/// 计时本身不依赖通知：读数一直按 `app_meta` 里的壁钟状态算，切后台、锁屏或
/// 进程被回收之后重新打开仍然是准确的。通知只是让用户离开应用之后还能看见
/// 计时；系统没有实现、没有授权或被用户关掉时，这里只把 [posted] 置假，界面
/// 据此说明“应用内计时照常”，不重复尝试、也不打断计时。
///
/// 与 [StudySurface] 一样挂在首页壳上：它只随应用根会话存在，不随某个页面
/// 出现或消失；页面之间切换时通知不会断。
class FocusSurface {
  FocusSurface(this.timer);

  final FocusTimer timer;

  static const MethodChannel channel = MethodChannel('com.zhixin.app/focus');

  /// 只有 Android 实现了专注通知；其他平台直接按不可用处理。
  static bool get supported => defaultTargetPlatform == TargetPlatform.android;

  /// 最近一次通知是否真的发出；为空表示还没有同步过。
  static final ValueNotifier<bool?> posted = ValueNotifier<bool?>(null);

  bool _attached = false;
  int _sequence = 0;

  /// 上一次通知内容的签名：读数每秒变一次，但通知只在状态变化时重发。
  String _postedSignature = '';

  void attach() {
    if (_attached) return;
    _attached = true;
    timer.addListener(_onTimerChanged);
    unawaited(refresh());
  }

  void dispose() {
    timer.removeListener(_onTimerChanged);
  }

  /// 回到前台或换库之后重新读一次计时状态，再按新读数同步通知。
  Future<void> refresh() async {
    try {
      await timer.load();
    } catch (_) {
      // 库正在关闭或换空间时读不到状态；通知保持原样，等下一次回到前台再试。
      return;
    }
    unawaited(_sync());
  }

  void _onTimerChanged() => unawaited(_sync());

  Future<void> _sync() async {
    final state = timer.state;
    final signature = state.isActive
        ? '${state.status.name}|${state.instanceId}|'
              '${state.countdownSeconds}|${state.needsConfirmation}|'
              '${state.isPaused ? timer.elapsed.inSeconds : 0}'
        : '';
    if (signature == _postedSignature) return;
    _postedSignature = signature;
    final sequence = ++_sequence;
    if (!state.isActive) {
      await _invoke<void>('clear');
      if (sequence == _sequence) posted.value = false;
      return;
    }
    final ok =
        await _invoke<bool>('sync', {
          'status': state.status.name,
          'elapsedMs': timer.elapsed.inMilliseconds,
          'countdownSeconds': state.countdownSeconds,
          'needsConfirmation': state.needsConfirmation,
        }) ??
        false;
    if (sequence == _sequence) posted.value = ok;
  }

  /// 打开系统通知设置；系统没有对应页面时返回假。
  static Future<bool> openSettings() async =>
      await _invoke<bool>('settings') ?? false;

  static Future<bool> canPromote() async =>
      await _invoke<bool>('canPromote') ?? false;

  static Future<T?> _invoke<T>(String method, [Object? argument]) async {
    if (!supported) return null;
    try {
      return await channel.invokeMethod<T>(method, argument);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }
}
