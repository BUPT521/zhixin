import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';

const String _endpoint = 'https://zhixin.test/v1/llm/responses';

const List<LlmMessage> _hi = [LlmMessage(role: 'user', content: 'hi')];

/// 只记录是否被关闭的注入客户端：关闭连接是调用方的事，传输层不代劳。
class _TrackingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      http.StreamedResponse(Stream.value(utf8.encode('{}')), 200);

  @override
  void close() => closed = true;
}

/// 只实现两个请求入口的测试替身，用来确认接口默认的 dispose 什么都不做。
class _StubClient extends LlmClient {
  @override
  Future<LlmReply> complete({
    required String system,
    required List<LlmMessage> messages,
    List<LlmTool> tools = const [],
    String? forceTool,
    bool allowToolCalls = true,
    LlmRequestBudget? budget,
  }) async => const LlmReply(text: '好的');

  @override
  Stream<LlmDelta> stream({
    required String system,
    required List<LlmMessage> messages,
    List<LlmTool> tools = const [],
    String? forceTool,
    bool allowToolCalls = true,
    LlmCancelToken? cancelToken,
    LlmRequestBudget? budget,
  }) => const Stream.empty();
}

void main() {
  String event(String name, Map<String, Object?> payload) =>
      'event: $name\ndata: ${jsonEncode(payload)}\n\n';

  String textDelta(String text) => event('response.output_text.delta', {
    'type': 'response.output_text.delta',
    'output_index': 0,
    'delta': text,
  });

  String completed() => event('response.completed', {
    'type': 'response.completed',
    'response': {'id': 'resp_1', 'status': 'completed'},
  });

  HttpLlmClient streaming(
    String body, {
    List<List<int>>? chunks,
    LlmRequestBudget? budget,
    int status = 200,
  }) {
    return HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      budget: budget,
      retryDelay: Duration.zero,
      httpClient: MockClient.streaming((request, bodyStream) async {
        return http.StreamedResponse(
          Stream.fromIterable(chunks ?? [utf8.encode(body)]),
          status,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
  }

  test('最后一条事件没有空行收尾时仍然处理，不当作截断', () async {
    // 服务端在结束事件之后直接断开，没有补空行：这一条仍要读，否则正文会被
    // 当成半截回答再标一次截断。
    final body = '${textDelta('先看定义')}${completed().trimRight()}';
    final deltas = await streaming(body)
        .stream(system: 's', messages: _hi)
        .toList();
    expect(deltas.map((delta) => delta.text).join(), '先看定义');
    expect(deltas.any((delta) => delta.truncated), isFalse);
  });

  test('收到完成事件后先中止仍打开的连接，再等待流清理结束', () async {
    final aborted = Completer<void>();
    final cancelling = Completer<void>();
    final release = Completer<void>();
    final client = HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      httpClient: MockClient.streaming((request, _) async {
        final trigger = (request as http.AbortableRequest).abortTrigger!;
        unawaited(trigger.then((_) => aborted.complete()));
        final body = StreamController<List<int>>(
          onCancel: () {
            cancelling.complete();
            return release.future;
          },
        );
        body.add(utf8.encode('${textDelta('完整正文')}${completed()}'));
        return http.StreamedResponse(
          body.stream,
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );

    final result = client.stream(system: 's', messages: _hi).toList();
    await cancelling.future;
    // 让已发出的中止信号传过 Future.any，清理仍由 release 控制。
    await Future<void>(() {});
    final abortedBeforeRelease = aborted.isCompleted;
    release.complete();
    final deltas = await result;
    expect(abortedBeforeRelease, isTrue);
    expect(deltas.map((delta) => delta.text).join(), '完整正文');
    expect(deltas.any((delta) => delta.truncated), isFalse);
  });

  test('首字期限为零时一个请求也不发就按超时结束', () async {
    var requests = 0;
    final client = HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      budget: LlmRequestBudget(firstOutputTimeout: Duration.zero),
      retryDelay: Duration.zero,
      httpClient: MockClient.streaming((request, bodyStream) async {
        requests++;
        return http.StreamedResponse(
          Stream.value(utf8.encode(completed())),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
    await expectLater(
      client.stream(system: 's', messages: _hi).drain<void>(),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.timeout)
            .having((error) => error.detail, 'detail', contains('首个有效事件')),
      ),
    );
    expect(requests, 0, reason: '期限在发请求之前就用完了');
  });

  test('错误响应体读不出来时按状态码归类，5xx 仍然重试一次', () async {
    var requests = 0;
    final client = HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      budget: LlmRequestBudget(
        firstOutputTimeout: const Duration(milliseconds: 150),
      ),
      retryDelay: Duration.zero,
      httpClient: MockClient.streaming((request, bodyStream) async {
        requests++;
        // 响应体一直不结束：读错误说明超时，只剩状态码可用。
        final stream = StreamController<List<int>>();
        unawaited(
          (request as http.AbortableRequest).abortTrigger!.then(
            (_) => unawaited(stream.close()),
          ),
        );
        return http.StreamedResponse(
          stream.stream,
          500,
          headers: {'content-type': 'application/json'},
        );
      }),
    );
    await expectLater(
      client.stream(system: 's', messages: _hi).drain<void>(),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.server)
            .having((error) => error.detail, 'detail', 'HTTP 500'),
      ),
    );
    expect(requests, 2);
  });

  test('请求连接被底层中断时按离线报告，不再重试', () async {
    var requests = 0;
    final client = HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      retryDelay: Duration.zero,
      httpClient: MockClient((request) async {
        requests++;
        throw http.RequestAbortedException(Uri.parse(_endpoint));
      }),
    );
    await expectLater(
      client.complete(system: 's', messages: _hi),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.offline)
            .having((error) => error.detail, 'detail', '请求连接已中断'),
      ),
    );
    expect(requests, 1);
  });

  test('底层 SocketException 归为离线，普通请求重试一次后报告', () async {
    var requests = 0;
    final client = HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      retryDelay: Duration.zero,
      httpClient: MockClient((request) async {
        requests++;
        throw const SocketException('网络不可达');
      }),
    );
    await expectLater(
      client.complete(system: 's', messages: _hi),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.offline)
            .having((error) => error.detail, 'detail', '网络不可达'),
      ),
    );
    expect(requests, 2);
  });

  test('不完整的 problem 体按读不出处理，不当成有错误码', () {
    expect(problemCodeOf('{"code": '), isNull);
    expect(problemReasonOf('{"extra": '), isNull);
    expect(problemCodeOf('{"code":""}'), isNull);
    expect(problemReasonOf('{"extra":{}}'), isNull);
  });

  test('关闭时只释放自己创建的连接，测试替身的 dispose 默认为空', () {
    final injected = _TrackingClient();
    HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
      httpClient: injected,
    ).dispose();
    expect(injected.closed, isFalse, reason: '注入的连接由调用方负责关闭');

    // 自己创建的连接走真实 http.Client，只能确认关闭时不需要调用方给参数。
    HttpLlmClient(
      config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
    ).dispose();

    final stub = _StubClient();
    stub.dispose();
    stub.dispose();
  });
}
