import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/question_picker.dart';

void main() {
  testWidgets('长题库只构建附近的候选，仍能按题干找到末尾原题', (tester) async {
    final questions = List.generate(
      500,
      (i) => Question(id: 'q-$i', stem: '求函数极限 第$i题'),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: const Scaffold(body: SizedBox()),
      ),
    );
    final result = chooseDuplicateQuestion(
      tester.element(find.byType(Scaffold)),
      questions,
      '求函数极限',
    );
    await tester.pumpAndSettle();
    final last = find.byKey(
      const ValueKey('question-picker-q-499'),
      skipOffstage: false,
    );
    expect(find.byKey(const ValueKey('question-picker-q-0')), findsOneWidget);
    expect(last, findsNothing);
    final list = find.byKey(const ValueKey('question-picker-list'));
    await tester.drag(list, const Offset(0, -250));
    await tester.pumpAndSettle();
    await tester.drag(list, const Offset(0, -250));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('question-picker-q-0')).hitTestable(),
      findsNothing,
    );
    expect(find.byType(EditableText).hitTestable(), findsOneWidget);
    await tester.enterText(find.byType(EditableText), '第499题');
    await tester.pumpAndSettle();
    expect(last, findsOneWidget);
    expect(find.byKey(const ValueKey('question-picker-q-0')), findsNothing);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(await result, 'q-499');
  });

  testWidgets('选原题面板按题干在本机过滤，点按返回题目编号', (tester) async {
    String? picked;
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () async {
                  picked = await Navigator.of(context).push<String>(
                    MaterialPageRoute(
                      builder: (_) => const Scaffold(
                        body: QuestionPicker(
                          questions: [
                            Question(
                              id: 'q-limit',
                              stem: '求极限 lim(x→0) sin x / x',
                              mastery: QuestionMastery.vague,
                            ),
                            Question(id: 'q-integral', stem: '计算定积分 ∫0^1 x dx'),
                          ],
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('question-picker-q-limit')), findsOne);
    expect(find.byKey(const ValueKey('question-picker-q-integral')), findsOne);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('question-picker-search')),
        matching: find.byType(EditableText),
      ),
      '定 积分',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('question-picker-q-limit')), findsNothing);

    await tester.tap(find.byKey(const ValueKey('question-picker-q-integral')));
    await tester.pumpAndSettle();
    expect(picked, 'q-integral');
    expect(tester.takeException(), isNull);
  });
}
