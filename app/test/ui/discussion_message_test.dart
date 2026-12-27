import 'dart:io';

import 'package:flutter/services.dart' show SystemUiOverlayStyle;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/material.dart' show Citation;
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/shared/image_preview.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

ChatMessagePayload _answerWithCitations(List<Citation> citations) =>
    ChatMessagePayload.decode(
      ChatMessagePayload(citations: citations).encode(),
      pages: {
        for (final citation in citations)
          EvidenceId.materialPage(citation.materialId, citation.pageNo).value: (
            citation.materialId,
            citation.pageNo,
          ),
      },
    )!;

void main() {
  Widget app(Widget body) => MaterialApp(
    theme: zhixinTheme,
    // 卡片、进度与展开区都来自 Forui，需要上层提供 FTheme 与无障碍作用域。
    builder: (context, child) =>
        forui.FTheme(data: zhixinForuiTheme, child: child!),
    home: Scaffold(body: body),
  );

  testWidgets('流式回答先显示等待，收到正文后直接显示', (tester) async {
    await tester.pumpWidget(app(const StreamingMessage(text: '')));
    expect(find.text('正在回答'), findsOneWidget);

    await tester.pumpWidget(app(const StreamingMessage(text: '先看定义，再回到这一步。')));
    expect(
      find.textContaining('先看定义，再回到这一步。', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('正在回答'), findsNothing);
  });

  testWidgets('回答按 Markdown 渲染，不把星号显示出来', (tester) async {
    await tester.pumpWidget(
      app(const StreamingMessage(text: '**先看定义**，再看例题。')),
    );
    expect(find.textContaining('先看定义', findRichText: true), findsOneWidget);
    expect(find.textContaining('**', findRichText: true), findsNothing);
  });

  testWidgets('完成后的回答也按 Markdown 渲染', (tester) async {
    await tester.pumpWidget(
      app(
        DiscussionMessage(
          message: const ChatMessage(
            id: 'msg-1',
            conversationId: 'conv-1',
            role: MessageRole.assistant,
            content: '## 看条件\n\n**重点**是 `P(B) > 0`。',
          ),
          imagePath: (path) => path,
        ),
      ),
    );

    expect(find.textContaining('看条件', findRichText: true), findsWidgets);
    expect(find.textContaining('**', findRichText: true), findsNothing);
    expect(find.textContaining('##', findRichText: true), findsNothing);
  });

  testWidgets('窄屏里带代码块与表格的回答不溢出', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const content = '''
## 小标题

先看 **定义**，再看 `示例`。

| 条件 | 概率 | 说明 |
|---|---|---|
| A 发生 | 0.5 | 第一次试验 |
| B 发生 | 0.3 | 第二次试验 |

```dart
final value = computeSomethingVeryLong(alpha, beta, gamma, delta);
```
''';

    await tester.pumpWidget(
      app(const SingleChildScrollView(child: StreamingMessage(text: content))),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('先看', findRichText: true), findsOneWidget);
  });

  testWidgets('生成中的回答末尾显示三点提示，完成后不再显示', (tester) async {
    await tester.pumpWidget(app(const StreamingMessage(text: '先看定义，再回到这一步。')));
    expect(find.byType(StreamingHint), findsOneWidget);

    await tester.pumpWidget(
      app(
        DiscussionMessage(
          message: const ChatMessage(
            id: 'msg-1',
            conversationId: 'conv-1',
            role: MessageRole.assistant,
            content: '先看定义，再回到这一步。',
          ),
          imagePath: (path) => path,
        ),
      ),
    );
    expect(find.byType(StreamingHint), findsNothing);
  });

  testWidgets('美元符号包裹的内容按公式渲染，不显示美元符号', (tester) async {
    await tester.pumpWidget(
      app(const StreamingMessage(text: r'面积是 $x^2$ 平方。')),
    );
    expect(find.textContaining(r'$', findRichText: true), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('引用条写明文字核对状态，展开后可以选中完整引文', (tester) async {
    tester.view.physicalSize = const Size(320, 700);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      app(
        SingleChildScrollView(
          child: DiscussionMessage(
            message: ChatMessage(
              id: 'msg-1',
              conversationId: 'conv-1',
              role: MessageRole.assistant,
              content: '下面两条材料的核对结果不同。',
              payload: _answerWithCitations(const [
                Citation(
                  materialId: 'mat-1',
                  materialTitle: '概率论',
                  pageNo: 7,
                  quote: '概率只在所给事件中重新计算。',
                  verified: true,
                ),
                Citation(
                  materialId: 'mat-2',
                  materialTitle: '习题',
                  pageNo: 9,
                  quote: '还未核对的引文。',
                  verified: false,
                ),
              ]),
            ),
            imagePath: (path) => path,
          ),
        ),
      ),
    );

    expect(find.text('原文已核对'), findsOneWidget);
    expect(find.text('待核实'), findsOneWidget);
    expect(find.text('概率论'), findsOneWidget);
    expect(find.text('第 7 页'), findsOneWidget);
    expect(find.text('习题'), findsOneWidget);
    expect(find.text('第 9 页'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.check), findsOneWidget);
    expect(find.byIcon(FLucideIcons.circleAlert), findsOneWidget);
    final colors = tester
        .element(find.byType(CitationStrip).first)
        .zhixin
        .colors;
    expect(
      tester.widget<Text>(find.text('原文已核对')).style?.color,
      colors.primary,
    );
    expect(
      tester.widget<Text>(find.text('待核实')).style?.color,
      colors.attention,
    );
    final quote = find.text('概率只在所给事件中重新计算。');
    // 收起时不建引文正文与待核实说明，展开之后才放进树里。
    expect(
      find.byKey(const ValueKey('citation-unverified-note')),
      findsNothing,
    );
    expect(quote, findsNothing);

    await tester.tap(find.bySemanticsLabel('展开引文').first);
    await tester.pumpAndSettle();
    expect(quote, findsOneWidget);
    expect(
      find.ancestor(of: quote, matching: find.byType(SelectionArea)),
      findsOneWidget,
    );
    await tester.tap(find.bySemanticsLabel('展开引文').last);
    await tester.pumpAndSettle();
    expect(find.text('引文与原文不符，请对照原文'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('不是模型给出的回答不在正文上方标来源，说明写在下方', (tester) async {
    await tester.pumpWidget(
      app(
        DiscussionMessage(
          message: const ChatMessage(
            id: 'msg-1',
            conversationId: 'conv-1',
            role: MessageRole.assistant,
            content: '先记录一道题。',
            payload: ChatMessagePayload(fromModel: false),
          ),
          imagePath: (path) => path,
        ),
      ),
    );

    expect(find.widgetWithText(DiscussionMessage, '本地规则'), findsNothing);
    expect(find.bySemanticsLabel('复制回答'), findsOneWidget);
    // 回答上方不写角色名，也不画来源图标；正常完成的回答没有状态标签。
    expect(find.text('知新搭子'), findsNothing);
    expect(find.byType(StatusTag), findsNothing);
    // 可见的抬头没有了，读屏仍要听得出这一段是搭子的回答。
    expect(find.bySemanticsLabel('搭子的回答'), findsOneWidget);
  });

  testWidgets('停止生成的回答带标记，重新打开也能看出没写完', (tester) async {
    await tester.pumpWidget(
      app(
        DiscussionMessage(
          message: const ChatMessage(
            id: 'msg-1',
            conversationId: 'conv-1',
            role: MessageRole.assistant,
            content: '先看定义',
            payload: ChatMessagePayload(fromModel: false, stopped: true),
          ),
          imagePath: (path) => path,
        ),
      ),
    );

    expect(find.textContaining('先看定义', findRichText: true), findsOneWidget);
    expect(find.text('已停止生成'), findsOneWidget);
    expect(find.text('本地规则'), findsNothing);
  });

  testWidgets('生成中断的回答带标记，重新打开也能看出没写完', (tester) async {
    await tester.pumpWidget(
      app(
        DiscussionMessage(
          message: const ChatMessage(
            id: 'msg-1',
            conversationId: 'conv-1',
            role: MessageRole.assistant,
            content: '先看定义',
            payload: ChatMessagePayload(fromModel: true, interrupted: true),
          ),
          imagePath: (path) => path,
        ),
      ),
    );

    expect(find.textContaining('先看定义', findRichText: true), findsOneWidget);
    expect(find.text('生成中断'), findsOneWidget);
    expect(find.text('已停止生成'), findsNothing);
  });

  testWidgets('图片缩略图标成按钮并说明可以查看原图', (tester) async {
    final handle = tester.ensureSemantics();
    final dir = Directory.systemTemp.createTempSync('discussion-image');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File(p.join(dir.path, 'shot.jpg'))
      ..writeAsBytesSync(const [0, 1, 2, 3]);

    await tester.pumpWidget(
      app(
        DiscussionMessage(
          message: ChatMessage(
            id: 'msg-1',
            conversationId: 'conv-1',
            role: MessageRole.user,
            content: '',
            imageHashes: [file.path],
          ),
          imagePath: (path) => path,
        ),
      ),
    );
    await tester.pump();

    final target = find.bySemanticsLabel('查看原图');
    expect(target, findsOneWidget);
    expect(
      tester.getSemantics(target),
      isSemantics(label: '查看原图', isButton: true),
    );
    handle.dispose();
  });

  testWidgets('浅色主题打开图片大图预览时注入深色背景对应的浅色系统栏图标样式', (tester) async {
    final dir = Directory.systemTemp.createTempSync('discussion-preview-');
    addTearDown(() async {
      try {
        if (dir.existsSync()) await dir.delete(recursive: true);
      } on FileSystemException {
        // Windows 偶发占用交由系统清理。
      }
    });
    final file = File(p.join(dir.path, 'shot.jpg'))
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 24, height: 24)));

    await tester.pumpWidget(
      app(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => showImagePreview(context, file.path),
            child: const Text('预览'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('预览'));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final region = tester.widget<AnnotatedRegion<SystemUiOverlayStyle>>(
      find
          .ancestor(
            of: find.byType(InteractiveViewer),
            matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
          )
          .first,
    );
    expect(region.value, zhixinSystemOverlayStyle(Brightness.dark));
    expect(region.value.statusBarIconBrightness, Brightness.light);
    expect(region.value.systemNavigationBarIconBrightness, Brightness.light);
  });

  testWidgets(
    'DiscussionMessage 自带 RepaintBoundary 且非查找态跳过 AnimatedContainer',
    (tester) async {
      const message = ChatMessage(
        id: 'msg-1',
        conversationId: 'conv-1',
        role: MessageRole.assistant,
        content: '普通回答',
        payload: ChatMessagePayload(fromModel: true),
      );
      await tester.pumpWidget(
        app(DiscussionMessage(message: message, imagePath: (path) => path)),
      );
      expect(
        find.descendant(
          of: find.byType(DiscussionMessage),
          matching: find.byType(RepaintBoundary),
        ),
        findsWidgets,
      );
      expect(
        find.descendant(
          of: find.byType(DiscussionMessage),
          matching: find.byType(AnimatedContainer),
        ),
        findsNothing,
      );

      await tester.pumpWidget(
        app(
          DiscussionMessage(
            message: message,
            imagePath: (path) => path,
            highlighted: true,
            searchActive: true,
          ),
        ),
      );
      final highlightedBox = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(DiscussionMessage),
          matching: find.byType(AnimatedContainer),
        ),
      );
      final highlightedShape =
          (highlightedBox.decoration! as ShapeDecoration).shape
              as RoundedSuperellipseBorder;
      expect(highlightedShape.side.width, 1.5);

      await tester.pumpWidget(
        app(
          DiscussionMessage(
            message: message,
            imagePath: (path) => path,
            highlighted: false,
            searchActive: true,
          ),
        ),
      );
      final inactiveBox = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(DiscussionMessage),
          matching: find.byType(AnimatedContainer),
        ),
      );
      final inactiveShape =
          (inactiveBox.decoration! as ShapeDecoration).shape
              as RoundedSuperellipseBorder;
      expect(inactiveBox.padding, highlightedBox.padding);
      expect(inactiveShape.side.width, 1.5);
      expect(inactiveShape.side.color, Colors.transparent);
    },
  );

  testWidgets('流式回答从等待切到正文时淡入一次，直接显示正文时不嵌套淡入', (tester) async {
    final text = ValueNotifier('');
    addTearDown(text.dispose);

    await tester.pumpWidget(
      app(
        ValueListenableBuilder<String>(
          valueListenable: text,
          builder: (context, value, _) => StreamingMessage(text: value),
        ),
      ),
    );
    expect(find.text('正在回答'), findsOneWidget);

    text.value = '先看定义';
    await tester.pump();
    expect(find.text('正在回答'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(StreamingMessage),
        matching: find.byType(FadeIn),
      ),
      findsOneWidget,
    );
    await tester.pump(const Duration(milliseconds: 50));
    final fade = tester.widget<FadeTransition>(
      find.descendant(
        of: find.byType(FadeIn),
        matching: find.byType(FadeTransition),
      ),
    );
    expect(fade.opacity.value, lessThan(1));

    text.value = '先看定义，再继续。';
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(fade.opacity.value, 1);

    await tester.pumpWidget(
      app(const StreamingMessage(key: ValueKey('direct'), text: '直接正文')),
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('direct')),
        matching: find.byType(FadeIn),
      ),
      findsNothing,
    );
  });

  testWidgets('引用条点按直接打开材料原文，展开后保留打开入口', (tester) async {
    Citation? opened;
    await tester.pumpWidget(
      app(
        SingleChildScrollView(
          child: DiscussionMessage(
            message: ChatMessage(
              id: 'msg-1',
              conversationId: 'conv-1',
              role: MessageRole.assistant,
              content: '查看依据。',
              payload: _answerWithCitations(const [
                Citation(
                  materialId: 'mat-1',
                  materialTitle: '概率论',
                  pageNo: 7,
                  quote: '条件概率公式。',
                  verified: true,
                ),
              ]),
            ),
            imagePath: (path) => path,
            onOpenCitation: (citation) => opened = citation,
          ),
        ),
      ),
    );

    // 收起时点按整条引用直接定位到材料原文。
    expect(find.text('打开材料原文'), findsNothing);
    await tester.tap(find.text('概率论'));
    await tester.pumpAndSettle();
    expect(opened?.materialId, 'mat-1');
    expect(opened?.pageNo, 7);

    // 展开引文预览之后仍有“打开材料原文”的文字入口。
    opened = null;
    await tester.tap(find.bySemanticsLabel('展开引文'));
    await tester.pumpAndSettle();
    final openButton = find.text('打开材料原文');
    expect(openButton, findsOneWidget);
    await tester.tap(openButton);
    await tester.pumpAndSettle();
    expect(opened?.materialId, 'mat-1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('流式空正文按当前阶段展示思考或查阅资料提示', (tester) async {
    await tester.pumpWidget(
      app(const StreamingMessage(text: '', phase: AnswerPhase.thinking)),
    );
    expect(find.text('正在思考'), findsOneWidget);

    await tester.pumpWidget(
      app(const StreamingMessage(text: '', phase: AnswerPhase.reading)),
    );
    expect(find.text('正在查阅资料'), findsOneWidget);
  });

  testWidgets('刚从流式接管的正式回答只淡入引用与复制入口，不重播正文淡入', (tester) async {
    await tester.pumpWidget(
      app(
        SingleChildScrollView(
          child: DiscussionMessage(
            justSettled: true,
            message: ChatMessage(
              id: 'msg-settled',
              conversationId: 'conv-1',
              role: MessageRole.assistant,
              content: '整理好的正文结论。',
              payload: _answerWithCitations(const [
                Citation(
                  materialId: 'mat-1',
                  materialTitle: '概率论',
                  pageNo: 2,
                  quote: '定义如下。',
                  verified: true,
                ),
              ]),
            ),
            imagePath: (path) => path,
          ),
        ),
      ),
    );

    expect(
      find.descendant(
        of: find.byType(MarkdownText),
        matching: find.byType(FadeIn),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byType(DiscussionMessage),
        matching: find.byType(FadeIn),
      ),
      findsNWidgets(2),
    );

    await tester.pump(const Duration(milliseconds: 30));
    final fades = tester
        .widgetList<FadeTransition>(
          find.descendant(
            of: find.byType(FadeIn),
            matching: find.byType(FadeTransition),
          ),
        )
        .toList();
    expect(fades, hasLength(2));
    for (final fade in fades) {
      expect(fade.opacity.value, lessThan(1));
    }

    await tester.pump(const Duration(milliseconds: 300));
    for (final fade in fades) {
      expect(fade.opacity.value, 1);
    }
  });

  testWidgets('自己的消息可直接看原题，复制和转存在消息菜单内，未知角色没有菜单', (tester) async {
    await tester.pumpWidget(
      app(
        Column(
          children: [
            DiscussionMessage(
              message: const ChatMessage(
                id: 'u1',
                conversationId: 'c1',
                role: MessageRole.user,
                content: '求解这道极限题',
              ),
              imagePath: (path) => path,
              onSaveAsNote: (_) {},
              onAddToQuestion: (_) {},
              questionSaved: true,
            ),
            DiscussionMessage(
              message: const ChatMessage(
                id: 'x1',
                conversationId: 'c1',
                role: MessageRole.unknown,
                content: '系统说明',
              ),
              imagePath: (path) => path,
              onSaveAsNote: (_) {},
            ),
          ],
        ),
      ),
    );

    expect(find.text('查看题目'), findsOneWidget);
    expect(find.text('转存为笔记'), findsNothing);
    final menu = find.bySemanticsLabel('消息操作');
    expect(tester.getSize(menu).height, greaterThanOrEqualTo(44));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('复制消息'), findsOneWidget);
    expect(find.text('收入题库'), findsNothing);
    expect(find.text('转存为笔记'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('引用条长标题不会被短页码平分宽度', (tester) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    const longTitle = '高等数学讲义第一章极限与连续';
    await tester.pumpWidget(
      app(
        const CitationStrip(
          citation: Citation(
            materialId: 'mat-1',
            materialTitle: longTitle,
            pageNo: 7,
            quote: '定义原文。',
            verified: true,
          ),
        ),
      ),
    );

    final titleRect = tester.getRect(find.text(longTitle));
    final pageRect = tester.getRect(find.text('第 7 页'));
    expect(titleRect.width, greaterThan(pageRect.width * 2));
    expect(pageRect.left - titleRect.right, closeTo(8, 1));
    expect(tester.takeException(), isNull);
  });
}
