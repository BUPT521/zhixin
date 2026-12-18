import 'package:flutter/services.dart';

/// 调起系统分享面板发送纯文本；只负责把内容交给系统，不读取或保存接收方。
class SystemShareChannel {
  const SystemShareChannel({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'com.zhixin.app/system_share';
  final MethodChannel _channel;

  /// 返回系统分享面板是否已打开。调用被系统拒绝或平台未实现时抛出异常，
  /// 由界面用统一失败说明告知用户，不静默假装已经分享。
  Future<bool> sharePlainText({required String text, String? subject}) async {
    final opened = await _channel.invokeMethod<bool>('shareText', {
      'text': text,
      'subject': subject,
    });
    return opened == true;
  }
}
