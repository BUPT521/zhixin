// 开发者页的模型配置：服务端给出的可选模型、图片开关与上下文上限、保存与
// 恢复默认，以及几处失败路径。
//
// 服务地址、API Key 入口与语义索引入口在 workspace_developer_mode_test.dart 与
// embedding_server_source_test.dart 里各自核对；这里只补模型这一节与首读失败。

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/settings_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/account_page.dart';
import 'package:zhixin/ui/features/developer_page.dart';
import 'package:zhixin/ui/features/embedding_settings_page.dart';
import 'package:zhixin/ui/features/model_api_keys_page.dart';
import 'package:zhixin/ui/design/zhixin_select.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 开发者页自己的滚动区域；与设置页分开取，避免两个页面的 Scrollable 混在一起。
Finder _developerScrollable() => find
    .descendant(
      of: find.byType(DeveloperPage),
      matching: find.byType(Scrollable),
    )
    .first;

/// 保存与清除都失败的设置服务：页面据此走“这一步没有完成”的说明。
///
/// 生产装配里的这两步都要写安全存储，测试换成必失败的替身，不必去动平台通道。
class _FailingSettings extends SettingsService {
  _FailingSettings(SettingsService base)
    : super(
        settings: base.settings,
        transactions: base.transactions,
        llmStore: base.llmStore,
        ai: base.ai,
        runtime: base.runtime,
        packages: base.packages,
        authorizeConfig: base.authorizeConfig,
        onResetAllData: base.onResetAllData,
      );

  @override
  Future<void> saveConfig(LlmConfig config) async =>
      throw StateError('模拟保存模型配置失败');

  @override
  Future<void> clearConfig() async => throw StateError('模拟清除模型配置失败');
}

void main() {
  registerWorkspaceTests();
  late FakeServer server;
  late Map<String, String> secrets;

  setUp(() {
    secrets = useFakeSecureStorage();
    server = FakeServer();
  });

  /// 先装应用根，再把开发者页推上去；页面首读拿得到账号与应用根上的设置。
  Future<void> openDeveloper(WidgetTester tester, {bool signIn = false}) async {
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(430, 1300),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
    );
    scope = appScope;
    if (signIn) {
      await tester.runAsync(
        () => appScope.accountServices.account.register(
          identifier: 'developer@example.com',
          password: 'password123',
          code: '123456',
        ),
      );
    }
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const DeveloperPage()),
    );
    // 首读完成之前页面上只有骨架，“知新服务”一节要等读完才建出来。
    await waitFor(tester, find.text('知新服务'), rounds: 200);
    await tester.pumpAndSettle();
  }

  /// 把开发者页里的目标控件滚进可点区域，再做一次 ensureVisible。
  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    for (var step = 0; step < 60 && finder.evaluate().isEmpty; step++) {
      await tester.drag(_developerScrollable(), const Offset(0, -260));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
    }
    await Scrollable.ensureVisible(tester.element(finder), alignment: 0.4);
    await tester.pumpAndSettle();
  }

  Finder modelField() => find.descendant(
    of: find.widgetWithText(forui.FTextField, '模型名'),
    matching: find.byType(EditableText),
  );

  /// 恢复默认的确认框由点击直接打开，等进退场动画结束即可核对按钮状态。
  Future<void> finishRestoreDialog(
    WidgetTester tester, {
    required bool open,
  }) async {
    await tester.pumpAndSettle(
      const Duration(milliseconds: 100),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 5),
    );
    expect(find.byType(forui.FCircularProgress), findsNothing);
    expect(find.text('恢复默认模型配置'), open ? findsOneWidget : findsNothing);
    expect(
      find.widgetWithText(forui.FButton, '恢复默认'),
      open ? findsOneWidget : findsNothing,
    );
  }

  /// 当前写进安全存储的模型配置；还没写过时为空。
  Map<String, Object?>? storedConfig() {
    final raw = secrets[LlmConfigStore.storageKey];
    if (raw == null) return null;
    return jsonDecode(raw) as Map<String, Object?>;
  }

  testWidgets('登录之后列出服务端给的聊天模型，嵌入模型不进这一行', (tester) async {
    await openDeveloper(tester, signIn: true);

    final chip = find.text('zhixin-chat');
    await scrollTo(tester, find.widgetWithText(forui.FTextField, '模型名'));
    // 服务端模型要等一次网络读取；读取回来之前这一行是空的。
    await waitFor(tester, chip.first, rounds: 400);
    await tester.pumpAndSettle();

    expect(chip, findsWidgets, reason: '服务端给出的聊天模型作为快捷选项');
    expect(
      find.text('zhixin-embedding-v2'),
      findsNothing,
      reason: '嵌入模型给语义索引用，回答选不了',
    );

    // 语义索引入口：打开它自己的页面，返回之后按当前配置重写右侧条数。
    final semantic = find.widgetWithText(GroupRow, '语义索引');
    await scrollTo(tester, semantic);
    expect(find.text('未启用'), findsWidgets);
    await tester.tap(semantic);
    await waitFor(tester, find.byType(EmbeddingSettingsPage), rounds: 300);
    await tester.pumpAndSettle();
    expect(find.byType(EmbeddingSettingsPage), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')).last);
    await settle(tester);
    expect(find.byType(DeveloperPage), findsOneWidget);

    // 登录之后 API Key 入口直接打开密钥页，不再先绕到账号页。
    final keys = find.widgetWithText(GroupRow, '知新 API Key');
    await scrollTo(tester, keys);
    await tester.tap(keys);
    await waitFor(tester, find.byType(ModelApiKeysPage), rounds: 300);
    expect(find.byType(ModelApiKeysPage), findsOneWidget);
  });

  testWidgets('图片开关与上下文上限随模型配置一起保存', (tester) async {
    await openDeveloper(tester, signIn: true);

    // 关掉图片开关：整行点按切换。
    final imagesSwitch = find.ancestor(
      of: find.text('允许上传图片'),
      matching: find.byType(ZhixinSwitch),
    );
    await scrollTo(tester, imagesSwitch);
    await tester.tap(find.text('允许上传图片'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ZhixinSwitch>(imagesSwitch).value,
      isFalse,
      reason: '点一次之后开关落到关闭',
    );

    // 上下文上限从一个档位换到另一个档位，选中默认档时输入框留空。
    final window = find.byType(ZhixinSelect<int>);
    await scrollTo(tester, window);
    expect(find.text('65536（默认）'), findsOneWidget);
    await tester.tap(
      find.descendant(of: window, matching: find.byType(EditableText)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('32768').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: window, matching: find.byType(EditableText)),
          )
          .controller
          .text,
      '32768',
    );
    await tester.tap(
      find.descendant(of: window, matching: find.byType(EditableText)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('65536（默认）').last);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<EditableText>(
            find.descendant(of: window, matching: find.byType(EditableText)),
          )
          .controller
          .text,
      '65536（默认）',
      reason: '默认档留空，选择框按默认值显示',
    );

    // 保存之后写进安全存储：图片关闭，上下文上限仍是默认那一档。
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await waitFor(tester, find.textContaining('模型配置已保存'));
    await settle(tester);
    expect(storedConfig(), {
      'model': LlmConfig.defaultModel,
      'allow_images': '0',
      'context_window_tokens': '${LlmConfig.defaultContextWindowTokens}',
    });
  });

  testWidgets('未登录保存模型配置时先说明要登录，再打开账号页', (tester) async {
    await openDeveloper(tester, signIn: false);

    await scrollTo(tester, modelField());
    await tester.enterText(modelField(), 'zhixin-chat-preview');
    await tester.tap(find.text('允许上传图片'));
    await tester.pumpAndSettle();
    final window = find.byType(ZhixinSelect<int>);
    await tester.tap(
      find.descendant(of: window, matching: find.byType(EditableText)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('32768').last);
    await tester.pumpAndSettle();
    await scrollTo(tester, find.widgetWithText(forui.FButton, '保存'));
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await settle(tester);

    // 未登录时代替保存的是账号页；回到开发者页之后，说明仍留在模型一栏。
    await waitFor(tester, find.byType(AccountPage), rounds: 200);
    expect(storedConfig(), isNull);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    expect(find.byType(DeveloperPage), findsOneWidget);

    await scrollTo(tester, modelField());
    expect(
      tester.widget<EditableText>(modelField()).controller.text,
      'zhixin-chat-preview',
    );
    expect(tester.widget<ZhixinSelect<int>>(window).value, 32768);
    final imagesSwitch = find.ancestor(
      of: find.text('允许上传图片'),
      matching: find.byType(ZhixinSwitch),
    );
    expect(tester.widget<ZhixinSwitch>(imagesSwitch).value, isFalse);
    expect(storedConfig(), isNull);
    await scrollTo(tester, find.textContaining('还没有登录，登录后可以使用'));
    expect(find.textContaining('还没有登录，登录后可以使用云端备份、同步与知新服务'), findsOneWidget);
  });

  testWidgets('登录后回到模型配置仍需主动保存，重试写入登录前的草稿', (tester) async {
    await openDeveloper(tester);
    await scrollTo(tester, modelField());
    await tester.enterText(modelField(), 'zhixin-chat-preview');
    final save = find.widgetWithText(forui.FButton, '保存');
    await tester.tap(save);
    await waitFor(tester, find.byType(AccountPage));
    await settle(tester);
    await tester.runAsync(
      () => scope!.accountServices.account.register(
        identifier: 'developer@example.com',
        password: 'password123',
        code: '123456',
      ),
    );
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await scrollTo(tester, save);
    expect(storedConfig(), isNull);
    expect(find.textContaining('还没有登录，登录后可以使用'), findsNothing);
    await tester.tap(save);
    await waitFor(tester, find.textContaining('模型配置已保存'));
    expect(storedConfig()?['model'], 'zhixin-chat-preview');
    await clearToasts(tester);
  });

  testWidgets('保存失败时说明留在模型一栏，已经保存的配置没有被替换', (tester) async {
    final saved = LlmConfig(
      model: 'zhixin-chat-saved',
      allowImages: false,
      contextWindowTokens: 32000,
    );
    secrets[LlmConfigStore.storageKey] = jsonEncode(saved.toJson());
    await openDeveloper(tester, signIn: true);
    // 换掉保存这一步：页面读到的配置不变，写回时失败。
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: SettingsServices(
          edit: _FailingSettings(current.settings.edit),
          embedding: current.settings.embedding,
          personas: current.settings.personas,
          aiFactory: current.settings.aiFactory,
        ),
        data: current.data,
        account: current.account,
      ),
    );

    await scrollTo(tester, modelField());
    await tester.enterText(modelField(), 'zhixin-chat-changed');
    await tester.tap(find.widgetWithText(forui.FButton, '保存'));
    await settle(tester);

    await scrollTo(tester, find.textContaining('保存模型配置没有完成'));
    expect(find.textContaining('保存模型配置没有完成'), findsOneWidget);
    expect(find.textContaining('请重试'), findsOneWidget);
    expect(storedConfig(), saved.toJson(), reason: '失败时保留原来写下的配置');

    // 同一个替身让“恢复默认”也失败：说明换成这一步的动作，配置仍然不动。
    final restore = find.widgetWithText(GroupRow, '恢复默认配置');
    await scrollTo(tester, restore);
    await tester.tap(restore);
    await finishRestoreDialog(tester, open: true);
    await tester.tap(find.widgetWithText(forui.FButton, '恢复默认'));
    await finishRestoreDialog(tester, open: false);
    await scrollTo(tester, find.textContaining('恢复默认模型配置没有完成'));
    expect(find.textContaining('恢复默认模型配置没有完成'), findsOneWidget);
    expect(storedConfig(), saved.toJson());
  });

  testWidgets('恢复默认配置先确认，取消不动，确认之后回到默认', (tester) async {
    final saved = LlmConfig(
      model: 'zhixin-chat-custom',
      allowImages: false,
      contextWindowTokens: 32000,
    );
    secrets[LlmConfigStore.storageKey] = jsonEncode(saved.toJson());
    await openDeveloper(tester, signIn: true);

    final restore = find.widgetWithText(GroupRow, '恢复默认配置');
    await scrollTo(tester, restore);
    expect(find.textContaining('当前已是默认配置'), findsNothing);
    expect(find.textContaining('清除本机覆盖的模型名'), findsNothing);

    await tester.tap(restore);
    await finishRestoreDialog(tester, open: true);
    expect(find.textContaining('清除本机覆盖的模型名'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await finishRestoreDialog(tester, open: false);
    expect(storedConfig(), saved.toJson(), reason: '取消时不清除配置');

    await tester.tap(restore);
    await finishRestoreDialog(tester, open: true);
    await tester.tap(find.widgetWithText(forui.FButton, '恢复默认'));
    await waitFor(tester, find.textContaining('已恢复默认模型'));
    await finishRestoreDialog(tester, open: false);
    await clearToasts(tester);

    expect(storedConfig(), isNull, reason: '清除本机覆盖的模型配置');
    // 回到默认之后这一行的说明改成没有可清除的覆盖项，也不再可点。
    expect(find.textContaining('当前已是默认配置'), findsOneWidget);
  });

  testWidgets('测试连接未登录时说明先登录，登录后连接失败也留在模型一栏', (tester) async {
    await openDeveloper(tester, signIn: false);
    final test = find.widgetWithText(GroupRow, '测试连接');
    await scrollTo(tester, test);

    await tester.tap(test);
    await scrollTo(tester, find.textContaining('还没有登录，登录后可以使用'));
    expect(find.textContaining('可以检查网络与登录状态后重试'), findsOneWidget);

    await tester.runAsync(
      () => scope!.accountServices.account.register(
        identifier: 'developer@example.com',
        password: 'password123',
        code: '123456',
      ),
    );
    await settle(tester);
    await scrollTo(tester, test);
    await tester.tap(test);
    // 测试环境里的 HTTP 请求一律回 400，按“服务端没有接受这次工具调用”说明。
    await waitFor(tester, find.textContaining('回答失败（'), rounds: 400);
    await settle(tester);
    expect(find.textContaining('可以检查登录状态与网络后重试'), findsOneWidget);
    expect(find.byIcon(FLucideIcons.circleAlert), findsWidgets);
  });

  testWidgets('首读读不出模型配置时说明失败，修好之后点重试恢复', (tester) async {
    secrets[LlmConfigStore.storageKey] = '这不是一段模型配置';
    await openDeveloper(tester, signIn: false);

    await scrollTo(tester, find.textContaining('保存的模型配置读不出来'));
    expect(find.textContaining('可以重新保存一次模型配置'), findsOneWidget);

    // 把存储里的内容换成一份可读的配置再重试，页面应当读到它。
    secrets[LlmConfigStore.storageKey] = jsonEncode(
      const LlmConfig(model: 'zhixin-chat-retry').toJson(),
    );
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await settle(tester);
    await waitForGone(tester, find.textContaining('保存的模型配置读不出来'));
    expect(find.textContaining('保存的模型配置读不出来'), findsNothing);
    expect(find.text('zhixin-chat-retry'), findsWidgets);
  });
}
