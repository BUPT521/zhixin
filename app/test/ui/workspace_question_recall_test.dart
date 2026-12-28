import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/design/zhixin_sheet.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/shared/copy.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Future<void> openSearch(
    WidgetTester tester, {
    String range = 'questions',
  }) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('records-search-entry')));
    await settle(tester);
    final option = find.byKey(ValueKey('search-range-$range'));
    await tester.ensureVisible(option);
    await settle(tester);
    await tester.tap(option);
    await settle(tester);
  }

  Future<void> search(
    WidgetTester tester,
    String query, {
    String range = 'questions',
  }) async {
    final field = find.descendant(
      of: find.byKey(ValueKey('$range-search-field')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  Finder row(String id) =>
      find.byKey(ValueKey('records-search-row-question:$id'));

  Finder detail(String text) => find.descendant(
    of: find.byType(ZhixinSheetList),
    matching: find.text(text),
  );

  testWidgets('带入本次回答时按出处选择同一条提交里的原话或反馈，取消不清空之前的选择', (tester) async {
    await openApp(tester, size: const Size(390, 920));
    const phrase = '两个条件都满足';
    const answer = '我已经确认两个条件都满足。';
    const feedback = '请检查两个条件都满足的依据。';
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final id = await data.questions.create(title: '条件核对', stem: '这一步有依据吗？');
      final attempt = await data.attempts.ensureOpen(id);
      await data.attempts.submit(attempt.id, answerText: answer);
      await data.attempts.setModelAssessment(
        attempt.id,
        result: AttemptModelResult.partial,
        feedback: feedback,
      );
      return (question: id, attempt: attempt.id);
    }))!;
    await openSearch(tester);
    await search(tester, phrase);
    await waitFor(tester, row(seed.question));
    Future<void> bring() async {
      await tester.longPress(row(seed.question));
      await settle(tester);
      await tester.tap(find.text('加入本次回答'));
      await waitFor(tester, find.text('选择带入的原文'));
      await settle(tester);
      expect(detail(answer), findsOneWidget);
      expect(detail(feedback), findsOneWidget);
    }

    await bring();
    await preview(tester, 'source-choice');
    await tester.tap(detail(feedback));
    await settle(tester);
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
    await tester.tap(find.textContaining('已加入 1 条来源'));
    await waitFor(tester, detail(feedback));
    expect(detail(answer), findsNothing);
    await settle(tester);
    await preview(tester, 'source-review');
    await back(tester);
    await bring();
    await back(tester);
    final selected = scope!.broughtSources.beginSend();
    expect(selected.identities, {'attempt/${seed.attempt}'});
    expect(selected.sources.values.single!.field, QuestionField.feedback);
    selected.restoreIfUnsent();
    await bring();
    await tester.tap(detail(answer));
    await settle(tester);
    expect(
      scope!.broughtSources.beginSend().sources.values.single!.field,
      QuestionField.answer,
    );
  });

  testWidgets('已选摘录在打开期间删除，旧文字立即收起，可单独移除且保留另一条', (tester) async {
    await openApp(tester, size: const Size(390, 920));
    final data = scope!.testing;
    final ids = (await tester.runAsync(() async {
      final q = await data.questions.create(stem: '确认两个条件');
      final old = await data.attempts.ensureOpen(q);
      await data.attempts.submit(old.id, answerText: '带入前要核对的条件');
      final current = await data.attempts.ensureOpen(q);
      await data.attempts.submit(current.id, answerText: '带入前要核对的结论');
      return (a: old.id, b: current.id);
    }))!;
    await openSearch(tester);
    scope!.broughtSources
      ..add('attempt/${ids.a}')
      ..add('attempt/${ids.b}');
    await settle(tester);
    await tester.tap(find.textContaining('已加入 2 条来源'));
    await waitFor(tester, detail('带入前要核对的条件'));
    expect(detail('带入前要核对的结论'), findsOneWidget);
    await tester.runAsync(() => data.attempts.delete(ids.a));
    await waitFor(tester, find.textContaining('原文已变化或无法查看'));
    expect(detail('带入前要核对的条件'), findsNothing);
    await tester.tap(find.byKey(ValueKey('selected-remove-attempt/${ids.a}')));
    await settle(tester);
    expect(scope!.broughtSources.identities, {'attempt/${ids.b}'});
    expect(find.textContaining('已加入 1 条来源'), findsOneWidget);
  });

  testWidgets('无法在题目字段中核对出摘录时不得带入未展示的正文', (tester) async {
    await openApp(tester);
    const title = '两类事件';
    const stem = '这段正文没有被选中。';
    await tester.runAsync(
      () => scope!.testing.questions.create(title: title, stem: stem),
    );
    await openSearch(tester);
    final menu = find.byWidgetPredicate(
      (widget) =>
          widget is ZhixinRowMenuButton && widget.label == '题目更多操作，$title',
    );
    await search(tester, title);
    await waitFor(tester, menu);
    await tester.tap(menu);
    await settle(tester);
    expect(find.text('加入本次回答'), findsOneWidget);
    await back(tester);
    // “题名”只出现在题目存储格式的前缀里，不属于用户的题名或题干。
    await search(tester, '“题名”');
    expect(menu, findsNothing);
    expect(find.text(title), findsNothing);
    expect(find.text(stem), findsNothing);
    expect(scope!.broughtSources.identities, isEmpty);
  });

  testWidgets('只记得搭子反馈也能直接回看那次提交，不会将模型建议当成已确认的对错', (tester) async {
    await openApp(tester, size: const Size(390, 1030));
    const feedback = '还需说明两个事件的概率都大于零。';
    const answer = '我推出来两个事件一定不独立。';
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final id = await data.questions.create(
        title: '独立性',
        stem: '互斥的两个事件一定不独立吗？',
      );
      final first = await data.attempts.ensureOpen(id);
      await data.attempts.submit(first.id, answerText: answer);
      await data.attempts.setModelAssessment(
        first.id,
        result: AttemptModelResult.partial,
        modelBasis: '缺少对零概率事件的讨论。',
        feedback: feedback,
      );
      final next = await data.attempts.ensureOpen(id);
      await data.attempts.submit(
        next.id,
        answerText: '重做时考虑了零概率。',
        isCorrect: true,
      );
      final draft = await data.attempts.ensureOpen(id, draftText: '新草稿也写了大于零。');
      return (id: id, draft: draft.id);
    }))!;
    await openSearch(tester);
    await search(tester, '大于零');
    await waitFor(tester, find.text(feedback));
    expect(find.textContaining('搭子反馈 · '), findsOneWidget);
    expect(find.text('独立性'), findsOneWidget);
    expect(find.text(answer), findsNothing);
    await preview(tester, 'question-feedback');
    await tester.tap(find.text(feedback));
    await waitFor(tester, detail(answer));
    await settle(tester);
    expect(detail(feedback), findsOneWidget);
    expect(detail('搭子反馈'), findsOneWidget);
    expect(detail('你的作答'), findsOneWidget);
    expect(detail('当时的判断 · 未判定'), findsOneWidget);
    expect(detail('AI 批改建议 · 部分正确'), findsOneWidget);
    expect(detail('建议依据 · 缺少对零概率事件的讨论。'), findsOneWidget);
    expect(find.text('重做时考虑了零概率。'), findsNothing);
    expect(find.text('新草稿也写了大于零。'), findsNothing);
    await preview(tester, 'question-attempt');
    await tester.tap(detail('查看原题'));
    await waitFor(tester, find.byType(LearningPage));
    await settle(tester);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      seed.id,
    );
    await back(tester);
    final draft = await tester.runAsync(
      () => scope!.testing.attempts.openFor(seed.id),
    );
    expect(draft?.id, seed.draft);
    expect(draft?.answerText, '新草稿也写了大于零。');
    expect(scope!.broughtSources.identities, isEmpty);
  });

  testWidgets('全部范围内一题只占一行，逐次看同词作答时不会打开另一题、最新提交或草稿', (tester) async {
    await openApp(tester, size: const Size(390, 1000));
    const firstAnswer = '第一次先算两个向量的内积。';
    const secondAnswer = '第二次先用内积求模长。';
    const otherAnswer = '另一题也要求内积。';
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final id = await data.questions.create(stem: '求向量夹角');
      final first = await data.attempts.ensureOpen(id);
      await data.attempts.submit(
        first.id,
        answerText: firstAnswer,
        isCorrect: false,
      );
      final second = await data.attempts.ensureOpen(id);
      await data.attempts.submit(
        second.id,
        answerText: secondAnswer,
        isCorrect: true,
      );
      final otherId = await data.questions.create(stem: '判断向量正交');
      final other = await data.attempts.ensureOpen(otherId);
      await data.attempts.submit(other.id, answerText: otherAnswer);
      return (id: id, first: first.id, other: otherId);
    }))!;
    await openSearch(tester, range: 'all');
    await search(tester, '内积', range: 'all');
    await waitFor(tester, row(seed.id));
    expect(find.text('题目 · 2'), findsOneWidget);
    expect(row(seed.id), findsOneWidget);
    expect(row(seed.other), findsOneWidget);
    expect(find.textContaining('共 2 处'), findsOneWidget);
    await tester.tap(row(seed.id));
    await waitFor(tester, detail(firstAnswer));
    await settle(tester);
    expect(detail(secondAnswer), findsOneWidget);
    expect(detail(otherAnswer), findsNothing);
    expect(find.textContaining('第 1 次提交'), findsOneWidget);
    expect(find.textContaining('第 2 次提交'), findsOneWidget);
    await preview(tester, 'question-choice');
    await tester.tap(detail(firstAnswer));
    await waitFor(tester, detail('当时的判断 · 有误'));
    await settle(tester);
    expect(detail(firstAnswer), findsOneWidget);
    expect(detail(secondAnswer), findsNothing);
    expect(find.textContaining('第 1 次提交'), findsOneWidget);
    await tester.runAsync(() => scope!.testing.attempts.delete(seed.first));
    await waitFor(tester, find.text('来源已删除'));
    expect(detail(firstAnswer), findsNothing);
    await tester.runAsync(() => scope!.testing.attempts.restore(seed.first));
    await waitFor(tester, detail(firstAnswer));
    await back(tester);
    await tester.tap(row(seed.id));
    await waitFor(tester, detail(secondAnswer));
    await settle(tester);
    await tester.runAsync(() => scope!.testing.attempts.delete(seed.first));
    await settle(tester);
    expect(detail(firstAnswer), findsNothing);
    await tester.tap(detail(secondAnswer));
    await waitFor(tester, detail('当时的判断 · 答对'));
    await back(tester);
    // 同一关键词刷新时保留旧列表，等来源核对和重查完成，再核对剩下的那次作答。
    await waitForGone(tester, find.textContaining('共 2 处'));
    expect(find.textContaining('共 2 处'), findsNothing);
    expect(row(seed.id), findsOneWidget);
    expect(find.text(firstAnswer), findsNothing);
    expect(find.text(secondAnswer), findsOneWidget);
    await tester.tap(row(seed.id));
    await waitFor(tester, detail('当时的判断 · 答对'));
    expect(detail(secondAnswer), findsOneWidget);
    await back(tester);
    expect(
      await tester.runAsync(() => scope!.testing.attempts.openFor(seed.id)),
      isNull,
    );
    await tester.tap(row(seed.other));
    await waitFor(tester, detail(otherAnswer));
    expect(detail(firstAnswer), findsNothing);
    expect(detail(secondAnswer), findsNothing);
  });

  testWidgets('参考解法直接打开原文，题目进回收站或换库时收起旧内容', (tester) async {
    await openApp(tester);
    const solution = '对两端取对数，再用洛必达法则。';
    final id = (await tester.runAsync(
      () => scope!.testing.questions.create(
        title: '极限练习',
        stem: '求幂函数的极限。',
        referenceSolution: solution,
      ),
    ))!;
    await openSearch(tester);
    await search(tester, '洛必达');
    await waitFor(tester, find.text(solution));
    expect(find.text('参考解法'), findsOneWidget);
    await tester.tap(find.text(solution));
    await waitFor(tester, detail(solution));
    await settle(tester);
    expect(detail('查看原题'), findsOneWidget);
    expect(find.byType(LearningPage), findsNothing);
    await tester.runAsync(() => scope!.testing.questions.delete(id));
    await waitFor(tester, find.text('来源已删除'));
    expect(detail(solution), findsNothing);
    await tester.runAsync(() => scope!.testing.questions.restore(id));
    await waitFor(tester, detail(solution));
    await back(tester);
    expect(
      await tester.runAsync(() => scope!.testing.attempts.forQuestion(id)),
      isEmpty,
    );
    await tester.tap(find.text(solution));
    await waitFor(tester, detail(solution));
    scope!.dataVersion.value++;
    await settle(tester);
    expect(find.text(solution), findsNothing);
    expect(find.text('查看原题'), findsNothing);
    expect(find.text('学习数据已更换，请重新查找'), findsOneWidget);
  });

  testWidgets('窄屏大字号时同一分钟的相同回答也能按提交次序区分', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(360, 800));
    const answer = '先作垂线。';
    final id = (await tester.runAsync(() async {
      final data = scope!.testing;
      final id = await data.questions.create(stem: '给定一个三角形，${'求线段的长度。' * 40}');
      for (final correct in [false, true]) {
        final attempt = await data.attempts.ensureOpen(id);
        await data.attempts.submit(
          attempt.id,
          answerText: answer,
          isCorrect: correct,
        );
      }
      return id;
    }))!;
    await openSearch(tester);
    await search(tester, '垂线');
    await waitFor(tester, row(id));
    await tester.tap(row(id));
    final first = find.textContaining('第 1 次提交');
    await waitFor(tester, first);
    await settle(tester);
    expect(detail(answer), findsNWidgets(2));
    await preview(tester, 'question-choice-large');
    await tester.tap(first);
    await waitFor(tester, detail('当时的判断 · 有误'));
    await settle(tester);
    expect(detail('当时的判断 · 答对'), findsNothing);
    expect(tester.takeException(), isNull);
    await preview(tester, 'question-attempt-large');
  });

  testWidgets('已经更正的反馈不再打开旧原文，题干仍直接进入原题', (tester) async {
    await openApp(tester);
    const feedback = '需要检查余项。';
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final id = await data.questions.create(title: '函数展开', stem: '求泰勒多项式。');
      final attempt = await data.attempts.ensureOpen(id);
      await data.attempts.submit(attempt.id, answerText: '先求各阶导数。');
      await data.attempts.setModelAssessment(
        attempt.id,
        result: AttemptModelResult.partial,
        feedback: feedback,
      );
      return (id: id, attempt: attempt.id);
    }))!;
    await openSearch(tester);
    await search(tester, '余项');
    await waitFor(tester, find.text(feedback));
    await tester.runAsync(
      () => scope!.testing.attempts.setModelAssessment(
        seed.attempt,
        result: AttemptModelResult.correct,
        feedback: '各阶系数正确。',
      ),
    );
    await tester.tap(find.text(feedback));
    await settle(tester);
    expect(find.text(feedback), findsNothing);
    expect(find.text('当时的作答'), findsNothing);
    await search(tester, '泰勒');
    await waitFor(tester, find.text('求泰勒多项式。'));
    expect(find.text('题干'), findsOneWidget);
    await tester.tap(find.text('求泰勒多项式。'));
    await waitFor(tester, find.byType(LearningPage));
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      seed.id,
    );
    await settle(tester);
  });
}
