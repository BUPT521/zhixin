import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../plugins/share/share_intake_plugin.dart';

/// 从宿主传来的参数里解析一次分享负载；文字和图片都为空时返回 null。
SharePayload? parseSharePayload(Object? raw) {
  if (raw is! Map) return null;
  final rawText = raw['text'];
  final text = rawText is String && rawText.trim().isNotEmpty
      ? rawText.trim()
      : null;
  final rawPaths = raw['imagePaths'];
  final imagePaths = <String>[
    if (rawPaths is List)
      for (final item in rawPaths)
        if (item is String && item.trim().isNotEmpty) item.trim(),
  ];
  final payload = SharePayload(
    text: text,
    imagePaths: List.unmodifiable(imagePaths),
  );
  return payload.isEmpty ? null : payload;
}

/// 系统分享平台通道：读取冷启动分享，并接收运行期间的新分享。
class ShareIntakeChannel {
  ShareIntakeChannel({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('com.zhixin.app/share_intake');

  static const String channelName = 'com.zhixin.app/share_intake';

  final MethodChannel _channel;
  final ValueNotifier<SharePayload?> pending = ValueNotifier<SharePayload?>(
    null,
  );
  bool _listening = false;

  /// 绑定通道并读取冷启动尚未处理的分享；未注册原生通道的环境静默忽略。
  Future<void> attach() async {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onShare') {
          final payload = parseSharePayload(call.arguments);
          if (payload != null) pending.value = payload;
        }
        return null;
      });
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('takeInitialShare');
      final payload = parseSharePayload(raw);
      if (payload != null) pending.value = payload;
    } on MissingPluginException {
      // 桌面端或测试环境未挂载原生宿主通道时保持静默。
    }
  }

  /// 取出并清空当前等待确认的分享。
  SharePayload? takePending() {
    final current = pending.value;
    if (current != null) pending.value = null;
    return current;
  }

  void dispose() {
    if (_listening) {
      _channel.setMethodCallHandler(null);
      _listening = false;
    }
    pending.dispose();
  }
}
