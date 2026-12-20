import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';

const String _endpoint = 'https://zhixin.test/v1/llm/responses';
const _hi = [LlmMessage(role: 'user', content: 'hi')];
const _base = Duration(milliseconds: 600);
const _okSse =
    'event: response.output_text.delta\n'
    'data: {"type":"response.output_text.delta","delta":"ok","output_index":0}\n\n'
    'event: response.completed\n'
    'data: {"type":"response.completed","response":{"id":"r","status":"completed"}}\n\n';

String _completedBody() => jsonEncode({
  'object': 'response',
  'status': 'completed',
  'output': [
    {
      'type': 'message',
      'role': 'assistant',
      'content': [
        {'type': 'output_text', 'text': 'ok', 'annotations': []},
      ],
    },
  ],
  'usage': {'input_tokens': 1, 'output_tokens': 1},
});

/// 把接入 [LlmRequestBudget.wait] 的等待时长记下来，不真的等待。
class _RecordingBudget extends LlmRequestBudget {
  final waits = <Duration>[];

  @override
  Future<void> wait(Duration duration) async {
    waits.add(duration);
    check();
  }
}

/// 零等待的场景不应读取随机源。
class _ThrowingRandom implements math.Random {
  @override
  bool nextBool() => throw StateError('零等待不应消耗随机数');

  @override
  double nextDouble() => throw StateError('零等待不应消耗随机数');

  @override
  int nextInt(int max) => throw StateError('零等待不应消耗随机数');
}

class _FixedRandom implements math.Random {
  _FixedRandom(this.value);

  final double value;

  @override
  double nextDouble() => value;

  @override
  bool nextBool() => throw StateError('只使用 nextDouble');

  @override
  int nextInt(int max) => throw StateError('只使用 nextDouble');
}

Duration _maxWait(Duration base) =>
    base + Duration(microseconds: (base.inMicroseconds * 0.2).floor());

http.Response _jsonOk() => http.Response(
  _completedBody(),
  200,
  headers: {'content-type': 'application/json'},
);

http.StreamedResponse _sseOk() => http.StreamedResponse(
  Stream.value(utf8.encode(_okSse)),
  200,
  headers: {'content-type': 'text/event-stream'},
);

http.Response _rateLimited() => http.Response(
  jsonEncode({'code': 'rate_limited', 'message': 'busy'}),
  429,
  headers: {'content-type': 'application/problem+json', 'retry-after': '1'},
);

http.StreamedResponse _streamedRateLimited() => http.StreamedResponse(
  Stream.value(
    utf8.encode(jsonEncode({'code': 'rate_limited', 'message': 'busy'})),
  ),
  429,
  headers: {'content-type': 'application/problem+json', 'retry-after': '1'},
);

HttpLlmClient _client({
  required http.Client httpClient,
  required math.Random random,
  Duration retryDelay = _base,
}) => HttpLlmClient(
  config: const LlmConfig(endpoint: _endpoint, apiKey: 'test-key'),
  httpClient: httpClient,
  retryDelay: retryDelay,
  random: random,
);

void main() {
  test('普通请求的自动重试等待有界，不同种子产生分散的等待', () async {
    final waits = <Duration>[];
    for (var seed = 0; seed < 16; seed++) {
      var calls = 0;
      final budget = _RecordingBudget();
      final client = _client(
        random: math.Random(seed),
        httpClient: MockClient((request) async {
          calls++;
          if (calls == 1) return http.Response('busy', 500);
          return _jsonOk();
        }),
      );

      final reply = await client.complete(
        system: 's',
        messages: _hi,
        budget: budget,
      );
      expect(reply.text, 'ok');
      expect(calls, 2);
      expect(budget.waits, hasLength(1));
      final wait = budget.waits.single;
      expect(wait, greaterThanOrEqualTo(_base));
      expect(wait, lessThanOrEqualTo(_maxWait(_base)));
      waits.add(wait);
    }

    expect(waits.toSet().length, greaterThan(1));
    final shortest = waits.reduce((a, b) => a < b ? a : b);
    final longest = waits.reduce((a, b) => a > b ? a : b);
    expect(longest - shortest, greaterThan(const Duration(milliseconds: 1)));
  });

  test('流式请求的自动重试也经过同一处抖动等待', () async {
    var calls = 0;
    final budget = _RecordingBudget();
    final client = _client(
      random: _FixedRandom(0.25),
      httpClient: MockClient.streaming((request, body) async {
        calls++;
        if (calls == 1) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('busy')),
            500,
            headers: {'content-type': 'text/plain'},
          );
        }
        return _sseOk();
      }),
    );

    final deltas = await client
        .stream(system: 's', messages: _hi, budget: budget)
        .toList();
    expect(deltas.map((delta) => delta.text).join(), 'ok');
    expect(calls, 2);
    expect(budget.waits, [const Duration(milliseconds: 630)]);
  });

  for (final streaming in [false, true]) {
    test(
      streaming
          ? '流式短时 busy 的 Retry-After 等待加入抖动且不缩短'
          : '整段短时 busy 的 Retry-After 等待加入抖动且不缩短',
      () async {
        var calls = 0;
        final budget = _RecordingBudget();
        final client = _client(
          random: _FixedRandom(0.5),
          retryDelay: Duration.zero,
          httpClient: streaming
              ? MockClient.streaming((request, body) async {
                  calls++;
                  if (calls == 1) return _streamedRateLimited();
                  return _sseOk();
                })
              : MockClient((request) async {
                  calls++;
                  if (calls == 1) return _rateLimited();
                  return _jsonOk();
                }),
        );
        final Future<void> pending = streaming
            ? client.stream(system: 's', messages: _hi, budget: budget).drain()
            : client
                  .complete(system: 's', messages: _hi, budget: budget)
                  .then((reply) => expect(reply.text, 'ok'));
        await pending;

        expect(calls, 2);
        // 基础等待来自 Retry-After 的 1 秒，随机值 0.5 再加 10% 的抖动。
        expect(budget.waits, [const Duration(milliseconds: 1100)]);
        expect(
          budget.waits.single,
          greaterThanOrEqualTo(const Duration(seconds: 1)),
        );
        expect(
          budget.waits.single,
          lessThanOrEqualTo(_maxWait(const Duration(seconds: 1))),
        );
      },
    );
  }

  test('Duration.zero 的重试等待保持为零且不消耗随机数', () async {
    var calls = 0;
    final completeBudget = _RecordingBudget();
    final completeClient = _client(
      random: _ThrowingRandom(),
      retryDelay: Duration.zero,
      httpClient: MockClient((request) async {
        calls++;
        if (calls == 1) return http.Response('busy', 500);
        return _jsonOk();
      }),
    );
    final reply = await completeClient.complete(
      system: 's',
      messages: _hi,
      budget: completeBudget,
    );
    expect(reply.text, 'ok');
    expect(calls, 2);
    expect(completeBudget.waits, [Duration.zero]);

    calls = 0;
    final streamBudget = _RecordingBudget();
    final streamClient = _client(
      random: _ThrowingRandom(),
      retryDelay: Duration.zero,
      httpClient: MockClient.streaming((request, body) async {
        calls++;
        if (calls == 1) {
          return http.StreamedResponse(
            Stream.value(utf8.encode('busy')),
            500,
            headers: {'content-type': 'text/plain'},
          );
        }
        return _sseOk();
      }),
    );
    final deltas = await streamClient
        .stream(system: 's', messages: _hi, budget: streamBudget)
        .toList();
    expect(deltas.map((delta) => delta.text).join(), 'ok');
    expect(calls, 2);
    expect(streamBudget.waits, [Duration.zero]);
  });

  test('抖动后的重试等待仍由整轮预算截断', () async {
    for (final streaming in [false, true]) {
      var calls = 0;
      final client = _client(
        random: _FixedRandom(0.5),
        retryDelay: const Duration(seconds: 10),
        httpClient: streaming
            ? MockClient.streaming((request, body) async {
                calls++;
                return http.StreamedResponse(
                  Stream.value(utf8.encode('busy')),
                  500,
                  headers: {'content-type': 'text/plain'},
                );
              })
            : MockClient((request) async {
                calls++;
                return http.Response('busy', 500);
              }),
      );
      final budget = LlmRequestBudget(
        timeout: const Duration(milliseconds: 120),
      );
      final Future<void> pending = streaming
          ? client.stream(system: 's', messages: _hi, budget: budget).drain()
          : client
                .complete(system: 's', messages: _hi, budget: budget)
                .then((_) {});
      final watch = Stopwatch()..start();
      await expectLater(
        pending,
        throwsA(
          isA<LlmException>().having(
            (error) => error.failure,
            'failure',
            LlmFailure.timeout,
          ),
        ),
      );
      watch.stop();

      // 抖动后的等待是 11 秒，但整轮预算只有 120 毫秒，所以没有发出第二次请求。
      expect(calls, 1);
      expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
    }
  });

  test('加入抖动不改变最多自动重试一次的判据', () async {
    var calls = 0;
    final budget = _RecordingBudget();
    final client = _client(
      random: math.Random(3),
      httpClient: MockClient((request) async {
        calls++;
        return http.Response('busy', 503);
      }),
    );
    await expectLater(
      client.complete(system: 's', messages: _hi, budget: budget),
      throwsA(
        isA<LlmException>().having(
          (error) => error.failure,
          'failure',
          LlmFailure.server,
        ),
      ),
    );
    expect(calls, 2);
    expect(budget.waits, hasLength(1));
  });
}
