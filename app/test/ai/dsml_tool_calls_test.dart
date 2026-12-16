import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/dsml_tool_calls.dart';
import 'package:zhixin/ai/llm_protocol.dart';

/// 标记名拆开写，源码里不出现完整标记；测试只关心解析结果。
const String _m =
    '｜'
    'DSML'
    '｜';

String _open(String body) => '<$_m $body>';
String _close(String body) => '</$_m $body>';

void main() {
  test('独立调用后继续显示正文，任意增量切点都不暴露标签或参数', () {
    final call =
        '${_open('invoke name="search_memory"')}'
        '${_open('parameter name="query"')}内部参数${_close('parameter')}'
        '${_close('invoke')}';
    for (final block in [call, '${_open('calls')}$call${_close('calls')}']) {
      for (var i = 0; i <= block.length; i++) {
        expect(
          dsmlPreview('前文${block.substring(0, i)}'),
          '前文',
          reason: '切点 $i',
        );
      }
      final raw = '前文$block后文';
      expect(dsmlPreview(raw), '前文后文');
      final read = readDsmlToolCalls(raw);
      expect(read.text, '前文后文');
      expect(jsonDecode(read.calls.single.arguments), {'query': '内部参数'});
    }
    expect(dsmlPreview('x < 2'), 'x < 2');
  });

  test('整段标记读成工具调用，正文为空', () {
    final raw =
        '${_open('tool_calls')}'
        '${_open('invoke name="propose_assessment"')}'
        '${_open('parameter name="result" string="true"')}待核实${_close('parameter')}'
        '${_open('parameter name="basis" string="true"')}依据是记录里没有自评${_close('parameter')}'
        '${_close('invoke')}'
        '${_close('tool_calls')}';
    final read = readDsmlToolCalls(raw);
    expect(read.text, isEmpty);
    expect(read.calls, hasLength(1));
    expect(read.calls.single.name, 'propose_assessment');
    expect(jsonDecode(read.calls.single.arguments), {
      'result': '待核实',
      'basis': '依据是记录里没有自评',
    });
  });

  test('参数套在 input_text 里也能读出，末尾没有闭合标记时删到正文末尾', () {
    final inner = jsonEncode({'result': '待核实', 'basis': '记录里没有自评'});
    final input = jsonEncode([
      {'type': 'input_text', 'text': inner},
    ]);
    final raw =
        '先说明一句。\n'
        '${_open('calls')}'
        '${_open('invoke name="propose_assessment"')}'
        '${_open('parameter name="input" string="false"')}$input';
    final read = readDsmlToolCalls(raw);
    expect(read.text, '先说明一句。');
    expect(read.calls, hasLength(1));
    expect(jsonDecode(read.calls.single.arguments), {
      'result': '待核实',
      'basis': '记录里没有自评',
    });
  });

  test('套在列表里的 JSON 没有转义引号时按字段名读出', () {
    final raw =
        '${_open('calls')}'
        '${_open('invoke name="propose_assessment"')}'
        '${_open('parameter name="input" string="false"')}'
        '[{"type": "input_text", "text": "{"result":"待核实","basis":"用户自评对错未记录"}"}]';
    final read = readDsmlToolCalls(raw);
    expect(read.calls, hasLength(1));
    expect(jsonDecode(read.calls.single.arguments), {
      'result': '待核实',
      'basis': '用户自评对错未记录',
    });
  });

  test('闭合标记之后的正文保留', () {
    final raw =
        '判断如下。'
        '${_open('tool_calls')}'
        '${_open('invoke name="propose_assessment"')}'
        '${_open('parameter name="result" string="true"')}正确${_close('parameter')}'
        '${_close('invoke')}'
        '${_close('tool_calls')}'
        '以上是这次检查。';
    final read = readDsmlToolCalls(raw);
    expect(read.text, '判断如下。以上是这次检查。');
    expect(read.calls.single.name, 'propose_assessment');
  });

  test('两段各自包裹的标记都删掉，重复的调用只算一次', () {
    final input = jsonEncode({'query': '长'});
    String block() =>
        '${_open('calls')}'
        '${_open('invoke name="search_memory"')}'
        '${_open('parameter name="input" string="false"')}$input'
        '${_close('parameter')}'
        '${_close('invoke')}'
        '${_close('calls')}';
    final raw = '正文一。${block()}中间正文。${block()}正文二。';
    final read = readDsmlToolCalls(raw);
    expect(read.text, '正文一。中间正文。正文二。');
    expect(read.calls, hasLength(1), reason: '同一个调用写了两段，只执行一次');
    expect(read.calls.single.name, 'search_memory');
    expect(jsonDecode(read.calls.single.arguments), {'query': '长'});
  });

  test('读不出调用时只删标记，正文保留', () {
    final raw = '正文在前。${_open('calls')} 这一段没有 invoke';
    final read = readDsmlToolCalls(raw);
    expect(read.text, '正文在前。');
    expect(read.calls, isEmpty);
  });

  test('没有标记的正文原样返回', () {
    const raw = '普通回答，没有任何标记。';
    final read = readDsmlToolCalls(raw);
    expect(read.text, raw);
    expect(read.calls, isEmpty);
  });

  test('整段响应里的标记同样被读出', () {
    final raw =
        '${_open('tool_calls')}'
        '${_open('invoke name="propose_assessment"')}'
        '${_open('parameter name="result" string="true"')}正确${_close('parameter')}'
        '${_close('invoke')}'
        '${_close('tool_calls')}';
    final reply = decodeResponse(
      jsonEncode({
        'status': 'completed',
        'output': [
          {
            'type': 'message',
            'content': [
              {'type': 'output_text', 'text': raw},
            ],
          },
        ],
      }),
    );
    expect(reply.text, isEmpty);
    expect(reply.toolCalls.single.name, 'propose_assessment');
    expect(jsonDecode(reply.toolCalls.single.arguments)['result'], '正确');
  });
}
