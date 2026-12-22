// 模型配置表单：把一份配置填回输入框、按输入框拼下一份配置，以及上限校验。
//
// 页面里只通过下拉框给出几档合法值，越界的输入走不到；这里直接改输入框，
// 核对表单自己在读的时候先把越界值与空值挡下来，页面不必各写一遍。

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/ui/features/settings_model_form.dart';

void main() {
  // 输入框控制器要在 Flutter 绑定就绪之后建；这里只用它读写文本，不建界面。
  TestWidgetsFlutterBinding.ensureInitialized();

  late SettingsModelForm form;

  setUp(() => form = SettingsModelForm());
  tearDown(() => form.dispose());

  test('没有配置时填默认模型与空的上限，图片开关默认打开', () {
    form.apply(
      const LlmConfig(
        model: 'zhixin-chat-old',
        allowImages: false,
        contextWindowTokens: 131072,
      ),
    );
    expect(form.customized, isTrue);
    expect(form.allowImages, isFalse);

    form.apply(null);
    expect(form.customized, isFalse);
    expect(form.model.text, LlmConfig.defaultModel);
    expect(form.contextWindow.text, isEmpty, reason: '默认档留空');
    expect(form.allowImages, isTrue, reason: '没有配置时图片允许发送');
  });

  test('配置里填的就是默认上限时也只把输入框留空', () {
    form.apply(const LlmConfig(contextWindowTokens: 32000));
    expect(form.contextWindow.text, '32000');
    expect(form.customized, isTrue);

    form.apply(const LlmConfig());
    expect(form.contextWindow.text, isEmpty);
  });

  test('读的时候把空模型名换成默认模型，并带上图片开关', () {
    form.model.text = '   ';
    form.contextWindow.text = '';
    form.setAllowImages(false);

    final config = form.read();
    expect(config.model, LlmConfig.defaultModel);
    expect(config.allowImages, isFalse);
    expect(config.contextWindowTokens, LlmConfig.defaultContextWindowTokens);
  });

  test('上限不是正整数时抛出给用户看的说明', () {
    for (final input in ['0', '-8', '很多']) {
      form.contextWindow.text = input;
      expect(
        () => form.read(),
        throwsA(
          isA<FormatException>().having(
            (error) => error.message,
            'message',
            '模型上下文上限须为正整数',
          ),
        ),
        reason: '输入 $input 时按非正整数拦下',
      );
    }
  });

  test('上限超过本机允许的最大值时说明上限数字', () {
    form.contextWindow.text = '${LlmConfig.maxContextWindowTokens + 1}';
    expect(
      () => form.read(),
      throwsA(
        isA<FormatException>().having(
          (error) => error.message,
          'message',
          '模型上下文上限不能超过 ${LlmConfig.maxContextWindowTokens}',
        ),
      ),
    );

    form.contextWindow.text = ' ${LlmConfig.maxContextWindowTokens} ';
    expect(form.read().contextWindowTokens, LlmConfig.maxContextWindowTokens);
  });
}
