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
