import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/repository/link_repository.dart' show putLink;
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/zhixin_link.dart';
import 'package:zhixin/ui/features/discussion_message.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/memory_page.dart';
import 'package:zhixin/ui/features/memory_search_panel.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  Future<void> openMemoryPage(WidgetTester tester) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const MemoryPage()),
      ),
    );
    await settle(tester);
  }

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await settle(tester);
  }

  testWidgets('记忆可点正文编辑，也可分别查证自己的原话、搭子的解释和材料原页', (tester) async {
    await openApp(tester, size: const Size(390, 1000));
    const memory = '讨论独立性时要看事件的概率。';
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final conversation = await data.conversations.create(title: '条件概率');
      final question = await data.conversations.append(
        conversation,
        role: MessageRole.user,
        content: '两个事件互斥就不独立吗？',
      );
      final reply = await data.conversations.append(
        conversation,
        role: MessageRole.assistant,
        content: '要先看事件概率是否为零。',
      );
      final material = await data.materials.create(title: '第二讲讲义');
      await data.materials.addPage(
        materialId: material,
        pageNo: 1,
        content: '目录。',
      );
      final page = await data.materials.addPage(
        materialId: material,
        pageNo: 2,
        content: '原件里对独立事件的定义。',
      );
      final id = await data.memories.create(
        content: memory,
        link: ZhixinLink.conversation(conversation, messageId: question.id),
      );
      await scope!.memory.edit.transactions.run((txn) async {
        await putLink(txn, 'origin', 'memory', id, 'message', reply.id);
        await putLink(txn, 'origin', 'memory', id, 'material_page', page);
      });
      return (question: question.id, reply: reply.id, material: material);
    }))!;
    await openMemoryPage(tester);
    final user = find.textContaining('你的原话 · ');
    final assistant = find.textContaining('搭子的回答 · ');
    final page = find.text('第二讲讲义 · 第 2 页');
    await waitFor(tester, user);
    expect(assistant, findsOneWidget);
    expect(page, findsOneWidget);
    await preview(tester, 'recall-memory-sources');
    await tester.tap(find.text(memory));
    await waitFor(tester, find.text('修改记忆'));
    await tester.tap(find.text('取消').last);
    await settle(tester);

    Future<void> verifyMessage(Finder link, String id) async {
      await tester.tap(link);
      await waitFor(
        tester,
        find.byWidgetPredicate(
          (w) => w is DiscussionMessage && w.highlighted && w.message.id == id,
        ),
      );
      expect(find.text('修改记忆'), findsNothing);
      await back(tester);
    }

    await verifyMessage(user, seed.question);
    await tester.tap(find.byIcon(FLucideIcons.search));
    await waitFor(tester, find.byType(MemorySearchPanel));
    await waitFor(tester, assistant);
    await settle(tester);
    await verifyMessage(assistant, seed.reply);

    await tester.tap(page);
    await waitFor(
      tester,
      find.textContaining('原件里对独立事件的定义', findRichText: true),
    );
    expect(
      tester
          .widget<MaterialDetailPage>(find.byType(MaterialDetailPage))
          .pageFrom,
      2,
    );
    await back(tester);
    await tester.runAsync(() => scope!.testing.materials.delete(seed.material));
    await waitFor(tester, find.text('来源已删除'));
    expect(page, findsNothing);
    expect(user, findsOneWidget);
    expect(assistant, findsOneWidget);
    await tester.runAsync(
      () => scope!.testing.materials.restore(seed.material),
    );
    await waitFor(tester, page);
    await tester.runAsync(
      () => scope!.testing.conversations.deleteMessage(seed.question),
    );
    await waitFor(tester, find.text('来源已删除'));
    expect(user, findsNothing);
    expect(find.textContaining('两个事件互斥'), findsNothing);
    expect(assistant, findsOneWidget);
    expect(find.text(memory), findsOneWidget);
  });

  testWidgets('作答来源打开指定的历史提交，返回或看原题都不覆盖当前草稿', (tester) async {
    await openApp(tester);
    final seed = (await tester.runAsync(() async {
      final data = scope!.testing;
      final question = await data.questions.create(stem: '计算矩阵的秩');
      final first = await data.attempts.ensureOpen(question);
      await data.attempts.submit(
        first.id,
        answerText: '第一次作答只有两行。',
        isCorrect: false,
      );
      final second = await data.attempts.ensureOpen(question);
      await data.attempts.submit(
        second.id,
        answerText: '后来补全了第三行。',
        isCorrect: true,
      );
      final draft = await data.attempts.ensureOpen(
        question,
        draftText: '新的推导还没完成。',
      );
      final memory = await data.memories.create(
        content: '行变换时保留每一步。',
        link: ZhixinLink(kind: ZhixinLinkKind.attempt, id: first.id),
      );
      await scope!.memory.edit.transactions.run(
        (txn) => putLink(txn, 'origin', 'memory', memory, 'question', question),
      );
      return (id: question, draft: draft.id);
    }))!;
    await openMemoryPage(tester);
    final attempt = find.textContaining('作答 · ');
    await waitFor(tester, attempt);
    expect(find.text('题目 · 计算矩阵的秩'), findsOneWidget);
    await tester.tap(attempt);
    await waitFor(tester, find.text('第一次作答只有两行。'));
    await settle(tester);
    expect(find.text('当时的判断 · 有误'), findsOneWidget);
    expect(find.text('后来补全了第三行。'), findsNothing);
    expect(find.text('新的推导还没完成。'), findsNothing);
    await preview(tester, 'recall-memory-attempt');
    await tester.tap(find.text('查看原题'));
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
    expect(draft?.answerText, '新的推导还没完成。');
  });
}
