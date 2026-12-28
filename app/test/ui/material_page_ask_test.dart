import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/ui/features/discussion_message.dart' show CitationStrip;
import 'package:zhixin/domain/models/result.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_composer.dart';
import 'package:zhixin/ui/design/zhixin_icon_button.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/learning_page.dart';
import 'package:zhixin/ui/features/material_page_widgets.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/source_panes.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart' show waitFor, waitForGone;
import 'workspace_support.dart';

/// 记下每次回答请求拿到的上下文，用来确认“就这一页提问”把当前页传给了回答。
class CapturingAi implements BuddyAi {
  final List<BuddyContext> contexts = [];
  bool citePage = false;

  @override
  Future<Result<LlmConfig?>> config() async => const Success(null);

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
    const answer = '针对这一页的回答。';
    onText?.call(answer);
    final page = context.materialPage;
    if (citePage && page != null) {
      return BuddyReply(
        text: answer,
        citations: [
          CitationDraft(
            materialId: page.materialId,
            pageNo: page.pageNo,
            quote: '泰勒公式',
          ),
        ],
      );
    }
    return const BuddyReply(text: answer);
  }
}

void main() {
  registerWorkspaceTests();

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 480,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> openApp(
    WidgetTester tester, {
    Size size = const Size(390, 900),
    BuddyAi? ai,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(ZhixinApp(ai: ai));
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await settle(tester);
  }

  /// 建一份三页的《高等数学讲义》，第三页正文含被引文字。
  Future<String> seedMaterial(WidgetTester tester) async {
    late String materialId;
    await tester.runAsync(() async {
      final material = scope!.library.material;
      materialId = await material.create(title: '高等数学讲义');
      await material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '第一页正文：若函数在含 x₀ 的开区间内具有直到 n+1 阶的导数。',
        label: '3.1 导数',
      );
      await material.addPage(
        materialId: materialId,
        pageNo: 2,
        content: '第二页正文：泰勒公式把函数展开为多项式与余项之和。',
        label: '3.2 泰勒公式',
      );
      await material.addPage(
        materialId: materialId,
        pageNo: 3,
        content: '第三页正文：其中余项称为拉格朗日型余项，这里讨论它的余项公式。',
        label: '3.3 余项',
      );
    });
    return materialId;
  }

  Future<void> pushMaterial(
    WidgetTester tester,
    String materialId, {
    int? pageFrom,
    int? pageTo,
    String? stepTitle,
    String? citationQuote,
    bool? citationVerified,
  }) async {
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => MaterialDetailPage(
          materialId: materialId,
          pageFrom: pageFrom,
          pageTo: pageTo,
          stepTitle: stepTitle,
          citationQuote: citationQuote,
          citationVerified: citationVerified,
        ),
      ),
    );
    await settle(tester);
  }

  Future<int?> readPage(WidgetTester tester, String materialId) async {
    final material = await tester.runAsync(
      () => scope!.library.material.byId(materialId),
    );
    return material?.lastReadPage;
  }

  Future<void> waitForReadPage(
    WidgetTester tester,
    String materialId,
    int expected,
  ) async {
    for (var round = 0; round < 80; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (await readPage(tester, materialId) == expected) return;
    }
    fail('等待 last_read_page=$expected 超时');
  }

  testWidgets('讨论回答中的引用在左栏定位原文且不替换讨论', (tester) async {
    final ai = CapturingAi()..citePage = true;
    await openApp(tester, size: const Size(1200, 1000), ai: ai);
    final id = await seedMaterial(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(
              startNew: true,
              initialText: '这页讲什么？',
              initialMaterialId: id,
              initialPageNo: 2,
            ),
          ),
        );
    await settle(tester);
    await pumpUntil(tester, find.byType(CitationStrip));
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(3);
    await settle(tester);
    expect(find.text('3 / 3 页'), findsOneWidget);
    await tester.tap(find.byType(CitationStrip));
    await settle(tester);
    await pumpUntil(tester, find.text('2 / 3 页'));
    expect(find.byType(DiscussionPage), findsOneWidget);
    expect(
      find.byKey(const ValueKey('material-citation-status')),
      findsWidgets,
    );
  });

  testWidgets('宽屏讨论翻页后收窄和展开保留草稿与当前原文', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(
              startNew: true,
              autoSend: false,
              initialMaterialId: id,
              initialPageNo: 2,
            ),
          ),
        );
    await settle(tester);
    await pumpUntil(tester, find.text('2 / 3 页'));
    final field = find.byType(EditableText).last;
    await tester.enterText(field, '待发送的问题');
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(3);
    await settle(tester);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 3 页'), findsOneWidget);
    tester.view.physicalSize = const Size(480, 900);
    await settle(tester);
    expect(find.byType(MaterialPageScrubber), findsNothing);
    expect(find.text('待发送的问题'), findsOneWidget);
    tester.view.physicalSize = const Size(1200, 900);
    await settle(tester);
    await pumpUntil(tester, find.text('3 / 3 页'));
    expect(find.text('待发送的问题'), findsOneWidget);
  });

  testWidgets('宽屏题目页点击关联页码后左栏回到原题出处', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    final q = await tester.runAsync(
      () =>
          scope!.chat.learning.capture(stem: '计算余项', materialId: id, pageNo: 2),
    );
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: q!)),
        );
    await settle(tester);
    await pumpUntil(tester, find.text('2 / 3 页'));
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(3);
    await settle(tester);
    expect(find.text('3 / 3 页'), findsOneWidget);
    await tester.tap(find.text('关联材料第 2 页'));
    await settle(tester);
    await pumpUntil(tester, find.text('2 / 3 页'));
  });

  testWidgets('宽屏切换引用与改选材料时各自保留未发送的提问', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final first = await seedMaterial(tester);
    final second = await seedMaterial(tester);
    final selection = ValueNotifier(first);
    addTearDown(selection.dispose);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => ValueListenableBuilder<String>(
              valueListenable: selection,
              builder: (_, id, _) => SourcePanes(
                materialId: id,
                page: 1,
                child: const SizedBox.shrink(),
              ),
            ),
          ),
        );
    await settle(tester);
    await pumpUntil(tester, find.text('1 / 3 页'));
    TextEditingController draft() => tester
        .widget<MaterialDetailPage>(find.byType(MaterialDetailPage))
        .draft!
        .input;
    final panes = tester.state<SourcePanesState>(find.byType(SourcePanes));
    draft().text = '第一份材料的问题';
    expect(panes.locate(second, 2), isTrue);
    await settle(tester);
    expect(draft().text, isEmpty);
    draft().text = '第二份材料的问题';
    selection.value = second;
    await settle(tester);
    expect(draft().text, '第二份材料的问题');
    selection.value = first;
    await settle(tester);
    expect(draft().text, '第一份材料的问题');
    expect(panes.locate(second, 3), isTrue);
    await settle(tester);
    expect(draft().text, '第二份材料的问题');
  });

  testWidgets('同一材料由右侧改选另一页后左栏也定位到新页', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    final page = ValueNotifier<int>(1);
    addTearDown(page.dispose);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => ValueListenableBuilder<int>(
              valueListenable: page,
              builder: (context, value, _) => SourcePanes(
                materialId: id,
                page: value,
                child: const Center(child: Text('右侧题目')),
              ),
            ),
          ),
        );
    await settle(tester);
    await pumpUntil(tester, find.text('1 / 3 页'));
    page.value = 3;
    await settle(tester);
    await pumpUntil(tester, find.text('3 / 3 页'));
  });

  testWidgets('宽屏讨论收窄再展开同时保留两侧草稿与左栏页码', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(
              startNew: true,
              autoSend: false,
              initialMaterialId: id,
              initialPageNo: 2,
            ),
          ),
        );
    await settle(tester);
    await pumpUntil(tester, find.text('2 / 3 页'));
    await tester.enterText(find.byType(EditableText).last, '右侧对话草稿');
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final askField = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(askField, '左侧提问草稿');
    await tester.pump();
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(3);
    await settle(tester);
    expect(find.text('3 / 3 页'), findsOneWidget);
    tester.view.physicalSize = const Size(480, 900);
    await settle(tester);
    expect(find.text('右侧对话草稿'), findsOneWidget);
    expect(find.byKey(const ValueKey('material-ask-panel')), findsNothing);
    tester.view.physicalSize = const Size(1200, 900);
    await settle(tester);
    await pumpUntil(tester, find.text('3 / 3 页'));
    expect(find.text('右侧对话草稿'), findsOneWidget);
    await tester.tap(find.text('继续提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('左侧提问草稿'), findsOneWidget);
  });

  testWidgets('宽屏题目收窄再展开保留作答草稿与左栏页码', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    final q = await tester.runAsync(
      () =>
          scope!.chat.learning.capture(stem: '计算余项', materialId: id, pageNo: 2),
    );
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(builder: (_) => LearningPage(questionId: q!)),
        );
    await settle(tester);
    await pumpUntil(tester, find.text('2 / 3 页'));
    await tester.tap(find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    final draft = find.descendant(
      of: find.byKey(const ValueKey('learning-answer-draft')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(draft, '题目作答草稿');
    await tester.pump();
    tester
        .widget<MaterialPageScrubber>(find.byType(MaterialPageScrubber))
        .onCommitPage(3);
    await settle(tester);
    expect(find.text('3 / 3 页'), findsOneWidget);
    tester.view.physicalSize = const Size(480, 900);
    await settle(tester);
    expect(find.text('题目作答草稿'), findsOneWidget);
    expect(find.byType(MaterialPageScrubber), findsNothing);
    tester.view.physicalSize = const Size(1200, 900);
    await settle(tester);
    await pumpUntil(tester, find.text('3 / 3 页'));
    expect(find.text('题目作答草稿'), findsOneWidget);
  });

  Future<void> openPageQuestions(WidgetTester tester, String id) async {
    await pushMaterial(tester, id, pageFrom: 2);
    await pumpUntil(tester, find.text('2 / 3 页'));
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is ZhixinIconButton && widget.tooltip == '更多',
      ),
    );
    await settle(tester);
    await tester.tap(find.text('本页讨论与题目'));
    await settle(tester);
  }

  testWidgets('只列明确关联到本页的讨论和题目，打开原话并返回原页', (tester) async {
    await openApp(tester);
    final id = await seedMaterial(tester);
    late String original;
    await tester.runAsync(() async {
      final chats = scope!.testing.conversations;
      Future<String> ask(int? page, String text) async {
        final key = await chats.create(materialId: id, pageNo: page);
        await chats.append(key, role: MessageRole.user, content: text);
        return key;
      }

      original = await ask(2, '这里为什么要加余项？');
      await chats.append(
        original,
        role: MessageRole.assistant,
        content: '先看两式的差。',
      );
      await ask(1, '仅关联第一页');
      await ask(null, '仅关联整本讲义');
      await chats.delete(await ask(2, '已删的提问'));
      final moved = await ask(2, '后来换到第三页');
      await chats.setMaterial(moved, materialId: id, pageNo: 3);
      await scope!.chat.learning.capture(
        stem: '计算余项',
        materialId: id,
        pageNo: 2,
      );
    });
    await openPageQuestions(tester, id);
    await pumpUntil(tester, find.text('第 2 页的讨论与题目'));
    expect(find.text('计算余项'), findsOneWidget);
    for (final hidden in ['仅关联第一页', '仅关联整本讲义', '已删的提问', '后来换到第三页']) {
      expect(find.text(hidden), findsNothing);
    }
    await tester.tap(find.text('这里为什么要加余项？'));
    await settle(tester);
    await pumpUntil(tester, find.byType(DiscussionPage));
    final opened = tester.widget<DiscussionPage>(find.byType(DiscussionPage));
    expect(opened.conversationId, original);
    expect(opened.initialMessageId, isNotNull);
    expect(find.text('先看两式的差。', findRichText: true), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('本页只有一道题时直接打开，保留左右双栏', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    final question = await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      await learning.capture(stem: '求导数', materialId: id, pageNo: 1);
      return learning.capture(stem: '计算余项', materialId: id, pageNo: 2);
    });
    await openPageQuestions(tester, id);
    await pumpUntil(tester, find.byType(LearningPage));
    expect(find.text('第 2 页的题目'), findsNothing);
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      question,
    );
    await pumpUntil(tester, find.text('2 / 3 页'));
    expect(find.text('第二页正文：泰勒公式把函数展开为多项式与余项之和。'), findsOneWidget);
  });

  testWidgets('本页题目按实际出处匹配，左栏保留来处，题卡标明求助用的另一页', (tester) async {
    await openApp(tester, size: const Size(1200, 900));
    final id = await seedMaterial(tester);
    final question = await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final materials = scope!.testing.materials;
      final notes = await materials.create(title: '课堂笔记');
      final first = await materials.addPage(
        materialId: notes,
        pageNo: 1,
        content: '新参考页',
      );
      final second = await materials.addPage(
        materialId: notes,
        pageNo: 2,
        content: '其他同号页',
      );
      final wanted = await learning.capture(
        stem: '计算余项',
        materialId: id,
        pageNo: 2,
      );
      await learning.addQuestionMaterialPage(
        wanted,
        materialId: notes,
        pageNo: 1,
        pageId: first,
      );
      final other = await learning.capture(
        stem: '求导数',
        materialId: id,
        pageNo: 1,
      );
      await learning.addQuestionMaterialPage(
        other,
        materialId: notes,
        pageNo: 2,
        pageId: second,
      );
      return wanted;
    });
    await openPageQuestions(tester, id);
    await pumpUntil(tester, find.byType(LearningPage));
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      question,
    );
    await pumpUntil(tester, find.text('2 / 3 页'));
    expect(find.text('第二页正文：泰勒公式把函数展开为多项式与余项之和。'), findsOneWidget);
    expect(find.text('题目求助时参考《课堂笔记》第 1 页'), findsOneWidget);
  });

  testWidgets('本页有多道题时仍可从列表选择', (tester) async {
    await openApp(tester);
    final id = await seedMaterial(tester);
    final question = await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      await learning.capture(stem: '写出泰勒公式', materialId: id, pageNo: 2);
      return learning.capture(stem: '计算余项', materialId: id, pageNo: 2);
    });
    await openPageQuestions(tester, id);
    await pumpUntil(tester, find.text('第 2 页的题目'));
    expect(find.byType(LearningPage), findsNothing);
    expect(find.text('写出泰勒公式'), findsOneWidget);
    await tester.tap(find.text('计算余项'));
    await settle(tester);
    await pumpUntil(tester, find.byType(LearningPage));
    expect(
      tester.widget<LearningPage>(find.byType(LearningPage)).questionId,
      question,
    );
  });

  testWidgets('材料页单页阅读：页首大号页码、17sp/1.75 正文、底部滑条与提问入口', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    await pushMaterial(tester, materialId);

    await pumpUntil(tester, find.text('第一页正文：若函数在含 x₀ 的开区间内具有直到 n+1 阶的导数。'));
    expect(find.byType(MaterialPageHeading), findsOneWidget);
    expect(find.text('1 / 3 页'), findsOneWidget);
    expect(find.byType(MaterialPageScrubber), findsOneWidget);
    expect(find.byKey(const ValueKey('material-page-slider')), findsOneWidget);
    expect(find.text('第 1 页'), findsOneWidget);
    expect(find.text('就这一页提问'), findsOneWidget);
    // 正文 17sp、行高 1.75，不套卡片外框。
    final content = tester.widget<Text>(
      find.byKey(const ValueKey('material-page-content-1')),
    );
    expect(content.style?.fontSize, 17);
    expect(content.style?.height, 1.75);
    expect(find.text('3.1 导数'), findsOneWidget);

    // 打开第 1 页也记一次阅读进度。
    await waitForReadPage(tester, materialId, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('滑条翻页更新页码、正文与 last_read_page，重开回到上次页', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    await pushMaterial(tester, materialId);
    await pumpUntil(tester, find.text('第 1 页'));

    await tester.drag(
      find.byKey(const ValueKey('material-page-slider')),
      const Offset(600, 0),
    );
    await settle(tester);
    expect(find.text('3 / 3 页'), findsOneWidget);
    expect(find.text('第 3 页'), findsOneWidget);
    expect(find.textContaining('拉格朗日型余项'), findsOneWidget);
    await waitForReadPage(tester, materialId, 3);

    // 返回再打开：接着上次读到的第 3 页，不从头开始。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(MaterialDetailPage), findsNothing);
    await pushMaterial(tester, materialId);
    await pumpUntil(tester, find.text('3 / 3 页'));
    expect(find.textContaining('拉格朗日型余项'), findsOneWidget);
    expect(find.text('第 3 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('读屏增减页码逐页翻阅，同步更新正文与阅读进度', (tester) async {
    await openApp(tester);
    final id = await seedMaterial(tester);
    await pushMaterial(tester, id);
    await pumpUntil(tester, find.text('第 1 页'));

    tester.semantics.increase(find.semantics.byValue('第 1 页'));
    await settle(tester);
    expect(find.text('第 2 页'), findsOneWidget);
    expect(find.textContaining('泰勒公式把函数展开'), findsOneWidget);
    await waitForReadPage(tester, id, 2);

    tester.semantics.decrease(find.semantics.byValue('第 2 页'));
    await settle(tester);
    expect(find.text('第 1 页'), findsOneWidget);
    expect(find.textContaining('若函数在含'), findsOneWidget);
    await waitForReadPage(tester, id, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从首页读材料再发问，三处提问框等宽，引用保留页码和书名', (tester) async {
    const size = Size(390, 808);
    await openApp(tester, size: size);

    Future<void> checkFrame() async {
      await pumpUntil(tester, find.text('输入你的问题'));
      await settle(tester);
      final bounds = tester.getRect(find.byType(ComposerFrame).last);
      expect(bounds.left, closeTo(QuestionComposer.horizontalInset, .1));
      expect(
        size.width - bounds.right,
        closeTo(QuestionComposer.horizontalInset, .1),
      );
    }

    await checkFrame();
    final id = await seedMaterial(tester);
    await pushMaterial(tester, id);
    await pumpUntil(tester, find.text('就这一页提问'));
    await tester.tap(find.text('就这一页提问'));
    await checkFrame();
    final source = tester
        .widget<ComposerPageLabel>(find.byType(ComposerPageLabel).last)
        .source;
    await tester.enterText(find.byType(EditableText).last, '这一步是怎样得到的？');
    await tester.pumpAndSettle();
    await tester.tap(find.bySemanticsLabel('发送').last);
    await pumpUntil(tester, find.text('登录后继续使用'));
    await checkFrame();
    expect(
      tester
          .widget<ComposerPageLabel>(find.byType(ComposerPageLabel).last)
          .source,
      source,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('单页材料没有空滑条，展开提问后让出整个底栏，收起能续写', (tester) async {
    await openApp(tester);
    final id = await tester.runAsync(() async {
      final material = scope!.library.material;
      final id = await material.create(title: '单页材料');
      await material.addPage(materialId: id, pageNo: 1, content: '短文正文');
      return id;
    });
    await pushMaterial(tester, id!);
    await pumpUntil(tester, find.text('短文正文'));
    expect(find.byKey(const ValueKey('material-page-slider')), findsNothing);
    final bar = tester.getRect(find.byType(MaterialPageScrubber));
    final button = tester.getRect(
      find.byKey(const ValueKey('material-ask-button')),
    );
    expect(bar.right - button.right, lessThanOrEqualTo(20));
    await tester.tap(find.text('就这一页提问'));
    await settle(tester);
    expect(find.byType(MaterialPageScrubber), findsNothing);
    final field = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '草稿内容');
    await tester.tap(find.text('收起'));
    await settle(tester);
    await tester.tap(find.text('继续提问'));
    await settle(tester);
    expect(tester.widget<EditableText>(field).controller.text, '草稿内容');
  });

  testWidgets('就这一页提问在本页下方展开输入条并聚焦，翻页后上下文跟着更新', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    await pushMaterial(tester, materialId);
    await pumpUntil(tester, find.text('第 1 页'));

    expect(find.byKey(const ValueKey('material-ask-panel')), findsNothing);
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    // 没有跳去别的页，也没有用系统弹窗：输入条就在本页下方。
    expect(find.byType(MaterialDetailPage), findsOneWidget);
    expect(find.byKey(const ValueKey('material-ask-panel')), findsOneWidget);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 1 页'), findsOneWidget);
    expect(find.text('1 / 3 页'), findsOneWidget);
    final askField = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    expect(askField, findsOneWidget);
    expect(tester.widget<EditableText>(askField).focusNode.hasFocus, isTrue);
    expect(find.text('收起'), findsOneWidget);

    // 输入条展开期间翻到第 3 页：上下文行改成第 3 页，草稿保留。
    expect(find.text('就这一页提问'), findsNothing);
    await tester.enterText(askField, '拉格朗日余项里的 ξ 怎么取？');
    await tester.pump();
    await tester.drag(
      find.byKey(const ValueKey('material-page-slider')),
      const Offset(600, 0),
    );
    await settle(tester);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 3 页'), findsOneWidget);
    expect(find.text('拉格朗日余项里的 ξ 怎么取？'), findsOneWidget);
    expect(find.text('3 / 3 页'), findsOneWidget);

    // 收起保留草稿，再次展开仍是同一段话。
    await tester.tap(find.text('收起'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('material-ask-panel')), findsNothing);
    await tester.tap(find.text('继续提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.text('拉格朗日余项里的 ξ 怎么取？'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('连点页内发送只开一条讨论，首问和追问都带当前材料页，返回仍在原页', (tester) async {
    final ai = CapturingAi();
    await openApp(tester, size: const Size(390, 1400), ai: ai);
    final materialId = await seedMaterial(tester);
    await pushMaterial(tester, materialId);
    await pumpUntil(tester, find.text('第 1 页'));

    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final askField = find.descendant(
      of: find.byKey(const ValueKey('material-ask-panel')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(askField, '拉格朗日余项里的 ξ 到底在哪取？');
    await tester.pump();
    final send = tester.getCenter(find.byIcon(FLucideIcons.arrowUp));
    await tester.tapAt(send);
    await tester.tapAt(send);
    await pumpUntil(tester, find.byType(DiscussionPage));
    await settle(tester);
    expect(find.byType(DiscussionPage, skipOffstage: false), findsOneWidget);

    // 首条消息与新讨论都带着当前材料页：回答取到第 1 页。
    expect(find.text('拉格朗日余项里的 ξ 到底在哪取？'), findsWidgets);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 1 页'), findsOneWidget);
    for (var round = 0; round < 100 && ai.contexts.isEmpty; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    expect(ai.contexts, hasLength(1));
    expect(ai.contexts.first.material?.id, materialId);
    expect(ai.contexts.first.materialPage?.pageNo, 1);

    final records = await tester.runAsync(
      () => scope!.chat.discussion.records(),
    );
    expect(records, hasLength(1));
    final record = records!.first;
    expect(record.materialId, materialId);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.history(record.id)),
      isNotEmpty,
    );

    // 请求已经到达模型时，回答可能还在写入。等正文显示且本轮结束后再追问。
    await waitFor(tester, find.textContaining('针对这一页的回答', findRichText: true));
    await waitForGone(tester, find.bySemanticsLabel('停止生成'));
    // 已有讨论里继续问：当前页仍传给回答。
    final composer = find.descendant(
      of: find.byType(DiscussionPage),
      matching: find.byWidgetPredicate(
        (widget) => widget is EditableText && !widget.readOnly,
      ),
    );
    await tester.enterText(composer.last, '那它的误差怎么估计？');
    await tester.pump();
    await tester.tap(find.bySemanticsLabel('发送'));
    // 输入框也能命中问题文字，等第二次调用确实收到页面再检查。
    for (var round = 0; round < 100 && ai.contexts.length < 2; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    await waitForGone(tester, find.bySemanticsLabel('停止生成'));
    await settle(tester);
    expect(ai.contexts, hasLength(2));
    expect(ai.contexts.last.material?.id, materialId);
    expect(ai.contexts.last.materialPage?.pageNo, 1);

    // 返回材料页：仍停在第 1 页，输入条已清空收起。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.text('1 / 3 页'), findsOneWidget);
    expect(find.byKey(const ValueKey('material-ask-panel')), findsNothing);
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(tester.widget<EditableText>(askField).controller.text, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点页码翻到第 2 页再提问，消息带的是当前第 2 页', (tester) async {
    final ai = CapturingAi();
    await openApp(tester, size: const Size(390, 1400), ai: ai);
    final materialId = await seedMaterial(tester);
    await pushMaterial(tester, materialId, pageFrom: 2, pageTo: 2);

    // 从引用或学习步骤定位到第 2 页。
    await pumpUntil(tester, find.text('2 / 3 页'));
    expect(find.text('第二页正文：泰勒公式把函数展开为多项式与余项之和。'), findsOneWidget);
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 2 页'), findsOneWidget);
    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('material-ask-panel')),
        matching: find.byType(EditableText),
      ),
      '泰勒公式的余项怎么理解？',
    );
    await tester.pump();
    await tester.tap(find.byIcon(FLucideIcons.arrowUp));
    await pumpUntil(tester, find.byType(DiscussionPage));

    for (var round = 0; round < 100 && ai.contexts.isEmpty; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
    }
    expect(ai.contexts, isNotEmpty);
    // 回答在真实异步里落库；等正文出现再收动画，避免边生成边等时被持续动画拖住。
    await pumpUntil(tester, find.textContaining('针对这一页的回答'));
    await settle(tester);
    expect(ai.contexts.first.material?.id, materialId);
    expect(ai.contexts.first.materialPage?.pageNo, 2);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 2 页'), findsOneWidget);

    // 返回后只凭讨论编号重开，不再由材料阅读页提供页码。
    final id = (await tester.runAsync(
      () async => (await scope!.chat.discussion.records()).single.id,
    ))!;
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => DiscussionPage(conversationId: id),
          ),
        );
    await settle(tester);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 2 页'), findsOneWidget);
    await tester.tap(discussionMoreMenu());
    await settle(tester);
    await tester.tap(find.text('查看原文'));
    await settle(tester);
    expect(find.text('高等数学讲义 · 第 2 页'), findsOneWidget);
    expect(find.textContaining('第二页正文'), findsOneWidget);
    expect(find.textContaining('第一页正文'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从引用跳转：页首写原文已核对，被引文字主色浅底加下划线', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    await pushMaterial(
      tester,
      materialId,
      pageFrom: 3,
      pageTo: 3,
      stepTitle: '引用原文',
      citationQuote: '拉格朗日型余项',
      citationVerified: true,
    );
    await pumpUntil(tester, find.text('3 / 3 页'));

    final status = find.byKey(const ValueKey('material-citation-status'));
    expect(status, findsOneWidget);
    final headingStatus = find.descendant(
      of: status,
      matching: find.text('原文已核对'),
    );
    expect(headingStatus, findsOneWidget);
    expect(find.byIcon(FLucideIcons.check), findsOneWidget);
    final colors = tester
        .element(find.byType(MaterialDetailPage))
        .zhixin
        .colors;
    final statusBox = tester.widget<DecoratedBox>(
      find.descendant(of: status, matching: find.byType(DecoratedBox)).first,
    );
    expect((statusBox.decoration as ShapeDecoration).color, colors.primarySoft);
    expect(tester.widget<Text>(headingStatus).style?.color, colors.primary);

    // 被引文字在正文里用主色浅底与主色下划线标出。
    final content = tester.widget<Text>(
      find.byKey(const ValueKey('material-page-content-3')),
    );
    final spans = (content.textSpan as TextSpan).children!;
    final marked = spans.where((span) {
      final style = span.style;
      return style?.backgroundColor != null &&
          span is TextSpan &&
          span.text == '拉格朗日型余项';
    });
    expect(marked, hasLength(1));
    final markedStyle = marked.single.style!;
    expect(markedStyle.backgroundColor, colors.primarySoft);
    expect(markedStyle.decoration, TextDecoration.underline);
    expect(markedStyle.decorationColor, colors.primary);
    expect(
      find.descendant(
        of: find.byType(MaterialPageScrubber),
        matching: find.text('原文已核对'),
      ),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('引文仅标在被引页，翻回原页时恢复，更正正文后重新核对', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    await pushMaterial(
      tester,
      materialId,
      pageFrom: 3,
      pageTo: 3,
      stepTitle: '引用原文',
      citationQuote: '余项',
      citationVerified: true,
    );
    await pumpUntil(tester, find.text('原文已核对'));

    final slider = find.byKey(const ValueKey('material-page-slider'));
    Text pageText(int pageNo) => tester.widget<Text>(
      find.byKey(ValueKey('material-page-content-$pageNo')),
    );

    // 第二页也有“余项”，但它不是这条引用的出处。
    await tester.tapAt(tester.getCenter(slider));
    await settle(tester);
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('引用原文'), findsNothing);
    expect(
      find.byKey(const ValueKey('material-citation-status')),
      findsNothing,
    );
    expect(pageText(2).textSpan, isNull);

    await tester.tapAt(
      tester.getRect(slider).centerRight - const Offset(24, 0),
    );
    await settle(tester);
    expect(find.text('引用原文'), findsOneWidget);
    expect(find.text('原文已核对'), findsOneWidget);
    expect(pageText(3).textSpan, isNotNull);

    await tester.runAsync(() async {
      final material = scope!.library.material;
      final page = await material.page(materialId, 3);
      await material.correctPage(page: page!, corrected: '更正后讨论导数。');
    });
    await pumpUntil(tester, find.text('待核实'));
    expect(find.text('原文已核对'), findsNothing);
    expect(find.text('未在本页找到匹配引文'), findsOneWidget);
    expect(pageText(3).textSpan, isNull);

    await tester.tapAt(tester.getCenter(slider));
    await settle(tester);
    expect(find.text('2 / 3 页'), findsOneWidget);
    expect(find.text('待核实'), findsNothing);
    expect(find.text('未在本页找到匹配引文'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('从引用跳转但引文对不上：页首用提醒色底纹写待核实，不用错误红', (tester) async {
    await openApp(tester);
    final materialId = await seedMaterial(tester);
    await pushMaterial(
      tester,
      materialId,
      pageFrom: 3,
      pageTo: 3,
      stepTitle: '引用原文',
      citationQuote: '这段引文在原文里并不存在',
      citationVerified: false,
    );
    await pumpUntil(tester, find.text('3 / 3 页'));

    final status = find.byKey(const ValueKey('material-citation-status'));
    final headingStatus = find.descendant(
      of: status,
      matching: find.text('待核实'),
    );
    expect(headingStatus, findsOneWidget);
    expect(find.byIcon(FLucideIcons.circleAlert), findsOneWidget);
    final colors = tester
        .element(find.byType(MaterialDetailPage))
        .zhixin
        .colors;
    final statusBox = tester.widget<DecoratedBox>(
      find.descendant(of: status, matching: find.byType(DecoratedBox)).first,
    );
    expect(
      (statusBox.decoration as ShapeDecoration).color,
      colors.attentionContainer,
    );
    final alert = tester.widget<Text>(headingStatus);
    expect(alert.style?.color, colors.onAttentionContainer);
    expect(alert.style?.color, isNot(colors.error));
    expect(
      find.descendant(
        of: find.byType(MaterialPageScrubber),
        matching: find.text('待核实'),
      ),
      findsNothing,
    );
    // 对不上时说明没有标出位置，不假装高亮。
    expect(find.text('未在本页找到匹配引文'), findsOneWidget);
    final content = tester.widget<Text>(
      find.byKey(const ValueKey('material-page-content-3')),
    );
    expect(content.textSpan, isNull, reason: '没有对上的引文不做高亮');
    expect(tester.takeException(), isNull);
  });

  testWidgets('图片页显示页面图像，并与文字共存', (tester) async {
    await openApp(tester);
    late String materialId;
    await tester.runAsync(() async {
      final material = scope!.library.material;
      materialId = await material.create(title: '扫描讲义');
      await scope!.testing.materials.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '图片页的文字说明。',
        imageHash: 'f' * 64,
      );
    });
    await pushMaterial(tester, materialId);
    await pumpUntil(tester, find.text('图片页的文字说明。'));
    expect(find.byType(Image), findsOneWidget);
    expect(find.text('1 / 1 页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏键盘弹起时提问仍看得到原文，收键盘后恢复翻页与草稿', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.3;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetViewInsets);
    await openApp(tester, size: const Size(360, 740));
    await pushMaterial(tester, await seedMaterial(tester));
    await pumpUntil(tester, find.text('就这一页提问'));
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    final panel = find.byKey(const ValueKey('material-ask-panel'));
    final slider = find.byKey(const ValueKey('material-page-slider'));
    final field = find.descendant(
      of: panel,
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '如何理解导数？');
    tester.view.viewInsets = const FakeViewPadding(bottom: 320);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final body = find.byKey(const ValueKey('material-page-content-1'));
    final visible = tester.getTopLeft(panel).dy - tester.getTopLeft(body).dy;
    expect(visible, greaterThanOrEqualTo(2 * 17 * 1.75 * 1.3));
    expect(tester.getBottomLeft(panel).dy, lessThanOrEqualTo(420));
    expect(slider, findsNothing);
    expect(find.bySemanticsLabel('关于《高等数学讲义》第 1 页'), findsOneWidget);
    tester.view.resetViewInsets();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(slider, findsOneWidget);
    expect(find.text('如何理解导数？'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('横屏与放大文字下材料页与输入条不溢出', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openApp(tester, size: const Size(844, 420));
    late String materialId;
    await tester.runAsync(() async {
      final material = scope!.library.material;
      materialId = await material.create(title: '高等数学讲义：泰勒公式与拉格朗日余项');
      await material.addPage(
        materialId: materialId,
        pageNo: 1,
        content: '若函数 f(x) 在含有 x₀ 的某个开区间 (a, b) 内具有直到 (n+1) 阶的导数，则对任一 x ∈ (a, b)，有泰勒公式。',
      );
      await material.addPage(
        materialId: materialId,
        pageNo: 2,
        content: '其中余项称为拉格朗日型余项。',
      );
    });
    await pushMaterial(tester, materialId);
    await pumpUntil(tester, find.text('1 / 2 页'));
    await tester.tap(find.text('就这一页提问'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(
      find.bySemanticsLabel('关于《高等数学讲义：泰勒公式与拉格朗日余项》第 1 页'),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('material-ask-panel')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('材料页提问输入框占位字在 44 高度内垂直居中', (tester) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        builder: (context, child) =>
            forui.FTheme(data: zhixinForuiTheme, child: child!),
        home: Scaffold(
          body: Center(
            child: MaterialAskComposer(
              controller: controller,
              focusNode: focus,
              source: (title: '高等数学讲义', pageNo: 1),
              onSend: () {},
              onCollapse: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('高等数学讲义'), findsOneWidget);
    expect(find.text('第 1 页'), findsOneWidget);
    final hintRect = tester.getRect(find.text('输入你的问题'));
    final fieldRect = tester.getRect(
      find.descendant(
        of: find.byKey(const ValueKey('material-ask-panel')),
        matching: find.byType(InputDecorator),
      ),
    );
    expect(hintRect.center.dy, closeTo(fieldRect.center.dy, 0.2));
  });
}
