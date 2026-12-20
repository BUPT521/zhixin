import '../domain/models/buddy_protocol.dart';
import 'prompt_text.dart';

/// 根据辅导模式生成当轮请求说明。
///
/// 文案均来自 `assets/prompts/buddy_prompts.md`。
String modePrompt(BuddyMode mode) {
  final text = PromptText.instance;
  return text['request.${mode.value}'];
}
