import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import '../../ai/llm_client.dart';

/// 回答阶段在界面内的简短提示文案；首字之前与停顿查资料期间共用同一口径。
String answerPhaseLabel(AnswerPhase phase) => switch (phase) {
  AnswerPhase.preparing => '正在准备回答',
  AnswerPhase.thinking => '正在思考',
  AnswerPhase.reading => '正在查阅资料',
  AnswerPhase.writing => '正在回答',
};

/// 渲染器报告尾字还需多久才完全可见，缓冲区返回本轮允许的渐显时间。
typedef FadeBudget = Duration Function(Duration remaining);

/// 讨论页与学习页共用的流式正文缓冲：按帧合并分片、转达回答阶段，并在收尾时
/// 给刚抵达的末尾字符留出极短的渐显落定窗口，避免整段还没淡完就被正式卡片
/// 顶掉而突然跳实。
class StreamingReplyBuffer {
  StreamingReplyBuffer({this.onSettled});

  /// 当异步收尾（排空末段淡入）真正完成时回调；同步完成时不重复回调。
  final VoidCallback? onSettled;

  /// 只让流式正文区域跟着刷新，不带着整页重建。
  final ValueNotifier<String> text = ValueNotifier<String>('');

  /// 模型当前所处阶段，驱动等待提示与工具查资料提示。
  final ValueNotifier<AnswerPhase> phase = ValueNotifier<AnswerPhase>(
    AnswerPhase.preparing,
  );

  /// 为真时表示网络流已结束，仅在等待末段约两百毫秒的淡入收齐。
  final ValueNotifier<bool> settling = ValueNotifier<bool>(false);

  static const Duration _drainWindow = Duration(milliseconds: 220);

  String? _pending;
  bool _flushScheduled = false;
  bool _active = false;
  bool _stopped = false;
  bool _disposed = false;
  Stopwatch? _lastEmitClock;
  Timer? _settleTimer;
  AnswerProgress? _progress;
  VoidCallback? _pendingOnSettled;

  bool get active => _active;

  /// 开始一轮流式回答：清空上轮内容并挂接阶段进度。
  void begin(AnswerProgress? progress) {
    _cancelSettleTimer();
    _detachProgress();
    _stopped = false;
    _active = true;
    settling.value = false;
    _pending = null;
    _lastEmitClock = null;
    text.value = '';
    _attachProgress(progress);
  }

  /// 保持生成状态并清掉占位正文，用在用户消息落库后的衔接点。
  void resume() {
    _cancelSettleTimer();
    _active = true;
    settling.value = false;
    _pending = null;
    _lastEmitClock = null;
    text.value = '';
  }

  /// 流式正文按帧合并：同一帧里收到多少分片都只重排一次。
  void showPartial(String value) {
    if (_disposed || !_active) return;
    _pending = value;
    if (_flushScheduled) return;
    _flushScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _flushScheduled = false;
      _flushPending();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  /// 标记用户主动停止；收尾时立即落定，不再继续等待淡入。
  void markStopped() {
    _stopped = true;
  }

  /// 请求收尾：若刚发出过流式正文且仍在淡入窗口内，最多等待 [_drainWindow]
  /// 排空视觉尾段；主动停止、调用失败或空正文则同步立即完成。窗口从最后一次
  /// 分片起算，收尾请求之后迟到的分片会重新计时，末尾不会被提前截断。
  void requestSettle({bool immediate = false, VoidCallback? onDone}) {
    if (_disposed || !_active) return;
    _flushPending();
    final done = onDone ?? onSettled;
    if (done != null) _pendingOnSettled = done;
    final remaining = _settleRemaining();
    if (immediate ||
        _stopped ||
        text.value.trim().isEmpty ||
        remaining <= Duration.zero) {
      _completeSettle(notifyAsync: false);
      return;
    }
    settling.value = true;
    if (_settleTimer?.isActive ?? false) return;
    _armSettleTimer(remaining);
  }

  /// 失败或异常中断：立刻退出生成态并清掉流式缓冲。
  void fail() {
    if (_disposed) return;
    _completeSettle(notifyAsync: false);
  }

  void _completeSettle({required bool notifyAsync}) {
    _cancelSettleTimer();
    _detachProgress();
    _pending = null;
    _lastEmitClock = null;
    _stopped = false;
    _active = false;
    settling.value = false;
    text.value = '';
    phase.value = AnswerPhase.preparing;
    final callback = _pendingOnSettled;
    _pendingOnSettled = null;
    if (notifyAsync) callback?.call();
  }

  void _flushPending() {
    final pending = _pending;
    _pending = null;
    if (_disposed || !_active || pending == null) return;
    if (text.value == pending) return;
    text.value = pending;
    if (pending.trim().isNotEmpty) {
      // 默认使用单调计时，只有显式覆盖时钟时才跟随虚拟时间。
      (_lastEmitClock ??= clock == const Clock()
            ? Stopwatch()
            : clock.stopwatch())
        ..reset()
        ..start();
      if (settling.value) _armSettleTimer(_drainWindow);
    }
  }

  Duration _settleRemaining() {
    final elapsed = _lastEmitClock?.elapsed;
    if (elapsed == null) return Duration.zero;
    final remaining = _drainWindow - elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  Duration fadeBudget(Duration remaining) {
    if (!settling.value) return remaining;
    // 给正式消息切换前的最后一次绘制留出约一帧。
    final available = _settleRemaining() - const Duration(milliseconds: 17);
    if (available <= Duration.zero) return Duration.zero;
    return remaining < available ? remaining : available;
  }

  void _armSettleTimer(Duration wait) {
    _settleTimer?.cancel();
    _settleTimer = Timer(wait, _onSettleTimer);
  }

  void _onSettleTimer() {
    _settleTimer = null;
    if (_disposed || !_active) return;
    // 分片已经到达但帧回调尚未执行时，先交付正文并沿用新窗口。
    _flushPending();
    if (_settleTimer != null) return;
    _completeSettle(notifyAsync: true);
  }

  void _attachProgress(AnswerProgress? progress) {
    _progress = progress;
    if (progress == null) {
      phase.value = AnswerPhase.preparing;
      return;
    }
    phase.value = progress.phase;
    progress.addListener(_onProgressChanged);
  }

  void _detachProgress() {
    _progress?.removeListener(_onProgressChanged);
    _progress = null;
  }

  void _onProgressChanged(AnswerProgress progress) {
    if (_disposed || !_active) return;
    final next = progress.phase;
    if (phase.value == next) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed && _active) phase.value = next;
      });
    } else {
      phase.value = next;
    }
  }

  void _cancelSettleTimer() {
    _settleTimer?.cancel();
    _settleTimer = null;
  }

  void dispose() {
    _disposed = true;
    _cancelSettleTimer();
    _detachProgress();
    _active = false;
    _pending = null;
    _pendingOnSettled = null;
    text.dispose();
    phase.dispose();
    settling.dispose();
  }
}
