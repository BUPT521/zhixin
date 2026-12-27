import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/ai/llm_reply_reader.dart';
import 'package:zhixin/domain/models/model_usage.dart';

const _config = LlmConfig(
  endpoint: 'https://zhixin.test/v1/llm/responses',
  apiKey: 'test-key',
);
const _messages = [LlmMessage(role: 'user', content: 'hi')];
const _ok =
    '{"status":"completed","output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"ok"}]}]}';
http.Response _consent(num estimate) => http.Response(
  jsonEncode({
    'code': 'quota_exceeded',
    'extra': {'reason': 'consent', 'estimated_points': estimate},
  }),
  429,
  headers: {'content-type': 'application/problem+json'},
);

void main() {
  test('响应丢失后先查任务回执，已结算的任务不自动重发', () async {
    for (final streaming in [true, false]) {
      final sent = <http.Request>[];
      final lookups = <String>[];
      final client = HttpLlmClient(
        config: _config,
        retryDelay: Duration.zero,
        lookupTask: (id) async {
          lookups.add(id);
          return TaskReceipt.fromJson({
            'task_id': id,
            'purpose': 'chat',
            'outcome': 'success',
            'points': 1,
            'paid_points': 0,
            'free_points': 1,
            'created_at': '2026-12-10T09:00:00Z',
          });
        },
        httpClient: MockClient((request) async {
          sent.add(request);
          throw http.ClientException('connection closed');
        }),
      );
      await expectLater(
        streaming
            ? client.stream(system: 's', messages: _messages).drain<void>()
            : client.complete(system: 's', messages: _messages),
        throwsA(
          isA<LlmException>().having(
            (e) => e.failure,
            'failure',
            LlmFailure.taskConflict,
          ),
        ),
      );
      expect(sent, hasLength(1));
      expect(lookups, [sent.single.headers['X-Zhixin-Task-Id']]);
    }
  });

  test('授权和短时故障复用步骤，工具续接新建步骤，下一次提问不继承授权', () async {
    final sent = <http.Request>[];
    final confirmations = <SpendRequest>[];
    final client = HttpLlmClient(
      config: _config,
      retryDelay: Duration.zero,
      confirmSpend: (request) async {
        confirmations.add(request);
        return true;
      },
      httpClient: MockClient((request) async {
        sent.add(request);
        return switch (sent.length) {
          1 => _consent(1.2),
          2 => http.Response('{}', 503),
          4 => _consent(2.5),
          _ => http.Response(_ok, 200),
        };
      }),
    );
    final budget = LlmRequestBudget.answer(
      purpose: 'hint',
      sessionId: 'session',
    );
    final reader = LlmReplyReader(
      client: client,
      system: 's',
      tools: const [],
      budget: budget,
    );
    for (var i = 0; i < 2; i++) {
      expect((await reader.read(_messages, allowToolCalls: true)).text, 'ok');
    }
    await client.complete(
      system: 's',
      messages: _messages,
      budget: LlmRequestBudget.answer(sessionId: 'session'),
    );
    expect(sent, hasLength(6));
    expect(sent.take(3).map((r) => r.body).toSet(), hasLength(1));
    expect(confirmations.map((r) => r.estimate), [1.2, 2.5]);
    expect(confirmations.map((r) => r.purpose), everyElement('hint'));
    expect(sent.take(5).map((r) => r.headers['X-Zhixin-Task-Id']).toSet(), {
      budget.usage.id,
    });
    expect(budget.usage.id, matches(RegExp(r'^[a-zA-Z0-9_.:-]{1,64}$')));
    expect(sent.last.headers['X-Zhixin-Task-Id'], isNot(budget.usage.id));
    expect(sent.map((r) => r.headers['X-Zhixin-Step-Id']), [
      '1',
      '1',
      '1',
      '2',
      '2',
      '1',
    ]);
    expect(sent.map((r) => r.headers['X-Zhixin-Allow-Paid']), [
      null,
      '1',
      '1',
      '1',
      '1',
      null,
    ]);
    expect(sent.map((r) => r.headers['X-Zhixin-Max-Points']), [
      null,
      '2',
      '2',
      '2',
      '3',
      null,
    ]);
  });

  test('确认积分期间来源失效时，普通和流式请求均不再发送', () async {
    for (final streaming in [false, true]) {
      final sent = <http.Request>[];
      var allowed = true;
      final changed = StateError('来源已撤回');
      final client = HttpLlmClient(
        config: _config,
        beforeSend: () async {
          if (!allowed) throw changed;
          return 'current-session';
        },
        confirmSpend: (_) async {
          allowed = false;
          return true;
        },
        httpClient: MockClient((request) async {
          sent.add(request);
          return _consent(1);
        }),
      );
      await expectLater(
        streaming
            ? client.stream(system: 's', messages: _messages).drain<void>()
            : client.complete(system: 's', messages: _messages),
        throwsA(same(changed)),
      );
      expect(sent.single.headers['Authorization'], 'Bearer current-session');
      expect(sent.single.headers['X-Zhixin-Task-Id'], isNotEmpty);
      expect(sent.single.headers['X-Zhixin-Allow-Paid'], isNull);
    }
  });

  test('拒绝授权不再发送，已处理的步骤只查回执', () async {
    for (final conflict in [true, false]) {
      var calls = 0;
      var prompts = 0;
      String? lookup;
      final budget = LlmRequestBudget.answer();
      final client = HttpLlmClient(
        config: _config,
        confirmSpend: (request) async {
          prompts++;
          return false;
        },
        lookupTask: (id) async {
          lookup = id;
          return null;
        },
        httpClient: MockClient((request) async {
          calls++;
          return conflict
              ? http.Response('{"code":"task_conflict"}', 409)
              : _consent(10);
        }),
      );
      await expectLater(
        client
            .stream(system: 's', messages: _messages, budget: budget)
            .drain<void>(),
        throwsA(
          isA<LlmException>().having(
            (e) => e.failure,
            'failure',
            conflict ? LlmFailure.taskConflict : LlmFailure.quotaExhausted,
          ),
        ),
      );
      expect(calls, 1);
      expect(prompts, conflict ? 0 : 1);
      expect(lookup, conflict ? budget.usage.id : null);
    }
  });

  test('估算缺失、无效或已授权的额度均不追加授权', () async {
    var asks = 0;
    Future<bool> allow(SpendRequest _) async {
      asks++;
      return true;
    }

    final task = UsageTask('grade');
    for (final value in [null, 0, -5, double.nan, double.infinity]) {
      expect(await task.authorize(value, allow), isFalse);
    }
    expect(await task.authorize(0.25, allow), isTrue);
    expect(await task.authorize(1, allow), isFalse);
    expect(asks, 1);
    expect(
      UsageTask('pdf').headers('1', ceiling: 0)['X-Zhixin-Max-Points'],
      '0',
    );
  });

  test('密钥上限增删不影响其他密钥或应用设置', () {
    const policy = SpendingPolicy(
      mode: PaidMode.auto,
      dailyPaidLimit: 10,
      foregroundReserve: 3,
      backgroundPaid: true,
      keyLimits: {'k1': 2, 'k2': 3},
    );
    final changed = SpendingPolicy.fromJson(policy.toJson())
        .withKeyLimit('k1', 0)
        .withKeyLimit('k3', 5);
    expect(changed.toJson(), {
      ...policy.toJson(),
      'key_limits': {'k2': 3, 'k3': 5},
    });
    expect(policy.keyLimits, {'k1': 2, 'k2': 3});
  });
}
