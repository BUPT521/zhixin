import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/features/discussion_page.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 回答停在半途的模型替身：用例在用户消息落库之后退出页面，再放行回答。
class _BlockingAi implements BuddyAi {
  final entered = Completer<void>();
  final release = Completer<void>();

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
    if (!entered.isCompleted) entered.complete();
    await release.future;
    return const BuddyReply(text: '收到图片');
  }
}

/// 取图临时副本的生命周期：发送成功后即使页面已经退出也要删掉；发送没有
/// 成功时保留，用户还能在原页面重试（§4 P1）。
void main() {
  registerWorkspaceTests();

  setUp(() {
    useFakeSecureStorage();
  });

  testWidgets('图片无需补字即可发送，发送成功后立即退出讨论仍删除取图临时副本', (tester) async {
    final ai = _BlockingAi();
    await openApp(tester, ai: ai, size: const Size(390, 1000));

    final tempFile = File(p.join(directory.path, 'shot-cleanup.jpg'));
    await tester.runAsync(() async {
      await tempFile.writeAsBytes(
        img.encodeJpg(img.Image(width: 8, height: 8)),
      );
    });

    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => DiscussionPage(
            startNew: true,
            initialImages: [XFile(tempFile.path)],
            autoSend: false,
          ),
        ),
      ),
    );
    await waitFor(tester, find.bySemanticsLabel('发送'));
    await tester.pumpAndSettle();

    expect(find.text('可直接发图，也可补充说明'), findsOneWidget);
    expect(ai.entered.isCompleted, isFalse);
    await tester.tap(find.bySemanticsLabel('发送'));
    await tester.pump();

    // 用户消息落库、回答停在半途：此时临时副本还在，页面也还没有退出。
    for (var round = 0; round < 800 && !ai.entered.isCompleted; round++) {
      await advanceAsync(
        tester,
        scope!.testing.gate,
        const Duration(milliseconds: 20),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(ai.entered.isCompleted, isTrue, reason: '问题应当先写进记录再请求回答');
    expect(await tester.runAsync(tempFile.exists), isTrue);
    final message = await tester.runAsync(() async {
      final record = (await scope!.chat.discussion.records()).single;
      return (await scope!.testing.conversations.messages(record.id)).single;
    });
    expect(message!.content, isEmpty);
    expect(message.imageHashes, hasLength(1));

    // 发送成功之后马上退出页面，清理不能依赖页面是否还挂着。
    navigator.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(DiscussionPage), findsNothing);

    ai.release.complete();
    var exists = true;
    for (var round = 0; round < 200 && exists; round++) {
      await tester.pump(const Duration(milliseconds: 10));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      exists = await tester.runAsync(tempFile.exists) ?? true;
    }
    expect(exists, isFalse, reason: '发送成功后临时副本应被删除');
  });
}
