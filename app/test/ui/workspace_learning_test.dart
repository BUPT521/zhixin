import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/domain/rules/notices.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/question_picker.dart';

import '../support/fake_server.dart';
import '../support/app_settle.dart';
import 'workspace_support.dart';

class _RetryHelpAi implements BuddyAi {
  final modes = <BuddyMode>[];

  @override
  Future<Result<LlmConfig?>> config() async => const Success(LlmConfig());

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) async {
    modes.add(context.mode);
    return modes.length == 1
        ? const BuddyReply(text: '先列出已知条件', truncated: true)
        : const BuddyReply(text: '补全后的提示');
  }
}

class _PageReuseHelpAi implements BuddyAi {
  String? materialId;
  final contexts = <BuddyContext>[];

  @override
  Future<Result<LlmConfig?>> config() async => const Success(LlmConfig());

  @override
  Future<BuddyReply> ask({
    required BuddyContext context,
    required List<ChatMessage> history,
    required String text,
    String? inputMessageId,
    List<LlmImage> images = const [],
    void Function(String text)? onText,
    LlmCancelToken? cancelToken,
    LlmConfigSnapshot? configSnapshot,
  }) async {
    contexts.add(context);
    final materialId = this.materialId;
    if (contexts.length == 1 && materialId != null) {
      return BuddyReply(
        text: '先看第二页',
        truncated: true,
        providedSources: [
          CitationSource(
            materialId: materialId,
            pageNo: 2,
            content: '第 2 页原文',
            materialTitle: '概率讲义',
          ),
        ],
      );
    }
    return const BuddyReply(text: '补全后的提示');
  }
}

void main() {
  registerWorkspaceTests();

  Future<void> pushLearning(WidgetTester tester, Widget page) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(MaterialPageRoute<void>(builder: (_) => page));
    await settle(tester);
  }

  Future<void> openLearningMenu(WidgetTester tester) async {
    await tester.tap(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byIcon(FLucideIcons.ellipsis),
      ),
    );
    await settle(tester);
  }

  Finder draftField() => find
      .descendant(of: find.byType(LearningPage), matching: editableFields())
      .first;

  /// 等某个控件出现：进入订正与确认落库都要先读模型配置、再写库，逐帧给真实
  /// 异步留时间，避免 settle 的忙态刚好错过一帧就提前断言。
  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 240; i++) {
      if (finder.evaluate().isNotEmpty) return;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
  }

  testWidgets('查重面板可选择原题，也可另存新题', (tester) async {
    await openApp(tester, size: const Size(390, 844));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '求导数'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));
    await waitFor(tester, find.byKey(const ValueKey('learning-scroll')));
    final learningList = find.byKey(const ValueKey('learning-scroll'));
    final learningHeader = find
        .descendant(
          of: find.byType(LearningPage),
          matching: find.byType(ZhixinHeader),
        )
        .first;
    final inset = tester
        .widget<ListView>(learningList)
        .padding!
        .resolve(TextDirection.ltr)
        .top;
    expect(
      tester.getTopLeft(learningList).dy + inset,
      greaterThanOrEqualTo(tester.getBottomLeft(learningHeader).dy),
    );
    final matches = (await tester.runAsync(
      () => scope!.chat.learning.duplicateCandidates('求导数', []),
    ))!;
    final reuse = chooseDuplicateQuestion(
      tester.element(find.byType(LearningPage)),
      matches,
      '求导数',
    );
    await settle(tester);
    expect(find.text('发现可能重复的题目'), findsOneWidget);
    await tester.tap(find.byKey(ValueKey('question-picker-$id')));
    await settle(tester);
    expect(await reuse, id);
    final create = chooseDuplicateQuestion(
      tester.element(find.byType(LearningPage)),
      matches,
      '求导数',
    );
    await settle(tester);
    await tester.tap(find.text('另存为新题'));
    await settle(tester);
    expect(await create, '');
    expect(tester.takeException(), isNull);
  });

  testWidgets('题目菜单合并其他题目并从回执撤销', (tester) async {
    await openApp(tester, size: const Size(390, 900));
    final (target, source) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      return (
        await learning.capture(stem: '保留的题目'),
        await learning.capture(stem: '待归并的题目'),
      );
    }))!;
    await pushLearning(tester, LearningPage(questionId: target));
    await openLearningMenu(tester);
    await tester.tap(find.text('合并其他题目'));
    await settle(tester);
    await tester.tap(find.byKey(ValueKey('question-picker-$source')));
    await settle(tester);
    await tester.tap(find.text('合并'));
    await settleFrames(tester, scope);
    expect(find.text('已合并到当前题'), findsOneWidget);
    expect(
      (await tester.runAsync(() => scope!.chat.learning.listQuestions()))!
          .single
          .id,
      target,
    );
    await tester.tap(find.text('撤销'));
    await settle(tester);
    expect(
      await tester.runAsync(() => scope!.chat.learning.listQuestions()),
      hasLength(2),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('重开学习页保留截断提示，使用原题与相同模式重试', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final ai = _RetryHelpAi();
    final server = FakeServer();
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    final id = (await tester.runAsync(() async {
      final account = scope!.accountServices.account;
      await account.setServerBaseUrl('http://server.test');
      await account.register(
        identifier: 'retry@example.test',
        password: 'password123',
        code: '123456',
      );
      expect((await scope!.settings.edit.config()).valueOrNull, isNull);
      expect(await scope!.modelReady(), isTrue);
      final config = (await scope!.settings.edit.ai.config()).valueOrNull!;
      expect(config.model, 'zhixin-chat');
      expect(config.endpoint, 'http://server.test/v1/llm/responses');
      expect(config.apiKey, isNotEmpty);
      final convId = await scope!.chat.discussion.createConversation(
        title: '证明等式',
      );
      final id = await scope!.chat.learning.capture(
        stem: '原题：证明等式',
        conversationId: convId,
      );
      await scope!.chat.learning.help(questionId: id, mode: BuddyMode.hint);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: id));
    expect(find.textContaining('先列出已知条件', findRichText: true), findsWidgets);
    expect(find.textContaining('回答被截断'), findsOneWidget);

    final retry = find.text('重试这次回答');
    for (var i = 0; i < 20 && retry.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(retry, findsOneWidget);
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await settle(tester);
    expect(ai.modes, [BuddyMode.hint, BuddyMode.hint]);
    final view = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(id),
    ))!;
    expect(view.question.stem, '原题：证明等式');
    final helps = view.recentMessages
        .where((message) => message.helpKind != null)
        .toList();
    expect(helps.map((help) => help.content), ['先列出已知条件', '补全后的提示']);
    expect(helps.first.payload?.notices, [Notice.answerTruncated]);
    expect(helps.last.payload?.notices ?? const [], isEmpty);
    expect(find.textContaining('补全后的提示', findRichText: true), findsWidgets);
    expect(retry, findsNothing);
  });

  testWidgets('重试求助接续上一次读到的材料页，原文按当前版本读取', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final ai = _PageReuseHelpAi();
    await openApp(tester, ai: ai, size: const Size(390, 1400));
    final reused = (await tester.runAsync(() async {
      final material = await scope!.testing.materials.create(title: '概率讲义');
      await scope!.testing.materials.addPage(
        materialId: material,
        pageNo: 2,
        content: '第 2 页原文',
      );
      ai.materialId = material;
      final convId = await scope!.chat.discussion.createConversation(
        title: '条件概率',
      );
      final id = await scope!.chat.learning.capture(
        stem: '原题：条件概率',
        conversationId: convId,
      );
      await scope!.chat.learning.help(questionId: id, mode: BuddyMode.hint);
      final first = (await scope!.chat.learning.loadQuestion(id)).recentMessages
          .where((message) => message.helpKind != null)
          .toList();
      expect(first.single.payload!.usedPages.single.pageNo, 2);
      await scope!.chat.learning.help(questionId: id, mode: BuddyMode.hint);
      return ai.contexts.last.materialHits
          .where((hit) => hit.pageNo == 2 && hit.materialId == material)
          .toList();
    }))!;
    expect(reused.single.materialTitle, '概率讲义');
    expect(reused.single.content, '第 2 页原文');
  });

  testWidgets('学习页可以进入先不看上次答案的独立重做', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(
        stem: '独立重做界面',
        referenceSolution: '旧参考解法不能提前显示',
      );
      final attempt = await scope!.chat.learning.openAttempt(id);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '旧的答案',
        isCorrect: true,
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(find.text('参考解法'), findsOneWidget);
    expect(find.textContaining('上次作答：独立做对'), findsOneWidget);

    await openLearningMenu(tester);
    expect(find.text('重做这道题'), findsOneWidget);
    await tester.tap(find.text('重做这道题'));
    await settle(tester);

    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    expect(find.text('参考解法'), findsNothing);
    expect(find.textContaining('旧的答案'), findsNothing);
    expect(find.text('我的草稿'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有开放草稿时重做会真正开始独立重做并结算', (tester) async {
    final now = DateTime.utc(2026, 12, 17, 4, 30);
    await openApp(tester, clock: () => now, size: const Size(390, 1400));
    final (questionId, firstId, draftId) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(
        stem: '有草稿时重做',
        referenceSolution: '参考：原来的做法',
      );
      final first = await learning.openAttempt(id);
      await learning.submit(
        attemptId: first.id,
        answerText: '第一次的答案',
        isCorrect: true,
      );
      final draft = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: draft.id, draftText: '还没写完的旧草稿');
      return (id, first.id, draft.id);
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(find.textContaining('上次作答：独立做对'), findsOneWidget);

    await openLearningMenu(tester);
    await tester.tap(find.text('重做这道题'));
    await waitFor(tester, find.textContaining('参考解法、历次作答和来源讨论已隐藏'));
    await settle(tester);

    expect(find.textContaining('参考：原来的做法'), findsNothing);
    expect(tester.widget<EditableText>(draftField()).controller.text, isEmpty);
    expect(find.textContaining('还没写完的旧草稿'), findsNothing);
    var attempts = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!;
    expect(attempts, hasLength(2));
    final open = attempts.firstWhere((attempt) => !attempt.submitted);
    expect(open.id, draftId);
    expect(open.redoOfAttemptId, firstId);
    expect(open.draftText, isEmpty);
    expect(open.answerText, isEmpty);
    expect(open.isCorrect, isNull);
    expect(open.maxHintLevel, 0);
    expect(open.feedback, isEmpty);
    expect(open.modelBasis, isNull);
    expect(open.userBasis, isNull);

    await tester.enterText(draftField(), '重做时写下的答案');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    await tester.ensureVisible(find.text('做对了'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('做对了'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitFor(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    attempts = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!;
    final submitted = attempts.firstWhere((attempt) => attempt.id == draftId);
    expect(submitted.submitted, isTrue);
    expect(submitted.redoOfAttemptId, firstId);
    expect(submitted.isCorrect, isTrue);
    expect(submitted.answerText, '重做时写下的答案');
    final question = (await tester.runAsync(
      () => scope!.testing.questions.byId(questionId),
    ))!;
    expect(question.mastery, QuestionMastery.basic);
    expect(question.intervalDays, 6);
    expect(question.reviewCount, 2);
    expect(question.nextReviewAt, now.add(const Duration(days: 6)));
    expect(find.text('完成'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录页重做遇到已有草稿也会清掉草稿进入独立重做', (tester) async {
    await openApp(tester);
    final (questionId, firstId, draftId) = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '重做遇到草稿');
      final first = await learning.openAttempt(id);
      await learning.submit(
        attemptId: first.id,
        answerText: '上次的答案',
        isCorrect: false,
      );
      final draft = await learning.openAttempt(id);
      await learning.saveDraft(attemptId: draft.id, draftText: '旧草稿还会显示');
      return (id, first.id, draft.id);
    }))!;
    await pushLearning(
      tester,
      LearningPage(questionId: questionId, reviewMode: true, startRedo: true),
    );

    Attempt? redoOpen;
    for (var i = 0; i < 120; i++) {
      final rows = (await tester.runAsync(
        () => scope!.testing.attempts.forQuestion(questionId),
      ))!;
      redoOpen = rows.where((attempt) => !attempt.submitted).firstOrNull;
      if (redoOpen?.redoOfAttemptId == firstId) break;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
    }
    await settle(tester);

    expect(redoOpen, isNotNull);
    expect(redoOpen!.id, draftId);
    expect(redoOpen.redoOfAttemptId, firstId);
    expect(redoOpen.draftText, isEmpty);
    expect(tester.widget<EditableText>(draftField()).controller.text, isEmpty);
    expect(find.textContaining('旧草稿还会显示'), findsNothing);
    expect(find.text('题目'), findsOneWidget);

    // 自动进入独立重做后，不再把旧复习入口的跳过菜单带出来。
    await openLearningMenu(tester);
    expect(find.text('跳过，24 小时后再出现'), findsNothing);
    expect(find.text('移出本轮'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('复习中只改题干后参考解法仍在', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(
        stem: '原先的题干',
        referenceSolution: '参考：先换元再代回',
      ),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        reviewMode: true,
        reviewQueue: [questionId],
        reviewKind: LearningRoundKind.daily,
      ),
    );
    expect(find.textContaining('参考：先换元再代回'), findsNothing);

    await openLearningMenu(tester);
    await tester.tap(find.text('编辑题目'));
    await waitFor(tester, find.byKey(const ValueKey('question-edit-solution')));
    await settle(tester);
    final solutionField = find.descendant(
      of: find.byKey(const ValueKey('question-edit-solution')),
      matching: find.byType(EditableText),
    );
    expect(
      tester.widget<EditableText>(solutionField).controller.text,
      '参考：先换元再代回',
    );
    final stemField = find.descendant(
      of: find.byKey(const ValueKey('question-edit-stem')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(stemField).controller.text, '原先的题干');
    await tester.enterText(stemField, '修改后的题干');
    await tester.tap(find.text('保存'));
    await waitFor(tester, find.text('题目已更新'));
    await settle(tester);

    var question = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId, revealHistory: true),
    ))!.question;
    expect(question.stem, '修改后的题干');
    expect(question.referenceSolution, '参考：先换元再代回');

    // 不传参考解法时保留当前内容，避免只改题干的调用把解法清空。
    await tester.runAsync(
      () => scope!.chat.learning.updateQuestionContent(
        questionId,
        stem: '再次只改题干',
      ),
    );
    question = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId, revealHistory: true),
    ))!.question;
    expect(question.stem, '再次只改题干');
    expect(question.referenceSolution, '参考：先换元再代回');
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存知识点标签后关闭对话框，不再使用已释放的输入控制器', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '标签回归题目'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.tap(find.text('+ 标签'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'calculus calculus');
    await tester.tap(find.text('保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);

    expect(tester.takeException(), isNull);
    final names = (await tester.runAsync(() async {
      final view = await scope!.chat.learning.loadQuestion(questionId);
      return view.question.tags.map((tag) => tag.name).toList();
    }))!;
    expect(names, ['calculus']);
  });

  testWidgets('返回时草稿保存失败会留在学习页', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '保存失败也要留住');
      await scope!.chat.learning.openAttempt(id);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    PopScope<dynamic> popScope() => tester.widget<PopScope<dynamic>>(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byWidgetPredicate((w) => w is PopScope),
      ),
    );
    expect(popScope().canPop, isTrue);

    await tester.enterText(draftField(), '还没保存下来的草稿');
    await tester.pump();
    expect(popScope().canPop, isFalse);
    await tester.runAsync(() async {
      await scope!.testing.db.execute('''
        CREATE TRIGGER fail_attempt_update BEFORE UPDATE ON attempt
        BEGIN
          SELECT RAISE(ABORT, '模拟草稿保存失败');
        END;
      ''');
    });

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);

    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.textContaining('保存草稿没有完成'), findsOneWidget);
    expect(find.text('重试保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿保存失败后再次保存成功，失败说明随之收起', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '保存失败后再成功');
      await scope!.chat.learning.openAttempt(id);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await tester.enterText(draftField(), '第一次没有保存下来的草稿');
    await tester.runAsync(() async {
      await scope!.testing.db.execute('''
        CREATE TRIGGER fail_attempt_update_once BEFORE UPDATE ON attempt
        BEGIN
          SELECT RAISE(ABORT, '模拟草稿保存失败');
        END;
      ''');
    });

    // 输入停顿之后自动保存落库，失败说明出现在草稿下方。
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.textContaining('保存草稿没有完成'), findsOneWidget);

    // 故障解除之后再保存一次：成功之后不能继续顶着上一次的失败说明。
    await tester.runAsync(() async {
      await scope!.testing.db.execute('DROP TRIGGER fail_attempt_update_once;');
    });
    await tester.ensureVisible(find.text('重试保存'));
    await tester.tap(find.text('重试保存'));
    await settle(tester);
    expect(find.textContaining('保存草稿没有完成'), findsNothing);
    expect(find.text('已自动保存'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重新打开学习页仍保持独立重做', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '重做状态要留下');
      final attempt = await scope!.chat.learning.openAttempt(id);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '上一次的答案',
        isCorrect: false,
      );
      await scope!.chat.learning.openAttempt(id, independentRedo: true);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    expect(find.textContaining('上一次的答案'), findsNothing);
    expect(find.text('我的草稿'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('非复习时题卡显示来自讨论入口，点按进入原讨论', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    final (convId, id) = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '关联讨论记录',
      );
      await scope!.testing.conversations.append(
        convId,
        role: MessageRole.user,
        content: '这道题从哪里开始想？',
      );
      final qId = await scope!.chat.learning.capture(
        stem: '关联讨论题目',
        conversationId: convId,
      );
      return (convId, qId);
    }))!;
    await pushLearning(tester, LearningPage(questionId: id));

    expect(find.textContaining('来自讨论：关联讨论记录'), findsOneWidget);
    await tester.tap(find.textContaining('来自讨论：关联讨论记录'));
    await settle(tester);
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      tester.widget<DiscussionPage>(find.byType(DiscussionPage)).conversationId,
      convId,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('学习页不再在题卡下方列出最近讨论，复习时隐藏来源讨论', (tester) async {
    await openApp(tester);
    final id = (await tester.runAsync(() async {
      final result = await scope!.chat.discussion.reply(text: '讨论里的条件概率');
      return scope!.chat.learning.capture(
        stem: '同一条记录里的讨论',
        conversationId: result.userMessage.conversationId,
      );
    }))!;

    await pushLearning(tester, LearningPage(questionId: id));
    expect(find.text('同一条记录里的讨论'), findsOneWidget);
    expect(find.textContaining('来自讨论：'), findsOneWidget);
    expect(find.textContaining('你：讨论里的条件概率'), findsNothing);
    expect(find.textContaining('搭子：'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await pushLearning(tester, LearningPage(questionId: id, reviewMode: true));
    expect(find.textContaining('来自讨论：'), findsNothing);
    expect(find.textContaining('你：讨论里的条件概率'), findsNothing);
    expect(find.textContaining('搭子：'), findsNothing);
    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿自动保存、检查最后一行，确认后落库并可撤销', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '写出条件概率公式');
      final attempt = await scope!.chat.learning.openAttempt(id);
      // 旧界面里的“困难/核对依据”不再单列输入，仍要随草稿读回并随提交保留。
      await scope!.testing.attempts.setUserJudgment(
        attempt.id,
        userBasis: '与标准答案一致',
        feedback: '卡在定义',
      );
      await scope!.chat.learning.saveDraft(
        attemptId: attempt.id,
        draftText: '',
        solutionNote: '旧思路',
      );
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    expect(find.text('我的草稿'), findsOneWidget);
    expect(find.text('在这里写步骤，可以随时离开，草稿会留着'), findsOneWidget);

    await tester.enterText(draftField(), '先写出 P(A|B)=P(AB)/P(B)');
    await tester.pump();
    expect(find.text('保存中…'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    final draft = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(draft.draftText, '先写出 P(A|B)=P(AB)/P(B)');
    expect(draft.solutionNote, '旧思路');
    expect(draft.submitted, isFalse);

    // 检查这一步只检查草稿最后一行，并在面板里写明行号。
    await tester.enterText(draftField(), '先写出 P(A|B)=P(AB)/P(B)\n=P(A)');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-check-button')));
    await settle(tester);
    expect(find.text('检查第 2 行'), findsOneWidget);
    expect(find.text('=P(A)'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('confirm-check-line')));
    await settle(tester);
    // 没有登录时这次检查不会生成正文，草稿已保存且没有落成提交。
    expect(find.textContaining('这次没有生成回答', findRichText: true), findsWidgets);
    final checked = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(checked.openAttempt!.submitted, isFalse);
    expect(checked.openAttempt!.draftText, '先写出 P(A|B)=P(AB)/P(B)\n=P(A)');

    // 点提交作答先进入订正视图：无模型时没有批改段，自评不预选。
    await tester.tap(find.byKey(const ValueKey('learning-submit-button')));
    await waitFor(tester, find.text('这次没有模型批改，自评和对照参考解法照常可用。'));
    await settle(tester);
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.text('这次没有模型批改，自评和对照参考解法照常可用。'), findsOneWidget);
    expect(find.text('选一项，或者直接确认、保持原档。'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('learning-confirm-button')),
      findsOneWidget,
    );
    final beforeConfirm = await tester.runAsync(
      () => scope!.testing.attempts.byId(draft.id),
    );
    expect(beforeConfirm!.submitted, isFalse);

    // 自评后确认才落库。
    await tester.tap(find.text('做错了'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitFor(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final submitted = (await tester.runAsync(
      () => scope!.testing.attempts.byId(draft.id),
    ))!;
    expect(submitted.submitted, isTrue);
    expect(submitted.answerText, '先写出 P(A|B)=P(AB)/P(B)\n=P(A)');
    expect(submitted.isCorrect, isFalse);
    expect(submitted.feedback, '卡在定义');
    expect(submitted.userBasis, '与标准答案一致');
    expect(submitted.solutionNote, '旧思路');
    expect(
      (await tester.runAsync(
        () => scope!.chat.learning.loadQuestion(questionId),
      ))!.openAttempt,
      isNull,
    );
    // 确认之后仍停在订正视图，不跳回“草稿为空”；底部出现回执条与“完成”。
    expect(find.text('我的作答'), findsOneWidget);
    expect(find.textContaining('先写出 P(A|B)=P(AB)/P(B)'), findsWidgets);
    expect(find.byKey(const ValueKey('learning-receipt')), findsOneWidget);
    expect(find.text('已更新掌握度与复习日期'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);

    // 撤销：本次提交撤回，订正表单与开放草稿回来。
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitFor(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('learning-confirm-button')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('learning-receipt')), findsNothing);
    expect(find.text('我的作答'), findsOneWidget);
    final undone = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!;
    expect(undone.openAttempt, isNotNull);
    expect(undone.openAttempt!.submitted, isFalse);
    expect(undone.openAttempt!.draftText, '先写出 P(A|B)=P(AB)/P(B)\n=P(A)');
    expect(undone.question.mastery, QuestionMastery.unmastered);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续点开始作答只建立一份草稿', (tester) async {
    await openApp(tester);
    final id = (await tester.runAsync(() async {
      final result = await scope!.chat.discussion.reply(text: '第 8 题求条件概率');
      return result.userMessage.conversationId;
    }))!;
    await pushLearning(tester, DiscussionPage(conversationId: id));

    // 纯文字讨论在消息流末尾给一张占位题目卡，按钮是“去作答”。
    final button = find.text('去作答').last;
    await tester.ensureVisible(button);
    await tester.pumpAndSettle();
    await tester.tap(button);
    await tester.tap(button);
    await settle(tester);

    expect(find.byType(LearningPage), findsOneWidget);
    final questions = await tester.runAsync(
      () => scope!.testing.questions.ofConversation(id),
    );
    final attempts = await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questions!.single.id),
    );
    expect(attempts, hasLength(1));
    expect(attempts!.single.submitted, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录页显示题目与掌握度', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '记录摘要');
      final attempt = await scope!.chat.learning.openAttempt(id);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '设 P(A|B)=P(AB)/P(B)',
        isCorrect: true,
      );
      await scope!.testing.attempts.setModelAssessment(
        attempt.id,
        result: AttemptModelResult.correct,
        modelBasis: '对照材料第 2 页',
        feedback: '步骤完整，结论正确',
      );
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await preview(tester, 'records');

    expect(find.text('记录摘要'), findsOneWidget);
    // 学习库的题目行只保留题干、标签、目标、下次复习与掌握度四格。
    expect(find.textContaining('基本掌握'), findsOneWidget);
    expect(find.textContaining('作答：设 P(A|B)'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录默认打开学习页，复查入口直接进入独立重做', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '记录复查题目');
      final attempt = await scope!.chat.learning.openAttempt(id);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '上次写下的答案',
        isCorrect: true,
      );
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.text('记录复查题目').first);
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('我的草稿'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    // 新学习库在题目行上长按给动作；“先不看上次”从长按菜单进入。
    await tester.longPress(find.text('记录复查题目'));
    await tester.pumpAndSettle();
    expect(find.text('重做（先不看上次）'), findsOneWidget);
    await tester.tap(find.text('重做（先不看上次）'));
    final learningScroll = find.descendant(
      of: find.byType(LearningPage),
      matching: find.byType(Scrollable),
    );
    for (var i = 0; i < 60 && learningScroll.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.textContaining('参考解法、历次作答和来源讨论已隐藏'), findsOneWidget);
    expect(find.textContaining('上次写下的答案'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('记录里可以清空一条记录，消息删除且独立题目保留', (tester) async {
    await openApp(tester);
    await tester.runAsync(() => scope!.chat.learning.capture(stem: '保留的题目'));
    final conversationId = (await tester.runAsync(
      () => scope!.chat.discussion.createConversation(title: '要清空的记录'),
    ))!;
    await tester.runAsync(() async {
      await scope!.testing.conversations.append(
        conversationId,
        role: MessageRole.user,
        content: '这条记录会被清空',
      );
    });
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    await tester.tap(find.text(recordsTabDiscussions));
    await settle(tester);
    expect(find.text('要清空的记录'), findsOneWidget);

    await tester.longPress(find.text('要清空的记录'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    await tester.tap(find.text('清空'));
    await settle(tester);

    expect(find.text('要清空的记录'), findsNothing);
    final conversations = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(
      conversations!.any((record) => record.id == conversationId),
      isFalse,
    );
    final rows = await tester.runAsync(() => scope!.testing.questions.list());
    expect(rows!.single.stem, '保留的题目');
    expect(tester.takeException(), isNull);
  });

  testWidgets('切到后台时自动保存学习页未提交草稿', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '切应用后继续的题目'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: id));

    await tester.enterText(draftField(), '还没提交的答案草稿');
    await tester.tap(find.byKey(const ValueKey('learning-notes-toggle')));
    await settle(tester);
    final fields = find.descendant(
      of: find.byType(LearningPage),
      matching: editableFields(),
    );
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(1), '还没提交的思路草稿');
    await tester.pump();

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await settle(tester);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await settle(tester);

    final saved = await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    );
    expect(saved!.single.draftText, '还没提交的答案草稿');
    expect(saved.single.solutionNote, '还没提交的思路草稿');
    expect(saved.single.submitted, isFalse);
    expect(tester.takeException(), isNull);
  });
}
