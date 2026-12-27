import 'package:forui/forui.dart' as forui;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' show MaterialPageRoute;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/design/zhixin_menu.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

typedef QuizTestReply = BuddyReply Function(BuddyContext context, int call);

/// 按上下文与调用次序回答的模型替身。
class QuizTestAi implements BuddyAi {
  QuizTestAi(this.reply);

  final QuizTestReply reply;
  final contexts = <BuddyContext>[];
  final sentImages = <List<LlmImage>>[];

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
    sentImages.add(images);
    return reply(context, contexts.length - 1);
  }
}

Future<void> pushLearning(WidgetTester tester, LearningPage page) async {
  final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
  navigator.push(MaterialPageRoute<void>(builder: (_) => page));
  await settle(tester);
}

/// 账号已登录时模型才算可用；批改相关用例先走一遍注册，模型才由替身接管。
Future<void> loginForModel(WidgetTester tester) async {
  await tester.runAsync(() async {
    final account = scope!.accountServices.account;
    await account.setServerBaseUrl('http://server.test');
    await account.register(
      identifier: 'quiz@example.test',
      password: 'password123',
      code: '123456',
    );
    expect(await scope!.modelReady(), isTrue);
  });
}

Finder draftField() => find
    .descendant(of: find.byType(LearningPage), matching: editableFields())
    .first;

Finder draftText() => find.descendant(
  of: find.byKey(const ValueKey('learning-answer-draft')),
  matching: find.byType(EditableText),
);

/// 直接读题目行；用例只关心写入之后的结果，避免逐处处理可空类型。
Future<Question> readQuestion(WidgetTester tester, String questionId) async {
  final loaded = await tester.runAsync(
    () => scope!.testing.questions.byId(questionId),
  );
  return loaded!;
}

/// 更多菜单里的一个菜单项；页面上的同名按钮不算。
Finder menuItem(String label) =>
    find.descendant(of: find.byType(ZhixinMenu), matching: find.text(label));

Future<void> openLearningMenu(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(LearningPage),
      matching: find.byIcon(FLucideIcons.ellipsis),
    ),
  );
  await settle(tester);
}

Future<void> tapVisible(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// 等界面出现目标控件：批改、确认与撤销都有真实异步的落库与重读，单靠
/// settle 的忙态图标可能刚好错过一帧；这里逐帧给真实异步留时间。
Future<void> waitForFinder(
  WidgetTester tester,
  Finder finder, {
  int rounds = 240,
}) async {
  for (var i = 0; i < rounds; i++) {
    if (finder.evaluate().isNotEmpty) return;
    await tester.pump(const Duration(milliseconds: 50));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
  }
}

Future<void> expandAnswer(WidgetTester tester) async {
  await tapVisible(
    tester,
    find.byKey(const ValueKey('learning-answer-toggle')),
  );
}

/// 等登录状态读回后再按明确的按钮，避免手动订正与请求模型混用。
Future<void> reviewAnswer(WidgetTester tester, {bool withModel = false}) async {
  final action = find.descendant(
    of: find.byKey(const ValueKey('learning-submit-button')),
    matching: find.text(withModel ? '请 AI 批改' : '手动订正'),
  );
  await waitForFinder(tester, action.hitTestable());
  expect(action.hitTestable(), findsOneWidget);
  await tester.tap(action);
}

/// 提示条上的“撤销”：提示条只留几秒，用例要赶在它收起之前点掉。
Future<void> tapToastUndo(WidgetTester tester) async {
  final toast = find.byType(forui.FToast);
  final undo = find.descendant(of: toast, matching: find.text('撤销'));
  // 提示条从屏幕下方入场，等按钮本身能响应点击后再撤销。
  await waitForFinder(tester, undo.hitTestable());
  expect(undo.hitTestable(), findsOneWidget);
  await tester.tap(undo.hitTestable());
  await settleFrames(tester, scope, rounds: 4);
  await tester.pump(const Duration(milliseconds: 200));
}
