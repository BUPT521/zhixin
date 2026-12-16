import 'dart:async';

import '../domain/models/study.dart';
import '../domain/models/write_result.dart';
import 'study_log_service.dart';

/// 每秒触发一次的回调来源；默认用周期定时器，单元测试传入可控的假实现。
typedef FocusTicker = Timer Function(Duration interval, void Function() onTick);

/// 专注计时的界面状态：跨页面共享的唯一读数，每秒按壁钟重算。
///
/// 计时器本身由 [StudyLogService] 持久化在 `app_meta`，这里只负责三件事：
/// 把当前状态读成界面可用的读数、运行期间每秒通知订阅者、到达倒计时目标或
/// 120 分钟上限时自动暂停。页面离开、锁屏或进程重启都不影响读数，因为读数
/// 始终由起点与累计毫秒按当前壁钟算出，而不是在内存里累加。
///
/// 应用层不引 `package:flutter`，订阅用最朴素的回调列表；界面把回调接到
/// `setState` 或 `AnimatedBuilder` 上即可。
class FocusTimer {
  FocusTimer({
    required this.logs,
    FocusTicker? ticker,
    this.tickInterval = const Duration(seconds: 1),
  }) : _ticker = ticker ?? _periodic;

  final StudyLogService logs;

  /// 每秒刷新一次读数；测试可以把间隔与触发时机换成可控的值。
  final Duration tickInterval;
  final FocusTicker _ticker;
  final List<void Function()> _listeners = [];

  FocusTimerState _state = const FocusTimerState();
  Timer? _ticking;
  bool _busy = false;
  bool _pausing = false;

  FocusTimerState get state => _state;
  bool get isActive => _state.isActive;
  bool get isRunning => _state.isRunning;
  bool get isPaused => _state.isPaused;
  bool get needsConfirmation => _state.awaitingConfirmation;

  /// 正在提交开始、暂停、继续或结束；界面据此禁用重复点击。
  bool get busy => _busy;

  /// 正计时为 null，倒计时为开始时选定的目标秒数。
  int? get countdownSeconds => _state.countdownSeconds;

  DateTime get _now => logs.runtime.policy.now;

  /// 已经过的有效时长，按倒计时目标与 120 分钟上限截断。
  Duration get elapsed =>
      Duration(milliseconds: _state.cappedElapsedMillisAt(_now));

  /// 倒计时剩余秒数；正计时为空。
  int? get remainingSeconds {
    final target = _state.countdownSeconds;
    if (target == null) return null;
    final left = target - elapsed.inMilliseconds / 1000;
    return left <= 0 ? 0 : left.ceil();
  }

  void addListener(void Function() listener) {
    if (!_listeners.contains(listener)) _listeners.add(listener);
  }

  void removeListener(void Function() listener) => _listeners.remove(listener);

  void _notify() {
    for (final listener in List<void Function()>.of(_listeners)) {
      listener();
    }
  }

  /// 读一次持久化状态；应用启动、切换空间与回到前台时调用。
  Future<void> load() async {
    _state = await logs.focusState();
    _syncTicker();
    _notify();
  }

  /// 开始一轮专注；已有暂停中的那一轮会接着累计。
  Future<void> start({
    int? countdownSeconds,
    String? goalId,
    String? materialId,
    String? conversationId,
    String note = '',
  }) => _run(() async {
    _state = await logs.startFocus(
      countdownSeconds: countdownSeconds,
      goalId: goalId,
      materialId: materialId,
      conversationId: conversationId,
      note: note,
    );
  });

  Future<void> pause() => _run(() async {
    _state = await logs.pauseFocus();
  });

  /// 继续暂停中的计时；归零后开始新的一轮同样走这里。
  Future<void> resume() => _run(() async {
    _state = await logs.startFocus();
  });

  /// 结束并结算本轮专注；不足一秒或时长待确认时按服务的结论跳过。
  Future<WriteResult> finish() =>
      _runResult(() => logs.finishFocus(instanceId: _state.instanceId));

  /// 确认一条起止时间异常的记录，按用户选定或建议的秒数结算。
  Future<WriteResult> confirm(int seconds) => _runResult(
    () => logs.confirmFocus(seconds: seconds, instanceId: _state.instanceId),
  );

  /// 放弃本轮专注，不计入学习时长。
  Future<void> discard() => _run(() async {
    await logs.discardFocus();
    _state = const FocusTimerState();
  });

  /// 换算一次读数，并在到达目标时自动暂停。
  ///
  /// 每秒由定时器调用；界面每次通知都按壁钟重新读数，所以切后台再回来时
  /// 显示的时间会自动对上，不依赖期间是否真的收到过 tick。
  Future<void> tick() async {
    if (!isActive) return;
    _notify();
    if (!isRunning || _pausing) return;
    final target =
        _state.countdownMillis ?? FocusTimerState.maxDuration.inMilliseconds;
    if (_state.elapsedMillisAt(_now) < target) return;
    _pausing = true;
    try {
      _state = await logs.pauseFocus();
    } catch (_) {
      // 读数照常走；下一 tick 再试，不把一次失败留给界面。
    } finally {
      _pausing = false;
      _syncTicker();
      _notify();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    _busy = true;
    _notify();
    try {
      await action();
    } finally {
      _busy = false;
      _syncTicker();
      _notify();
    }
  }

  Future<WriteResult> _runResult(Future<WriteResult> Function() action) async {
    if (_busy) return const WriteResult.skipped('上一次专注操作还没有结束');
    _busy = true;
    _notify();
    try {
      return await action();
    } finally {
      _state = await logs.focusState();
      _busy = false;
      _syncTicker();
      _notify();
    }
  }

  void _syncTicker() {
    if (_state.isRunning) {
      _ticking ??= _ticker(tickInterval, () {
        unawaited(tick());
      });
    } else {
      _ticking?.cancel();
      _ticking = null;
    }
  }

  void dispose() {
    _ticking?.cancel();
    _ticking = null;
    _listeners.clear();
  }

  static Timer _periodic(Duration interval, void Function() onTick) =>
      Timer.periodic(interval, (_) => onTick());
}
