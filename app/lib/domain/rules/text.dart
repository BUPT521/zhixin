/// 文本入库与展示的两条统一规则：可选文本归一、按码位截断。
library;

/// 人格设定文本的上限，按 Unicode 码位计数；口径见 `docs/02` 第 6 节与
/// `docs/adr/0010`。超过时拒绝保存，提示词构建处只在读取到异常数据时兜底截断。
const int personaTextLimit = 800;

/// 可选文本入库前的归一：去掉首尾空白，空串写成 `null`。
///
/// 仓库原先各写一份 `_clean`，同样的列在不同写入路径上可能存成空串或 null；
/// 统一从这里取，读取侧只需要处理一种表示。
String? nullableText(String? value) {
  final text = value?.trim();
  return text == null || text.isEmpty ? null : text;
}

/// 联系邮箱的轻量格式核对：排除没有 `@`、含空白或域名没有点的输入。
///
/// 最终以服务端的校验为准（server/README.md 的“应用内反馈”）；这里只拦下明显
/// 写错的地址，不重复实现完整的邮箱语法。
bool looksLikeEmailAddress(String value) {
  final text = value.trim();
  if (text.isEmpty || text.length > 254 || text.contains(RegExp(r'\s'))) {
    return false;
  }
  return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(text);
}

/// 按 Unicode 码位截断；超出时补 [ellipsis]。
///
/// 字符串下标按 UTF-16 码元计数，直接 `substring` 会把表情或代理对切成两半；
/// 摘要与提示词统一按码位截断。
String truncateCodePoints(String text, int max, {String ellipsis = '…'}) {
  if (text.length <= max) return text;
  RangeError.checkNotNegative(max, 'max');
  // 找到第一个不展示的码位即可，避免为短摘要遍历整份材料。
  final it = text.runes.iterator;
  for (var i = 0; i <= max; i++) {
    if (!it.moveNext()) return text;
  }
  return '${text.substring(0, it.rawIndex)}$ellipsis';
}

/// 列表里的一段摘要：去掉代码块、行内代码、加粗与标题标记，把空白压成一个
/// 空格，再按码位截断。
///
/// 记录的作答摘要与判断摘要在页面里各剥一遍 Markdown；这件事只影响展示，放在
/// 这里之后可以单独核对，也省得换一个页面再写第三份。
String plainSummary(String text, {int max = 60}) {
  final plain = text
      .replaceAll(RegExp(r'```[\s\S]*?```'), ' ')
      .replaceAll(RegExp(r'^\s*:{3,}[^\n]*$', multiLine: true), ' ')
      // 行内代码、加粗、斜体、高亮与常见安全 HTML 排版标签按捕获组取回文字：
      // `replaceAll` 的替换串不认 `$1`，直接用回调取出内容。
      .replaceAllMapped(RegExp(r'`([^`]*)`'), (match) => match[1]!)
      .replaceAllMapped(RegExp(r'==([^=\n]+)=='), (match) => match[1]!)
      .replaceAllMapped(RegExp(r'(\*\*|__)(.*?)\1'), (match) => match[2]!)
      .replaceAllMapped(RegExp(r'(\*|_)(.*?)\1'), (match) => match[2]!)
      .replaceAllMapped(
        RegExp(
          r'</?(?:mark|u|ins|sup|sub|kbd|details|summary|span|small|big)\b[^>]*>',
          caseSensitive: false,
        ),
        (_) => '',
      )
      .replaceAll(RegExp(r'^\s{0,3}(?:#{1,6}\s+|>\s+)', multiLine: true), '');
  final flat = plain.replaceAll(RegExp(r'\s+'), ' ').trim();
  return truncateCodePoints(flat, max);
}
