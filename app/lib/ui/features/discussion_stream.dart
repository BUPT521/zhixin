import 'package:flutter/foundation.dart';

import '../../ai/llm_client.dart';
import '../shared/streaming_reply.dart';

/// 讨论页的流式回答状态：正文缓冲、回答阶段、生成标志与取消信号。
///
/// 页面原先把这些字段和三个帧回调都写在 State 里，发送与重答各复位一遍；
/// 现在收进一个普通控制器，正文合并与阶段监听复用 [StreamingReplyBuffer]。
class DiscussionStream {
  DiscussionStream({VoidCallback? onSettled})
    : _buffer = StreamingReplyBuffer(onSettled: onSettled);

  final StreamingReplyBuffer _buffer;

  /// 只让正在生成的气泡跟着正文重建，不带着整页消息一起重建。
  ValueNotifier<String> get text => _buffer.text;

  /// 模型当前所处阶段，用于等待首字与工具读资料期间的提示。
  ValueNotifier<AnswerPhase> get phase => _buffer.phase;

  /// 为真时表示网络流已收束，正在等待最后约两百毫秒的淡入收齐。
  ValueNotifier<bool> get settling => _buffer.settling;
  FadeBudget get fadeBudget => _buffer.fadeBudget;

  bool _sending = false;
  bool _retrying = false;
  bool _disposed = false;

  /// 开始作答的入口在等待打开页面，期间不重复发起。
  bool answering = false;

  /// 本次发送的取消信号；生成中按停止时用它中止请求。
  LlmCancelToken? _cancelToken;

  /// 生成中的回答出现之后用于判断订阅是否已经读回这条回答。
  String? _answeringAfterMessageId;

  bool get streaming => _buffer.active;
  bool get sending => _sending;
  bool get retrying => _retrying;
  String? get answeringAfterMessageId => _answeringAfterMessageId;

  /// 发送与重答共用的开头：换一个取消信号、清空流式正文并进入生成状态。
  ///
  /// [afterMessageId] 是这次回答之前最后一条消息的编号，订阅读回它之后的
  /// 回答时据此收起生成气泡。
  LlmCancelToken begin({
    required bool retrying,
    required String? afterMessageId,
  }) {
    final progress = AnswerProgress();
    final cancel = LlmCancelToken(progress: progress);
    _cancelToken = cancel;
    _answeringAfterMessageId = afterMessageId;
    _buffer.begin(progress);
    if (retrying) {
      _retrying = true;
    } else {
      _sending = true;
    }
    return cancel;
  }

  /// 用户消息已经落库、回答还没有回来：保持生成状态，清掉上一轮的正文。
  void resume() {
    if (_disposed) return;
    _buffer.resume();
  }

  /// 流式正文按帧合并：一帧里来多少分片，正文都只重排一次。
  void showPartial(String value) => _buffer.showPartial(value);

  /// 一次回答结束：排空末尾渐显后收起生成状态。
  void settle({bool immediate = false}) =>
      _buffer.requestSettle(immediate: immediate);

  /// 一次回答没有写回：立刻收起生成状态；原因由页面给出。
  void fail() => _buffer.fail();

  /// 一次回答结束后复位按钮与取消信号；只清理这一次的。
  void end(LlmCancelToken cancel, {required bool retrying}) {
    if (identical(_cancelToken, cancel)) _cancelToken = null;
    if (retrying) {
      _retrying = false;
    } else {
      _sending = false;
    }
  }

  /// 停止本次生成；服务会把已经显示的部分保存为回答。
  void stop() {
    _buffer.markStopped();
    _cancelToken?.cancel();
  }

  void dispose() {
    _disposed = true;
    _buffer.dispose();
  }

  /// 订阅已经读回这条回答：排空末尾渐显后交给正式消息显示。
  void receivedAnswer({bool immediate = false}) =>
      _buffer.requestSettle(immediate: immediate);
}
