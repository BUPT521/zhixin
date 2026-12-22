import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_client.dart';

/// 每种失败在界面上只有一句人话：删掉某个枚举值时不至于显示空白，工具被服务端
/// 拒绝与认不出的失败也要有自己的说法。
void main() {
  test('每种失败都有各自的说法，工具被拒与未知失败也不例外', () {
    for (final failure in LlmFailure.values) {
      expect(
        shortTextOf(failure),
        isNotEmpty,
        reason: '${failure.name} 没有给人看的说法',
      );
      expect(
        llmFailureFromName(failure.name),
        failure,
        reason: '${failure.name} 存进消息之后要能读回来',
      );
    }
    expect(
      LlmFailure.values.map(shortTextOf).toSet(),
      hasLength(LlmFailure.values.length),
      reason: '说法重复时用户分不清是哪一种失败',
    );
    expect(shortTextOf(LlmFailure.toolUnsupported), '服务端没有接受这次工具调用');
    expect(shortTextOf(LlmFailure.unknown), '调用失败');
    expect(
      const LlmException(LlmFailure.toolUnsupported, '模型没有返回工具调用').shortText,
      '服务端没有接受这次工具调用',
    );
  });
}
