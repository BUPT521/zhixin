import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/application/paged_result.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/score.dart';
import 'package:zhixin/domain/models/search.dart';
import 'package:zhixin/ui/records_search_page.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_accent_controller.dart';
import 'package:zhixin/ui/theme_mode_controller.dart';

import '../support/app_scope_teardown.dart';
import '../support/telemetry.dart';

/// 记录查找的快速切换（V10）：先发起的请求晚回来时，页面只保留最后一次
/// 查询的结果，不把旧结果覆盖到新条件上。记录页原本只有范围、翻页、焦点与
/// 语义的界面用例，这一条补在 2026-11-30 的 M2 回归之后。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  AppScopeState? scope;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-records-switch-');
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

  SearchEntry entry(String id, String title) {
    return SearchEntry(
      key: 'conversation:$id',
      hits: [
        EvidenceHit(
          kind: EvidenceKind.message,
          identity: 'message:$id',
          title: title,
          snippet: '$title 的摘要',
          matchedText: title,
          literal: true,
          score: Score.clamp(0.5),
          location: EvidenceLocation(conversationId: id),
        ),
      ],
      localRank: 1,
    );
  }

  testWidgets('快速改关键词只显示最后一次请求的结果', (tester) async {
    // 注入一份可控制完成顺序的读法：先发起的请求晚回来，页面不能因此回退。
    final pending = <String, Completer<PagedResult<SearchEntry>>>{};
    Future<PagedResult<SearchEntry>> fakeSearch(
      String query, {
      required EvidenceScope scope,
      required int offset,
      required int pageSize,
      required List<EvidenceHit> semanticHits,
    }) {
      final completer = Completer<PagedResult<SearchEntry>>();
      pending[query] = completer;
      return completer.future;
    }

    tester.view.physicalSize = const Size(390, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final themeMode = ThemeModeController();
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
                themeAccent: ThemeAccentController(),
                themeMode: themeMode,
                child: child!,
              ),
            ),
          ),
          home: RecordsSearchPage(
            onOpenLearning: (_) async {},
            onOpenDiscussion: (_) async {},
            search: fakeSearch,
          ),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();

    final field = find.descendant(
      of: find.byType(RecordsSearchPage),
      matching: find.byType(EditableText),
    );
    await tester.enterText(field, '甲');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.enterText(field, '乙');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    expect(pending.keys, containsAll(['甲', '乙']));

    // 后发起的请求先回来，页面显示乙的结果。
    pending['乙']!.complete(
      PagedResult(items: [entry('b', '乙的结果')], nextOffset: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text('乙的结果'), findsOneWidget);

    // 早发起的请求晚回来，不再覆盖已经显示的最后一次结果。
    pending['甲']!.complete(
      PagedResult(items: [entry('a', '甲的结果')], nextOffset: 1),
    );
    await tester.pumpAndSettle();
    expect(find.text('乙的结果'), findsOneWidget);
    expect(find.text('甲的结果'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
