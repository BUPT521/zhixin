import 'dart:async';
import 'dart:io';

/// 当前进程的常驻内存，单位字节。Android / Linux 读 `/proc/self/status`，
/// 其他平台退回 Dart 的 [ProcessInfo.currentRss]。
int readRssBytes() {
  try {
    for (final line in File('/proc/self/status').readAsLinesSync()) {
      if (!line.startsWith('VmRSS:')) continue;
      final kb = int.tryParse(line.substring(6).trim().split(' ').first);
      if (kb != null) return kb * 1024;
    }
  } on FileSystemException {
    // 读不到时用 Dart 自己报告的值。
  }
  return ProcessInfo.currentRss;
}

/// 在异步调用期间轮询进程常驻内存，记录窗口内的最大值。
class RssSampler {
  RssSampler({this.interval = const Duration(milliseconds: 10)})
    : _startRss = readRssBytes(),
      peak = readRssBytes();

  final Duration interval;
  final int _startRss;
  int peak;
  Timer? _timer;

  void start() {
    _timer = Timer.periodic(interval, (_) => sample());
  }

  void sample() {
    final value = readRssBytes();
    if (value > peak) peak = value;
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    sample();
  }

  int get startRss => _startRss;
}
