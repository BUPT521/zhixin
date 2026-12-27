import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../application/account_service.dart';
import '../domain/models/server_models.dart';

enum VoicePhase {
  idle,
  preparing,
  permission,
  connecting,
  listening,
  finishing,
  done,
  failed,
}

/// 每次录音只用一个会话。授权和开始收音分开，系统权限弹窗结束时手指可能早已松开。
class VoiceSession extends ChangeNotifier {
  VoiceSession({
    required this.connect,
    required this.microphone,
    this.prepareInput,
    this.isCurrent,
  });

  factory VoiceSession.forAccount(AccountService account) {
    const channel = MethodChannel('com.zhixin.app/voice');
    const audio = EventChannel('com.zhixin.app/voice/pcm');
    final epoch = account.identityEpoch;
    bool current() =>
        !account.disposed &&
        account.identityEpoch == epoch &&
        account.networkAllowed;
    late final VoiceSession session;
    void check() {
      if (!session.active || !current()) throw const AccountSignedOut();
    }

    session = VoiceSession(
      isCurrent: current,
      prepareInput: (request) => account.call((client, token) async {
        check();
        final granted =
            await channel.invokeMethod<bool>('hasPermission') == true;
        check();
        if (!granted || !request) {
          await client.checkSpeech(token);
          check();
        }
        if (granted) return true;
        if (!request) return false;
        final allowed = await channel.invokeMethod<bool>('requestPermission');
        check();
        if (allowed != true) throw const _PermissionDenied();
        return true;
      }),
      connect: () => account.call((client, token) {
        check();
        return client.openSpeech(token);
      }),
      microphone: () => audio.receiveBroadcastStream().cast<Uint8List>(),
    );
    session._accountChanges = account.syncSettingsChanges.listen(
      (_) => session._checkCurrent(),
    );
    return session;
  }

  final Future<WebSocket> Function() connect;
  final Stream<Uint8List> Function() microphone;
  final Future<bool> Function(bool request)? prepareInput;
  final bool Function()? isCurrent;
  VoicePhase phase = VoicePhase.idle;
  String text = '';
  String? error;
  bool permissionDenied = false;
  bool canRetry = true;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _response;
  StreamSubscription<Uint8List>? _audio;
  StreamSubscription<void>? _accountChanges;
  Timer? _timeout;
  Timer? _drain;
  final _pending = Queue<Uint8List>();
  int _frames = 0;
  bool _disposed = false;
  bool _prepared = false;
  bool _ready = false;
  bool _finishRequested = false;
  bool _finishSent = false;
  int get seconds => _frames * 160 ~/ 1000;
  bool get tooShort => _frames < 2;
  bool get current => !_disposed && (isCurrent?.call() ?? true);
  bool get active =>
      !_disposed &&
      switch (phase) {
        VoicePhase.preparing ||
        VoicePhase.connecting ||
        VoicePhase.listening ||
        VoicePhase.finishing => true,
        _ => false,
      };

  bool _checkCurrent() {
    if (current) return true;
    if (!_disposed && phase != VoicePhase.failed) {
      text = '';
      error = '账号或联网设置已变化，语音输入已停止。';
      canRetry = false;
      _end(VoicePhase.failed);
    }
    return false;
  }

  Future<void> prepare({bool request = false}) async {
    if (!_checkCurrent() ||
        (phase != VoicePhase.idle && phase != VoicePhase.permission)) {
      return;
    }
    if (prepareInput == null) {
      _prepared = true;
      return;
    }
    phase = VoicePhase.preparing;
    notifyListeners();
    try {
      final allowed = await prepareInput!(request);
      if (!active || !_checkCurrent()) return;
      _prepared = allowed;
      phase = allowed ? VoicePhase.idle : VoicePhase.permission;
      notifyListeners();
    } catch (e) {
      _connectionError(e);
    }
  }

  Future<void> start({bool hold = false}) async {
    if (!_checkCurrent() || phase != VoicePhase.idle) return;
    if (!_prepared && prepareInput != null) {
      await prepare(request: true);
      if (!_prepared || !_checkCurrent() || phase != VoicePhase.idle) return;
    }
    phase = VoicePhase.connecting;
    notifyListeners();
    try {
      // 按住即说时先在内存里暂存开头。连接失败或取消立即清空，绝不带到下一次。
      if (hold) _startMic();
      final socket = await connect();
      if (!active || !_checkCurrent()) {
        await socket.close();
        return;
      }
      _socket = socket;
      _armTimeout();
      _response = socket.listen(
        _receive,
        onDone: () => _fail('语音连接已断开。'),
        onError: (_) => _fail('语音连接已断开。'),
      );
    } catch (e) {
      _connectionError(e);
    }
  }

  void _connectionError(Object e) {
    if (!active) return;
    permissionDenied = e is _PermissionDenied;
    canRetry = switch (e) {
      AccountSignedOut() ||
      ServerProblem(status: 401 || 403 || 404 || 405 || 503) => false,
      _ => true,
    };
    _fail(switch (e) {
      _PermissionDenied() => '没有麦克风权限。请在系统设置中允许知新使用麦克风。',
      AccountSignedOut() || ServerProblem(status: 401) => '请在“我的”中登录后使用语音。',
      ServerProblem(status: 403) => '请先验证账号的联系方式。',
      ServerProblem(status: 429) => '语音输入正忙，请稍后再试。',
      ServerProblem(status: 503 || 404 || 405) => '当前服务尚未开启语音输入。',
      _ => '无法连接语音服务，请检查网络。',
    });
  }

  void _armTimeout() {
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 12), () => _fail('语音识别超时，请重试。'));
  }

  void _startMic() {
    _armTimeout();
    _audio = microphone().listen(
      _sendAudio,
      onDone: () => _fail('录音已中断。'),
      onError: (_) => _fail('录音已中断，请检查麦克风是否可用。'),
    );
  }

  void _receive(dynamic message) {
    if (!active || !_checkCurrent()) return;
    try {
      final data = jsonDecode(message as String) as Map<String, dynamic>;
      switch (data['type']) {
        case 'ready' when !_ready:
          _ready = true;
          if (_audio == null && !_finishRequested) _startMic();
          _flush(10);
        case 'partial' when _ready && _frames > 0:
          text = (data['text'] as String).trim();
          notifyListeners();
        case 'final' when _finishSent:
          final result = (data['text'] as String).trim();
          if (result.isEmpty) return _fail('没有听清，请再说一次。');
          text = result;
          _end(VoicePhase.done);
        case 'error':
          _fail(switch (data['code']) {
            'no_speech' => '没有听清，请再说一次。',
            'timeout' => '语音识别超时，请重试。',
            _ => '语音识别暂时不可用，请稍后再试。',
          });
        default:
          _fail('无法读取语音识别结果。');
      }
    } catch (_) {
      _fail('无法读取语音识别结果。');
    }
  }

  // 握手慢时最多保留 5 秒。先补发 10 帧，其余沿用实时速率，避免超过服务端限流。
  void _flush(int limit) {
    if (!_ready ||
        !active ||
        !_checkCurrent() ||
        _drain != null ||
        _finishSent) {
      return;
    }
    try {
      while (limit-- > 0 && _pending.isNotEmpty) {
        _socket!.add(_pending.removeFirst());
      }
      if (_pending.isNotEmpty) {
        _drain = Timer(const Duration(milliseconds: 160), () {
          _drain = null;
          _flush(1);
        });
      } else if (_finishRequested && _audio == null) {
        _socket!.add('{"type":"finish"}');
        _finishSent = true;
        _armTimeout();
      }
    } catch (_) {
      _fail('语音连接已断开。');
    }
  }

  void _sendAudio(Uint8List frame) {
    if (!active || _audio == null || !_checkCurrent()) return;
    if (frame.length != 5120) return _fail('录音格式不正确。');
    if (_pending.length >= 31) return _fail('网络较慢，请重新录音。');
    final before = seconds;
    _pending.add(frame);
    _frames++;
    if (_frames == 1) phase = VoicePhase.listening;
    if (_finishRequested || _frames == 375) {
      _finishRequested = true;
      phase = VoicePhase.finishing;
      _stopMic();
      _armTimeout();
      notifyListeners();
    } else if (_frames == 1 || before != seconds) {
      _armTimeout();
      notifyListeners();
    }
    _flush(1);
  }

  /// 收齐最后一帧再结束，避免丢失最后一个音节。
  void finish() {
    if (!active || phase != VoicePhase.listening) return;
    _finishRequested = true;
    phase = VoicePhase.finishing;
    notifyListeners();
  }

  void interrupt() => _fail('录音已中断。');

  void _fail(String message) {
    if (!active) return;
    error = message;
    _end(VoicePhase.failed);
  }

  void _stopMic() {
    unawaited(_audio?.cancel());
    _audio = null;
  }

  void _end(VoicePhase next) {
    phase = next;
    _timeout?.cancel();
    _drain?.cancel();
    _pending.clear();
    _stopMic();
    unawaited(_response?.cancel());
    unawaited(_socket?.close());
    _response = null;
    _socket = null;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_accountChanges?.cancel());
    _end(VoicePhase.idle);
    super.dispose();
  }
}

class _PermissionDenied implements Exception {
  const _PermissionDenied();
}
