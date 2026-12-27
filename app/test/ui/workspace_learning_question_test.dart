import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image/image.dart' as img;
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/ui/design/zhixin_ticks.dart';
import 'package:zhixin/ui/design/zhixin_toast.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/app_settle.dart';
import 'learning_quiz_support.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  final now = DateTime.utc(2026, 12, 17, 4, 30);

  testWidgets('题目页标题固定，更多菜单只留编辑、存为笔记与删除，参考解法默认折叠', (tester) async {
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final (first, _) = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '泰勒展开',
      );
      await scope!.testing.conversations.append(
        convId,
        role: MessageRole.user,
        content: '怎么用泰勒展开？',
      );
      final first = await scope!.chat.learning.capture(
        stem: '第一道复习题',
        conversationId: convId,
        referenceSolution: '参考：先换元再代入',
      );
      final second = await scope!.chat.learning.capture(stem: '第二道复习题');
      return (first, second);
    }))!;
    await pushLearning(tester, LearningPage(questionId: first));

    expect(find.text('题目'), findsOneWidget);
    expect(find.text('第一道复习题'), findsOneWidget);
    // 参考解法默认折叠；不防剧透，来源讨论照常显示。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：先换元再代入'), findsNothing);
    expect(find.textContaining('来自讨论：泰勒展开'), findsOneWidget);
    expect(find.textContaining('上次作答：'), findsNothing);
    // 更多菜单允许单独调整掌握度。
    await openLearningMenu(tester);
    expect(menuItem('编辑题目'), findsOneWidget);
    expect(menuItem('添加掌握度'), findsOneWidget);
    expect(menuItem('存为笔记'), findsOneWidget);
    expect(menuItem('删除题目'), findsOneWidget);
    expect(menuItem('不改掌握度'), findsNothing);
    expect(menuItem('查看完整讲解'), findsNothing);
    expect(menuItem('重做这道题'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('简要提示只有一档：有效交付后记为用到提示，再要一次也不递进', (tester) async {
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '提示正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '只要一档提示的题'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    expect(find.text('要提示'), findsOneWidget);
    await tester.tap(find.text('要提示'));
    await waitForFinder(
      tester,
      find.textContaining('提示正文', findRichText: true),
    );
    await settle(tester);

    // 一档提示交付后只把布尔 used_hint 置真，按钮与卡片上都没有等级。
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(find.text('提示'), findsOneWidget);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('L1'), findsNothing);
    expect(find.textContaining('L2'), findsNothing);
    expect(find.textContaining('提示 L'), findsNothing);

    // 再要一次仍是同一档提示；used_hint 保持为一，没有等级可以递进。
    await tester.tap(find.text('要提示'));
    await settle(tester);
    expect(ai.contexts, hasLength(2));
    expect(
      ai.contexts.map((context) => context.mode),
      everyElement(BuddyMode.hint),
    );
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('检查第'), findsNothing);
    expect(
      find.byKey(const ValueKey('learning-verdict-correct')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('完整讲解随时可打开，交付后同样记为用到提示', (tester) async {
    final ai = QuizTestAi(
      (context, call) => BuddyReply(
        text: context.mode == BuddyMode.explain ? '分步讲解正文' : '提示正文',
      ),
    );
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '随时可以看讲解的题',
        referenceSolution: '参考：先配方',
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    // 没有先要过提示也能直接看完整讲解：不弹确认、不要求先递进等级。
    expect(find.text('查看完整讲解'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-explain-button')));
    await waitForFinder(
      tester,
      find.textContaining('分步讲解正文', findRichText: true),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('confirm-full-explanation')),
      findsNothing,
    );
    expect(ai.contexts, hasLength(1));
    expect(ai.contexts.single.mode, BuddyMode.explain);
    expect(ai.contexts.single.question!.stem, '随时可以看讲解的题');
    expect(find.text('讲解'), findsOneWidget);
    expect(find.text('查看完整讲解'), findsOneWidget);
    final attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    // 完整讲解交付有效正文，与简要提示一样把这次作答记为用到提示。
    expect(attempt.usedHint, isTrue);
    // 参考解法在题卡里默认折叠，随时可以展开对照。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：先配方'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示失败保留输入，可重试并成功记为用到提示', (tester) async {
    final ai = QuizTestAi(
      (context, call) => call == 0
          ? const BuddyReply(text: '只给半句提示', truncated: true)
          : const BuddyReply(text: '修好的提示'),
    );
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '提示失败也不丢输入'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '还在这里的草稿');
    await tester.pump();
    await tester.tap(find.text('要提示'));
    await settle(tester);

    // 截断的提示不算交付，失败说明与重试入口在页面上，输入保持不变。
    expect(find.textContaining('回答被截断'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('要提示'), findsOneWidget);
    expect(find.textContaining('只给半句提示'), findsWidgets);
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isFalse);

    await tester.tap(find.text('重试'));
    await waitForFinder(
      tester,
      find.textContaining('修好的提示', findRichText: true),
    );
    await settle(tester);
    expect(ai.contexts, hasLength(2));
    expect(
      ai.contexts.map((context) => context.mode),
      everyElement(BuddyMode.hint),
    );
    expect(find.text('要提示'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    expect(tester.widget<EditableText>(draftText()).controller.text, '还在这里的草稿');
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('看完整讲解前不弹确认，参考解法与历次作答默认折叠、题卡仍可展开', (tester) async {
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '完整讲解正文'));
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      clock: () => now,
    );
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '看完整讲解时放开历史',
        referenceSolution: '参考：先把被积函数展开',
      );
      final first = await learning.openAttempt(id);
      await learning.submit(
        attemptId: first.id,
        answerText: '历史作答',
        isCorrect: false,
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    // 参考解法与历次作答都在题卡里默认折叠，不防剧透也不再额外隐藏。
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('参考：先把被积函数展开'), findsNothing);
    expect(find.textContaining('上次作答：有误'), findsOneWidget);
    expect(find.text('历次作答'), findsOneWidget);
    expect(find.textContaining('历史作答'), findsNothing);
    await tapVisible(tester, find.text('历次作答'));
    expect(find.text('历史作答'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-confirm-button')), findsNothing);
    expect(ai.contexts, isEmpty);
    final reopened = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(reopened.attempts, hasLength(1));
    expect(reopened.openAttempt, isNull);
    expect(reopened.question.mastery, QuestionMastery.unrated);
    await tapVisible(tester, find.text('历次作答'));
    expect(find.textContaining('历史作答'), findsNothing);

    // 点“查看完整讲解”直接请求分步讲解，不再先弹确认。
    await tester.tap(find.byKey(const ValueKey('learning-explain-button')));
    await waitForFinder(
      tester,
      find.textContaining('完整讲解正文', findRichText: true),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('confirm-full-explanation')),
      findsNothing,
    );

    expect(ai.contexts, hasLength(1));
    final context = ai.contexts.single;
    expect(context.mode, BuddyMode.explain);
    expect(context.question!.referenceSolution, '参考：先把被积函数展开');
    expect(
      context.recentAttempts.map((item) => item.attempt.answerText),
      contains('历史作答'),
    );
    // 模型能读到参考解法与历次作答；页面上参考解法仍折叠，点开后能看到全文。
    expect(find.text('讲解'), findsOneWidget);
    expect(find.text('参考解法'), findsOneWidget);
    await tapVisible(tester, find.text('参考解法'));
    expect(
      find.textContaining('参考：先把被积函数展开', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('历史作答'), findsNothing);

    // 完整讲解与简要提示一样记为用到提示，按钮仍是“要提示”。
    expect(find.text('要提示'), findsOneWidget);
    final attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.usedHint, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('删除题目后回到学习库并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400), clock: () => now);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '要删掉的题'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await openLearningMenu(tester);
    await tester.tap(find.text('删除题目'));
    await settle(tester);
    await tester.tap(find.text('删除'));
    // 提示条会被 settle 里的 clearToasts 收起，这里只等它出现再点撤销。
    await waitForFinder(tester, find.text('撤销'));
    await tester.pumpAndSettle();

    expect(find.byType(LearningPage), findsNothing);
    Future<Object?> deletedAt() => tester.runAsync<Object?>(() async {
      final rows = await scope!.testing.db.rawQuery(
        'SELECT deleted_at FROM question WHERE id = ?',
        [questionId],
      );
      return rows.single['deleted_at'];
    });
    expect(await deletedAt(), isNotNull);
    expect(find.textContaining('未找到这道题'), findsNothing);
    expect(find.text('撤销'), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(await deletedAt(), isNull);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 960.0]) {
    testWidgets('题目页 $width 宽时短提示避开作答、保存回执和撤销后的确认按钮', (tester) async {
      await openApp(tester, size: Size(width, 940));
      final id = (await tester.runAsync(
        () => scope!.chat.learning.capture(stem: '求前 n 个正奇数之和。'),
      ))!;
      await pushLearning(tester, LearningPage(questionId: id));
      expect(
        find.byKey(const ValueKey('learning-wide')),
        width >= learningWideBreakpoint ? findsOneWidget : findsNothing,
      );
      Finder control(String key) => find.byKey(ValueKey('learning-$key'));
      Future<void> checkToast(List<String> controls) async {
        final toast = find.byType(forui.FToast);
        await waitForFinder(tester, toast);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final bounds = tester.getRect(toast);
        for (final action in controls) {
          final target = control(action);
          expect(target.hitTestable(), findsOneWidget);
          expect(
            bounds.bottom,
            lessThan(tester.getTopLeft(target).dy),
            reason: action,
          );
        }
        await clearToasts(tester);
      }

      // 键盘上方的操作条在窄屏会换行。模拟短提示出现时，三项都应可点。
      await expandAnswer(tester);
      await tester.enterText(draftField(), '先画几个小正方形。');
      await tester.pump();
      await waitForFinder(tester, control('submit-button'));
      tester.view.viewInsets = const FakeViewPadding(bottom: 250);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      showToast(tester.element(control('submit-button')), '已保存');
      await checkToast(['submit-button', 'verdict-correct', 'verdict-wrong']);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();

      await reviewAnswer(tester);
      await waitForFinder(tester, control('confirm-button'));
      await tapVisible(tester, control('verdict-wrong'));
      await tapVisible(tester, control('select-mastery'));
      await tapVisible(
        tester,
        find.byKey(const ValueKey('records-filter-mastery-mastered')),
      );
      expect(find.text('按错误记录'), findsOneWidget);
      await tester.tap(control('confirm-button'));
      await waitForFinder(tester, control('receipt'));
      await settle(tester);

      // 成功后页面保留回执和完成按钮，额外出现的提示也要避开整条回执。
      expect(find.text('已记录这次作答'), findsOneWidget);
      showToast(tester.element(control('receipt')), '已保存');
      await checkToast(['receipt-undo', 'primary-action']);
      await tester.tap(control('receipt-undo'));
      await waitForFinder(tester, control('confirm-button'));
      // 这里核对真实撤销操作生成的提示。判定与主动选择的掌握度仍保留在表单中。
      await checkToast(['confirm-button']);
      expect(control('receipt'), findsNothing);
      expect(find.text('按错误记录'), findsOneWidget);
      expect(find.text('掌握度：已掌握'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('题卡“+ 标签”多选写入并撤销，单个标签可移除', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '给题目标签'),
    ))!;
    final (firstTag, secondTag) = (await tester.runAsync(() async {
      final first = await scope!.study.plan.createTag(title: '概率');
      final second = await scope!.study.plan.createTag(title: '条件概率');
      return (first.id, second.id);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-add-tag')));
    await waitForFinder(
      tester,
      find.byKey(ValueKey('tag-picker-option-$firstTag')),
    );
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$firstTag')));
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$secondTag')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    await waitForFinder(tester, find.text('已更新题目标签'));

    expect(find.text('已更新题目标签'), findsOneWidget);
    var question = await readQuestion(tester, questionId);
    expect(question.tagNames, containsAll(['概率', '条件概率']));

    // 撤销整组写入：标签回到修改前。
    await tapToastUndo(tester);
    await settle(tester);
    expect(find.text('未加标签'), findsNothing);
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, isEmpty);

    // 再加一个标签，然后从题卡上单独移除，撤销后回来。
    await tester.tap(find.byKey(const ValueKey('learning-add-tag')));
    await waitForFinder(
      tester,
      find.byKey(ValueKey('tag-picker-option-$firstTag')),
    );
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('tag-picker-option-$firstTag')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('tag-picker-save')));
    final removeChip = find.descendant(
      of: find.byKey(const ValueKey('learning-question-card')),
      matching: find.byIcon(FLucideIcons.x),
    );
    await waitForFinder(tester, removeChip.hitTestable());
    expect(removeChip.hitTestable(), findsOneWidget);
    final remove = find.bySemanticsLabel('移除标签 概率');
    final hit = tester.getSemantics(remove).rect;
    expect(hit.width, greaterThanOrEqualTo(44));
    expect(hit.height, greaterThanOrEqualTo(44));
    expect(
      tester
          .getRect(remove)
          .overlaps(
            tester.getRect(find.byKey(const ValueKey('learning-add-tag'))),
          ),
      isFalse,
    );
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, ['概率']);
    await tester.tapAt(tester.getTopRight(remove) + const Offset(-2, 1));
    await waitForFinder(tester, find.text('已移除标签「概率」'));
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, isEmpty);
    expect(find.text('已移除标签「概率」'), findsOneWidget);
    await tapToastUndo(tester);
    await waitForFinder(tester, removeChip);
    expect(removeChip, findsOneWidget);
    question = await readQuestion(tester, questionId);
    expect(question.tagNames, ['概率']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('独立调整掌握度后退出自动复习，不生成作答', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.testing.questions.create(
        stem: '单独调整掌握度',
        nextReviewAt: DateTime(2026),
      ),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    await openLearningMenu(tester);
    await tester.tap(menuItem('添加掌握度'));
    await settleFrames(tester, scope, rounds: 8);
    expect(find.text('清除掌握度'), findsNothing);
    expect(find.text('未评价'), findsNothing);
    await tester.tap(
      find.byKey(const ValueKey('records-filter-mastery-mastered')),
    );
    await settleFrames(tester, scope, rounds: 8);
    final view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    ))!;
    expect(view.question.mastery, QuestionMastery.mastered);
    expect(view.question.nextReviewAt, isNull);
    expect(view.hasSubmittedAttempt, isFalse);
    await openLearningMenu(tester);
    await tester.tap(menuItem('调整掌握度'));
    await settleFrames(tester, scope, rounds: 8);
    await tapVisible(tester, find.text('清除掌握度'));
    await settleFrames(tester, scope, rounds: 8);
    expect((await readQuestion(tester, id)).mastery, QuestionMastery.unrated);
    expect((await readQuestion(tester, id)).nextReviewAt, isNull);
    expect(find.byType(ZhixinMasteryTicks), findsNothing);
  });

  testWidgets('更多菜单的“存为笔记”写入来源指向题目的笔记并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final questionPhoto = File('${directory.path}/stem.jpg')
        ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
      final answerPhoto = File('${directory.path}/draft.jpg')
        ..writeAsBytesSync(img.encodeJpg(img.Image(width: 10, height: 10)));
      final id = await learning.capture(
        stem: '把这道题存成笔记',
        imagePaths: [questionPhoto.path],
      );
      final attempt = await learning.openAttempt(id);
      await learning.saveDraft(
        attemptId: attempt.id,
        draftText: '尚未提交的解答',
        approach: '先画图',
        imageHashes: await learning.storeAnswerImages([answerPhoto.path]),
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await openLearningMenu(tester);
    await tester.tap(menuItem('存为笔记'));
    await settleFrames(tester, scope, rounds: 8);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('已存为笔记'), findsOneWidget);

    final stored = (await tester.runAsync(() async {
      final materials = await scope!.testing.materials.list();
      final note = materials.singleWhere(
        (item) => item.sourceKind == MaterialSourceKind.manual,
      );
      final page = await scope!.testing.materials.page(note.id, 1);
      return (note: note, page: page);
    }))!;
    expect(stored.note.title, '把这道题存成笔记');
    expect(stored.page!.content, contains('题干'));
    expect(stored.page!.content, contains('尚未提交的解答'));
    expect(stored.page!.content, contains('先画图'));
    expect(stored.page!.imageHashes, hasLength(2));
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

    await tapToastUndo(tester);
    final after = await tester.runAsync(
      () => scope!.testing.materials.byId(stored.note.id),
    );
    expect(after, isNull, reason: '撤销之后笔记进入回收站');
    final recycleRows = await tester.runAsync(
      () => selectRows(
        scope!.testing.db,
        'material',
        where: 'id = ?',
        whereArgs: [stored.note.id],
      ),
    );
    expect(recycleRows!.single['deleted_at'], isNotNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑题干后立即返回，题目页卸载后仍能撤销修改', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '修改前的题干'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    final page = tester.element(find.byType(LearningPage));
    await openLearningMenu(tester);
    await tester.tap(find.text('编辑题目'));
    final field = find.descendant(
      of: find.byKey(const ValueKey('question-edit-stem')),
      matching: find.byType(EditableText),
    );
    await waitForFinder(tester, field);
    await tester.pumpAndSettle();
    await tester.enterText(field, '修改后的题干');
    await tester.tap(find.text('保存'));
    await waitForFinder(tester, find.text('题目已更新'));
    await tester.pumpAndSettle();
    expect((await readQuestion(tester, id)).stem, '修改后的题干');

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settleFrames(tester, scope, rounds: 8);
    expect(page.mounted, isFalse);
    await tapToastUndo(tester);
    expect((await readQuestion(tester, id)).stem, '修改前的题干');
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑题目写前后像回执并可撤销，题目标签不受影响', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '修改前的题干',
        referenceSolution: '修改前的解法',
      );
      final tag = await scope!.study.plan.createTag(title: '几何');
      await learning.setQuestionTagList(id, [Tag(id: tag.id, title: '几何')]);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await openLearningMenu(tester);
    await tester.tap(find.text('编辑题目'));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('question-edit-solution')),
    );
    await settle(tester);
    final stemField = find.descendant(
      of: find.byKey(const ValueKey('question-edit-stem')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(stemField, '修改后的题干');
    await tester.tap(find.text('保存'));
    await waitForFinder(tester, find.text('题目已更新'));
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));

    var question = await readQuestion(tester, questionId);
    expect(question.stem, '修改后的题干');
    expect(question.tagNames, ['几何'], reason: '编辑题干不顺带清空标签');

    // 撤销：题干回到修改前，标签仍在。
    await tapToastUndo(tester);
    question = await readQuestion(tester, questionId);
    expect(question.stem, '修改前的题干');
    expect(question.referenceSolution, '修改前的解法');
    expect(question.tagNames, ['几何']);
    expect(tester.takeException(), isNull);
  });
}
