import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_protocol.dart';

/// 协议层的错误行与事件收尾：SSE 事件、条目完成与整段响应各按同一套规则读出
/// 正文、工具调用与失败原因。这里直接喂事件，不经过 HTTP 传输。
void main() {
  Map<String, Object?> item(Map<String, Object?> value) => {
    'type': 'response.output_item.done',
    'item': value,
  };

  test('错误说明取 message 字段，纯文本说明按码位截断到两百字', () {
    expect(errorTextOf({'message': '  上游模型拒绝这次请求  '}), '上游模型拒绝这次请求');
    expect(errorTextOf('服务端给出了纯文本说明'), '服务端给出了纯文本说明');
    expect(errorTextOf({'message': '   '}), '模型服务出错');
    expect(errorTextOf(null), '模型服务出错');

    final long = errorTextOf('字' * 260);
    expect(long.runes.length, 201, reason: '两百字正文之后补一个省略号');
    expect(long, endsWith('…'));
  });

  test('error 事件从 message 或 error 字段读说明，都没有时用通用说法', () {
    final stream = LlmStream();
    expect(
      () => stream.accept(
        'error',
        jsonEncode({'type': 'error', 'message': '上游模型暂时不可用'}),
      ),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.server)
            .having((error) => error.detail, 'detail', '上游模型暂时不可用'),
      ),
    );
    expect(
      () => stream.accept('error', jsonEncode({'type': 'error'})),
      throwsA(
        isA<LlmException>().having((error) => error.detail, 'detail', '模型服务出错'),
      ),
    );
  });

  test('响应失败事件没有错误对象时退回响应状态说明原因', () {
    final stream = LlmStream();
    expect(
      () => stream.accept(
        'response.failed',
        jsonEncode({
          'type': 'response.failed',
          'response': {'status': 'incomplete'},
        }),
      ),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.server)
            .having((error) => error.detail, 'detail', '响应状态为 incomplete'),
      ),
    );
    expect(
      () => stream.accept(
        'response.failed',
        jsonEncode({
          'type': 'response.failed',
          'response': <String, Object?>{},
        }),
      ),
      throwsA(
        isA<LlmException>().having((error) => error.detail, 'detail', '模型服务出错'),
      ),
    );
  });

  test('条目完成事件缺少序号时先补未完成的分片，再从最小空位分配', () {
    final stream = LlmStream();
    final first = stream.accept(
      'response.output_item.done',
      jsonEncode({
        'type': 'response.output_item.done',
        'output_index': 0,
        'item': {
          'type': 'function_call',
          'call_id': 'call_a',
          'name': 'search_sources',
          'arguments': '{"query":"条件概率"}',
        },
      }),
    );
    expect(first.single.toolCalls.single.index, 0);

    // 服务端省略了两处的 output_index：序号 0 已经被取走，空位从 1 开始。
    final second = stream.accept(
      'response.output_item.done',
      jsonEncode(
        item({
          'type': 'function_call',
          'call_id': 'call_b',
          'name': 'read_material_page',
          'arguments': '{"material_id":"mat-1","page_no":1}',
        }),
      ),
    );
    expect(second.single.toolCalls.single.index, 1);
    expect(second.single.toolCalls.single.name, 'read_material_page');
  });

  test('整段响应状态为 failed 时按响应体里的错误说明报告', () {
    expect(
      () => decodeResponse(
        jsonEncode({
          'status': 'failed',
          'response': {
            'error': {'message': '上游已经停用这个模型'},
          },
        }),
      ),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.server)
            .having((error) => error.detail, 'detail', '上游已经停用这个模型'),
      ),
    );
    expect(
      () => decodeResponse(
        jsonEncode({
          'status': 'failed',
          'response': {'status': 'failed'},
        }),
      ),
      throwsA(
        isA<LlmException>().having((error) => error.detail, 'detail', '模型服务出错'),
      ),
    );
  });

  test('整段响应只有顶层拒答条目时按拒答报告', () {
    expect(
      () => decodeResponse(
        jsonEncode({
          'object': 'response',
          'status': 'completed',
          'output': [
            {'type': 'refusal', 'refusal': '我不能协助规避考试的行为'},
          ],
        }),
      ),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.refused)
            .having((error) => error.detail, 'detail', '我不能协助规避考试的行为'),
      ),
    );
  });

  test('整段响应的工具参数写成 JSON 对象时照样读成文本', () {
    final reply = decodeResponse(
      jsonEncode({
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'role': 'assistant',
            'content': [
              {'type': 'output_text', 'text': '先查一下材料'},
            ],
          },
          {
            'type': 'function_call',
            'call_id': 'call_a',
            'name': 'search_sources',
            'arguments': {'query': '条件概率'},
          },
        ],
      }),
    );
    expect(reply.text, '先查一下材料');
    expect(reply.toolCalls.single.arguments, '{"query":"条件概率"}');
    expect(reply.toolCalls.single.argumentsObject, {'query': '条件概率'});
  });

  test('增量不是 JSON 时按格式错误报告，带上解析说明', () {
    final stream = LlmStream();
    expect(
      () => stream.accept('response.output_text.delta', '不是 JSON 的负载'),
      throwsA(
        isA<LlmException>()
            .having((error) => error.failure, 'failure', LlmFailure.badResponse)
            .having((error) => error.detail, 'detail', contains('响应不是 JSON')),
      ),
    );
    expect(
      () => decodeResponse('<html>网关错误</html>'),
      throwsA(
        isA<LlmException>().having(
          (error) => error.failure,
          'failure',
          LlmFailure.badResponse,
        ),
      ),
    );
  });
}
