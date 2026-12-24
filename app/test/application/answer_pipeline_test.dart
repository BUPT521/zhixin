import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/application/answer_pipeline.dart';
import 'package:zhixin/application/attachment_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/rules/notices.dart';

import '../support/service_runtime.dart';

/// 固定回答的模型替身；可以选在请求期间改变数据代次。
class _FakeAi implements BuddyAi {
  _FakeAi(this.reply);

  BuddyReply reply;
  final calls = <LlmCancelToken?>[];
  List<ChatMessage>? history;
  String? prompt;
  String? inputMessageId;

  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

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
    calls.add(cancelToken);
    this.history = history;
    prompt = text;
    this.inputMessageId = inputMessageId;
    return reply;
  }
}

class _Harness {
  _Harness(this.reply);

  final BuddyReply reply;
  int epoch = 0;
  late final _FakeAi ai = _FakeAi(reply);

  Future<AnswerRun> run() => runAnswer(
    ai: ai,
    filesDir: () => 'unused',
    runtime: testRuntime(dataEpoch: () => epoch),
    requestEpoch: epoch,
    request: AnswerRequest(
      context: contextWithMaterialHit(),
      prompt: '条件概率怎么算',
      text: '条件概率怎么算',
      config: const LlmConfig(apiKey: 'test'),
    ),
  );
}

BuddyContext contextWithMaterialHit() => BuddyContext(
  now: DateTime(2026, 11, 6, 20, 30),
  conversationId: 'discussion-1',
  materialHits: const [
    MaterialHit(
      materialId: 'mat-1',
      materialTitle: '概率论讲义',
      pageNo: 3,
      content: '条件概率的定义',
      snippetText: '条件概率……',
    ),
  ],
);

void main() {
  test('完整回答可用，并算出本轮读到的材料页', () async {
    final h = _Harness(
      const BuddyReply(
        text: '按公式算。',
        providedSources: [
          CitationSource(materialId: 'mat-1', pageNo: 3, content: '条件概率的定义'),
          CitationSource(materialId: 'mat-2', pageNo: 7, content: '另一页'),
        ],
      ),
    );
    final result = await h.run();

    expect(result.outcome.text, '按公式算。');
    expect(result.outcome.usable, isTrue);
    expect(result.usable, isTrue);
    expect(result.answer, isNotNull);
    expect(
      result.usedPages.map((page) => page.pageKey),
      containsAll([('mat-1', 3), ('mat-2', 7)]),
    );
  });

  test('请求对象把历史、提示词与输入标识原样交给模型', () async {
    final h = _Harness(const BuddyReply(text: '接着上一轮说。'));
    const history = [
      ChatMessage(
        id: 'msg-0',
        conversationId: 'discussion-1',
        role: MessageRole.user,
        content: '上一轮的问题',
      ),
      ChatMessage(
        id: 'msg-1',
        conversationId: 'discussion-1',
        role: MessageRole.assistant,
        content: '上一轮的回答',
      ),
    ];
    await runAnswer(
      ai: h.ai,
      filesDir: () => 'unused',
      runtime: testRuntime(dataEpoch: () => h.epoch),
      requestEpoch: h.epoch,
      request: AnswerRequest(
        context: contextWithMaterialHit(),
        history: history,
        prompt: '按查找意图重写的提示词',
        text: '原来的问题',
        inputMessageId: 'msg-2',
        config: const LlmConfig(apiKey: 'test'),
      ),
    );

    expect(h.ai.history, same(history));
    expect(h.ai.prompt, '按查找意图重写的提示词');
    expect(h.ai.inputMessageId, 'msg-2');
  });

  test('讨论与作答共用同一收尾：相同回答得到相同状态，差异只在请求内容', () async {
    const reply = BuddyReply(
      text: '按定义计算。',
      providedSources: [
        CitationSource(materialId: 'mat-1', pageNo: 3, content: '条件概率的定义'),
      ],
    );
    final discussion = _FakeAi(reply);
    final learning = _FakeAi(reply);
    final runtime = testRuntime(dataEpoch: () => 0);
    final discussionRun = await runAnswer(
      ai: discussion,
      filesDir: () => 'unused',
      runtime: runtime,
      requestEpoch: 0,
      request: AnswerRequest(
        context: contextWithMaterialHit(),
        history: const [
          ChatMessage(
            id: 'msg-0',
            conversationId: 'discussion-1',
            role: MessageRole.user,
            content: '上一轮的问题',
          ),
        ],
        prompt: '条件概率怎么算',
        text: '条件概率怎么算',
        inputMessageId: 'msg-1',
        config: const LlmConfig(apiKey: 'test'),
      ),
    );
    final learningRun = await runAnswer(
      ai: learning,
      filesDir: () => 'unused',
      runtime: runtime,
      requestEpoch: 0,
      request: AnswerRequest(
        context: contextWithMaterialHit(),
        prompt: '按分级提示要求讲解',
        text: '按分级提示要求讲解',
        config: const LlmConfig(apiKey: 'test'),
      ),
    );

    expect(discussionRun.outcome.text, learningRun.outcome.text);
    expect(discussionRun.usable, learningRun.usable);
    expect(
      discussionRun.usedPages.map((page) => page.pageKey),
      learningRun.usedPages.map((page) => page.pageKey),
    );
    expect(discussion.history, hasLength(1), reason: '讨论带上一轮历史');
    expect(learning.history, isEmpty, reason: '作答只送当前题目');
    expect(discussion.prompt, '条件概率怎么算');
    expect(learning.prompt, '按分级提示要求讲解');
    expect(discussion.inputMessageId, 'msg-1');
    expect(learning.inputMessageId, isNull);
  });

  test('停止、中断、截断都按不可用处理，正文与原因照旧保留', () async {
    final stopped = await _Harness(
      const BuddyReply(text: '先看定义', stopped: true),
    ).run();
    expect(stopped.outcome.usable, isFalse);
    expect(stopped.outcome.stopped, isTrue);
    expect(stopped.outcome.text, '先看定义');
    expect(stopped.outcome.notices, contains(Notice.userStopped));

    final interrupted = await _Harness(
      const BuddyReply(
        text: '先看定义',
        interrupted: true,
        interruptedReason: '连接中断',
      ),
    ).run();
    expect(interrupted.outcome.usable, isFalse);
    expect(interrupted.outcome.interrupted, isTrue);
    expect(interrupted.outcome.detail, '连接中断');

    final truncated = await _Harness(
      const BuddyReply(text: '先看定义', truncated: true),
    ).run();
    expect(truncated.outcome.usable, isFalse);
    expect(truncated.outcome.truncated, isTrue);
    expect(truncated.outcome.notices, contains(Notice.answerTruncated));
  });

  test('普通请求抛出取消时按用户停止保存，重试沿用本轮材料页', () async {
    final result = await runAnswer(
      ai: _FailingAi(LlmFailure.cancelled),
      filesDir: () => 'unused',
      runtime: testRuntime(dataEpoch: () => 0),
      requestEpoch: 0,
      request: AnswerRequest(
        context: contextWithMaterialHit(),
        prompt: '问题',
        text: '问题',
        config: const LlmConfig(apiKey: 'test'),
      ),
    );

    expect(result.run.cancelled, isTrue);
    expect(result.outcome.stopped, isTrue);
    expect(result.outcome.fromModel, isFalse);
    expect(result.outcome.modelFailed, isFalse);
    expect(result.outcome.failure, isNull);
    expect(result.outcome.notices, [Notice.userStopped]);
    expect(result.outcome.text, '已停止生成。');
    expect(result.usedPages.single.pageKey, ('mat-1', 3));
  });

  test('调用失败不写正文，按模型失败记录并留下重试状态', () async {
    final result = await runAnswer(
      ai: _FailingAi(),
      filesDir: () => 'unused',
      runtime: testRuntime(dataEpoch: () => 0),
      requestEpoch: 0,
      request: AnswerRequest(
        context: contextWithMaterialHit(),
        prompt: '问题',
        text: '问题',
      ),
    );

    expect(result.answer, isNull);
    expect(result.outcome.fromModel, isFalse);
    expect(result.outcome.modelFailed, isTrue);
    expect(result.outcome.text, '');
    expect(result.outcome.failure, LlmFailure.offline);
    expect(result.outcome.notices, contains(Notice.modelCallFailed));
    expect(result.outcome.usable, isFalse);
    expect(result.usedPages, isEmpty);
  });

  test('纯图题要求图片而一张都发不出去时不调用模型', () async {
    final ai = _FakeAi(const BuddyReply(text: '不该出现的回答'));
    final result = await runAnswer(
      ai: ai,
      filesDir: () => 'unused',
      runtime: testRuntime(dataEpoch: () => 0),
      requestEpoch: 0,
      request: AnswerRequest(
        context: BuddyContext(
          now: DateTime(2026, 11, 21),
          question: const Question(id: 'q-1', imageHashes: ['hash-1']),
          attempt: const Attempt(id: 'a-1', questionId: 'q-1'),
          mode: BuddyMode.hint,
        ),
        prompt: '给我一个简要提示',
        text: '给我一个简要提示',
        imagePaths: const ['hash-1'],
        requiresImages: true,
        config: const LlmConfig(apiKey: 'test', allowImages: false),
      ),
    );

    expect(ai.calls, isEmpty, reason: '一张题图都发不出去时不应调用模型');
    expect(result.answer, isNull);
    expect(result.run.notSent, isTrue);
    expect(result.outcome.failure, isNull);
    expect(result.outcome.usable, isFalse);
    expect(result.outcome.notices, contains(Notice.noSendableContent));
    expect(result.outcome.omittedImages, [
      AttachmentOmissionReason.uploadDisabled,
    ]);
  });

  test('进入回答流程时数据已经恢复，不发送旧问题与材料', () async {
    final ai = _FakeAi(const BuddyReply(text: '不应发起请求'));
    await expectLater(
      runAnswer(
        ai: ai,
        filesDir: () => 'unused',
        runtime: testRuntime(dataEpoch: () => 1),
        requestEpoch: 0,
        request: AnswerRequest(
          context: contextWithMaterialHit(),
          prompt: '旧问题',
          text: '旧问题',
        ),
      ),
      throwsA(isA<UserFailure>()),
    );
    expect(ai.calls, isEmpty);
  });

  test('等待模型期间数据代次变化时按可预期失败结束', () async {
    final h = _Harness(const BuddyReply(text: '迟到的回答'));
    final pending = runAnswer(
      ai: _EpochChangingAi(() => h.epoch++),
      filesDir: () => 'unused',
      runtime: testRuntime(dataEpoch: () => h.epoch),
      requestEpoch: h.epoch,
      request: AnswerRequest(
        context: contextWithMaterialHit(),
        prompt: '问题',
        text: '问题',
        config: const LlmConfig(apiKey: 'test'),
      ),
    );

    await expectLater(
      pending,
      throwsA(
        isA<UserFailure>().having(
          (error) => error.message,
          'message',
          contains('数据已恢复或清空'),
        ),
      ),
    );
  });
}

class _FailingAi implements BuddyAi {
  _FailingAi([this.failure = LlmFailure.offline]);

  final LlmFailure failure;

  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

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
  }) async => throw LlmException(failure, failure.name);
}

class _EpochChangingAi implements BuddyAi {
  _EpochChangingAi(this.onAsk);

  final void Function() onAsk;

  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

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
    onAsk();
    return const BuddyReply(text: '迟到的回答');
  }
}
