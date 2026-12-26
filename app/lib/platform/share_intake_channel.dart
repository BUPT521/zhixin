import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 外部内容进入应用的来源方式。
enum ShareIntakeSource { share, drag }

/// 外部投递进来的单个文件描述。
class ShareDocument {
  const ShareDocument({required this.path, required this.name, this.mimeType});

  final String path;
  final String name;
  final String? mimeType;
}

/// 外部投递时宿主或平台层报出的错误。
class ShareIntakeError {
  const ShareIntakeError({required this.code, required this.message});

  final String code;
  final String message;
}

/// 一次系统分享或分屏拖拽带来的原始负载。
class SharePayload {
  const SharePayload({
    this.text,
    this.imagePaths = const <String>[],
    this.file,
    required this.source,
    required this.deliveryId,
    this.droppedImageCount = 0,
    this.error,
  });

  final String? text;
  final List<String> imagePaths;
  final ShareDocument? file;
  final ShareIntakeSource source;
  final String deliveryId;
  final int droppedImageCount;
  final ShareIntakeError? error;

  String get trimmedText => text?.trim() ?? '';
  bool get hasText => trimmedText.isNotEmpty;
  bool get hasImages => imagePaths.isNotEmpty;
  bool get hasError => error != null;
  bool get isDrag => source == ShareIntakeSource.drag;
  bool get isEmpty =>
      trimmedText.isEmpty &&
      imagePaths.isEmpty &&
      file == null &&
      error == null;

  String get contentFingerprint =>
      '${source.name}|${file?.path ?? ''}|$trimmedText|${imagePaths.join('\n')}|${error?.code ?? ''}';
}

/// 宿主必须标明来源与投递编号。来源无法识别、编号缺失或没有内容时忽略这次投递。
SharePayload? parseSharePayload(Object? raw) {
  if (raw is! Map) return null;
  final source = switch (raw['source']) {
    'share' => ShareIntakeSource.share,
    'drag' => ShareIntakeSource.drag,
    _ => null,
  };
  final deliveryId = raw['deliveryId'];
  if (source == null || deliveryId is! String || deliveryId.trim().isEmpty) {
    return null;
  }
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
  final file = _parseShareDocument(raw['file']);
  final error = _parseShareError(raw['error']);
  final rawDropped = raw['droppedImageCount'];
  final droppedImageCount = rawDropped is int && rawDropped > 0
      ? rawDropped
      : 0;
  final payload = SharePayload(
    text: file == null ? text : null,
    imagePaths: file == null ? List.unmodifiable(imagePaths) : const <String>[],
    file: file,
    source: source,
    deliveryId: deliveryId.trim(),
    droppedImageCount: droppedImageCount,
    error: error,
  );
  return payload.isEmpty ? null : payload;
}

ShareDocument? _parseShareDocument(Object? raw) {
  if (raw is! Map) return null;
  final path = raw['path'];
  final name = raw['name'];
  if (path is! String ||
      path.trim().isEmpty ||
      name is! String ||
      name.trim().isEmpty) {
    return null;
  }
  final mime = raw['mimeType'];
  return ShareDocument(
    path: path.trim(),
    name: name.trim(),
    mimeType: mime is String && mime.trim().isNotEmpty ? mime.trim() : null,
  );
}

ShareIntakeError? _parseShareError(Object? raw) {
  if (raw is! Map) return null;
  final message = raw['message'];
  if (message is! String || message.trim().isEmpty) return null;
  final code = raw['code'];
  return ShareIntakeError(
    code: code is String && code.trim().isNotEmpty ? code.trim() : 'unknown',
    message: message.trim(),
  );
}

/// 系统分享与分屏拖拽平台通道：读取冷启动分享，接收运行期的新分享、拖拽负载与拖入悬停状态。
class ShareIntakeChannel {
  ShareIntakeChannel({required this.onShare, MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('com.zhixin.app/share_intake');

  static const String channelName = 'com.zhixin.app/share_intake';

  final MethodChannel _channel;
  final ValueChanged<SharePayload> onShare;
  final ValueNotifier<bool> dragActive = ValueNotifier<bool>(false);
  final Set<String> _seenDeliveryIds = <String>{};
  bool _listening = false;

  void _acceptPayload(SharePayload? payload) {
    if (payload == null) return;
    if (!_seenDeliveryIds.add(payload.deliveryId)) return;
    if (_seenDeliveryIds.length > 64) {
      _seenDeliveryIds.remove(_seenDeliveryIds.first);
    }
    onShare(payload);
  }

  /// 绑定通道并读取冷启动尚未处理的分享；未注册原生通道的环境静默忽略。
  Future<void> attach() async {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'onShare') {
          _acceptPayload(parseSharePayload(call.arguments));
        } else if (call.method == 'onDragActive') {
          final active = call.arguments == true;
          if (dragActive.value != active) {
            dragActive.value = active;
          }
        }
        return null;
      });
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('takeInitialShare');
      _acceptPayload(parseSharePayload(raw));
    } on MissingPluginException {
      // 桌面端或测试环境未挂载原生宿主通道时保持静默。
    }
  }

  /// 失焦时仅允许可见、未锁屏的多窗口接收拖拽。无法确认时等待恢复前台。
  Future<bool> canPresentDrag() async {
    try {
      return await _channel.invokeMethod<bool>('canPresentDrag') == true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  void dispose() {
    if (_listening) {
      _channel.setMethodCallHandler(null);
      _listening = false;
    }
    dragActive.dispose();
  }
}
