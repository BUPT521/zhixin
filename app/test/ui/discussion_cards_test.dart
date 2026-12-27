import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/application/buddy_actions.dart';
import 'package:zhixin/application/discussion_service.dart';
import 'package:zhixin/application/memory_view.dart';
import 'package:zhixin/domain/models/action_receipt.dart' show ReceiptState;
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';
import 'package:zhixin/ui/shared/question_body.dart';
import 'package:zhixin/ui/shared/question_blocks.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

MemoryItemView memory({
  String content = '讲解概率时先用具体例子。',
  bool isPinned = false,
  MemorySource source = MemorySource.inferred,
  DateTime? validUntil,
  MemoryCardStatus status = MemoryCardStatus.pending,
  String? receiptId,
}) {
  return MemoryItemView.message(
    messageId: 'msg-1',
    draft: MemoryDraft(
      id: 'memory-1',
      isPinned: isPinned,
      content: content,
      source: source,
      validUntil: validUntil,
      status: status,
      receiptId: receiptId,
    ),
  );
}

PendingQuestionProposal proposal({
  required String proposalId,
  String stem = '已知数列极限，证明收敛',
  String referenceSolution = '先判断单调有界，再取极限。',
  List<String> suggestedTags = const ['数列极限', '单调有界'],
  int? pageNo = 12,
  List<String> imageHashes = const ['a', 'b'],
}) {
  return PendingQuestionProposal(
    messageId: 'msg-1',
    proposalId: proposalId,
    draft: QuestionProposalDraft(
      stem: stem,
      referenceSolution: referenceSolution,
      suggestedTags: suggestedTags,
      materialId: 'material-1',
      pageNo: pageNo,
      imageHashes: imageHashes,
    ),
  );
}

Widget wrap(Widget child) {
  return MaterialApp(
    theme: zhixinTheme,
    // 按钮已换成 Forui 的 FButton，它要求上层有 FTheme。
    builder: (context, child) =>
        forui.FTheme(data: zhixinForuiTheme, child: child!),
    home: Scaffold(body: SingleChildScrollView(child: child)),
  );
}

void main() {
  test('保留题号和公共条件，不将小数、代码行或公式内容识别为新问题', () {
    const source =
        '材料一：斜面实验\n3.14 米\n（1）求速度\n（2）解释误差\nA. 摩擦\nB. 计时\n```text\n(3) 示例\n```\n\$\$\n(4) x\n\$\$';
    final rows = QuestionBlocks.parse(source);
    expect(rows.map((r) => r.marker), [
      '材料一：',
      '（1）',
      '（2）',
      'A.',
      'B.',
      '',
      '',
    ]);
    expect(rows.first.text, contains('3.14'));
    expect(rows[5].text, contains('(3) 示例'));
    expect(rows.last.text, contains('(4) x'));
    expect(QuestionText.decode('# 普通标题\n\n正文').stem, '# 普通标题\n\n正文');
    expect(QuestionText.decode(QuestionText.encode('函数', source)), (
      title: '函数',
      stem: source,
    ));
  });

  testWidgets('窄屏大字号下展示阅读选项、填空、数学公式、实验表和代码', (tester) async {
    const examples = {
      '阅读理解': '材料一：The trees shade the path.\n21. What shades the path?\nA. Trees\nB. Houses',
      '完形填空': 'She ____ to school every day.',
      '函数极值': '已知 \$f(x)=x^2\$。\n（1）求导。\n（2）求极值。',
      '实验数据': '| 时刻 | 位移 |\n| --- | --- |\n| 1 | 2 |\n\n（1）求平均速度。',
      '循环输出': '```python\nfor i in range(3):\n    print(i)\n```\n（1）写出输出。',
    };
    await tester.pumpWidget(
      wrap(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: SizedBox(
            width: 290,
            child: Column(
              children: [
                for (final item in examples.entries)
                  QuestionBody(title: item.key, stem: item.value),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final name in examples.keys) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('21.'), findsOneWidget);
    expect(find.text('B.'), findsOneWidget);
    expect(find.text('（1）'), findsNWidgets(3));
    expect(find.byType(MarkdownText), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  test('支持跨行业考试的编号、材料分段、作答提示与代码围栏边界', () {
    const exam =
        '背景资料：某桥墩施工。\n'
        '事件一：监理下达停工令。\n'
        '问题：\n'
        '1）是否合理？\n'
        '（一）法律依据\n'
        '一、补充分析\n'
        '（A）同意\n'
        '[B] 备选词\n'
        'I. First part\n'
        'II. Second part\n'
        '(a) Alpha\n'
        '(ii) Beta\n'
        'e.g. should stay plain\n'
        'a.m. class\n'
        '[A](https://example.com) link\n'
        'user_1_id\n'
        '````markdown\n'
        '```python\n'
        '(3) nested\n'
        '```\n'
        '````\n'
        '2. 结束';
    final rows = QuestionBlocks.parse(exam);
    expect(rows.map((r) => r.marker), [
      '背景资料：',
      '事件一：',
      '问题：',
      '1）',
      '（一）',
      '一、',
      '（A）',
      '[B]',
      'I.',
      'II.',
      '(a)',
      '(ii)',
      '',
      '2.',
    ]);
    expect(rows[0].text, '某桥墩施工。');
    expect(rows[0].kind, QuestionBlockKind.passage);
    expect(rows[1].text, '监理下达停工令。');
    expect(rows[1].kind, QuestionBlockKind.passage);
    expect(rows[2].kind, QuestionBlockKind.field);
    expect(rows[7].kind, QuestionBlockKind.choice);
    expect(rows[8].kind, QuestionBlockKind.part);
    expect(rows[11].text, contains('e.g. should stay plain'));
    expect(rows[11].text, contains('a.m. class'));
    expect(rows[11].text, contains('[A](https://example.com)'));
    expect(rows[11].text, contains('user_1_id'));
    expect(rows[12].kind, QuestionBlockKind.rich);
    expect(rows[12].text, contains('(3) nested'));
  });

  testWidgets('跨行业考试题型在窄屏大字号下正常排版', (tester) async {
    const examples = {
      '病例配伍': '病例摘要：男，65 岁。\nA. 高血压\nB. 心衰\n1. 最可能诊断是（  ）。',
      '判断与填空': '下列说法正确的是（）\nShe took ___1___ book and left（　　）。',
      '财会分录表': '业务（1）：收到货款。\n<table><tr><th>科目</th><th>借</th></tr><tr><td>银行存款</td><td>100</td></tr></table>\n要求：写出分录。',
      '申论材料': '给定资料一：校园节水改造。\n作答要求：不超过 200 字。',
    };
    await tester.pumpWidget(
      wrap(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: SizedBox(
            width: 290,
            child: Column(
              children: [
                for (final item in examples.entries)
                  QuestionBody(title: item.key, stem: item.value),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final name in examples.keys) {
      expect(find.text(name), findsOneWidget);
    }
    expect(find.text('A.'), findsOneWidget);
    expect(find.text('1.'), findsOneWidget);
    expect(find.byType(MarkdownText), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未归类的特殊题型回退到 Markdown 渲染且保护容器内编号', (tester) async {
    const markdownStem =
        '## 设计任务书\n'
        '> 在 90 分钟内完成方案。\n'
        '- 用地面积：**1200 ㎡**\n'
        '- 必含空间：`展厅`、<u>无障碍通道</u>\n\n'
        ':::note 评审要点\n'
        '1. 平面功能分区\n'
        '2. 消防疏散路径\n'
        ':::';
    final blocks = QuestionBlocks.parse(markdownStem);
    expect(blocks, hasLength(1));

    const mixedStem =
        '1. 下列**不正确**的是（  ）。\n'
        '2. The answer is __1__ and __2__.\n'
        '3. 工程周期为 2~3年，复查 5~6次。\n'
        '4. She ____ to **school**.';
    await tester.pumpWidget(
      wrap(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: const SizedBox(
            width: 290,
            child: Column(
              children: [
                QuestionBody(title: '建筑快题', stem: markdownStem),
                QuestionBody(title: '混排回退', stem: mixedStem),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 建筑快题整段 + 混排第 1、4 题走 MarkdownText；第 2、3 题保持纯文本与填空高亮。
    expect(find.byType(MarkdownText), findsNWidgets(3));
    expect(find.text('评审要点'), findsOneWidget);
    expect(find.text('平面功能分区', findRichText: true), findsOneWidget);
    expect(find.text('消防疏散路径', findRichText: true), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('2~3年'), findsOneWidget);
    expect(find.textContaining('____', findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('深色与紧凑模式下材料标题栏、作答引导、选项徽章与填空底色不溢出', (tester) async {
    const sample =
        '材料一：某社区计划改造绿化带。\n'
        '作答要求：简述方案要点。\n'
        '1. 优先采用（  ）。\n'
        'A. 节水滴灌\n'
        'B. 漫灌\n'
        '问题二：说明预算依据。';
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinDarkTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinDarkForuiTheme, child: child!),
        home: const Scaffold(
          body: SingleChildScrollView(
            child: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(1.5)),
              child: SizedBox(
                width: 290,
                child: Column(
                  children: [
                    QuestionBody(title: '绿化改造方案', stem: sample),
                    QuestionBody(title: '绿化改造方案', stem: sample, compact: true),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('材料一：'), findsNWidgets(2));
    expect(find.text('A.'), findsNWidgets(2));
    expect(find.text('B.'), findsNWidgets(2));
    expect(find.textContaining('作答要求：', findRichText: true), findsNWidgets(2));
    expect(find.textContaining('问题二：', findRichText: true), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中多题可合并，仅勾选一题时改为拆分', (tester) async {
    final chosen = <String>[];
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(proposalId: 'q1', stem: '题干一'),
            proposal(proposalId: 'q2', stem: '题干二'),
          ],
          onAccept: (_) async {},
          onRegroup: (selected) async {
            chosen.addAll(selected.map((p) => p.proposalId));
          },
        ),
      ),
    );
    await tester.tap(find.text('合并所选'));
    await tester.pumpAndSettle();
    expect(chosen, ['q1', 'q2']);
    await tester.tap(find.text('题干二'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('拆分题目'));
    await tester.pumpAndSettle();
    expect(chosen, ['q1', 'q2', 'q1']);
  });

  testWidgets('待确认的单条新增记忆收拢为紧凑条，写明有效期并回调记下与不记', (tester) async {
    var accepted = 0;
    var dismissed = 0;
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(validUntil: DateTime(2026, 12, 31)),
          onAccept: () => accepted++,
          onDismiss: () => dismissed++,
          onUndo: () {},
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsNothing);
    expect(find.byKey(const ValueKey('memory-compact-strip')), findsOneWidget);
    expect(find.text('讲解概率时先用具体例子。'), findsOneWidget);
    expect(find.text('有效至 2026-12-31'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);

    await tester.tap(find.text('记下'));
    expect(accepted, 1);
    expect(dismissed, 0);

    await tester.tap(find.text('不记'));
    expect(dismissed, 1);
    expect(accepted, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('已写入的记忆用回执条给出撤销，不再显示确认操作', (tester) async {
    var undone = 0;
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(
            isPinned: true,
            source: MemorySource.user,
            status: MemoryCardStatus.accepted,
            receiptId: 'r9',
          ),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () => undone++,
        ),
      ),
    );

    expect(find.byType(ReceiptStrip), findsOneWidget);
    expect(find.text('已记下：讲解概率时先用具体例子。'), findsOneWidget);
    expect(find.text('待确认'), findsNothing);
    expect(find.text('记下'), findsNothing);
    expect(find.text('不记'), findsNothing);

    final undo = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '撤销'),
    );
    final label = tester.widget<Text>(find.text('撤销'));
    final colors = tester.element(find.byType(ReceiptStrip)).zhixin.colors;
    expect(label.style?.color, colors.primary);
    expect(undo.onPress, isNotNull);
    await tester.tap(find.text('撤销'));
    expect(undone, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('没有操作编号的已写入记忆不能撤销', (tester) async {
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(status: MemoryCardStatus.accepted),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );

    final undo = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '撤销'),
    );
    expect(undo.onPress, isNull);
  });

  testWidgets('未知种类的提案显示为需要新版本处理的只读灰卡，不提供操作按钮', (tester) async {
    await tester.pumpWidget(
      wrap(
        const UnsupportedProposalCard(
          proposal: ChatProposal(
            id: 'p-1',
            kind: 'course_link',
            status: 'pending',
            input: {'title': '关联到课程'},
          ),
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsOneWidget);
    expect(find.text('需要新版本处理'), findsOneWidget);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('关联到课程'), findsOneWidget);
    expect(find.textContaining('当前版本只读展示'), findsNothing);
    expect(find.byType(forui.FButton), findsNothing);
    expect(find.text('撤销'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未知状态的提案只读展示，不推断是否已处理，不提供操作按钮', (tester) async {
    await tester.pumpWidget(
      wrap(
        const UnsupportedProposalCard(
          proposal: ChatProposal(
            id: 'p-2',
            kind: 'memory',
            status: 'archived',
            input: {'content': '旧版本写下的一条记忆'},
          ),
        ),
      ),
    );

    expect(find.text('记忆建议'), findsOneWidget);
    expect(find.text('已处理'), findsNothing);
    expect(find.text('只读'), findsOneWidget);
    expect(find.text('旧版本写下的一条记忆'), findsOneWidget);
    expect(find.text('暂时无法确认这条建议是否已处理。'), findsOneWidget);
    expect(find.byType(forui.FButton), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回执过期保留事实文字并隐藏撤销，已主动撤销标明已撤销', (tester) async {
    await tester.pumpWidget(
      wrap(
        const Column(
          children: [
            ReceiptStrip(text: '已记下：喜欢先看例子', state: ReceiptState.expired),
            ReceiptStrip(text: '已记下：每周五复习高数', state: ReceiptState.reverted),
          ],
        ),
      ),
    );

    expect(find.text('已记下：喜欢先看例子'), findsOneWidget);
    expect(find.text('已记下：每周五复习高数'), findsOneWidget);
    expect(find.text('已撤销'), findsOneWidget);
    expect(find.text('撤销'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('建议标签提案在讨论页以轻量只读行展示，说明在题目页确认', (tester) async {
    await tester.pumpWidget(
      wrap(
        const TagProposalCard(
          proposal: ChatProposal(
            id: 'tag-1',
            kind: 'tag',
            status: 'pending',
            input: {
              'tags': ['概率', '条件概率'],
            },
          ),
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsNothing);
    expect(find.text('建议标签：概率、条件概率'), findsOneWidget);
    expect(find.text('在题目页确认'), findsOneWidget);
    // 采用与忽略只在题目页的题卡标签栏旁提供，讨论页不显示按钮。
    expect(find.byType(forui.FButton), findsNothing);
    expect(find.text('采用'), findsNothing);
    expect(find.text('忽略'), findsNothing);
    expect(find.text('撤销'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回执按条列出改动，一行灰字加主色撤销，撤销带出对应那一条', (tester) async {
    final undone = <AppliedChange>[];
    const changes = [
      AppliedChange(receiptId: 'r-3', text: '已添加记忆：语义 · 讲解先用例子'),
      AppliedChange(receiptId: 'r-4', text: '已创建学习事项：练习条件概率'),
    ];
    await tester.pumpWidget(
      wrap(ChangeReceiptCard(changes: changes, onUndo: undone.add)),
    );

    expect(find.byType(ReceiptStrip), findsNWidgets(2));
    expect(find.byType(CardDivider), findsNothing);
    expect(find.text('已添加记忆：语义 · 讲解先用例子'), findsOneWidget);
    expect(find.text('已创建学习事项：练习条件概率'), findsOneWidget);
    expect(find.text('撤销'), findsNWidgets(2));
    final colors = tester
        .element(find.byType(ReceiptStrip).first)
        .zhixin
        .colors;
    final text = tester.widget<Text>(find.text('已添加记忆：语义 · 讲解先用例子'));
    expect(text.style?.color, colors.onSurfaceVariant);
    final undoLabel = tester.widget<Text>(find.text('撤销').first);
    expect(undoLabel.style?.color, colors.primary);

    await tester.tap(find.text('撤销').at(1));
    expect(undone, [changes[1]]);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('题目提案合在一张提案卡里逐题勾选，写明题干、页码、题图、标签与默认折叠的参考解法', (tester) async {
    List<PendingQuestionProposal>? accepted;
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(proposalId: 'q2'),
            proposal(
              proposalId: 'q3',
              stem: '求极限',
              referenceSolution: '',
              suggestedTags: const [],
              pageNo: null,
              imageHashes: const [],
            ),
          ],
          materialTitles: const {'material-1': '高数讲义'},
          onAccept: (picked) async => accepted = picked,
        ),
      ),
    );

    expect(find.byType(ProposalCard), findsOneWidget);
    // 只有部分提案带图时，不再把整张卡片标为从照片识别。
    expect(find.text('识别出 2 道题'), findsOneWidget);
    expect(find.text('勾选后收进题库'), findsNothing);
    expect(find.text('已知数列极限，证明收敛'), findsOneWidget);
    expect(find.text('求极限'), findsOneWidget);
    expect(find.text('《高数讲义》第 12 页 · 含 2 张题图'), findsOneWidget);
    expect(find.text('标签：数列极限、单调有界'), findsOneWidget);
    // 参考解法默认折叠，点按后展开。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.text('先判断单调有界，再取极限。'), findsNothing);
    await tester.tap(find.text('参考解法'));
    await tester.pump();
    expect(find.text('先判断单调有界，再取极限。'), findsOneWidget);

    // 取消第二道题：只收被勾选的那一道。
    await tester.tap(find.text('求极限'));
    await tester.pump();
    expect(find.text('已选 1 道'), findsOneWidget);
    await tester.tap(find.text('收进题库'));
    await tester.pump();
    expect(accepted?.map((item) => item.proposalId), ['q2']);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('题目提案卡在提供 imagePath 时显示缩略图并支持移除误挂照片', (tester) async {
    final removed = <(String, String)>[];
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(proposalId: 'q1', imageHashes: const ['h1', 'h2']),
          ],
          imagePath: (hash) => '/missing/$hash.png',
          onRemoveImage: (item, hash) => removed.add((item.proposalId, hash)),
          onAccept: (_) async {},
        ),
      ),
    );

    expect(find.text('从照片里识别出 1 道题'), findsOneWidget);
    for (final number in [1, 2]) {
      expect(find.bySemanticsLabel('查看题图 $number'), findsOneWidget);
      expect(find.bySemanticsLabel('移除题图 $number'), findsOneWidget);
    }
    final second = find.bySemanticsLabel('移除题图 2');
    final bounds = tester.getRect(second);
    expect(bounds.size, const Size.square(44));
    // 右上角原本超出 Stack 的命中范围，即使点击位置在按钮内也不会触发。
    await tester.tapAt(bounds.topRight + const Offset(-4, 4));
    await tester.pump();
    expect(removed, [('q1', 'h2')]);
    await tester.tap(find.bySemanticsLabel('移除题图 1'));
    await tester.pump();
    expect(removed, [('q1', 'h2'), ('q1', 'h1')]);
  });

  testWidgets('没有页码、题图与标签的提案不显示空的出处行', (tester) async {
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(
              proposalId: 'q1',
              stem: '补全证明',
              referenceSolution: '',
              suggestedTags: const [],
              pageNo: null,
              imageHashes: const [],
            ),
          ],
          onAccept: (_) async {},
        ),
      ),
    );

    expect(find.text('识别出 1 道题'), findsOneWidget);
    expect(find.text('补全证明'), findsOneWidget);
    expect(find.textContaining('标签'), findsNothing);
    expect(find.textContaining('参考解法'), findsNothing);
    expect(find.textContaining('含 0 张题图'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连点收进题库只提交一次', (tester) async {
    final gate = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [proposal(proposalId: 'q1')],
          onAccept: (_) async {
            calls++;
            await gate.future;
          },
        ),
      ),
    );

    await tester.tap(find.text('收进题库'));
    await tester.tap(find.text('收进题库'));
    await tester.pump();
    expect(calls, 1);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('单题提案隐藏复选框，点击题干直接触发编辑，部分收编保留资产行', (tester) async {
    var edited = 0;
    Question? opened;
    const saved = Question(
      id: 'q-saved',
      stem: '已收编的题干',
      mastery: QuestionMastery.basic,
    );
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [proposal(proposalId: 'q1')],
          acceptedRows: const [
            AcceptedProposalAsset(stem: '已收编的题干', question: saved),
            AcceptedProposalAsset(stem: '后来删除的题干'),
          ],
          onOpenAccepted: (question) => opened = question,
          onEditStem: (_) => edited++,
          onAccept: (_) async {},
        ),
      ),
    );

    expect(find.text('识别出 3 道题'), findsOneWidget);
    expect(find.text('已收入 2 道，余 1 道待确认'), findsOneWidget);
    expect(find.bySemanticsLabel('选择题目：已知数列极限，证明收敛'), findsNothing);
    expect(find.text('已收进题库'), findsOneWidget);
    expect(find.text('题目已删除'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('question-proposal-stem')));
    await tester.pump();
    expect(edited, 1);

    await tester.tap(find.text('已收编的题干'));
    await tester.pump();
    expect(opened?.id, 'q-saved');

    final button = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '收进题库'),
    );
    expect(button.onPress, isNotNull);
  });

  testWidgets('多题全部取消勾选时收进题库不可点', (tester) async {
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [
            proposal(proposalId: 'q1'),
            proposal(proposalId: 'q2', stem: '求导数'),
          ],
          onAccept: (_) async {},
        ),
      ),
    );

    await tester.tap(find.text('已知数列极限，证明收敛'));
    await tester.tap(find.text('求导数'));
    await tester.pump();
    final button = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '收进题库'),
    );
    expect(button.onPress, isNull);
  });

  testWidgets('超过写入长度的记忆提示编辑删减，未提供编辑入口时按钮禁用', (tester) async {
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(content: '记' * 2001),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );

    expect(find.text('记忆内容超过 2000 字，请编辑删减后再记下。'), findsOneWidget);
    expect(find.text('建议记住'), findsOneWidget);
    expect(find.text('待确认'), findsOneWidget);
    expect(find.text('编辑后记下'), findsOneWidget);
    expect(
      tester
          .widget<forui.FButton>(find.widgetWithText(forui.FButton, '编辑后记下'))
          .onPress,
      isNull,
    );
    expect(find.text('不记'), findsOneWidget);
    expect(find.text('已记下'), findsNothing);
    expect(tester.takeException(), isNull);

    var edited = 0;
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(content: '记' * 2001),
          onAccept: () {},
          onEdit: () => edited++,
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );
    await tester.ensureVisible(find.text('编辑后记下'));
    await tester.tap(find.text('编辑后记下'));
    expect(edited, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('记忆修改态展示常驻与有效期变化，删除态与回执取同一字段', (tester) async {
    final updateItem = MemoryItemView.message(
      messageId: 'msg-1',
      draft: MemoryDraft(
        id: 'm-upd',
        action: MemoryCardAction.update,
        isPinned: true,
        content: '新版内容',
        previousContent: '旧版内容',
        validUntil: DateTime(2026, 12, 31),
        previous: const MemoryDraftSnapshot(content: '旧版内容', isPinned: false),
      ),
    );
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: updateItem,
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );
    expect(find.text('原文：旧版内容'), findsOneWidget);
    expect(
      find.text('置顶：否 → 是 · 对话中整理 · 有效期：长期有效 → 有效至 2026-12-31'),
      findsOneWidget,
    );

    final deleteItem = MemoryItemView.message(
      messageId: 'msg-1',
      draft: const MemoryDraft(
        id: 'm-del',
        action: MemoryCardAction.delete,
        content: '草案内容',
        previousContent: '原记忆正文',
      ),
    );
    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: deleteItem,
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );
    expect(find.text('将删除：原记忆正文'), findsOneWidget);
  });

  testWidgets('窄屏与放大文字下记忆卡不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      wrap(
        MemoryCard(
          item: memory(
            content: '讲解概率时先用具体例子，再回到公式，最后才做需要两步推理的题目。',
            validUntil: DateTime(2026, 12, 31),
          ),
          onAccept: () {},
          onDismiss: () {},
          onUndo: () {},
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey('memory-compact-strip')), findsOneWidget);
    expect(find.text('有效至 2026-12-31'), findsOneWidget);
  });

  testWidgets('题目卡显示题干、掌握度四格与文字，去作答回调', (tester) async {
    var opened = 0;
    var linked = 0;
    await tester.pumpWidget(
      wrap(
        QuestionCard(
          stem: '求极限 lim(x→0) (sin x − x) / x³',
          mastery: QuestionMastery.vague,
          onAnswer: () => opened++,
          onCreateItem: () => linked++,
        ),
      ),
    );

    expect(find.text('题目'), findsOneWidget);
    expect(find.text('求极限 lim(x→0) (sin x − x) / x³'), findsOneWidget);
    expect(find.text('模糊'), findsOneWidget);
    await tester.tap(find.text('去作答'));
    expect(opened, 1);

    // 更多菜单保留新建待办，不把低频操作都堆成按钮。
    await tester.tap(find.byIcon(FLucideIcons.ellipsis));
    await tester.pumpAndSettle();
    await tester.tap(find.text('新建待办'));
    await tester.pumpAndSettle();
    expect(linked, 1);
    await tester.pump(const Duration(milliseconds: 150));
  });

  testWidgets('多题提案部分收编时标题汇总总数并提示剩余待确认题数', (tester) async {
    await tester.pumpWidget(
      wrap(
        QuestionProposalCard(
          proposals: [proposal(proposalId: 'q2', stem: '待确认题')],
          acceptedRows: const [AcceptedProposalAsset(stem: '已收编题')],
          onAccept: (_) async {},
        ),
      ),
    );
    expect(find.text('识别出 2 道题'), findsOneWidget);
    expect(find.text('已收入 1 道，余 1 道待确认'), findsOneWidget);
    expect(find.text('题目已删除'), findsOneWidget);
  });
}
