import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/question_blocks.dart';
import 'package:zhixin/ui/shared/question_body.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

Widget host(
  String text, {
  double width = 360,
  double scale = 1,
  bool dark = false,
}) => MaterialApp(
  theme: dark ? zhixinDarkTheme : zhixinTheme,
  builder: (_, child) => forui.FTheme(
    data: dark ? zhixinDarkForuiTheme : zhixinForuiTheme,
    child: child!,
  ),
  home: Scaffold(
    body: SingleChildScrollView(
      child: MediaQuery(
        data: MediaQueryData(textScaler: TextScaler.linear(scale)),
        child: SizedBox(
          width: width,
          child: QuestionBody(title: '', stem: text),
        ),
      ),
    ),
  ),
);

void main() {
  test('孤立或跳号的标记、英文说明、表达式和题号引用保留原文', () {
    for (final source in [
      'A. Smith wrote the book.',
      'I. Smith wrote the book.',
      '[A] 仅为文献编号',
      '（A）同意\n[O] 备选词',
      'A. 甲\nC. 丙',
      'A.name + B.name',
      'A.name\nB.name',
      'A.name B.name',
      'A.run()\nB.run()',
      '(a) + (b) = 3',
      '（1）式的推导',
      '第一题中的条件不变。',
      '1.txt',
      'Note: Read carefully.\nHint: Use the graph.',
      'Input: n\nOutput: n + 1',
      'A: 10\nB: 20',
      'A: x = 2\nB: y = 3',
      'Tom: only one line.',
      '> 选择？A.甲 B.乙',
      '**示例：A.甲 B.乙**',
    ]) {
      final block = QuestionBlocks.parse(source).single;
      expect(block.kind, QuestionBlockKind.paragraph, reason: source);
      expect(block.text, source);
    }
  });

  test('连续选项可以从题干末尾换行，支持缩进、空行和紧贴英文', () {
    final rows = QuestionBlocks.parse(
      '（1）选哪个？Ａ．apple\n  fruit\nB.banana\n\nC.cherry\nD.date\n'
      '（2）配对\n[N] north\n[O] ocean',
    );
    expect(rows.map((b) => b.marker), [
      '（1）',
      'Ａ．',
      'B.',
      'C.',
      'D.',
      '（2）',
      '[N]',
      '[O]',
    ]);
    expect(rows[1].text, 'apple\nfruit');
    expect(rows[2].text, 'banana');
    expect(rows.last.kind, QuestionBlockKind.choice);
    expect(QuestionBlocks.parse('A.apple\nB.banana').map((b) => b.text), [
      'apple',
      'banana',
    ]);
    expect(QuestionBlocks.parse('A.____ B.____').map((b) => b.marker), [
      'A.',
      'B.',
    ]);
    expect(
      QuestionBlocks.parse('A. 甲\n（2）另一个问题\nB. 乙')
          .where((b) => b.kind == QuestionBlockKind.choice),
      isEmpty,
    );
  });

  test('HTML 预格式块和行内代码不拆选项，未闭合时显示原文', () {
    const pre = '<pre>\nA. 甲\nB. 乙\n（1）编号\n</pre>';
    final rows = QuestionBlocks.parse('$pre\n选哪个？A. <code>x B. y</code> B. 乙');
    expect(rows.map((b) => b.marker), ['', '', 'A.', 'B.']);
    expect(rows.first.text, pre);
    expect(rows[2].text, '<code>x B. y</code>');
    expect(
      QuestionBlocks.parse('<pre>\nA.甲\nB.乙').single.kind,
      QuestionBlockKind.literal,
    );
  });

  testWidgets('公式混排只转换正文填空，链接、代码与标识符保持原文', (tester) async {
    const prefix =
        r'$x$ 和 a__b、[__1__](https://example.com/a__b)、<code>__2__</code>，填 ';
    await tester.pumpWidget(host('${prefix}____。'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MarkdownText>(find.byType(MarkdownText)).text,
      prefix + r'$\underline{\qquad}$。',
    );
    expect(tester.takeException(), isNull);
  });

  test('拍照识别的选项可紧邻空位和中文，兼容全半角、数字及旧式回车', () {
    final rows = QuestionBlocks.parse(
      '（1）结果是（　）Ａ．甲B.乙Ｃ、丙D.丁\r问题：____[A]1[B]2[C]3',
    );
    expect(rows.map((r) => r.marker), [
      '（1）',
      'Ａ．',
      'B.',
      'Ｃ、',
      'D.',
      '问题：',
      '[A]',
      '[B]',
      '[C]',
    ]);
    expect(rows.map((r) => r.text), [
      '结果是（　）',
      '甲',
      '乙',
      '丙',
      '丁',
      '____',
      '1',
      '2',
      '3',
    ]);
    expect(rows[5].kind, QuestionBlockKind.field);
    for (final raw in [
      '选哪个？A.甲C.丙',
      '参见[A](https://a.cn)和[B](https://b.cn)',
      '选项为（A）甲（B）乙',
    ]) {
      expect(QuestionBlocks.parse(raw).single.text, raw);
    }
    final linked = QuestionBlocks.parse(
      r'A. [甲 B. 图](https://a.cn) B. $x + C. y$',
    );
    expect(linked.first.text, '[甲 B. 图](https://a.cn)');
    expect(linked.last.text, r'$x + C. y$');
  });

  testWidgets('缩进续行跟随最后一个选项，整组纵排，下一问和普通段落各自独立', (tester) async {
    const source = '选哪个？ A. 甲 B. 乙\n　续文\n  再续一行\n说明文字\n（2）下一问';
    final rows = QuestionBlocks.parse(source);
    expect(rows.map((r) => r.marker), ['', 'A.', 'B.', '', '（2）']);
    expect(rows[2].text, '乙\n续文\n再续一行');
    await tester.pumpWidget(host(source, width: 550));
    expect(
      tester.getTopLeft(find.text('B.')).dy,
      greaterThan(tester.getTopLeft(find.text('A.')).dy),
    );
    expect(find.text('乙\n续文\n再续一行'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字和深色模式下题号、紧排选项与公式都保持原顺序', (tester) async {
    await tester.pumpWidget(
      host(
        '1. 正确的是（）A.甲B.乙C.丙D.丁\n（2）求 \$x_1\$。',
        width: 230,
        scale: 2,
        dark: true,
      ),
    );
    await tester.pumpAndSettle();
    final tops = [
      '1.',
      'A.',
      'B.',
      'C.',
      'D.',
      '（2）',
    ].map((s) => tester.getTopLeft(find.text(s)).dy).toList();
    expect(tops, orderedEquals(tops.toList()..sort()));
    expect(tops.toSet(), hasLength(tops.length));
    expect(find.byType(MarkdownText), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('罗马数字小问与选词题的第九个选项按上下文区分', () {
    final rows = QuestionBlocks.parse('H. 西\nI. 北\nJ. 南\nI. 第一部分\nII. 第二部分');
    expect(rows.map((r) => r.kind), [
      QuestionBlockKind.choice,
      QuestionBlockKind.choice,
      QuestionBlockKind.choice,
      QuestionBlockKind.part,
      QuestionBlockKind.part,
    ]);
  });

  test('表格之后的绝对值题、相邻公式和英语选项各自排版', () {
    const source =
        '|x|y|\n|---|---|\n|1|2|\n'
        r'（1）求 $|x-y|$。A.$|x|$B.$|y|$'
        '\n'
        '（2）Choose one. A.look up B.take off C.put on';
    final rows = QuestionBlocks.parse(source);
    expect(rows.map((r) => r.marker), [
      '',
      '（1）',
      'A.',
      'B.',
      '（2）',
      'A.',
      'B.',
      'C.',
    ]);
    expect(rows.first.text, endsWith('|1|2|'));
    expect(rows[2].text, r'$|x|$');
    expect(rows.last.text, 'put on');
    expect(QuestionBlocks.parse('A.name').single.marker, isEmpty);
    expect(
      QuestionBlocks.parse('问题|答案\n---|---\n1. 颜色|红色').single.kind,
      QuestionBlockKind.rich,
    );
  });

  test('嵌套容器内的伪结束符和多行 HTML 表格中的编号保持原样', () {
    const source =
        '::::note 资料\n:::tip 例子\n```text\n::::\n1. 内容\n```\n:::\n::::\n<table>\n<tr><td>\n2. 内容\n</td></tr>\n</table>\n（3）求值';
    final blocks = QuestionBlocks.parse(source);
    expect(blocks.map((b) => b.kind), [
      QuestionBlockKind.rich,
      QuestionBlockKind.rich,
      QuestionBlockKind.part,
    ]);
    expect(blocks.first.text, contains('1. 内容'));
    expect(blocks[1].text, contains('2. 内容'));
    expect(blocks.last.marker, '（3）');
  });

  testWidgets('混排时保留编号空位、加粗和公式内部下划线', (tester) async {
    await tester.pumpWidget(host(r'__条件__：$x_1=3$，第 ___12___ 空为 ____。'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<MarkdownText>(find.byType(MarkdownText)).text,
      r'__条件__：$x_1=3$，第 $\underline{\quad 12 \quad}$ 空为 $\underline{\qquad}$。',
    );
    expect(tester.takeException(), isNull);
  });
  test('英文姓名和全角冒号标识对话，路径不作为说话人', () {
    final parts = QuestionBlocks.parse('Mia: Hello.\nLeo：Hi!\n\nC:\\docs');
    expect(parts.map((p) => p.marker), ['Mia:', 'Leo：', '']);
  });
  test('材料分段、题号和对话按原顺序保留，空行后的无编号问题离开材料区', () {
    final blocks = QuestionBlocks.parse(
      '【材料一】北方降水较少。\r\n\r\n说明原因。\n材料二：风向变化\n（一）归纳\n第2问 补全对话\nA: Is it dry?\nB: ____',
    );
    expect(blocks.map((b) => b.marker), [
      '【材料一】',
      '',
      '材料二：',
      '（一）',
      '第2问',
      'A:',
      'B:',
    ]);
    expect(blocks[1].kind, QuestionBlockKind.paragraph);
    expect(blocks.last.kind, QuestionBlockKind.speaker);
  });
  test('同行选项保留公式、全角编号和括号，跳号不擅自切开', () {
    final blocks = QuestionBlocks.parse(
      r'2. 选择正确结果？ A. $x + B. y$ B. `foo C. bar` C. 3.14',
    );
    expect(blocks.map((b) => b.marker), ['2.', 'A.', 'B.', 'C.']);
    expect(blocks[1].text, r'$x + B. y$');
    expect(blocks[2].text, '`foo C. bar`');
    expect(QuestionBlocks.parse('（Ａ）甲　（Ｂ）乙').map((b) => b.text), ['甲', '乙']);
    expect(
      QuestionBlocks.parse('A. two C. three').single.text,
      'A. two C. three',
    );
    expect(QuestionBlocks.parse('3.14 米\n2025.09.01').single.marker, isEmpty);
  });
  test('题内围栏、独立公式与表格各自完整，残缺围栏按原文显示', () {
    const text =
        '输入样例：\n````text\nA. a\n```\n（1）b\n````\n\\[\n（2）x\n\\]\n|题号|值|\n|---|---|\n|①|3|\n① 写出答案';
    final blocks = QuestionBlocks.parse(text);
    expect(blocks.map((b) => b.kind), [
      QuestionBlockKind.field,
      QuestionBlockKind.rich,
      QuestionBlockKind.rich,
      QuestionBlockKind.rich,
      QuestionBlockKind.part,
    ]);
    expect(blocks[1].text, contains('（1）b'));
    expect(blocks[2].text, contains('（2）x'));
    const broken = '~~~py\nA. unfinished\n（2）内容';
    final literal = QuestionBlocks.parse(broken).single;
    expect(literal.kind, QuestionBlockKind.literal);
    expect(literal.text, broken);
  });
  testWidgets('选项编号重新开始时单独计算栏宽，长句不影响前一组', (tester) async {
    await tester.pumpWidget(
      host('A. 红 B. 黄\nA. 正确\nB. 这个选项的句子很长，需要单独占用一行以便阅读', width: 430),
    );
    expect(find.byType(QuestionChoices), findsNWidgets(2));
    expect(
      tester.getTopLeft(find.text('红')).dy,
      tester.getTopLeft(find.text('黄')).dy,
    );
    expect(
      tester.getTopLeft(find.text('正确')).dy,
      greaterThan(tester.getTopLeft(find.text('红')).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('短选项在宽屏排成两列，在大字号窄屏和长句下逐项显示', (tester) async {
    const choices = 'A. 红 B. 黄 C. 蓝 D. 绿';
    double y(String label) => tester.getTopLeft(find.text(label)).dy;
    await tester.pumpWidget(host(choices, width: 430));
    expect(y('A.'), y('B.'));
    expect(y('C.'), greaterThan(y('B.')));
    await tester.pumpWidget(host(choices, width: 240, scale: 2, dark: true));
    expect(y('B.'), greaterThan(y('A.')));
    await tester.pumpWidget(host('A. 短句\nB. 长段文字需要留出整行的宽度供使用者阅读'));
    expect(y('B.'), greaterThan(y('A.')));
    expect(tester.takeException(), isNull);
  });
  testWidgets('词库不拆短语，公式与代码内部的下划线不被填空线覆盖', (tester) async {
    await tester.pumpWidget(
      host(
        '词库：look up | give in | carry on\nShe will ____.\n已知：\$x_1 = 3\$，求 ____。\n求证：`__init__`',
        width: 260,
        scale: 1.6,
        dark: true,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(QuestionWordBank), findsOneWidget);
    expect(find.text('look up'), findsOneWidget);
    expect(find.text('carry on'), findsOneWidget);
    final sources = tester
        .widgetList<MarkdownText>(find.byType(MarkdownText))
        .map((m) => m.text);
    expect(sources, [r'$x_1 = 3$，求 $\underline{\qquad}$。', '`__init__`']);
    expect(tester.takeException(), isNull);
  });
  testWidgets('多种题型可以同页混排，题型标签不重写原题编号', (tester) async {
    await tester.pumpWidget(
      host(
        '【判断题】如图所示。\n图1：线路示意\n（1）电压不变。（　）\n【排序题】按先后顺序排列。\n③ 加水\n① 取样\n② 加热\n实验现象：____\n写作要求：分两段说明理由。',
        width: 210,
        scale: 2,
      ),
    );
    expect(find.text('【判断题】'), findsOneWidget);
    expect(find.text('实验现象：'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('③')).dy,
      lessThan(tester.getTopLeft(find.text('①')).dy),
    );
    expect(tester.takeException(), isNull);
  });
}
