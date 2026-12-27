import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../domain/models/server_models.dart';
import '../application/account_service.dart';

enum VoicePhase { idle, connecting, listening, finishing, done, failed }

/// One recording, with a preview independent of the destination draft.
/// Only an explicit user action in the dialog can insert the text.
class VoiceSession extends ChangeNotifier {
  VoiceSession({required this.connect, required this.microphone});

  factory VoiceSession.forAccount(AccountService account) {
    const channel = MethodChannel('com.zhixin.app/voice');
    const audio = EventChannel('com.zhixin.app/voice/pcm');
    late final VoiceSession session;
    session = VoiceSession(
      connect: () => account.call((client, token) async {
        if (!session.active) throw const AccountSignedOut();
        final granted = await channel.invokeMethod<bool>('requestPermission');
        if (granted != true) throw const _PermissionDenied();
        if (!session.active || !account.networkAllowed || account.disposed) {
          throw const AccountSignedOut();
        }
        return client.openSpeech(token);
      }),
      microphone: () => audio.receiveBroadcastStream().cast<Uint8List>(),
    );
    return session;
  }

  final Future<WebSocket> Function() connect;
  final Stream<Uint8List> Function() microphone;
  VoicePhase phase = VoicePhase.idle;
  String text = '';
  String? error;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _response;
  StreamSubscription<Uint8List>? _audio;
  Timer? _timeout;
  int _frames = 0;
  bool _disposed = false;
  bool _finishRequested = false;
  int get seconds => _frames * 160 ~/ 1000;
  bool get active =>
      !_disposed &&
      switch (phase) {
        VoicePhase.connecting ||
        VoicePhase.listening ||
        VoicePhase.finishing => true,
        _ => false,
      };

  Future<void> start() async {
    if (_disposed || phase != VoicePhase.idle) return;
    phase = VoicePhase.connecting;
    notifyListeners();
    try {
      final socket = await connect();
      if (!active) {
        await socket.close();
        return;
      }
      _socket = socket;
      _armTimeout();
      _response = socket.listen(
        _receive,
        onDone: () => _fail('语音连接已断开'),
        onError: (_) => _fail('语音连接已断开'),
      );
    } catch (e) {
      _fail(switch (e) {
        _PermissionDenied() => '没有麦克风权限。可在系统设置中允许知新使用麦克风。',
        AccountSignedOut() || ServerProblem(status: 401) => '登录后才能使用语音输入。',
        ServerProblem(status: 403) => '请先验证账号的联系方式。',
        ServerProblem(status: 429) => '语音输入正忙，请稍后再试。',
        ServerProblem(status: 503 || 404) => '当前服务尚未开启语音输入。',
        _ => '无法连接语音服务，请检查网络。',
      });
    }
  }

  void _armTimeout() {
    _timeout?.cancel();
    _timeout = Timer(const Duration(seconds: 12), () => _fail('语音识别超时，请重试。'));
  }

  void _receive(dynamic message) {
    if (!active) return;
    try {
      final data = jsonDecode(message as String) as Map<String, dynamic>;
      switch (data['type']) {
        case 'ready' when phase == VoicePhase.connecting && _audio == null:
          _armTimeout();
          _audio = microphone().listen(
            _sendAudio,
            onDone: () => _fail('录音已中断。'),
            onError: (_) => _fail('录音已中断，请检查麦克风是否可用。'),
          );
        case 'partial'
            when phase == VoicePhase.listening || phase == VoicePhase.finishing:
          text = data['text'] as String;
          notifyListeners();
        case 'final' when phase == VoicePhase.finishing:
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

  void _sendAudio(Uint8List frame) {
    if (!active || _audio == null) return;
    if (frame.length != 5120) return _fail('录音格式不正确。');
    final before = seconds;
    _socket!.add(frame);
    _frames++;
    if (_frames == 1) phase = VoicePhase.listening;
    if (_finishRequested || _frames == 375) {
      phase = VoicePhase.finishing;
      _stopMic();
      _socket!.add('{"type":"finish"}');
      _armTimeout();
      notifyListeners();
    } else if (_frames == 1 || before != seconds) {
      _armTimeout();
      notifyListeners();
    }
  }

  /// Wait for the current 160 ms buffer, so the last syllable isn't truncated.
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
    _end(VoicePhase.idle);
    super.dispose();
  }
}

class _PermissionDenied implements Exception {
  const _PermissionDenied();
}
