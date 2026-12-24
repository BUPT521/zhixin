import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/query_shape.dart';
import 'package:zhixin/domain/rules/text.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';
import 'package:zhixin/ui/features/discussion_cards.dart';
import 'package:zhixin/ui/features/discussion_composer.dart';
import 'package:zhixin/ui/features/learning_question_widgets.dart';
import 'package:zhixin/ui/features/now_widgets.dart';

Widget _host(Widget child, {double textScale = 1.0}) {
  final material = materialThemesFor(ZhixinAccent.blue);
  final foruiThemes = foruiThemesFor(ZhixinAccent.blue);
  return MaterialApp(
    theme: material[Brightness.light],
    builder: (context, body) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: forui.FTheme(
        data: foruiThemes[Brightness.light]!,
        child: ZhixinToaster(child: body ?? const SizedBox.shrink()),
      ),
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  test('shapeQuery 区分引号字面查询与未加引号符号查询', () {
    final unquoted = shapeQuery('Corrected_Marker');
    expect(unquoted.literal, isTrue);
    expect(unquoted.quoted, isFalse);

    final quoted = shapeQuery('"Corrected_Marker"');
    expect(quoted.literal, isTrue);
    expect(quoted.quoted, isTrue);
    expect(quoted.text, 'Corrected_Marker');
  });

  test('plainSummary 剥离讨论摘要里的加粗标记', () {
    expect(plainSummary('你想测的是**扩展语法或高级语法**——说明'), '你想测的是扩展语法或高级语法——说明');
  });

  testWidgets('建议标签全部已挂在题目上时不残留孤立的“忽略”按钮', (tester) async {
    final question = Question(
      id: 'q1',
      stem: '已知 f(x)=x^2+1，求 f(2)',
      mastery: QuestionMastery.unmastered,
      createdAt: DateTime(2026, 12, 23),
      updatedAt: DateTime(2026, 12, 23),
      tags: const [Tag(id: 't1', title: 'accept_math')],
    );
    await tester.pumpWidget(
      _host(
        QuizQuestionCard(
          question: question,
          imagePaths: const [],
          suggestedTagProposals: const [
            SuggestedTagProposal(
              messageId: 'm1',
              proposalId: 'p1',
              tags: ['accept_math'],
              status: 'pending',
            ),
          ],
          onAcceptSuggestedTags: (_) {},
          onDismissSuggestedTags: (_) {},
        ),
      ),
    );
    expect(find.text('accept_math'), findsOneWidget);
    expect(find.text('忽略'), findsNothing);
  });

  testWidgets('仍存在未添加的建议标签时同时显示胶囊与“忽略”', (tester) async {
    final question = Question(
      id: 'q1',
      stem: '已知 f(x)=x^2+1，求 f(2)',
      mastery: QuestionMastery.unmastered,
      createdAt: DateTime(2026, 12, 23),
      updatedAt: DateTime(2026, 12, 23),
      tags: const [Tag(id: 't1', title: 'accept_math')],
    );
    await tester.pumpWidget(
      _host(
        QuizQuestionCard(
          question: question,
          imagePaths: const [],
          suggestedTagProposals: const [
            SuggestedTagProposal(
              messageId: 'm1',
              proposalId: 'p1',
              tags: ['accept_math', '函数求值'],
              status: 'pending',
            ),
          ],
          onAcceptSuggestedTags: (_) {},
          onDismissSuggestedTags: (_) {},
        ),
      ),
    );
    expect(find.text('函数求值'), findsOneWidget);
    expect(find.text('忽略'), findsOneWidget);
  });

  testWidgets('NowSearchPill 在 1.3 倍字号与窄宽下收起为“查找”', (tester) async {
    await tester.pumpWidget(
      _host(
        const Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 220, child: NowSearchPill(onPressed: _noop)),
        ),
        textScale: 1.3,
      ),
    );
    expect(find.text('查找'), findsOneWidget);
    expect(find.text('查找讨论、材料、题目与记忆'), findsNothing);
  });

  testWidgets('QuestionCard 点击卡片空白区域也可进入题目页', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      _host(
        QuestionCard(
          stem: '已知 f(x)=x^2+1，求 f(2)',
          mastery: QuestionMastery.unmastered,
          onAnswer: () => tapped++,
        ),
      ),
    );
    await tester.tap(find.text('题目'));
    await tester.pump();
    expect(tapped, 1);
  });

  testWidgets('材料标题超过两行时页码优先，读屏仍有完整标题，拉宽后恢复原顺序', (tester) async {
    const title = '高等数学上册第三章：微分中值定理与导数的应用（课后习题讲解）';
    const label = '关于《$title》第 127 页';
    Widget page(double width) => _host(
      Center(
        child: SizedBox(
          width: width,
          child: const ComposerPageLabel(source: (title: title, pageNo: 127)),
        ),
      ),
      textScale: 1.6,
    );
    await tester.pumpWidget(page(168));
    expect(find.text('第 127 页 · 《$title》'), findsOneWidget);
    expect(find.bySemanticsLabel(label), findsOneWidget);
    await tester.pumpWidget(page(720));
    expect(find.text(label), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字号下来源说明用满行宽，不带入与发送仍可操作', (tester) async {
    final controller = TextEditingController(text: '这个条件是什么意思？');
    addTearDown(controller.dispose);
    var cleared = false;
    var sent = false;
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 240,
          child: DiscussionComposer(
            controller: controller,
            broughtSourcesCount: 2,
            pickedPhotos: const [],
            pickingPhotos: false,
            sending: false,
            onClearBroughtSources: () => cleared = true,
            onPickPhotos: _noop,
            onRemovePhoto: (_) {},
            onSend: () => sent = true,
            onStop: _noop,
          ),
        ),
        textScale: 2,
      ),
    );
    await tester.pumpAndSettle();
    final description = find.text('已加入 2 条来源，发送后清除。');
    final clear = find.text('不带入');
    expect(
      tester.getTopLeft(clear).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(description).dy),
    );
    await tester.tap(clear);
    await tester.tap(find.bySemanticsLabel('发送'));
    await tester.pumpAndSettle();
    expect(cleared, isTrue);
    expect(sent, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带材料上下文的输入条会通过 ZhixinToastClearance 上报完整高度', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    final clearance = ClearanceNotifier(76.0);
    addTearDown(clearance.dispose);
    await tester.pumpWidget(
      _host(
        Stack(
          children: [
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: ZhixinToastClearance(
                ridesAboveKeyboard: true,
                onHeightChanged: clearance.report,
                child: DiscussionComposer(
                  controller: controller,
                  page: (title: 'acceptance_notes', pageNo: 1),
                  broughtSourcesCount: 0,
                  pickedPhotos: const [],
                  pickingPhotos: false,
                  sending: false,
                  onClearBroughtSources: _noop,
                  onPickPhotos: _noop,
                  onRemovePhoto: (_) {},
                  onSend: _noop,
                  onStop: _noop,
                ),
              ),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final composerRect = tester.getRect(find.byType(DiscussionComposer));
    expect(clearance.value, closeTo(composerRect.height, 1.0));
  });
}

void _noop() {}
