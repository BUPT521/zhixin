import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/learning_question_parts.dart';
import 'package:zhixin/ui/features/learning_question_widgets.dart';
import 'package:zhixin/ui/shared/image_preview.dart';

/// 题卡的题图：首图跟在题干右侧，其余排成一行缩略图；还没有原图时点开只说明
/// 一句。关联材料的页码入口在有没有材料时分别是可点与只读。
///
/// 宿主在这里自己搭一层 FToaster：点开原图时找不到文件走的是短提示。
Widget _host(Widget child) => MaterialApp(
  theme: zhixinTheme,
  locale: const Locale('zh', 'CN'),
  supportedLocales: const [Locale('zh', 'CN')],
  localizationsDelegates: const [
    ...GlobalMaterialLocalizations.delegates,
    forui.FLocalizations.delegate,
  ],
  builder: (context, page) => forui.FTheme(
    data: zhixinForuiTheme,
    child: forui.FToaster(
      style: const forui.FToasterStyleDelta.context(),
      child: page!,
    ),
  ),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  testWidgets('窄题卡和大字号下首图移到题干下方，恢复宽屏后可以侧排', (tester) async {
    const stem = '根据图中曲线说明函数在区间上的变化。';
    for (final (width, scale, below) in [
      (250.0, 1.0, true),
      (360.0, 2.0, true),
      (600.0, 1.0, false),
    ]) {
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: width,
            child: MediaQuery(
              data: MediaQueryData(textScaler: TextScaler.linear(scale)),
              child: const QuizQuestionCard(
                question: Question(id: 'illustration', stem: stem),
                imagePaths: ['/tmp/题图.png'],
              ),
            ),
          ),
        ),
      );
      final image = tester.getRect(find.byType(ImageThumbnail));
      final text = tester.getRect(find.text(stem));
      expect(image.top >= text.bottom, below);
      if (!below) expect(image.left, greaterThan(text.right));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('题图多于一张时首图在题干右侧，其余排成一行缩略图', (tester) async {
    await tester.pumpWidget(
      _host(
        const QuizQuestionCard(
          question: Question(id: 'question-1', stem: '求导数的定义'),
          imagePaths: ['/tmp/题图1.png', '/tmp/题图2.png', '/tmp/题图3.png'],
        ),
      ),
    );
    await tester.pump();

    // 三张都在：首图 76 见方贴着题干，后两张取 104 × 88 排在下面一行。
    expect(find.byType(ImageThumbnail), findsNWidgets(3));
    final extra = find.descendant(
      of: find.byType(Wrap),
      matching: find.byType(ImageThumbnail),
    );
    expect(extra, findsNWidgets(2), reason: '多出来的题图单独占一行');
    expect(tester.getSize(find.byType(ImageThumbnail).at(1)).width, 104);
    expect(tester.getSize(find.byType(ImageThumbnail).at(1)).height, 88);
    expect(tester.getSize(find.byType(ImageThumbnail).first).width, 76);
    expect(tester.takeException(), isNull);
  });

  testWidgets('只有一张题图时不另起一行', (tester) async {
    await tester.pumpWidget(
      _host(
        const QuizQuestionCard(
          question: Question(id: 'question-2', stem: '求导数的定义'),
          imagePaths: ['/tmp/题图1.png'],
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ImageThumbnail), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(Wrap),
        matching: find.byType(ImageThumbnail),
      ),
      findsNothing,
    );
  });

  testWidgets('原图在本机找不到时点开只给一句说明', (tester) async {
    await tester.pumpWidget(
      _host(
        const QuizQuestionCard(
          question: Question(id: 'question-3', stem: '求导数的定义'),
          imagePaths: ['/tmp/没有这张题图.png'],
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(ImageThumbnail), findsOneWidget);

    await tester.tap(find.byType(ImageThumbnail));
    // 读文件是真实异步：让真实时间走一小段，提示才会出现。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('找不到这张原图'), findsOneWidget);

    // 提示按定时器自己收起，收尾时推到它收起，免得留下未触发的计时器。
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('有关联材料时页码入口可点，没有材料时只读', (tester) async {
    await tester.pumpWidget(
      _host(
        const QuizQuestionCard(
          question: Question(
            id: 'question-4',
            stem: '求导数的定义',
            materialId: 'material-1',
            pageNo: 3,
          ),
        ),
      ),
    );
    final button = find.widgetWithText(forui.FButton, '关联材料第 3 页');
    expect(button, findsOneWidget);
    expect(tester.widget<forui.FButton>(button).onPress, isNotNull);

    await tester.pumpWidget(
      _host(
        const QuizQuestionCard(
          question: Question(id: 'question-5', stem: '求导数的定义', pageNo: 3),
        ),
      ),
    );
    final readOnly = find.widgetWithText(forui.FButton, '关联材料第 3 页');
    expect(readOnly, findsOneWidget);
    expect(
      tester.widget<forui.FButton>(readOnly).onPress,
      isNull,
      reason: '题目没记住材料时不提供入口',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('批改视图把页面的提示排在最上面，正文与判定都在它下面', (tester) async {
    final now = DateTime(2026, 12, 22, 10);
    final form = CorrectionForm(
      attemptId: 'attempt-1',
      answer: '2+1=3',
      approach: '',
      usedHint: false,
      masteryBefore: QuestionMastery.basic,
      intervalBefore: 3,
      history: const [],
      referenceSolution: '',
      conversationId: null,
    );
    final plan = form.masteryPlan(
      verdict: null,
      manualOverride: null,
      now: now,
    );
    await tester.pumpWidget(
      _host(
        QuizCorrectionView(
          form: form,
          verdict: null,
          manualMastery: null,
          plan: plan,
          now: now,
          confirmed: false,
          applied: null,
          enabled: true,
          onSelectVerdict: (_) {},
          onSelectMastery: (_) {},
          onClearMasteryOverride: () {},
          onContinueEditing: () {},
          notice: const Text('上一份批改结果没有保存'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final notice = find.text('上一份批改结果没有保存');
    expect(notice, findsOneWidget);
    expect(
      tester.getTopLeft(notice).dy,
      lessThan(tester.getTopLeft(find.text('我的作答')).dy),
      reason: '这一页的提示排在内容最上面',
    );
    expect(find.text('第一次做'), findsOneWidget, reason: '还没有历次作答');
    expect(find.text('未启用自动批改，请手动判定。'), findsNothing);
    expect(
      find.byKey(const ValueKey('learning-verdict-correct')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
