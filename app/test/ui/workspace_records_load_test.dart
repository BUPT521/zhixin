import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart' hide Material;
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/score.dart';
import 'package:zhixin/domain/models/search.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';
import 'package:zhixin/ui/features/records_search_panel.dart';
import 'package:zhixin/ui/features/search_page.dart';
import 'package:zhixin/ui/shared/copy.dart';
import 'package:zhixin/ui/shared/search_page_frame.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

/// 学习库的读取时序：三个页签首读失败时各自留说明并可重试；讨论翻页失败保留
/// 已经读出的内容、再点一次接着读；查找面板连续输入只查最后一次，删空时取消
/// 还没发出的那一次。
void main() {
  registerWorkspaceTests();

  final fixedNow = DateTime(2026, 12, 17, 10);

  Future<void> settle(WidgetTester tester) async {
    await settleFrames(tester, scope);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
  }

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

  Future<void> pumpUntilGone(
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
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面消失超时：$finder');
  }

  Future<void> openLibrary(WidgetTester tester) async {
    await tester.tap(find.text(tabLearning).last);
    await settle(tester);
  }

  Future<void> selectTab(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).hitTestable());
    await settle(tester);
  }

  /// 说明条上的“重试”。
  Future<void> retry(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await settle(tester);
  }

  /// 单独挂载记录查找面板：换一份可控的读法，发起次数与失败路径因此直接可见。
  ///
  /// 面板要读应用作用域里的标签与题目元数据，所以连应用根一起装，只把首页换成
  /// 这一块内容，不经过底栏与首页的读取。
  Future<void> pumpSearchPanel(
    WidgetTester tester, {
    required RecordsSearchRunner search,
  }) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final themeMode = ThemePreferenceController.mode();
    addTearDown(themeMode.dispose);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          theme: zhixinTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: zhixinForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeAccent: ThemePreferenceController.accent(),
                themeMode: themeMode,
                child: child!,
              ),
            ),
          ),
          home: RecordsSearchPanel(
            onOpenLearning: (_) async {},
            onOpenDiscussion: (_) async {},
            search: search,
          ),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();
  }

  /// 查找面板里的输入框。
  Finder searchField() => find.descendant(
    of: find.byType(RecordsSearchPanel),
    matching: find.byType(EditableText),
  );

  /// 用替身替换页面看到的服务；其余服务保持原样。
  void replaceServices({LearningService? learning, MaterialService? material}) {
    final current = scope!.services;
    final library = current.library;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: current.chat.discussion,
          learning: learning ?? current.chat.learning,
          context: current.chat.context,
        ),
        study: current.study,
        library: LibraryServices(
          material: material ?? library.material,
          search: library.search,
          searchIndexFactory: library.searchIndexFactory,
        ),
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
  }

  testWidgets('三个页签的读取都失败时各自说明，恢复之后在各页签重试读回内容', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    final goalId = (await tester.runAsync(() async {
      final goal = await scope!.testing.tasks.createGoal(title: '读取失败的目标');
      await scope!.chat.learning.capture(stem: '读取失败时的题目', goalId: goal);
      await scope!.testing.materials.create(title: '读取失败时的材料', goalId: goal);
      final id = await scope!.chat.discussion.createConversation(
        title: '读取失败时的讨论',
        goalId: goal,
      );
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '读取失败时的一条消息',
      );
      return goal;
    }))!;
    await settle(tester);
    await openLibrary(tester);
    await pumpUntil(tester, find.text('读取失败时的讨论'));
    final current = scope!.services;

    // 三个页签的读取都换成会失败的替身：选中一门标签让页面按新条件重订阅。
    replaceServices(
      learning: _FailingRecordsLearningService(current.chat.learning),
      material: _FailingMaterialService(current.library.material),
    );
    await tester.tap(find.byKey(ValueKey('records-goal-chip-$goalId')));
    await settle(tester);

    // 讨论页签：说明写明保留状态与下一步，重试就在同一张说明里。
    await pumpUntil(tester, find.textContaining('读取学习库讨论没有完成'));
    expect(find.textContaining('当前筛选和已经读出的内容保持不变'), findsOneWidget);
    expect(find.widgetWithText(forui.FButton, '重试'), findsOneWidget);

    // 题目页签与材料页签各有一份说明，文案按各自的动作写。
    await selectTab(tester, recordsTabQuestions);
    await pumpUntil(tester, find.textContaining('读取学习库题目没有完成'));
    await selectTab(tester, recordsTabMaterials);
    await pumpUntil(tester, find.textContaining('读取材料列表没有完成'));
    expect(find.textContaining('已有的材料没有改动'), findsOneWidget);

    // 恢复真实服务，三个页签各自重试一次，内容都读回来。
    replaceServices(
      learning: current.chat.learning,
      material: current.library.material,
    );
    await retry(tester);
    await pumpUntil(tester, find.text('读取失败时的材料'));

    await selectTab(tester, recordsTabQuestions);
    await retry(tester);
    await pumpUntil(tester, find.text('读取失败时的题目'));

    await selectTab(tester, recordsTabDiscussions);
    await retry(tester);
    await pumpUntil(tester, find.text('读取失败时的讨论'));
    expect(find.textContaining('读取学习库题目没有完成'), findsNothing);
    expect(find.textContaining('读取学习库讨论没有完成'), findsNothing);
    expect(find.textContaining('读取材料列表没有完成'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('选择文本期间不能重复导入，取消后可再次打开菜单', (tester) async {
    final previous = FilePickerPlatform.instance;
    addTearDown(() => FilePickerPlatform.instance = previous);
    final picker = _PendingTextPicker();
    FilePickerPlatform.instance = picker;
    await openApp(tester, size: const Size(390, 1400));
    await openLibrary(tester);
    await selectTab(tester, recordsTabMaterials);
    final add = find.byKey(const ValueKey('records-add-entry'));
    final text = find.byKey(const ValueKey('material-import-text'));
    await tester.tap(add);
    await settle(tester);
    await tester.ensureVisible(text);
    await tester.tap(text);
    await settle(tester);
    expect(picker.started, isTrue);
    expect(find.bySemanticsLabel('正在处理'), findsNothing);
    await tester.tap(add);
    await settle(tester);
    expect(find.text('新建笔记'), findsNothing);
    picker.result.complete(null);
    await settle(tester);
    await tester.tap(add);
    await settle(tester);
    expect(find.text('新建笔记'), findsOneWidget);
  });

  testWidgets('讨论翻页失败保留已读内容并说明，再点一次读到最早一条', (tester) async {
    await openApp(tester, clock: () => fixedNow);
    await tester.runAsync(() async {
      for (var index = 1; index <= 31; index++) {
        final id = await scope!.testing.conversations.create(
          title: '分页讨论 ${index.toString().padLeft(2, '0')}',
        );
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: '分页的第 $index 条消息',
        );
      }
    });
    await settle(tester);
    await openLibrary(tester);
    // 新写的排在最前：第一页 30 条里没有最早的那一条。
    await pumpUntil(tester, find.text('分页讨论 31'));
    expect(find.text('分页讨论 01'), findsNothing);
    final list = find.byKey(const ValueKey('records-discussions-list'));
    // 列表的行数＝第一页 30 条（连同日期分组抬头与分隔线）加底部一枚读取入口。
    int rowCount() =>
        (tester.widget<ListView>(list).childrenDelegate
                as SliverChildBuilderDelegate)
            .childCount!;
    final rowsBefore = rowCount();
    expect(rowsBefore, greaterThan(30));

    // 只让带游标的续读失败；第一页与已经读出的内容照常。滚到列表底部，
    // 自动续读在这里失败，列表末尾持久展示错误说明与“重试”。
    final realLearning = scope!.chat.learning;
    replaceServices(learning: _FailingPagingLearningService(realLearning));
    for (var round = 0; round < 12; round++) {
      if (find.textContaining('读取更多讨论没有完成').evaluate().isNotEmpty &&
          find.widgetWithText(forui.FButton, '重试').evaluate().isNotEmpty) {
        break;
      }
      await tester.drag(list, const Offset(0, -400));
      await settleFrames(tester, scope, rounds: 4);
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.textContaining('读取更多讨论没有完成'), findsOneWidget);
    expect(find.textContaining('已经读出的内容保持不变'), findsOneWidget);
    expect(find.text('读取更早的讨论'), findsNothing);
    expect(rowCount(), rowsBefore, reason: '翻页失败不改已经读出的行');
    expect(find.text('分页讨论 01'), findsNothing);

    // 修好之后点末尾“重试”：接着上一次的位置读到最早一条。
    replaceServices(learning: realLearning);
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await pumpUntil(tester, find.text('分页讨论 01'));
    // 第二页接在第一页后面：多出一行与它的分隔线，底部那枚入口随之收起。
    expect(rowCount(), rowsBefore + 1, reason: '第二页接在第一页后面');
    expect(find.text('读取更早的讨论'), findsNothing);
    expect(find.textContaining('读取更多讨论没有完成'), findsNothing);
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });

  testWidgets('查找面板连续输入只在停下之后查一次，删空输入取消还没发出的那一次', (tester) async {
    // 独立挂载查找面板，换一份计数读法：连续输入与删空时的发起次数直接可见。
    final queries = <String>[];
    Future<PagedResult<SearchEntry>> countingSearch(
      String query, {
      required EvidenceScope scope,
      required int offset,
      required int pageSize,
      required List<EvidenceHit> semanticHits,
    }) async {
      queries.add(query);
      return PagedResult(items: [_entry(query)], nextOffset: 1);
    }

    await pumpSearchPanel(tester, search: countingSearch);
    final field = searchField();

    // 防抖窗口（250 毫秒）里连续改动：只有最后一次生效。
    await tester.enterText(field, '甲');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(field, '甲乙');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(queries, ['甲乙']);

    // 提交立即查一次，不再等防抖。
    await tester.enterText(field, '丙');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(queries, ['甲乙', '丙']);

    // 防抖还没到就删空：那一次查找被取消，回到入口提示。
    await tester.enterText(field, '丁');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(field, '');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    expect(queries, ['甲乙', '丙']);
    expect(find.text('输入要查找的文字'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('查找失败给说明与重试，空结果里的清除查询回到入口提示', (tester) async {
    var failNext = true;
    var empty = false;
    final queries = <String>[];
    Future<PagedResult<SearchEntry>> flakySearch(
      String query, {
      required EvidenceScope scope,
      required int offset,
      required int pageSize,
      required List<EvidenceHit> semanticHits,
    }) async {
      queries.add(query);
      if (failNext) {
        failNext = false;
        throw StateError('测试注入：查找失败');
      }
      return empty
          ? const PagedResult<SearchEntry>(nextOffset: 0)
          : PagedResult(items: [_entry(query)], nextOffset: 1);
    }

    await pumpSearchPanel(tester, search: flakySearch);
    final field = searchField();

    // 第一次查找失败：结果区换成说明与重试，提示已经保存的记录没有改动。
    await tester.enterText(field, '甲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('查找记录没有完成'), findsOneWidget);
    expect(find.textContaining('已经保存的记录没有改动'), findsOneWidget);

    // 点重试：按当前关键词重查，这次读到结果。
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await tester.pumpAndSettle();
    expect(queries, ['甲', '甲']);
    expect(find.text('甲 的题干'), findsOneWidget);

    // 换一个查不到的关键词：空态给“清除查询”，点了清空输入并回到入口提示。
    empty = true;
    await tester.enterText(field, '乙');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.textContaining('题目里没有找到‘乙’'), findsOneWidget);
    expect(find.text('可以换一段原句，或换几个关键词再试。'), findsOneWidget);
    await tester.tap(find.text('清除查询'));
    await tester.pumpAndSettle();
    expect(find.text('输入要查找的文字'), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, isEmpty);
    expect(queries, ['甲', '甲', '乙']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('查找结果里清空讨论要先确认，清空之后按当前关键词重查', (tester) async {
    await openApp(tester);
    final seeded = (await tester.runAsync(() async {
      Future<String> discussion(String title, String content) async {
        final id = await scope!.chat.discussion.createConversation(
          title: title,
        );
        await scope!.testing.conversations.append(
          id,
          role: MessageRole.user,
          content: content,
        );
        return id;
      }

      return (
        removed: await discussion('要清空的查找结果', '矩阵的秩怎么求，这一条会被清空'),
        kept: await discussion('留下的查找结果', '矩阵的秩怎么求，这一条要留下'),
      );
    }))!;
    await settle(tester);

    // 查找页盖在整页上面，与从学习库点搜索进来是同一条路径。
    tester
        .state<NavigatorState>(find.byType(Navigator).first)
        .push(
          MaterialPageRoute<void>(
            builder: (_) => SearchPage(
              initialRange: SearchRange.discussions,
              onOpenLearning: (_) async {},
              onOpenDiscussion: (_) async {},
              onOpenFreshAttempt: (_) async {},
            ),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await settle(tester);
    final field = find.descendant(
      of: find.byType(RecordsSearchPanel),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '矩阵');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await pumpUntil(tester, find.text('要清空的查找结果'));
    expect(find.text('留下的查找结果'), findsOneWidget);

    // 取消：长按结果行的“清空记录”先问一次，关掉之后两条都还在。
    await tester.longPress(find.text('要清空的查找结果'));
    await settle(tester);
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    expect(find.textContaining('可以在“我的 → 回收站”还原'), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(forui.FDialog),
        matching: find.text('取消'),
      ),
    );
    await settle(tester);
    expect(find.text('要清空的查找结果'), findsOneWidget);

    // 确认：写入之后按同一个关键词重查，这条结果消失，另一条仍在。
    await tester.longPress(find.text('要清空的查找结果'));
    await settle(tester);
    await tester.tap(find.text('清空记录'));
    await settle(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(forui.FDialog),
        matching: find.text('清空'),
      ),
    );
    await settleFrames(tester, scope, rounds: 6);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已清空这条记录'), findsOneWidget);
    await pumpUntilGone(tester, find.text('要清空的查找结果'));
    expect(find.text('要清空的查找结果'), findsNothing);
    expect(
      await tester.runAsync(() => scope!.chat.discussion.byId(seeded.removed)),
      isNull,
    );
    expect(
      await tester.runAsync(() => scope!.chat.discussion.byId(seeded.kept)),
      isNotNull,
    );
    expect(tester.takeException(), isNull);
    await clearToasts(tester);
  });
}

/// 构造一条题目命中，用来让查找面板走完一次真实的结果渲染。
SearchEntry _entry(String query) => SearchEntry(
  key: 'question/$query',
  hits: [
    EvidenceHit(
      kind: EvidenceKind.question,
      identity: 'question/$query',
      title: '$query 的题干',
      snippet: '$query 的参考解法',
      matchedText: query,
      literal: true,
      score: Score.clamp(0.5),
      location: EvidenceLocation(questionId: query),
    ),
  ],
  localRank: 1,
);

class _PendingTextPicker extends FilePickerPlatform {
  final result = Completer<PlatformFile?>();
  bool started = false;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) {
    started = true;
    return result.future;
  }
}

/// 学习服务替身：三个页签共用的记录读取失败，其余访问照常转发。
class _FailingRecordsLearningService extends LearningService {
  _FailingRecordsLearningService(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  @override
  Future<RecordsView> recordsView({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    RecordsDueFilter? dueFilter,
    ({String updatedAt, String id})? after,
  }) async => throw StateError('测试注入：学习库读取失败');
}

/// 学习服务替身：只有带游标的续读失败，第一页照常。
class _FailingPagingLearningService extends LearningService {
  _FailingPagingLearningService(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  @override
  Future<RecordsView> recordsView({
    RecordsFilter filter = RecordsFilter.none,
    int limit = 30,
    RecordsDueFilter? dueFilter,
    ({String updatedAt, String id})? after,
  }) {
    if (after != null) throw StateError('测试注入：读取更多讨论失败');
    return super.recordsView(
      filter: filter,
      limit: limit,
      dueFilter: dueFilter,
      after: after,
    );
  }
}

/// 材料服务替身：列表读取失败，其余访问照常转发。
class _FailingMaterialService extends MaterialService {
  _FailingMaterialService(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  @override
  Future<List<Material>> list({String? goalId}) async =>
      throw StateError('测试注入：材料列表读取失败');
}
