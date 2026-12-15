import '../domain/models/buddy_protocol.dart';
import '../domain/rules/mastery_rules.dart';
import 'prompt_text.dart';

/// 根据辅导模式、提示层级与复习防剧透状态生成当轮请求说明。
///
/// 文案均来自 `assets/prompts/buddy_prompts.md`。
String modePrompt(BuddyMode mode, {int? hintLevel, bool reviewMode = false}) {
  final text = PromptText.instance;
  final base = switch (mode) {
    BuddyMode.hint when hintLevel != null => text.format('request.hint_level', {
      'level': '${hintLevel.clamp(1, maxHintLevelLimit)}',
    }),
    _ => text['request.${mode.value}'],
  };
  if (reviewMode && mode != BuddyMode.grade) {
    return '$base\n${text['request.review_guard']}';
  }
  return base;
}
