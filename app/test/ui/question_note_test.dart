import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/note_actions.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 题目页“存为笔记”：题干、最近一次作答、思路与批改要点整理成笔记，写
/// `origin` 指向这道题，并给 72 小时内可撤销的回执（清单 B18、B4）。
void main() {
  registerWorkspaceTests();

  testWidgets('存为笔记写入题干、作答、思路与批改要点，来源指向题目并支持撤销', (tester) async {
    await openApp(tester);
    late String questionId;
    await tester.runAsync(() async {
      questionId = await scope!.testing.questions.create(
        stem: '求函数的极限\n并说明左右极限',
      );
      final attempt = await scope!.testing.attempts.ensureOpen(questionId);
      await scope!.testing.attempts.submit(
        attempt.id,
        answerText: '答案：左右极限都等于 1。',
        approach: '先看左右极限是否相等。',
        isCorrect: false,
      );
      await scope!.testing.attempts.setModelAssessment(
        attempt.id,
        result: AttemptModelResult.partial,
        modelBasis: '左极限等于 0，右极限等于 1。',
        firstErrorPoint: '漏看左极限。',
        suggestedMastery: QuestionMastery.vague,
      );
      await scope!.testing.attempts.setUserJudgment(
        attempt.id,
        isCorrect: false,
      );
    });

    final context = tester.element(find.byType(ZhixinBottomBar));
    unawaited(openSaveQuestionAsNote(context, questionId));
    await settleFrames(
      tester,
      scope,
      rounds: 20,
      slice: const Duration(milliseconds: 30),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('已存为笔记'), findsOneWidget);
    final undo = find.descendant(
      of: find.byType(forui.FToast),
      matching: find.text('撤销'),
    );
    expect(undo, findsOneWidget);

    // 笔记落库：笔记类材料与第 1 页正文，标题取题干首行。
    final stored = await tester.runAsync(() async {
      final materials = await scope!.testing.materials.list();
      final note = materials.singleWhere(
        (item) => item.sourceKind == MaterialSourceKind.manual,
      );
      final page = await scope!.testing.materials.page(note.id, 1);
      return (note: note, page: page);
    });
    expect(stored!.note.title, '求函数的极限');
    expect(stored.page, isNotNull);
    final content = stored.page!.content;
    expect(content, contains('题干'));
    expect(content, contains('并说明左右极限'));
    expect(content, contains('我的作答'));
    expect(content, contains('答案：左右极限都等于 1。'));
    expect(content, contains('思路'));
    expect(content, contains('先看左右极限是否相等。'));
    expect(content, contains('批改要点'));
    expect(content, contains('判定：有误'));
    expect(content, contains('模型批改：部分正确'));
    expect(content, contains('首个错点：漏看左极限。'));
    expect(content, contains('依据：左极限等于 0，右极限等于 1。'));

    // 来源：一条 origin 指向这道题。
    final origins = await tester.runAsync(
      () => selectRows(
        scope!.testing.db,
        'link',
        where:
            "kind = 'origin' AND source_table = 'material' AND source_id = ? "
            'AND deleted_at IS NULL',
        whereArgs: [stored.note.id],
      ),
    );
    expect(origins, hasLength(1));
    expect(origins!.single['target_table'], 'question');
    expect(origins.single['target_id'], questionId);

    // 提示条上的撤销：笔记与来源一起回到回收站。
    await tester.tap(undo);
    await settleFrames(tester, scope, rounds: 4);
    await tester.pump(const Duration(milliseconds: 200));
    final after = await tester.runAsync(
      () => scope!.testing.materials.byId(stored.note.id),
    );
    expect(after, isNull);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('题目已被删除时给出说明，不写笔记', (tester) async {
    await openApp(tester);
    final context = tester.element(find.byType(ZhixinBottomBar));

    unawaited(openSaveQuestionAsNote(context, 'missing-question'));
    await settleFrames(
      tester,
      scope,
      rounds: 10,
      slice: const Duration(milliseconds: 30),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('未找到这道题'), findsOneWidget);
    final materials = await tester.runAsync(
      () => scope!.testing.materials.list(),
    );
    expect(materials, isEmpty);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}
