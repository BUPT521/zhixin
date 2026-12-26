// 嵌入客户端的失败与降级：哪些错误停下整条来源，哪些只算这一次失败。
//
// 语义索引每次刷新会用批量接口补算向量：来源级的失败（没有登录、凭据被拒、
// 限流、额度用完）换一段文本重发也只会得到同样的结果，索引更新据此停下本次剩余
// 请求；单次失败（5xx、格式不对、维度不符）只丢这一批。本地特征哈希是设备端兜底，
// 不联网也不需要模型文件，空文本返回零向量。

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:zhixin/application/embedding_client.dart';
import 'package:zhixin/domain/rules/embedding.dart';

http.Response _json(int status, Object? body) => http.Response(
  jsonEncode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

RemoteEmbeddingClient _client(
  MockClient inner, {
  int dim = 2,
  Duration timeout = const Duration(seconds: 8),
  Duration batchTimeout = const Duration(seconds: 30),
  String apiKey = 'token',
}) => RemoteEmbeddingClient(
  spec: EmbeddingModelSpec(id: 'embed-test', dim: dim),
  credentials: () async => (endpoint: 'https://embed.test/v1', apiKey: apiKey),
  httpClient: inner,
  timeout: timeout,
  batchTimeout: batchTimeout,
);

void main() {
  test('语义检索可确认本次付费，后台索引绝不弹出付费提示', () async {
    final sent = <http.Request>[];
    final prompts = <String>[];
    final client = RemoteEmbeddingClient(
      spec: const EmbeddingModelSpec(id: 'embed-test', dim: 2),
      credentials: () async =>
          (endpoint: 'https://embed.test/v1', apiKey: 'token'),
      confirmSpend: (request) async {
        prompts.add(request.purpose);
        return true;
      },
      httpClient: MockClient((request) async {
        sent.add(request);
        if (request.headers['X-Zhixin-Allow-Paid'] == '1') {
          return _json(200, {
            'data': [
              {
                'index': 0,
                'embedding': [1.0, 0.0],
              },
            ],
          });
        }
        return _json(429, {
          'code': 'quota_exceeded',
          'extra': {'reason': 'consent', 'estimated_points': 0.5},
        });
      }),
    );
    addTearDown(client.dispose);
    await expectLater(
      client.embed('学习资料', purpose: EmbeddingPurpose.document),
      throwsA(isA<EmbeddingSourceUnavailable>()),
    );
    expect(prompts, isEmpty);
    await client.embed('查询', purpose: EmbeddingPurpose.query);
    expect(prompts, ['query']);
    expect(sent, hasLength(3));
    expect(sent.first.headers['X-Zhixin-Purpose'], 'document');
    expect(sent.last.headers['X-Zhixin-Purpose'], 'query');
    expect(sent.last.headers['X-Zhixin-Max-Points'], '1');
    expect(
      sent.last.headers['X-Zhixin-Task-Id'],
      sent[1].headers['X-Zhixin-Task-Id'],
    );
    expect(
      sent.last.headers['X-Zhixin-Step-Id'],
      sent[1].headers['X-Zhixin-Step-Id'],
    );
    expect(sent.last.body, sent[1].body);
  });

  test('凭据被拒与限流说明整条来源暂时用不了，不是这一批的问题', () async {
    for (final (status, text) in [
      (401, '拒绝了凭据（401）'),
      (403, '拒绝了凭据（403）'),
      (429, '限流（429）'),
    ]) {
      final client = _client(MockClient((_) async => _json(status, {})));
      await expectLater(
        client.embed('条件概率', purpose: EmbeddingPurpose.query),
        throwsA(
          isA<EmbeddingSourceUnavailable>()
              .having((error) => error.message, 'message', contains(text))
              .having((error) => error.toString(), 'toString', contains(text)),
        ),
        reason: 'status $status 要停下本次剩余请求',
      );
      client.dispose();
    }
  });

  test('额度用完与未确认登录方式各给一句更接近用户下一步的说明', () async {
    for (final (reason, message, purchase) in [
      ('points', '购买积分余额不足', true),
      ('account', '今日免费额度已经用完', true),
      ('provider', '全站今日模型和文档解析预算已用完', false),
      ('policy', '超出消费授权或限额', false),
      ('syncing', '积分余额正在同步，请稍后重试', false),
    ]) {
      final quota = _client(
        MockClient(
          (_) async => _json(429, {
            'code': 'quota_exceeded',
            'extra': {'reason': reason},
          }),
        ),
      );
      addTearDown(quota.dispose);
      await expectLater(
        quota.embed('条件概率', purpose: EmbeddingPurpose.document),
        throwsA(
          isA<EmbeddingSourceUnavailable>()
              .having((e) => e.message, 'message', contains(message))
              .having(
                (e) => e.canPurchasePoints,
                'canPurchasePoints',
                purchase,
              ),
        ),
      );
    }

    final unverified = _client(
      MockClient((_) async => _json(403, {'code': 'contact_unverified'})),
    );
    await expectLater(
      unverified.embed('条件概率', purpose: EmbeddingPurpose.document),
      throwsA(
        isA<EmbeddingSourceUnavailable>().having(
          (error) => error.message,
          'message',
          contains('邮箱尚未验证'),
        ),
      ),
    );
    unverified.dispose();
  });

  test('其余状态码只算这次失败，错误体不是 JSON 时按状态码说明', () async {
    final serverError = _client(MockClient((_) async => _json(503, {})));
    await expectLater(
      serverError.embed('条件概率', purpose: EmbeddingPurpose.query),
      throwsA(
        isA<EmbeddingUnavailable>()
            .having(
              (error) => error is EmbeddingSourceUnavailable,
              '不是来源级失败',
              isFalse,
            )
            .having((error) => error.message, 'message', contains('503')),
      ),
    );
    serverError.dispose();

    final htmlError = _client(
      MockClient((_) async => http.Response('<html>bad</html>', 400)),
    );
    await expectLater(
      htmlError.embed('条件概率', purpose: EmbeddingPurpose.query),
      throwsA(
        isA<EmbeddingUnavailable>().having(
          (error) => error.message,
          'message',
          '嵌入服务返回 400',
        ),
      ),
    );
    htmlError.dispose();
  });

  test('维度不符、条数不符与格式不对都拒绝整批结果', () async {
    Future<void> expectRejected({
      required Object? body,
      required String expected,
    }) async {
      final client = _client(MockClient((_) async => _json(200, body)));
      await expectLater(
        client.embedBatch(['第一段', '第二段'], purpose: EmbeddingPurpose.document),
        throwsA(
          isA<EmbeddingUnavailable>().having(
            (error) => error.message,
            'message',
            contains(expected),
          ),
        ),
      );
      client.dispose();
    }

    await expectRejected(
      body: {
        'data': [
          {
            'embedding': [1, 0],
          },
        ],
      },
      expected: '条数不对',
    );
    await expectRejected(body: {'data': <Object?>[]}, expected: '没有返回向量');
    await expectRejected(
      body: {
        'data': [
          {
            'embedding': [1, 0, 0],
          },
          {
            'embedding': [1, 0],
          },
        ],
      },
      expected: '向量维度',
    );
    await expectRejected(
      body: {
        'data': [
          {
            'embedding': [1, 'x'],
          },
          {
            'embedding': [1, 0],
          },
        ],
      },
      expected: '非数字',
    );
    await expectRejected(
      body: {
        'data': [
          {
            'index': 0,
            'embedding': [1, 0],
          },
          {
            'index': 0,
            'embedding': [0, 1],
          },
        ],
      },
      expected: '重复的序号',
    );
    await expectRejected(
      body: [
        {
          'embedding': [1, 0],
        },
      ],
      expected: '格式不对',
    );
  });

  test('单条请求按单条等待上限超时，批量请求仍按更长的批量上限完成', () async {
    final client = _client(
      MockClient((request) async {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        return _json(200, {
          'data': [
            for (
              var index = 0;
              index < (request.body.contains('第一段') ? 2 : 1);
              index++
            )
              {
                'index': index,
                'embedding': [1, 0],
              },
          ],
        });
      }),
      timeout: const Duration(milliseconds: 10),
      batchTimeout: const Duration(seconds: 2),
    );

    await expectLater(
      client.embed('条件概率', purpose: EmbeddingPurpose.query),
      throwsA(isA<TimeoutException>()),
      reason: '检索查询是用户正在等的，不能按批量的长等待挂住',
    );
    final vectors = await client.embedBatch([
      '第一段',
      '第二段',
    ], purpose: EmbeddingPurpose.document);
    expect(vectors, hasLength(2));
    client.dispose();
  });

  test('批量请求为空时直接返回空列表，不发请求', () async {
    final requests = <http.Request>[];
    final client = _client(
      MockClient((request) async {
        requests.add(request);
        return _json(200, {'data': <Object?>[]});
      }),
    );

    expect(
      await client.embedBatch(const [], purpose: EmbeddingPurpose.document),
      isEmpty,
    );
    expect(requests, isEmpty);
    client.dispose();
  });

  test('请求按用途标出前台与后台批次，没有令牌时不带鉴权头', () async {
    final requests = <http.Request>[];
    final client = _client(
      MockClient((request) async {
        requests.add(request);
        return _json(200, {
          'data': [
            {
              'embedding': [1, 0],
            },
          ],
        });
      }),
      apiKey: '',
    );

    await client.embed('条件概率', purpose: EmbeddingPurpose.query);
    expect(requests.single.headers['X-Zhixin-Workload'], 'query');
    expect(requests.single.headers.containsKey('Authorization'), isFalse);
    expect(jsonDecode(requests.single.body), {
      'model': 'embed-test',
      'input': ['条件概率'],
      'purpose': 'query',
      'encoding_format': 'float',
    });
    expect(requests.single.url.toString(), 'https://embed.test/v1/embeddings');

    await client.embedBatch(['第一段'], purpose: EmbeddingPurpose.document);
    expect(requests.last.headers['X-Zhixin-Workload'], 'batch');
    expect(requests.last.headers['Authorization'], isNull);

    client.dispose();
  });

  test('嵌入接口地址由前缀加 /embeddings 拼出', () {
    expect(
      endpointUri((
        endpoint: 'https://server.test/v1/llm',
        apiKey: '',
      ), '/embeddings').toString(),
      'https://server.test/v1/llm/embeddings',
    );
  });

  test('本地特征哈希不联网，空文本给零向量，同一段文本给同一份向量', () async {
    final client = HashingEmbeddingClient(dim: 16);
    expect(client.usesNetwork, isFalse);
    expect(client.spec.dim, 16);
    expect(client.spec.provider, 'local');

    final empty = await client.embed('   ', purpose: EmbeddingPurpose.document);
    expect(empty, List<double>.filled(16, 0));

    final first = await client.embed('条件概率', purpose: EmbeddingPurpose.query);
    final second = await client.embed(
      '条件概率',
      purpose: EmbeddingPurpose.document,
    );
    expect(first, hasLength(16));
    expect(first, second, reason: '特征哈希与用途无关，只由正文决定');
    var sum = 0.0;
    for (final value in first) {
      sum += value * value;
    }
    expect(sum, closeTo(1, 1e-9), reason: '向量已经单位化');

    final batch = await client.embedBatch([
      '条件概率',
      '线代作业',
    ], purpose: EmbeddingPurpose.document);
    expect(batch, hasLength(2));
    expect(batch.first, first);

    client.dispose();
    expect(HashingEmbeddingClient().spec.dim, 256);
  });
}
