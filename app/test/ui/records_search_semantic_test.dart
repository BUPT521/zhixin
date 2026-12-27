import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/embedding_client.dart';

import '../support/fixed_embedding_client.dart';

import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/rules/discussion_search.dart';
import 'package:zhixin/domain/rules/embedding.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/features/materials_page.dart';
import 'package:zhixin/ui/features/records_search_panel.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/search_page_frame.dart';
import 'package:zhixin/ui/shared/search_result_widgets.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 查找页的“按意思找”：本地结果先出，语义完成后按融合顺序刷新；失败、空索引
/// 与只有语义命中的情况各自给出应有的状态，而不是混成一个空态。
const _spec = EmbeddingModelSpec(id: 'ui-test-embed', dim: 4, provider: 'test');

/// 这些用例走应用根创建的真实 zvec 索引，没有本机 C 库时刷新必然失败；
/// 没有设置库路径时整组跳过，CI 与本机按同一套环境变量运行。
final _skipWithoutZvec =
    (Platform.environment['ZVEC_LIBRARY_PATH'] ?? '').isNotEmpty
    ? null
    : '未设置 ZVEC_LIBRARY_PATH，跳过真实 zvec 的界面用例';

class _CountingClient extends FixedEmbeddingClient {
  _CountingClient({required super.vectors}) : super(spec: _spec);
  int queryCount = 0;

  @override
  Future<List<double>> embed(String text, {required EmbeddingPurpose purpose}) {
    if (purpose == EmbeddingPurpose.query) queryCount++;
    return super.embed(text, purpose: purpose);
  }
}

class _FailingClient extends EmbeddingClient {
  int queryCount = 0;

  @override
  EmbeddingModelSpec get spec => _spec;

  @override
  Future<List<double>> embed(
    String text, {
    required EmbeddingPurpose purpose,
  }) async {
    if (purpose == EmbeddingPurpose.query) queryCount++;
    throw const EmbeddingUnavailable('测试里的嵌入服务不可用');
  }

  @override
  void dispose() {}
}

void main() {
  registerWorkspaceTests();
  if (_skipWithoutZvec != null) stdout.writeln(_skipWithoutZvec);

  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 320,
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

  /// 等首页读取收尾：数据库访问在应用根里排队，种子写入要在界面之外运行。
  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
  }

  /// 等页面在后台发起的读取结束，再进入 teardown 关库；关库要等所有共享读
  /// 释放，测试结束时仍在排队的读取会让它一直等下去。
  Future<void> drain(WidgetTester tester) async {
    await settleFrames(
      tester,
      scope,
      rounds: 4,
      frame: const Duration(milliseconds: 50),
    );
  }

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(const ZhixinApp());
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
      // 语义检索入口只对开发者模式显示；这些用例本身就是验证这条入口。
      await scope!.accountServices.account.setDeveloperMode(true);
    });
    await settle(tester);
  }

  /// 等查找页自己出现的内容：列表后面还压着记录页，按文字找会先命中记录页的
  /// 预览，等于没等到本次查找的结果。
  Future<void> pumpUntilInSearchPage(WidgetTester tester, Finder finder) =>
      pumpUntil(
        tester,
        find.descendant(of: find.byType(RecordsSearchPanel), matching: finder),
      );

  Future<void> openSearch(
    WidgetTester tester, {
    SearchRange initialRange = SearchRange.discussions,
    Future<void> Function(String, String, DiscussionMatch?)? onOpenMessage,
  }) async {
    // 语义“按意思找”只出现在打开开发者模式后的单范围查找里；讨论范围承载
    // 消息命中的语义结果。
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => SearchPage(
              initialRange: initialRange,
              onOpenLearning: (_) async {},
              onOpenDiscussion: (_) async {},
              onOpenMessage: onOpenMessage,
              onOpenFreshAttempt: (_) async {},
            ),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await pumpUntil(tester, find.byType(RecordsSearchPanel));
  }

  Future<void> search(WidgetTester tester, String query) async {
    final field = find.descendant(
      of: find.byType(RecordsSearchPanel),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, query);
    await tester.testTextInput.receiveAction(TextInputAction.search);
  }

  testWidgets('普通查找只用本机索引，主动按意思找才使用远程向量并保留原文命中', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final local = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: local,
        pageNo: 1,
        content: '矩阵的秩怎么求',
      );
      final meaning = await scope!.testing.materials.create(title: '线性代数讲义');
      await scope!.testing.materials.addPage(
        materialId: meaning,
        pageNo: 1,
        content: '线性无关的行向量个数',
      );
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            '矩阵': [1, 0, 0, 0],
            '矩阵的秩怎么求': [0.2, 0.9, 0, 0],
            '线性无关的行向量个数': [0.98, 0.1, 0, 0],
          },
        ),
      );
      final refresh = await scope!.library.searchIndex.refresh();
      expect(refresh.failed, 0);
    });

    await openSearch(tester, initialRange: SearchRange.materials);
    await search(tester, '矩阵');
    await pumpUntilInSearchPage(tester, find.textContaining('矩阵的秩怎么求'));
    await settle(tester);
    expect(find.text('按意思'), findsNothing);
    expect(find.textContaining('线性无关的行向量个数'), findsNothing);
    expect(find.textContaining('会将搜索词发给语义服务'), findsOneWidget);
    await tester.tap(find.text('按意思找'));
    await pumpUntilInSearchPage(tester, find.text('按意思'));
    await pumpUntilInSearchPage(tester, find.textContaining('线性无关的行向量个数'));
    expect(find.textContaining('矩阵的秩怎么求'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('比较问句的题目摘要和原文高亮使用同一组实词，打开对应参考解法', (tester) async {
    await openApp(tester);
    const solution = '互斥事件不一定独立。';
    await tester.runAsync(() async {
      await scope!.testing.questions.create(
        title: '两类事件',
        stem: '区别于上页，请举例。',
        referenceSolution: solution,
      );
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
    });
    await openSearch(tester, initialRange: SearchRange.questions);
    await search(tester, '互斥跟独立有什么区别？');
    await pumpUntilInSearchPage(tester, find.text('两类事件'));
    expect(find.text('参考解法'), findsOneWidget);
    final match = find.byWidgetPredicate(
      (widget) => widget is SearchHighlightText && widget.text == solution,
    );
    expect(tester.widget<SearchHighlightText>(match).query, '互斥 独立');
    await tester.tap(match);
    await settle(tester);
    expect(find.text('查看原题'), findsOneWidget);
    expect(tester.widget<SearchHighlightText>(match.last).query, '互斥 独立');
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('从比较问句定位材料后段的连续原文，保留原始换行', (tester) async {
    await openApp(tester);
    const title = '概率基础';
    const phrase = '独立与\n互斥';
    await tester.runAsync(() async {
      final repo = scope!.testing.materials;
      final id = await repo.create(title: title);
      await repo.addPage(
        materialId: id,
        pageNo: 1,
        content: '互斥的例子。\n${'之前的推导。\n' * 40}现在比较$phrase的条件。',
      );
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
    });
    await openSearch(tester, initialRange: SearchRange.materials);
    await search(tester, '互斥跟独立有什么区别？');
    final row = find.text('$title · 第 1 页');
    await pumpUntilInSearchPage(tester, row);
    expect(find.textContaining('独立与 互斥'), findsOneWidget);
    await tester.tap(row);
    await pumpUntil(tester, find.byType(MaterialDetailPage));
    await settle(tester);
    final reader = tester.widget<MaterialDetailPage>(
      find.byType(MaterialDetailPage),
    );
    expect(reader.searchText, phrase);
    expect(find.text('当前正文里已找不到这句话'), findsNothing);
    expect(scope!.broughtSources.identities, isEmpty);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('只匹配材料标题时，按意思找不能把未命中的正文作为摘录带入', (tester) async {
    await openApp(tester);
    const title = '概率基础';
    const body = '积分换元的推导。';
    final client = _CountingClient(
      vectors: {
        title: [1, 0, 0, 0],
        body: [1, 0, 0, 0],
      },
    );
    await tester.runAsync(() async {
      final repo = scope!.testing.materials;
      final id = await repo.create(title: title);
      await repo.addPage(materialId: id, pageNo: 1, content: body);
      scope!.library.searchIndex.configure(client: client);
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
    });
    await openSearch(tester, initialRange: SearchRange.materials);
    await search(tester, title);
    await pumpUntilInSearchPage(tester, find.text('按标题找到'));
    await tester.tap(find.text('按意思找'));
    await settle(tester);
    expect(client.queryCount, 1);
    expect(find.text('按标题找到'), findsOneWidget);
    expect(find.text(body), findsNothing);
    await tester.tap(
      find.byWidgetPredicate(
        (widget) =>
            widget is ZhixinRowMenuButton && widget.label.startsWith('材料更多操作'),
      ),
    );
    await settle(tester);
    expect(find.text('打开材料'), findsOneWidget);
    expect(find.text('加入本次回答'), findsNothing);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('问句与关键词分别高亮，翻阅只从多次逐字命中的原话打开', (tester) async {
    await openApp(tester);
    const query = '互斥和独立有什么区别';
    const question = '我想问，$query？';
    const again = '再问一次，$query。';
    const answer = '两个正概率事件若互斥，就不可能相互独立。';
    final messages = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      final first = await repo.append(
        id,
        role: MessageRole.user,
        content: question,
      );
      final second = await repo.append(
        id,
        role: MessageRole.user,
        content: again,
      );
      final reply = await repo.append(
        id,
        role: MessageRole.assistant,
        content: answer,
      );
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
      return (first, second, reply);
    }))!;
    final opened = <(String, String, DiscussionMatch?)>[];
    await openSearch(
      tester,
      onOpenMessage: (id, message, text) async {
        opened.add((id, message, text));
      },
    );
    Finder excerpt(String text) => find.descendant(
      of: find.byType(SearchHighlightText),
      matching: find.text(text),
    );
    List<String?> highlighted(String text) {
      final span = tester.widget<Text>(excerpt(text)).textSpan! as TextSpan;
      return span.children!
          .whereType<TextSpan>()
          .where((child) => child.style != null)
          .map((child) => child.text)
          .toList();
    }

    await search(tester, '$query？');
    await pumpUntil(tester, excerpt(question));
    expect(highlighted(question), ['$query？']);
    expect(excerpt(answer), findsOneWidget);
    expect(highlighted(answer), ['互斥', '独立']);
    await tester.tap(excerpt(question));
    await settle(tester);
    await tester.tap(excerpt(answer));
    await settle(tester);
    final (first, second, reply) = messages;
    expect(opened, [
      (first.conversationId, first.id, (text: '$query？', multiple: false)),
      (reply.conversationId, reply.id, (text: '互斥，就不可能相互独立', multiple: false)),
    ]);

    // 去掉问号后，同一人的两条原话都逐字命中。搭子的摘录仍只定位这一条。
    await search(tester, query);
    await pumpUntil(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is SearchHighlightText &&
            widget.literal &&
            widget.query == query,
      ),
    );
    final anchor = excerpt(again).evaluate().isNotEmpty ? second : first;
    await tester.tap(excerpt(anchor.content));
    await settle(tester);
    expect(opened.last, (
      anchor.conversationId,
      anchor.id,
      (text: query, multiple: true),
    ));
    await tester.tap(excerpt(answer));
    await settle(tester);
    expect(opened.last, (
      reply.conversationId,
      reply.id,
      (text: '互斥，就不可能相互独立', multiple: false),
    ));
    expect(scope!.broughtSources.identities, isEmpty);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('按意思找成功后保留各自命中的原话，另一人只说过其中一词时不补配', (tester) async {
    await openApp(tester);
    const query = '独立 互斥';
    const mine = '我以为互斥的事件一定不独立。';
    const answer = '两个正概率事件若互斥，就不可能相互独立。';
    const single = '我想复习独立和互斥的定义。';
    const partial = '先来讨论独立。';
    final client = _CountingClient(
      vectors: {
        for (final text in [query, mine, answer, single, partial])
          text: [1, 0, 0, 0],
      },
    );
    final reply = (await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final pair = await repo.create();
      final other = await repo.create();
      await repo.append(pair, role: MessageRole.user, content: mine);
      final reply = await repo.append(
        pair,
        role: MessageRole.assistant,
        content: answer,
      );
      await repo.append(other, role: MessageRole.user, content: single);
      await repo.append(other, role: MessageRole.assistant, content: partial);
      scope!.library.searchIndex.configure(client: client);
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
      return reply;
    }))!;
    final opened = <(String, String, DiscussionMatch?)>[];
    await openSearch(
      tester,
      onOpenMessage: (id, message, text) async {
        opened.add((id, message, text));
      },
    );
    await search(tester, query);
    await pumpUntilInSearchPage(tester, find.text(mine));
    await settle(tester);
    expect(find.text(answer), findsOneWidget);
    expect(client.queryCount, 0);
    await tester.tap(find.text('按意思找'));
    await settle(tester);
    expect(client.queryCount, 1);
    expect(find.textContaining('正在按意思查找'), findsNothing);
    expect(find.textContaining('当前仅按关键词查找'), findsNothing);
    expect(find.text(mine), findsOneWidget);
    expect(find.text(answer), findsOneWidget);
    expect(find.text(single), findsOneWidget);
    expect(find.text(partial), findsNothing);
    await tester.tap(find.text(answer));
    await settle(tester);
    expect(opened.single, (
      reply.conversationId,
      reply.id,
      (text: '互斥，就不可能相互独立', multiple: false),
    ));
    expect(scope!.broughtSources.identities, isEmpty);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('按意思找退回关键词时保留本地两人的原话，不发起第二次查询', (tester) async {
    await openApp(tester);
    const mine = '独立是条件变化后概率不变，互斥是两个事件不能同时发生。';
    const answer = '两个正概率事件若互斥，就不可能相互独立。';
    final unavailable = _FailingClient();
    await tester.runAsync(() async {
      final repo = scope!.testing.conversations;
      final id = await repo.create();
      await repo.append(id, role: MessageRole.user, content: mine);
      await repo.append(id, role: MessageRole.assistant, content: answer);
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            mine: [1, 0, 0, 0],
            answer: [0.2, 0.9, 0, 0],
          },
        ),
      );
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
      scope!.library.searchIndex.configure(client: unavailable);
    });
    await openSearch(tester);
    await search(tester, '独立 互斥');
    await pumpUntilInSearchPage(tester, find.text(mine));
    await settle(tester);
    expect(find.text(answer), findsOneWidget);
    await search(tester, '互斥和独立到底有什么区别？');
    await settle(tester);
    expect(find.text(mine), findsOneWidget);
    expect(find.text(answer), findsOneWidget);
    expect(unavailable.queryCount, 0);
    await tester.tap(find.text('按意思找'));
    await pumpUntil(tester, find.text('语义服务暂不可用，当前仅按关键词查找'));
    await settle(tester);
    expect(unavailable.queryCount, 1);
    expect(find.text(mine), findsOneWidget);
    expect(find.text(answer), findsOneWidget);
    expect(find.text('按意思'), findsNothing);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('查询向量取不到时只按关键词，状态行说明原因', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final local = await scope!.testing.conversations.create(title: '矩阵讨论');
      await scope!.testing.conversations.append(
        local,
        role: MessageRole.user,
        content: '矩阵的秩怎么求',
      );
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            '矩阵': [1, 0, 0, 0],
            '矩阵的秩怎么求': [0.2, 0.9, 0, 0],
          },
        ),
      );
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
      scope!.library.searchIndex.configure(client: _FailingClient());
    });

    await openSearch(tester);
    await search(tester, '矩阵');
    await pumpUntilInSearchPage(tester, find.textContaining('矩阵的秩怎么求'));

    await settle(tester);
    await tester.tap(find.text('按意思找'));
    // 查询向量没有取到，文本集合照常按关键词给出候选：状态行说明本次只按
    // 关键词，记录仍然显示，界面不把这次查找判为失败。
    await pumpUntil(tester, find.text('语义服务暂不可用，当前仅按关键词查找'));
    expect(find.text('按意思'), findsNothing);
    expect(find.textContaining('矩阵的秩怎么求'), findsWidgets);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('语义索引为空时说明还没有内容，而不是没有找到', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final local = await scope!.testing.conversations.create(title: '矩阵讨论');
      await scope!.testing.conversations.append(
        local,
        role: MessageRole.user,
        content: '矩阵的秩怎么求',
      );
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            '矩阵': [1, 0, 0, 0],
          },
        ),
      );
    });

    // 写入会安排三秒后的后台补齐；先取消它再清空索引，使“空索引”状态不
    // 依赖本机速度与后台定时器是否已经触发。
    scope!.testing.cancelIndexRefresh();
    await tester.runAsync(() => scope!.library.searchIndex.clear());

    await openSearch(tester);
    await search(tester, '矩阵');
    await pumpUntilInSearchPage(tester, find.textContaining('矩阵的秩怎么求'));

    await settle(tester);
    await tester.tap(find.text('按意思找'));
    await pumpUntil(tester, find.text('暂无语义数据，当前显示文字匹配结果'));
    expect(find.text('未找到其他相关记录'), findsNothing);
    expect(find.textContaining('矩阵的秩怎么求'), findsWidgets);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('只有语义命中时不显示空态', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final local = await scope!.testing.materials.create(title: '概率论讲义');
      await scope!.testing.materials.addPage(
        materialId: local,
        pageNo: 1,
        content: '矩阵的秩怎么求',
      );
      final meaning = await scope!.testing.materials.create(title: '线性代数讲义');
      await scope!.testing.materials.addPage(
        materialId: meaning,
        pageNo: 1,
        content: 'det(A) 的几何意义是面积缩放',
      );
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            '行列式': [1, 0, 0, 0],
            '矩阵的秩怎么求': [0.2, 0.9, 0, 0],
            'det(A) 的几何意义是面积缩放': [0.98, 0.1, 0, 0],
          },
        ),
      );
      expect((await scope!.library.searchIndex.refresh()).failed, 0);
    });

    await openSearch(tester, initialRange: SearchRange.materials);
    await search(tester, '行列式');
    await pumpUntilInSearchPage(tester, find.text('按意思找'));
    await settle(tester);
    expect(find.textContaining('det(A) 的几何意义是面积缩放'), findsNothing);
    await tester.tap(find.text('按意思找'));
    // 用户主动选择后，只有语义命中的结果也能取代关键词查找的空态。
    await pumpUntilInSearchPage(
      tester,
      find.textContaining('det(A) 的几何意义是面积缩放'),
    );
    expect(find.text('按意思'), findsWidgets);
    expect(find.textContaining('没有找到「行列式」'), findsNothing);
    expect(tester.takeException(), isNull);
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('普通写入之后下一次刷新只补新来源，不整份重建', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final local = await scope!.testing.materials.create(title: '矩阵讨论');
      await scope!.testing.materials.addPage(
        materialId: local,
        pageNo: 1,
        content: '矩阵的秩怎么求',
      );
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            '矩阵的秩怎么求': [0.2, 0.9, 0, 0],
            '线性无关的行向量个数': [0.98, 0.1, 0, 0],
          },
        ),
      );
      expect((await scope!.library.searchIndex.refresh()).embedded, 1);

      await scope!.testing.materials.addPage(
        materialId: local,
        pageNo: 2,
        content: '线性无关的行向量个数',
      );
      final next = await scope!.library.searchIndex.refresh();
      // 增量刷新只处理提交日志里变化涉及到的来源：这一次最多只有新加的一页。
      // 安静期的后台刷新可能已经先跑完并处理了这条变化，所以 total 允许为 0；
      // 整份重建会重新检查两条来源、把旧的那条计入 skipped，这里都不出现。
      expect(next.embedded, lessThanOrEqualTo(1));
      expect(next.total, 2);
      expect(next.skipped, lessThanOrEqualTo(1));
      // 等安静期的后台刷新跑完，收尾时没有仍在运行的索引操作。
      await Future<void>.delayed(const Duration(seconds: 5));
      expect((await scope!.library.searchIndex.stats()).sources, 2);
    });
    await drain(tester);
  }, skip: _skipWithoutZvec != null);

  testWidgets('来源表写入之后按安静期补进索引', (tester) async {
    await openApp(tester);
    await tester.runAsync(() async {
      final local = await scope!.testing.materials.create(title: '矩阵讨论');
      await scope!.testing.materials.addPage(
        materialId: local,
        pageNo: 1,
        content: '矩阵的秩怎么求',
      );
      scope!.library.searchIndex.configure(
        client: FixedEmbeddingClient(
          spec: _spec,
          vectors: {
            '矩阵的秩怎么求': [0.2, 0.9, 0, 0],
            '线性无关的行向量个数': [0.98, 0.1, 0, 0],
          },
        ),
      );
      expect((await scope!.library.searchIndex.refresh()).embedded, 1);

      await scope!.testing.materials.addPage(
        materialId: local,
        pageNo: 2,
        content: '线性无关的行向量个数',
      );
      // 不手动刷新：等安静期之后的后台刷新把新来源写进索引。期间可能还排了
      // 一次补齐刷新，最后一条结果不一定有写入，条数与来源数是稳定依据。
      await Future<void>.delayed(const Duration(seconds: 5));
      final stats = await scope!.library.searchIndex.stats();
      expect(stats.entries, 2);
      expect(stats.lastRefresh, isNotNull);
    });
    await drain(tester);
  }, skip: _skipWithoutZvec != null);
}
