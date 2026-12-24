/// 流式显示与材料导入共用围栏标记和长度，避免误把代码里的标题当成段落边界。
typedef MarkdownFence = ({String marker, int count});

MarkdownFence? openingFence(String line) {
  final trimmed = line.trimLeft();
  if (trimmed.length < 3) return null;
  final ch = trimmed[0];
  if (ch != '`' && ch != '~') return null;
  var count = 0;
  while (count < trimmed.length && trimmed[count] == ch) {
    count++;
  }
  if (count < 3) return null;
  if (ch == '`' && trimmed.substring(count).contains('`')) return null;
  return (marker: ch, count: count);
}

bool closesFence(String line, MarkdownFence open) {
  final trimmed = line.trim();
  if (trimmed.length < open.count) return false;
  for (var i = 0; i < trimmed.length; i++) {
    if (trimmed[i] != open.marker) return false;
  }
  return true;
}
