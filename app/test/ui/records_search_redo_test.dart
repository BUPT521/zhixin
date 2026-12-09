import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/score.dart';
import 'package:zhixin/domain/models/search.dart';
import 'package:zhixin/ui/records_search_page.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_preference_controller.dart';

import '../support/app_scope_teardown.dart';
import '../support/telemetry.dart';

/// 记录查找的结果行与记录列表一样提供“复查（先不看上次）”。
///
/// 查找结果只带命中，不带记录本身的状态，所以点按之后先读一次记录：有未提交
/// 草稿时改为继续作答，与记录列表“有草稿时不出现复查”的规则一致。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  AppScopeState? scope;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-records-redo-');
    await disableTelemetryForTests(directory.path);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
  });

  tearDown(() async {
    await closeAppScope(scope, directory);
    scope = null;
  });

  EvidenceHit hit(EvidenceKind kind, String id, String title, String snippet) {
    return EvidenceHit(
      kind: kind,
      identity: '${kind.name}:$id',
      title: title,
      snippet: snippet,
      matchedText: snippet,
      literal: true,
      score: Score.clamp(0.5),
      location: EvidenceLocation(conversationId: id),
    );
  }

  SearchEntry entry(String conversationId) {
    return SearchEntry(
      key: 'conversation:$conversationId',
      hits: [
        hit(EvidenceKind.question, conversationId, '二次根式', '化简二次根式'),
        hit(EvidenceKind.answer, conversationId, '二次根式', '已经作答过一次'),
      ],
      localRank: 1,
    );
  }

  /// 查找读法：固定返回这一条记录，不读本机检索。
  ///
  /// 记录编号在页面挂上之后才建出来，因此这里取一个闭包，等第一次查找时再取。
  RecordsSearchRunner searchFor(String Function() conversationId) {
    return (
      String query, {
      required EvidenceScope scope,
      required int offset,
      required int pageSize,
      required List<EvidenceHit> semanticHits,
    }) async => PagedResult(items: [entry(conversationId())], nextOffset: 1);
  }

  /// 建好一条真实记录，供复查点按之后读取它的草稿状态。
  Future<String?> createRecord(WidgetTester tester) async {
    return tester.runAsync(() async {
      final id = await scope!.chat.discussion.createConversation(title: '二次根式');
      await scope!.testing.conversations.append(
        id,
        role: MessageRole.user,
        content: '化简二次根式',
      );
      return id;
    });
  }

  Future<void> openPage(
    WidgetTester tester, {
    required RecordsSearchRunner search,
    Future<void> Function(String questionId)? onOpenLearning,
    Future<void> Function(String questionId)? onOpenLearningRedo,
  }) async {
    final themeMode = ThemePreferenceController.mode();
    addTearDown(themeMode.dispose);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          title: '知新',
          debugShowCheckedModeBanner: false,
          theme: zhixinTheme,
          darkTheme: zhixinDarkTheme,
          locale: const Locale('zh', 'CN'),
          supportedLocales: const [Locale('zh', 'CN')],
          localizationsDelegates: const [
            ...GlobalMaterialLocalizations.delegates,
            forui.FLocalizations.delegate,
          ],
          builder: (context, child) => forui.FTheme(
            data: Theme.brightnessOf(context) == Brightness.light
                ? zhixinForuiTheme
                : zhixinDarkForuiTheme,
            child: forui.FToaster(
              child: AppScope(
                themeAccent: ThemePreferenceController.accent(),
                themeMode: themeMode,
                child: child!,
              ),
            ),
          ),
          home: RecordsSearchPage(
            onOpenLearning: onOpenLearning ?? (_) async {},
            onOpenDiscussion: (_) async {},
            onOpenLearningRedo: onOpenLearningRedo,
            search: search,
          ),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();
  }

  Future<void> search(WidgetTester tester) async {
    final field = find.descendant(
      of: find.byType(RecordsSearchPage),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '根式');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
  }

  testWidgets('提供复查入口时，有作答的命中可以进入先不看上次的复查', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late String conversationId;
    var opened = '';
    await openPage(
      tester,
      search: searchFor(() => conversationId),
      onOpenLearningRedo: (questionId) async => opened = questionId,
    );
    conversationId = (await createRecord(tester))!;
    await search(tester);

    await tester.longPress(find.text('二次根式'));
    await tester.pumpAndSettle();
    expect(find.text('复查（先不看上次）'), findsOneWidget);
    await tester.tap(find.text('复查（先不看上次）'));
    for (var round = 0; round < 40 && opened.isEmpty; round++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    expect(opened, conversationId);
    expect(tester.takeException(), isNull);
  });

  testWidgets('没有提供复查入口时结果行不出现这一项', (tester) async {
    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    late String conversationId;
    await openPage(tester, search: searchFor(() => conversationId));
    conversationId = (await createRecord(tester))!;
    await search(tester);

    await tester.longPress(find.text('二次根式'));
    await tester.pumpAndSettle();
    expect(find.text('复查（先不看上次）'), findsNothing);
    expect(find.text('继续作答'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
