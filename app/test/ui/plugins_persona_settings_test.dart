import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/domain/rules/text.dart' show personaTextLimit;
import 'package:zhixin/plugins/persona/builtin_personas.dart';
import 'package:zhixin/plugins/persona/persona_catalog.dart';
import 'package:zhixin/plugins/runtime/plugin_runtime.dart';
import 'package:zhixin/ui/copy.dart';
import 'package:zhixin/ui/developer_page.dart';
import 'package:zhixin/ui/embedding_settings_page.dart';
import 'package:zhixin/ui/mine_page.dart';
import 'package:zhixin/ui/persona_page.dart';
import 'package:zhixin/ui/plugins_page.dart';
import 'package:zhixin/ui/settings_page.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_preference_controller.dart';
import 'package:zhixin/ui/workspace_widgets.dart';
import 'package:zhixin/ui/zhixin_switch.dart';

import 'workspace_support.dart';

/// 设置页、“我的”页的入口，以及插件与人格的列表、启停与切换写进 app_meta。
///
/// 直接装配页面与 [AppScope]，不从首页推进导航：这两页的验收点是列表、文案与
/// 启停结果，导航动画与首页加载另有用例覆盖。
void main() {
  registerWorkspaceTests();

  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    int rounds = 100,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<String?> readMeta(WidgetTester tester, String key) async {
    String? value;
    await tester.runAsync(() async {
      value = await scope!.testing.db.selectGenerated(
        (db) => db.appMetaValue(key).getSingleOrNull(),
      );
    });
    return value;
  }

  Future<void> waitForMeta(
    WidgetTester tester,
    String key,
    String? expected,
  ) async {
    for (var round = 0; round < 100; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      if (await readMeta(tester, key) == expected) return;
    }
    fail('等待 app_meta $key 变成 $expected 超时');
  }

  /// 只装应用根，首页留空；页面稍后按路由推进去。
  ///
  /// 要先写库再打开页面的用例用它：页面一挂上就读 `app_meta`，先装页面就没有
  /// 机会在首读之前构造损坏的配置。
  Future<void> pumpHost(
    WidgetTester tester, {
    required Widget home,
    GlobalKey<NavigatorState>? navigatorKey,
  }) async {
    tester.view.physicalSize = const Size(390, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: navigatorKey,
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
                themeMode: ThemePreferenceController.mode(),
                child: child!,
              ),
            ),
          ),
          home: home,
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
    await tester.pump();
  }

  /// 只装应用根与一个页面，等首读完成；页面里的列表与开关照常工作。
  Future<void> pumpPage(WidgetTester tester, Widget page) =>
      pumpHost(tester, home: page);

  /// 等某个东西从界面上消失；恢复内置人格这类写库之后的重读要用。
  Future<void> waitForGone(
    WidgetTester tester,
    Finder finder, {
    int rounds = 100,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      if (finder.evaluate().isEmpty) return;
    }
    fail('等待界面消失超时：$finder');
  }

  testWidgets('设置页不显示开发者模式与语义索引，危险操作在页底', (tester) async {
    await pumpPage(tester, const SettingsPage());
    // 先等首读骨架换成内容，再核对入口；只看标题栏会在骨架阶段就返回。
    await waitFor(tester, find.text('外观'));
    expect(find.byType(SettingsPage), findsOneWidget);

    // 开发者模式入口默认隐藏，语义索引也不在设置页里。
    expect(find.text('开发者模式'), findsNothing);
    expect(find.widgetWithText(GroupRow, '语义索引'), findsNothing);

    // 账号、插件与人格都移到了“我的”，设置页只留偏好配置。
    expect(find.text('账号与云同步'), findsNothing);
    expect(find.widgetWithText(GroupRow, pluginsPageTitle), findsNothing);
    expect(find.widgetWithText(GroupRow, personaPageTitle), findsNothing);

    // 设置页比手机屏长，清空全部记录单独成段，在页底。
    final scrollable = find
        .descendant(
          of: find.byType(SettingsPage),
          matching: find.byType(Scrollable),
        )
        .first;
    for (var step = 0; step < 10; step++) {
      if (find.widgetWithText(GroupRow, '清空全部记录').evaluate().isNotEmpty) {
        break;
      }
      await tester.drag(scrollable, const Offset(0, -400));
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.widgetWithText(GroupRow, '清空全部记录'), findsOneWidget);
    expect(find.text('危险操作'), findsOneWidget);
  });

  testWidgets('我的页未登录时给登录入口，并列出数据、学习与通用入口', (tester) async {
    final active = ValueNotifier<int>(3);
    addTearDown(active.dispose);
    await pumpPage(tester, MinePage(activeTab: active));
    await waitFor(tester, find.text('登录'));

    expect(find.text('未登录'), findsOneWidget);
    expect(find.text('学习记录只保存在这台设备'), findsOneWidget);
    // 未登录时不显示云端备份；同步按钮只在登录之后出现。
    expect(find.widgetWithText(GroupRow, '云端备份'), findsNothing);
    expect(find.text('立即同步'), findsNothing);

    for (final title in [
      '数据版本',
      '学习记忆',
      personaPageTitle,
      pluginsPageTitle,
      '设置',
      '关于',
    ]) {
      expect(
        find.widgetWithText(GroupRow, title),
        findsOneWidget,
        reason: '我的页缺少入口：$title',
      );
    }

    await tester.tap(find.text('登录'));
    // 账号页先放骨架，读完登录状态才排出登录卡与账号信息；未登录时标题就是“登录”。
    await waitFor(tester, find.text('忘记密码'));
    expect(find.text('登录'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的页的设置入口打开设置页', (tester) async {
    final active = ValueNotifier<int>(3);
    addTearDown(active.dispose);
    await pumpPage(tester, MinePage(activeTab: active));
    await waitFor(tester, find.widgetWithText(GroupRow, '设置'));

    await tester.tap(find.widgetWithText(GroupRow, '设置'));
    await waitFor(tester, find.text('外观'));
    expect(find.byType(SettingsPage), findsOneWidget);
  });

  testWidgets('开发者页面的语义索引入口打开语义索引页', (tester) async {
    await pumpPage(tester, const DeveloperPage());
    await waitFor(tester, find.widgetWithText(GroupRow, '语义索引'));

    await tester.tap(find.widgetWithText(GroupRow, '语义索引'));
    await waitFor(tester, find.text('索引状态'));

    // 三段分开排：索引状态、嵌入来源、可发送范围。
    expect(find.text('索引状态'), findsOneWidget);
    expect(find.text('嵌入来源'), findsWidgets);
    expect(find.text('可发送范围'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(EmbeddingSettingsPage),
        matching: find.byType(ZhixinSwitch),
      ),
      findsOneWidget,
    );
  });

  testWidgets('插件页列出第一方插件并可以分别停用', (tester) async {
    await pumpPage(tester, const PluginsPage());
    await waitFor(tester, find.textContaining('人格插件 · 版本 1.0.0'));

    expect(find.byType(PluginsPage), findsOneWidget);
    expect(find.text('人格'), findsWidgets, reason: '人格插件名称');
    expect(find.text('分享到知新'), findsOneWidget, reason: '分享能力插件名称');
    expect(find.textContaining('能力插件 · 版本 1.0.0'), findsOneWidget);
    expect(find.textContaining('已启用'), findsNWidgets(2));
    expect(find.textContaining('权限：不需要权限'), findsOneWidget);
    expect(find.textContaining('权限：提交草稿：material_draft'), findsOneWidget);
    final switches = find.descendant(
      of: find.byType(PluginsPage),
      matching: find.byType(ZhixinSwitch),
    );
    expect(switches, findsNWidgets(2));

    await tester.tap(switches.first);
    await waitForMeta(tester, pluginEnabledKey('persona'), '0');
    await tester.pump(const Duration(milliseconds: 100));
    expect(
      find.descendant(
        of: find.byType(PluginsPage),
        matching: find.textContaining('已停用'),
      ),
      findsOneWidget,
    );

    await tester.ensureVisible(switches.at(1));
    await tester.tap(switches.at(1));
    await waitForMeta(tester, pluginEnabledKey('share-intake'), '0');
    expect(
      find.descendant(
        of: find.byType(PluginsPage),
        matching: find.textContaining('已停用'),
      ),
      findsNWidgets(2),
    );
  });

  testWidgets('人格页点整张卡切换启用项，写进 app_meta 并更新对勾', (tester) async {
    await pumpPage(tester, const PersonaPage());
    await waitFor(tester, find.text('温和讲题'));

    expect(find.byType(PersonaPage), findsOneWidget);
    expect(find.text('简短直接'), findsOneWidget);
    expect(find.text('苏格拉底追问'), findsOneWidget);
    expect(find.text('先立提纲'), findsOneWidget);
    expect(find.textContaining('人格只影响语气、称呼、讲解风格与篇幅倾向'), findsOneWidget);
    expect(find.text('不使用人格'), findsOneWidget);
    expect(find.text(personaDefaultTone), findsOneWidget);

    // 右上角只有一枚加号，不再用“导入人格”四个字；单选圈与状态标签也都去掉了，
    // 选中状态由卡片上的对勾表示。
    expect(find.byKey(const ValueKey('persona-import-entry')), findsOneWidget);
    expect(find.text('导入人格'), findsNothing);
    expect(find.byType(forui.FRadio), findsNothing);
    expect(find.byKey(const ValueKey('persona-active-none')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('persona-active-calm-teacher')),
      findsNothing,
    );

    await tester.tap(find.text('温和讲题'));
    await waitForMeta(tester, personaActiveKey, 'calm-teacher');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('persona-active-calm-teacher')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('persona-active-none')), findsNothing);
    expect(find.text(personaDefaultTone), findsNothing);

    // 点另一个人格会替换当前项，同一时间只留一个启用。
    await tester.tap(find.text('简短直接'));
    await waitForMeta(tester, personaActiveKey, 'brief-coach');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('persona-active-brief-coach')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('persona-active-calm-teacher')),
      findsNothing,
    );

    // 点“不使用人格”停用；对勾回到这一项。
    await tester.tap(find.text('不使用人格'));
    await waitForMeta(tester, personaActiveKey, '');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('persona-active-calm-teacher')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('persona-active-none')), findsOneWidget);
    expect(find.text(personaDefaultTone), findsOneWidget);
  });

  testWidgets('人格卡只列名称、说明与作者，不再摆设定文本', (tester) async {
    await pumpPage(tester, const PersonaPage());
    await waitFor(tester, find.text('温和讲题'));

    expect(find.text(calmTeacherPersona.description), findsOneWidget);
    expect(find.text('作者：知新内置'), findsWidgets);
    // 设定文本只在导入与编辑的对话框里核对，卡面上一个字都不露。
    expect(find.text(calmTeacherPersona.text), findsNothing);
    expect(find.text('设定文本'), findsNothing);
  });

  testWidgets('人格页支持纯文本导入、编辑、分享复制与删除自定义人格', (tester) async {
    String? copiedText;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copiedText = (call.arguments as Map)['text'] as String?;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await pumpPage(tester, const PersonaPage());
    await waitFor(tester, find.byKey(const ValueKey('persona-import-entry')));

    // 打开导入对话框，粘贴纯文本并识别保存。
    await tester.tap(find.byKey(const ValueKey('persona-import-entry')));
    await waitFor(tester, find.text('识别纯文本'));

    const sharedRaw = '''知新人格
名称：严谨审题
说明：先逐条核对题干条件再动笔
作者：陈英硕
---
先列出全部已知条件，再给出解法。''';
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), sharedRaw);
    await tester.tap(find.text('识别纯文本'));
    await tester.pump();
    await tester.tap(find.text('保存'));
    await waitFor(tester, find.text('自定义人格'));
    expect(find.text('严谨审题'), findsOneWidget);
    expect(find.text('先逐条核对题干条件再动笔'), findsOneWidget);

    // 打开自定义人格菜单：分享纯文本、编辑、删除。
    await tester.tap(find.bySemanticsLabel('严谨审题操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('分享纯文本'));
    await tester.pumpAndSettle();
    expect(copiedText, contains('名称：严谨审题'));
    expect(copiedText, contains('先列出全部已知条件，再给出解法。'));

    await tester.tap(find.bySemanticsLabel('严谨审题操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('编辑'));
    await waitFor(tester, find.text('编辑人格'));
    await tester.enterText(find.byType(TextField).at(0), '严谨审题二版');
    await tester.tap(find.text('保存'));
    await waitFor(tester, find.text('严谨审题二版'));

    await tester.tap(find.bySemanticsLabel('严谨审题二版操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await waitFor(tester, find.text('删除「严谨审题二版」'));
    await tester.tap(find.widgetWithText(forui.FButton, '删除'));
    for (var round = 0; round < 100; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      if (find.text('严谨审题二版').evaluate().isEmpty) break;
    }
    expect(find.text('严谨审题二版'), findsNothing);
    expect(find.text('自定义人格'), findsNothing);
  });

  testWidgets('人格导入的格式错误在保存前逐项说明，改好之后才保存', (tester) async {
    await pumpPage(tester, const PersonaPage());
    await waitFor(tester, find.byKey(const ValueKey('persona-import-entry')));
    await tester.tap(find.byKey(const ValueKey('persona-import-entry')));
    await waitFor(tester, find.text('识别纯文本'));

    // 只贴一段正文：识别之后名称、说明与作者仍是空的，保存先说明缺哪一项。
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), '先列出全部已知条件，再给出解法。');
    await tester.tap(find.text('识别纯文本'));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.tap(find.text('保存'));
    await tester.pump(const Duration(milliseconds: 200));
    // FTextField 的字段错误要下一帧才进入组件树，补一帧再断言。
    await tester.pump();
    expect(find.text('人格名称不能为空'), findsOneWidget, reason: '格式错误先说缺名称');

    // 补全名称与说明之后，超长的设定文本按码位算出超出多少字。
    await tester.enterText(find.byType(TextField).at(1), '严谨审题');
    await tester.enterText(find.byType(TextField).at(2), '先逐条核对题干条件再动笔');
    await tester.enterText(find.byType(TextField).at(3), '我');
    await tester.enterText(
      find.byType(TextField).at(4),
      '长' * (personaTextLimit + 1),
    );
    await tester.pump();
    await tester.ensureVisible(find.text('保存'));
    await tester.tap(find.text('保存'));
    // 按钮按下与松开的动画计时器走完，别把计时器留给用例收尾检查。
    await tester.pump(const Duration(milliseconds: 200));
    // FTextField 的字段错误要下一帧才进入组件树，补一帧再断言。
    await tester.pump();

    expect(
      find.textContaining('超出上限'),
      findsOneWidget,
      reason: '超长设定说明超出多少字，不静默截断',
    );
    // 对话框仍在：页面上四张人格卡各有一节“设定文本”，对话框里的这一项是第五个。
    expect(find.text('设定文本'), findsOneWidget, reason: '格式错误时对话框不关闭，改好之后可以再保存');
  });

  testWidgets('人格清单读不出来时说明读取失败，恢复内置人格后回到正常清单', (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    await pumpHost(
      tester,
      home: const SizedBox.shrink(),
      navigatorKey: navigator,
    );
    // 先把 persona.items 写成不是 JSON 数组的内容，再打开人格页，模拟配置损坏。
    await tester.runAsync(() async {
      await scope!.testing.db.writeGenerated(
        (db) => db.saveAppMetadata(
          personaItemsKey,
          '{"不是数组":true}',
          '2026-12-05 10:00:00',
        ),
      );
    });
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const PersonaPage()),
    );

    await waitFor(tester, find.textContaining('人格清单读不出来'), rounds: 150);
    await tester.pumpAndSettle();
    expect(find.text('恢复内置人格'), findsOneWidget, reason: '读不出来时给出恢复入口');
    expect(
      find.text('温和讲题'),
      findsWidgets,
      reason: '读不出来时保留上一次读到的人格，不静默换成别的清单',
    );

    await tester.tap(find.text('恢复内置人格'));
    await waitForGone(tester, find.textContaining('人格清单读不出来'));
    await waitFor(tester, find.text('温和讲题'));
    expect(find.text('恢复内置人格'), findsNothing, reason: '恢复之后不再提示读取失败');
    expect(tester.takeException(), isNull);
  });
}
