import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/domain/rules/text.dart';

void main() {
  test('按码位截断只在有剩余内容时补后缀', () {
    expect(truncateCodePoints('📖书', 2), '📖书');
    expect(truncateCodePoints('📖书', 1, ellipsis: ''), '📖');
    expect(truncateCodePoints('书📖', 1), '书…');
    expect(truncateCodePoints('书', 0), '…');
    expect(truncateCodePoints('', 0), '');
  });

  test('摘要去掉代码块、行内代码、加粗与标题标记', () {
    const source = '## 题目\n\n用 **分配律** 展开 `2(x+3)`，\n\n```\n2x+6\n```';
    expect(plainSummary(source), '题目 用 分配律 展开 2(x+3)，');
  });

  test('摘要把连续空白压成一个空格并去掉首尾空白', () {
    expect(plainSummary('  第一行\n\n第二行\t第三行  '), '第一行 第二行 第三行');
  });

  test('摘要按码位截断并补省略号，表情不会被切成两半', () {
    expect(plainSummary('一二三四五六七八九十', max: 4), '一二三四…');
    expect(plainSummary('😀😀😀', max: 2), '😀😀…');
  });

  test('空文本给出空串', () {
    expect(plainSummary('   \n  '), '');
  });

  test('摘要剥离高亮、容器围栏与常见安全 HTML 排版标签', () {
    const source =
        ':::details 解析\n'
        '==核心结论==，<mark>重点</mark>与<kbd>Ctrl</kbd>。\n'
        ':::\n'
        '<details><summary>提示</summary>再看 <u>这里</u> H<sub>2</sub>O</details>';
    expect(plainSummary(source), '核心结论，重点与Ctrl。 提示再看 这里 H2O');
  });
}
