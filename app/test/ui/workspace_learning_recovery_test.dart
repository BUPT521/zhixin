import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import 'workspace_support.dart';

/// 题目页的失败与恢复：首读失败就地重试、确认写入失败后重试，以及恢复入口。
void main() {
  registerWorkspaceTests();

  Future<void> pushLearning(WidgetTester tester, Widget page) async {
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  Finder draftField() => find
      .descendant(of: find.byType(LearningPage), matching: editableFields())
      .first;

  /// 进入订正与确认落库都要先读模型配置、再写库；逐帧给真实异步留时间。
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  testWidgets('首读失败时在骨架位置就地说明，补建题目后点重试读到内容', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    await pushLearning(
      tester,
      const LearningPage(questionId: 'missing-question-id'),
    );

    // 题目不存在：说明里写清哪一步没有完成与可以再读一次，不再是空骨架。
    await waitFor(tester, find.textContaining('未找到这道题'));
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    final retry = find.text('重试');
    expect(retry, findsOneWidget);

    // 补建同一编号的题目之后，点重试重新订阅这道题。
    await tester.runAsync(
      () => scope!.testing.questions.create(
        id: 'missing-question-id',
        stem: '补建的题目',
        referenceSolution: '参考：先化简',
      ),
    );
    await tester.tap(retry);
    await waitFor(tester, find.text('补建的题目'));
    await settle(tester);
    expect(find.textContaining('未找到这道题'), findsNothing);
    expect(find.text('添加作答'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    expect(draftField(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('直接判定写入失败时保留作答，重试沿用原选择且只结算一次', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '写完之后直接判错'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    await tester.enterText(draftField(), '我把正负号弄反了');
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    await tester.runAsync(
      () => scope!.testing.db.execute('''
      CREATE TRIGGER fail_self_rating BEFORE UPDATE ON attempt
      WHEN NEW.submitted_at IS NOT NULL
      BEGIN
        SELECT RAISE(ABORT, '模拟判定失败');
      END;
    '''),
    );
    await tester.tap(find.byKey(const ValueKey('learning-verdict-wrong')));
    await waitFor(tester, find.text('重试记录'));
    await settle(tester);
    expect(find.textContaining('记录这次作答没有完成'), findsOneWidget);
    expect(find.byKey(const ValueKey('learning-confirm-button')), findsNothing);
    expect(
      tester.widget<EditableText>(draftField()).controller.text,
      '我把正负号弄反了',
    );
    final previous = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(previous.submitted, isFalse);
    await tester.runAsync(
      () => scope!.testing.db.execute('DROP TRIGGER fail_self_rating;'),
    );
    await tester.tap(find.text('重试记录'));
    await waitFor(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    expect(find.textContaining('记录这次作答没有完成'), findsNothing);
    final saved = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(saved.id, previous.id);
    expect(saved.submitted, isTrue);
    expect(saved.answerText, previous.answerText);
    expect(saved.isCorrect, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('确认写入失败时就地说明，故障解除后重试确认成功并完成返回', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '确认之后再失败'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    await tester.enterText(draftField(), '写完了准备提交');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);

    // 写库失败：答案留在订正页上，说明旁边给重试确认，不回到草稿。
    await tester.runAsync(() async {
      await scope!.testing.db.execute('''
        CREATE TRIGGER fail_attempt_update BEFORE UPDATE ON attempt
        BEGIN
          SELECT RAISE(ABORT, '模拟确认写入失败');
        END;
      ''');
    });
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitFor(tester, find.textContaining('记录这次作答没有完成'));
    await settle(tester);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(find.text('我的作答'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-retry-confirm')),
      findsOneWidget,
    );

    // 故障解除之后重试确认：暂缓写入，期间的两种返回都不能丢弃订正表单。
    late Completer<void> release;
    late Future<void> lock;
    await tester.runAsync(() async {
      await scope!.testing.db.execute('DROP TRIGGER fail_attempt_update;');
      final entered = Completer<void>();
      release = Completer<void>();
      lock = scope!.testing.gate.exclusive(() {
        entered.complete();
        return release.future;
      });
      await entered.future;
    });
    try {
      final retry = find.byKey(const ValueKey('learning-retry-confirm'));
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pump();
      expect(find.text('正在确认'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
      await tester.pump();
      expect(find.text('我的作答'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(find.text('我的作答'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('learning-answer-toggle')),
        findsNothing,
      );
    } finally {
      release.complete();
      await tester.runAsync(() => lock);
    }
    await waitFor(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    expect(find.textContaining('记录这次作答没有完成'), findsNothing);
    expect(find.text('完成'), findsOneWidget);
    final attempts = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!;
    expect(attempts.single.submitted, isTrue);
    expect(attempts.single.answerText, '写完了准备提交');

    await tester.tap(find.byKey(const ValueKey('learning-primary-action')));
    await settle(tester);
    expect(find.byType(LearningPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示发出后再选择的来源不会被本次回答清除', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '求助期间保留另选的依据'),
    ))!;
    final sources = scope!.broughtSources..add('question/$id');
    await pushLearning(tester, LearningPage(questionId: id));
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    expect(sources.isEmpty, isTrue);
    sources
      ..add('question/$id')
      ..add('message/new');
    await waitFor(tester, find.text('登录后继续使用'));
    await settle(tester);
    expect(sources.identities, {'question/$id', 'message/new'});
    expect(tester.takeException(), isNull);
  });

  testWidgets('带入的来源在题卡下可清除，未登录时恢复入口可打开账号页', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '带入来源之后求助');
      // 记录检索面板用同样的标识把来源加到下一次回答。
      scope!.broughtSources.add('question/$id');
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    expect(find.text('已加入 1 条来源，提示或讲解时带入一次。'), findsOneWidget);
    await tester.tap(find.text('不带入'));
    await tester.pumpAndSettle();
    expect(find.text('已加入 1 条来源，提示或讲解时带入一次。'), findsNothing);
    expect(scope!.broughtSources.length, 0);
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(scope!.broughtSources.identities, {'question/$questionId'});
    await tester.tap(find.text('不带入'));
    await settle(tester);

    // 缺少登录时只提供一个能进入账号页的操作。
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await waitFor(tester, find.text('登录后继续使用'));
    await settle(tester);
    expect(find.text('重试'), findsNothing);

    await tester.ensureVisible(find.text('登录后继续使用'));
    await tester.tap(find.text('登录后继续使用'));
    await settle(tester);
    expect(find.byType(AccountPage), findsOneWidget);

    tester.state<NavigatorState>(find.byType(Navigator).first).pop();
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('登录后继续使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
