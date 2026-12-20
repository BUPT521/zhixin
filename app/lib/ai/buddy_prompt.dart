// 保留统一入口，具体职责由独立文件实现。
import '../domain/models/buddy_protocol.dart';
import 'prompt_text.dart';

export '../domain/models/buddy_protocol.dart';
export 'buddy_prompt_builder.dart';
export 'buddy_tools.dart';
export 'material_page_tool.dart' show readMaterialPageTool;
export 'prompt_text.dart';
export 'search_sources_tool.dart' show searchSourcesTool;

/// 根据辅导模式、提示层级与复习防剧透状态生成当轮请求说明。
///
/// 文案均来自 `assets/prompts/buddy_prompts.md`。
/// 根据辅导模式生成当轮请求说明。
///
/// 文案均来自 `assets/prompts/buddy_prompts.md`。
String modePrompt(BuddyMode mode) {
  final text = PromptText.instance;
  return text['request.${mode.value}'];
}
