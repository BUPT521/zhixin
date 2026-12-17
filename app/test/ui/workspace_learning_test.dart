import 'package:forui/forui.dart' as forui;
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

import '../support/fake_server.dart';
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
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: id)),
    );
    await settle(tester);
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
      final id = await scope!.chat.learning.capture(stem: '独立重做界面');
      final attempt = await scope!.chat.learning.openAttempt(id);
      await scope!.chat.learning.submit(
        attemptId: attempt.id,
        answerText: '旧的答案',
        isCorrect: true,
      );
      return id;
    }))!;
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LearningPage(questionId: questionId),
      ),
    );
    await settle(tester);

    await tester.scrollUntilVisible(
      find.text('复查（先不看上次）'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('复查（先不看上次）'));
    await settle(tester);

    await tester.scrollUntilVisible(
      find.textContaining('独立重做：'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(LearningPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.textContaining('独立重做：'), findsOneWidget);
    expect(find.text('作答草稿'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保存知识点标签后关闭对话框，不再使用已释放的输入控制器', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '标签回归题目'),
    ))!;
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LearningPage(questionId: questionId),
      ),
    );
    await settle(tester);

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
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LearningPage(questionId: questionId),
      ),
    );
    await settle(tester);

    PopScope<dynamic> popScope() => tester.widget<PopScope<dynamic>>(
      find.descendant(
        of: find.byType(LearningPage),
        matching: find.byWidgetPredicate((w) => w is PopScope),
      ),
    );
    expect(popScope().canPop, isTrue);

    await tester.enterText(
      find.descendant(
        of: find.ancestor(
          of: find.text('答案或关键步骤'),
          matching: find.byType(forui.FTextField),
        ),
        matching: editableFields(),
      ),
      '还没保存下来的草稿',
    );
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
    expect(find.textContaining('保存草稿'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿保存失败后再次保存成功，失败说明随之收起', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(() async {
      final id = await scope!.chat.learning.capture(stem: '保存失败后再成功');
      await scope!.chat.learning.openAttempt(id);
      return id;
    }))!;
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LearningPage(questionId: questionId),
      ),
    );
    await settle(tester);

    await tester.enterText(
      find.descendant(
        of: find.ancestor(
          of: find.text('答案或关键步骤'),
          matching: find.byType(forui.FTextField),
        ),
        matching: editableFields(),
      ),
      '第一次没有保存下来的草稿',
    );
    await tester.runAsync(() async {
      await scope!.testing.db.execute('''
        CREATE TRIGGER fail_attempt_update_once BEFORE UPDATE ON attempt
        BEGIN
          SELECT RAISE(ABORT, '模拟草稿保存失败');
        END;
      ''');
    });

    await tester.ensureVisible(find.text('保存草稿'));
    await tester.tap(find.text('保存草稿'));
    await settle(tester);
    expect(find.textContaining('保存草稿没有完成'), findsOneWidget);

    // 故障解除之后再保存一次：成功之后不能继续顶着上一次的失败说明。
    await tester.runAsync(() async {
      await scope!.testing.db.execute('DROP TRIGGER fail_attempt_update_once;');
    });
    await tester.ensureVisible(find.text('保存草稿'));
    await tester.tap(find.text('保存草稿'));
    await settle(tester);
    expect(find.textContaining('保存草稿没有完成'), findsNothing);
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
    await tester.pumpAndSettle();
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => LearningPage(questionId: questionId),
      ),
    );
    await settle(tester);

    await tester.scrollUntilVisible(
      find.textContaining('独立重做：'),
      300,
      scrollable: find
          .descendant(
            of: find.byType(LearningPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    expect(find.textContaining('独立重做：'), findsOneWidget);
    expect(find.text('上一次的答案'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('学习页显示最近关联讨论，可打开完整讨论', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    final id = (await tester.runAsync(() async {
      final convId = await scope!.chat.discussion.createConversation(
        title: '关联讨论记录',
      );
      final qId = await scope!.chat.learning.capture(
        stem: '关联讨论题目',
        conversationId: convId,
      );
      for (var index = 0; index < 3; index++) {
        await scope!.chat.learning.help(questionId: qId, mode: BuddyMode.hint);
      }
      return qId;
    }))!;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: id)),
    );
    await settle(tester);

    final scroll = find
        .descendant(
          of: find.byType(LearningPage),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('打开完整讨论'),
      300,
      scrollable: scroll,
    );
    expect(find.text('打开完整讨论'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('作答草稿在页面里先保存再检查，提交后清空', (tester) async {
    await openApp(tester, size: const Size(390, 1200));
    final questionId = await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '写出条件概率公式'),
    );
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
    // 独立题目在“题目与掌握度”页签里。
    await tester.tap(find.text(recordsTabQuestions));
    await settle(tester);
    await tester.tap(find.text('写出条件概率公式'));
    await settle(tester);
    expect(find.byType(LearningPage), findsOneWidget);
    expect(find.text('作答草稿'), findsOneWidget);

    final page = find.byType(LearningPage);
    await tester.enterText(
      find.descendant(of: page, matching: editableFields()).first,
      '先写出 P(A|B)=P(AB)/P(B)',
    );
    await tester.tap(find.text('做错了'));
    await tester.pump();
    await tester.tap(find.text('补充依据（可选）'));
    await settle(tester);
    final fields = find.descendant(of: page, matching: editableFields());
    await tester.ensureVisible(fields.at(2));
    await tester.enterText(fields.at(2), '卡在定义');
    await tester.ensureVisible(fields.at(3));
    await tester.enterText(fields.at(3), '与标准答案一致');

    // 点检查时先把整份草稿写进未提交尝试，回答再读这一份。
    await tester.ensureVisible(find.text('检查'));
    await tester.tap(find.text('检查').hitTestable());
    // 没有登录时这次检查不会生成正文，等失败说明出现。
    for (var i = 0; i < 80; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      final result = find.textContaining('这次没有生成回答', findRichText: true);
      final busy = find.byType(forui.FProgress).evaluate().isNotEmpty;
      if (result.evaluate().isNotEmpty && !busy) break;
    }
    await settle(tester);
    expect(find.textContaining('这次没有生成回答', findRichText: true), findsWidgets);

    final draft = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId!),
    ))!.openAttempt!;
    expect(draft.draftText, '先写出 P(A|B)=P(AB)/P(B)');
    expect(draft.redoOfAttemptId, isNull);
    expect(draft.hintUsed, isFalse);
    expect(draft.submitted, isFalse);

    // 提交直接使用页面上的草稿，不再经过提交弹窗；提交后编辑区清空。
    await tester.ensureVisible(find.text('提交作答'));
    await tester.tap(find.text('提交作答').hitTestable());
    await settle(tester);
    expect(find.text('记下这次作答'), findsNothing);
    final submitted = await tester.runAsync(
      () => scope!.testing.attempts.byId(draft.id),
    );
    expect(submitted!.submitted, isTrue);
    expect(submitted.answerText, '先写出 P(A|B)=P(AB)/P(B)');
    expect(submitted.isCorrect, isFalse);
    expect(submitted.hintUsed, isFalse);
    expect(submitted.feedback, '卡在定义');
    expect(
      (await tester.runAsync(
        () => scope!.chat.learning.loadQuestion(questionId!),
      ))!.openAttempt,
      isNull,
    );
    final cleared = tester
        .widget<EditableText>(
          find.descendant(of: page, matching: editableFields()).first,
        )
        .controller
        .text;
    expect(cleared, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连续点开始作答只建立一份草稿', (tester) async {
    await openApp(tester);
    final id = (await tester.runAsync(() async {
      final result = await scope!.chat.discussion.reply(text: '第 8 题求条件概率');
      return result.userMessage.conversationId;
    }))!;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => DiscussionPage(conversationId: id),
      ),
    );
    await settle(tester);

    final button = find.text('开始作答');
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

  testWidgets('记录页显示最近一次作答与模型判断', (tester) async {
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
    expect(find.textContaining('作答：设 P(A|B)'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('学习页把最近讨论与作答放在同一条记录里', (tester) async {
    await openApp(tester);
    final id = (await tester.runAsync(() async {
      final result = await scope!.chat.discussion.reply(text: '讨论里的条件概率');
      return scope!.chat.learning.capture(
        stem: '同一条记录里的讨论',
        conversationId: result.userMessage.conversationId,
      );
    }))!;
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: id)),
    );
    await settle(tester);

    final scroll = find
        .descendant(
          of: find.byType(LearningPage),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('同一条记录里的讨论'),
      300,
      scrollable: scroll,
    );
    expect(find.text('同一条记录里的讨论'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('你：讨论里的条件概率'),
      200,
      scrollable: scroll,
    );
    expect(find.textContaining('你：讨论里的条件概率'), findsOneWidget);
    // 标题进入视口时，惰性列表可能还没有构建最后一条消息。
    await tester.scrollUntilVisible(
      find.textContaining('搭子：'),
      200,
      scrollable: scroll,
    );
    expect(find.textContaining('搭子：'), findsOneWidget);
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
    expect(find.text('作答草稿'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await tester.tap(find.byIcon(FLucideIcons.ellipsis).first);
    await settle(tester);
    await tester.tap(find.text('复查（先不看上次）'));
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
    await tester.scrollUntilVisible(
      find.textContaining('独立重做：'),
      300,
      scrollable: learningScroll.first,
    );
    expect(find.textContaining('独立重做：'), findsOneWidget);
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
    expect(find.text('要清空的记录'), findsOneWidget);

    await tester.tap(find.byIcon(FLucideIcons.ellipsis).first);
    await settle(tester);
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
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: id)),
    );
    await settle(tester);

    final fields = find.descendant(
      of: find.byType(LearningPage),
      matching: editableFields(),
    );
    await tester.enterText(fields.at(0), '还没提交的答案草稿');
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
