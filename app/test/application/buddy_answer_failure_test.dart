import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/attachment_service.dart';
import 'package:zhixin/application/buddy_answer.dart';
import 'package:zhixin/application/service_runtime.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/rules/notices.dart';

/// 固定回答来源：只回放用例给的配置读取结果与调用结果，不发任何请求。
class _FakeBuddyAi implements BuddyAi {
  _FakeBuddyAi(this._config, {this.onAsk});

  final Result<LlmConfig?> _config;
  final Future<BuddyReply> Function()? onAsk;
  int askCount = 0;
  final askedImages = <LlmImage>[];

  @override
  Future<Result<LlmConfig?>> config() async => _config;

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) async {
    askCount++;
    askedImages.addAll(images);
    final ask = onAsk;
    if (ask != null) return ask();
    return const BuddyReply(text: '模型回答');
  }
}

Future<BuddyAnswerRun> _ask(
  BuddyAi ai, {
  String text = '这道题怎么做',
  List<String> imagePaths = const [],
  bool requiresImages = false,
  ModelFailureRecorder? recordFailure,
}) => askBuddyModel(
  ai: ai,
  filesDir: () => Directory.systemTemp.path,
  context: BuddyContext(now: DateTime.utc(2026, 12, 22, 9)),
  history: const [],
  prompt: '系统提示',
  text: text,
  imagePaths: imagePaths,
  requiresImages: requiresImages,
  recordFailure: recordFailure,
);

void main() {
  test('没有可发送内容时不调用模型，没配置的还要先说明没有登录', () async {
    final ai = _FakeBuddyAi(const Success<LlmConfig?>(null));

    final run = await _ask(ai, text: '   ');

    expect(ai.askCount, 0);
    expect(run.notSent, isTrue);
    expect(run.answer, isNull);
    expect(run.failure, isNull);
    expect(run.omittedImages, isEmpty);
    expect(run.notices, [Notice.modelNotConfigured, Notice.noSendableContent]);
    // 没配置不算调用失败：界面说明还没有登录，不给失败重试入口。
    expect(run.modelFailed, isFalse);
    expect(run.cancelled, isFalse);
  });

  test('只带图片的作答依据没有可发出去的图片时也不调用模型', () async {
    final ai = _FakeBuddyAi(const Success<LlmConfig?>(LlmConfig()));

    final run = await _ask(ai, text: '检查这道题', requiresImages: true);

    expect(ai.askCount, 0);
    expect(run.notSent, isTrue);
    // 配置已读且可用，只说明没有可发送的内容。
    expect(run.notices, [Notice.noSendableContent]);
    expect(run.modelFailed, isFalse);
  });

  test('读取模型配置失败时按未配置说明并记一次诊断，不重复加未配置提示', () async {
    final ai = _FakeBuddyAi(
      const Failure<LlmConfig?>(FailureReason('读取模型配置失败')),
    );
    final recorded = <String>[];

    final run = await _ask(
      ai,
      text: '检查这道题',
      requiresImages: true,
      recordFailure: (error, stack, {required kind}) => recorded.add(kind),
    );

    expect(ai.askCount, 0);
    expect(run.notSent, isTrue);
    expect(run.notices, [
      Notice.modelConfigReadFailed,
      Notice.noSendableContent,
    ]);
    expect(run.notices, isNot(contains(Notice.modelNotConfigured)));
    expect(run.modelFailed, isTrue);
    expect(run.failure, isNull);
    expect(recorded, ['model_config_read']);
  });

  test('用户停止生成按取消返回，不算失败也不写诊断', () async {
    final ai = _FakeBuddyAi(
      const Success<LlmConfig?>(LlmConfig()),
      onAsk: () => throw const LlmException(LlmFailure.cancelled, '用户停止'),
    );
    final recorded = <String>[];

    final run = await _ask(
      ai,
      recordFailure: (error, stack, {required kind}) => recorded.add(kind),
    );

    expect(ai.askCount, 1);
    expect(run.cancelled, isTrue);
    expect(run.answer, isNull);
    expect(run.failure, LlmFailure.cancelled);
    expect(run.modelFailed, isFalse);
    expect(run.notices, isEmpty);
    expect(recorded, isEmpty);
  });

  test('额度用完时带上具体原因，界面据此区分购买积分与稍后再试', () async {
    final ai = _FakeBuddyAi(
      const Success<LlmConfig?>(LlmConfig()),
      onAsk: () => throw const LlmException(
        LlmFailure.quotaExhausted,
        '积分不足',
        quotaReason: QuotaExhaustedReason.points,
      ),
    );
    final recorded = <String>[];

    final run = await _ask(
      ai,
      recordFailure: (error, stack, {required kind}) => recorded.add(kind),
    );

    expect(run.failure, LlmFailure.quotaExhausted);
    expect(run.quotaReason, QuotaExhaustedReason.points);
    expect(run.cancelled, isFalse);
    expect(run.answer, isNull);
    expect(run.notices, [Notice.modelCallFailed]);
    expect(recorded, ['model_call']);
  });

  test('模型以外的异常按未知失败记诊断，说明仍然只有调用失败一条', () async {
    final ai = _FakeBuddyAi(
      const Success<LlmConfig?>(LlmConfig()),
      onAsk: () => throw StateError('传输层坏了'),
    );
    final recorded = <Object>[];

    final run = await _ask(
      ai,
      recordFailure: (error, stack, {required kind}) {
        expect(kind, 'model_call');
        recorded.add(error);
      },
    );

    expect(run.failure, LlmFailure.unknown);
    expect(run.answer, isNull);
    expect(run.notices, [Notice.modelCallFailed]);
    expect(recorded.single, isA<StateError>());
  });

  test('图片上传关闭时把未发送原因交给界面，正文照常发送', () async {
    final ai = _FakeBuddyAi(
      const Success<LlmConfig?>(LlmConfig(allowImages: false)),
    );

    final run = await _ask(ai, imagePaths: ['attachments/question.jpg']);

    expect(ai.askCount, 1);
    expect(ai.askedImages, isEmpty);
    expect(run.notSent, isFalse);
    expect(run.answer!.text, '模型回答');
    expect(run.notices, [Notice.imagesUnavailable]);
    expect(run.omittedImages, [AttachmentOmissionReason.uploadDisabled]);
  });
}
