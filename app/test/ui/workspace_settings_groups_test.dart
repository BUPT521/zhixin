// 设置页的分组入口与保存失败路径：拍照方式、对话风格、匿名统计、用户须知、
// 清空全部记录，以及首读失败之后的重试。
//
// 外观、检查更新与设置提示本身在 settings_update_test.dart 与
// workspace_settings_notices_test.dart 里覆盖；这里只补各组入口与写入失败时
// 页面怎么退回原值、在哪里说明。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/active_report_service.dart';
import 'package:zhixin/application/settings_service.dart';
import 'package:zhixin/domain/models/write_result.dart';
import 'package:zhixin/platform/app_info.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/design/zhixin_switch.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/features/settings_page.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 读设置项、保存拍照方式与清空记录都会按需失败的设置服务。
class _FlakySettings extends SettingsService {
  _FlakySettings(SettingsService base)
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

  bool failWatch = false;
  bool failCamera = false;
  bool failReset = false;

  @override
  Stream<SettingsView> watchSettings() {
    if (failWatch) {
      return Stream<SettingsView>.error(StateError('模拟读取设置项失败'));
    }
    return super.watchSettings();
  }

  @override
  Future<WriteResult> setUseSystemCamera(bool value) async {
    if (failCamera) throw StateError('模拟保存拍照方式失败');
    return super.setUseSystemCamera(value);
  }

  @override
  Future<void> resetAllData() async {
    if (failReset) throw StateError('模拟清空本机记录失败');
    return super.resetAllData();
  }
}

/// 第一次保存匿名统计时失败，重试只写本机偏好。
class _FailingActiveReport extends ActiveReportService {
  _FailingActiveReport(ActiveReportService base)
    : super(
        store: base.store,
        signedIn: base.signedIn,
        serverBaseUrl: base.serverBaseUrl,
        crashLog: base.crashLog,
        appVersion: base.appVersion,
        platform: base.platform,
        clientFactory: base.clientFactory,
        retryDelay: base.retryDelay,
      );

  int _attempts = 0;

  @override
  Future<void> setEnabled(bool value) async {
    if (_attempts++ == 0) throw StateError('模拟保存匿名统计开关失败');
    await store.setEnabled(value);
  }
}

void main() {
  registerWorkspaceTests();

  setUp(() {
    useFakeSecureStorage();
  });

  /// 把页面看到的服务换成替身；没换的那一组沿用装配出来的那一份。
  void replaceServices({SettingsService? edit, AccountServices? account}) {
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: current.chat,
        study: current.study,
        library: current.library,
        memory: current.memory,
        settings: SettingsServices(
          edit: edit ?? current.settings.edit,
          embedding: current.settings.embedding,
          personas: current.settings.personas,
          aiFactory: current.settings.aiFactory,
        ),
        data: current.data,
        account: account ?? current.account,
      ),
    );
  }

  /// 装应用根，（可选）把服务换成替身，再推入设置页。
  Future<void> openSettings(
    WidgetTester tester, {
    _FlakySettings Function(SettingsService base)? edit,
    AccountServices Function(AccountServices base)? account,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1700),
    );
    scope = appScope;
    if (edit != null || account != null) {
      replaceServices(
        edit: edit?.call(appScope.settings.edit),
        account: account?.call(appScope.accountServices),
      );
    }
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );
    await waitFor(tester, find.text('外观'), rounds: 300);
    await tester.pumpAndSettle();
  }

  /// 开关的值要靠一条新的设置项读回来；每轮画一帧并放行一小段真异步。
  Future<void> waitForSwitch(
    WidgetTester tester,
    Finder finder, {
    required bool value,
  }) async {
    for (var round = 0; round < 200; round++) {
      await tester.pump(const Duration(milliseconds: 50));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      if (tester.widget<ZhixinSwitch>(finder).value == value) return;
    }
    fail('开关没有落到 $value');
  }

  testWidgets('从我的进入设置，开关与普通入口的标题、图标和箭头沿用同一列', (tester) async {
    await openApp(tester, size: const Size(390, 1150));
    await tester.tap(
      find.descendant(
        of: find.byType(ZhixinBottomBar),
        matching: find.text('我的'),
      ),
    );
    await settle(tester);
    final titleLeft = tester.getTopLeft(find.text('设置')).dx;
    final iconLeft = tester.getTopLeft(find.byIcon(FLucideIcons.settings)).dx;
    double arrowRight(String title) => tester
        .getTopRight(
          find.descendant(
            of: find.widgetWithText(GroupRow, title),
            matching: find.byIcon(FLucideIcons.chevronRight),
          ),
        )
        .dx;
    final right = arrowRight('设置');
    await tester.tap(find.text('设置'));
    await waitFor(tester, find.text('拍照使用系统相机'));
    await settle(tester);

    for (final title in [
      '拍照使用系统相机',
      '回答进度通知',
      '匿名使用统计与崩溃报告',
      '用户须知与隐私政策',
      '检查更新',
      '清空全部记录',
    ]) {
      expect(
        tester.getTopLeft(find.text(title)).dx,
        closeTo(titleLeft, 0.1),
        reason: title,
      );
    }
    expect(
      tester.getTopLeft(find.byIcon(FLucideIcons.camera)).dx,
      closeTo(iconLeft, 0.1),
    );
    for (final title in ['用户须知与隐私政策', '检查更新', '清空全部记录']) {
      expect(arrowRight(title), closeTo(right, 0.1), reason: title);
    }
    expect(find.text('已同意').hitTestable(), findsOneWidget);
    expect(
      tester.getCenter(find.text('已同意')).dy,
      closeTo(tester.getCenter(find.text('用户须知与隐私政策')).dy, 0.5),
    );
  });

  testWidgets('窄屏大字号时同意状态和版本号移到标题下方', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await openSettings(tester);
    tester.view.physicalSize = const Size(320, 1700);
    await tester.pumpAndSettle();
    for (final (title, value) in [
      ('用户须知与隐私政策', '已同意'),
      ('检查更新', appVersionLabel),
    ]) {
      final label = tester.getRect(find.text(title));
      final summary = tester.getRect(find.text(value));
      expect(summary.left, closeTo(label.left, 0.5), reason: title);
      expect(summary.top, greaterThanOrEqualTo(label.bottom), reason: title);
    }
  });

  testWidgets('拍照方式保存之后开关换到新值，保存失败时保持原样并就地说明', (tester) async {
    await openSettings(tester);
    final camera = find.ancestor(
      of: find.text('拍照使用系统相机'),
      matching: find.byType(ZhixinSwitch),
    );
    await scrollSettingsTo(tester, camera);
    expect(tester.widget<ZhixinSwitch>(camera).value, isFalse);
    expect(
      await tester.runAsync(() => scope!.settings.edit.useSystemCamera()),
      isFalse,
    );

    // 保存成功：拍照方式写在 app_meta 里，保存之后换一条新流把开关带到新值。
    await tester.tap(find.text('拍照使用系统相机'));
    await waitForSwitch(tester, camera, value: true);
    expect(
      await tester.runAsync(() => scope!.settings.edit.useSystemCamera()),
      isTrue,
    );

    // 保存失败：开关留在原值，说明挂在学习这一段卡片下方。
    final flaky = _FlakySettings(scope!.settings.edit)..failCamera = true;
    replaceServices(edit: flaky);
    await scrollSettingsTo(tester, find.text('拍照使用系统相机'));
    await tester.tap(find.text('拍照使用系统相机'));
    await waitFor(tester, find.textContaining('保存拍照方式没有完成'));
    expect(find.textContaining('拍照方式保持原样'), findsOneWidget);
    expect(
      tester.widget<ZhixinSwitch>(camera).value,
      isTrue,
      reason: '失败时开关退回原来的值',
    );
    expect(
      await tester.runAsync(() => scope!.settings.edit.useSystemCamera()),
      isTrue,
    );

    flaky.failCamera = false;
    await tester.tap(find.text('拍照使用系统相机'));
    await waitForSwitch(tester, camera, value: false);
    expect(find.textContaining('保存拍照方式没有完成'), findsNothing);
  });

  testWidgets('读设置项失败时页顶说明并给重试，恢复之后说明收起', (tester) async {
    late _FlakySettings flaky;
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(390, 1700),
    );
    scope = appScope;
    flaky = _FlakySettings(appScope.settings.edit)..failWatch = true;
    replaceServices(edit: flaky);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
    );

    await waitFor(tester, find.textContaining('读取设置没有完成'), rounds: 300);
    expect(find.textContaining('现有设置没有改动'), findsOneWidget);
    expect(find.textContaining('请在顶部重试'), findsOneWidget);
    expect(find.byType(InlineNotice), findsOneWidget);

    // 读法恢复正常之后点重试：重新订阅并再读一次本机配置。
    flaky.failWatch = false;
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitFor(tester, find.text('外观'), rounds: 300);
    await waitForGone(tester, find.textContaining('读取设置没有完成'));
    expect(find.byType(InlineNotice), findsNothing);
  });

  testWidgets('清空全部记录先确认，取消不动，确认之后给出结果，失败时就地说明', (tester) async {
    await openSettings(tester);
    final reset = find.text('清空全部记录');
    await scrollSettingsTo(tester, reset);

    await tester.tap(reset);
    await waitFor(tester, find.text('清空全部记录'), rounds: 100);
    await tester.pumpAndSettle();
    expect(find.textContaining('且无法撤销'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await waitForGone(tester, find.widgetWithText(forui.FButton, '取消'));
    expect(find.text('本机记录已清空'), findsNothing, reason: '取消时不清空');

    // 清空失败：说明留在危险操作这一段，记录没有被当作已清空。
    final flaky = _FlakySettings(scope!.settings.edit)..failReset = true;
    replaceServices(edit: flaky);
    await scrollSettingsTo(tester, reset);
    await tester.tap(reset);
    await waitFor(tester, find.widgetWithText(forui.FButton, '清空'));
    await tester.tap(find.widgetWithText(forui.FButton, '清空'));
    await waitFor(tester, find.textContaining('清空全部记录没有完成'));
    expect(find.textContaining('没有删掉的记录仍在原处'), findsOneWidget);
    expect(find.text('本机记录已清空'), findsNothing);

    // 再试一次成功：给出结果短提示。
    flaky.failReset = false;
    await scrollSettingsTo(tester, reset);
    await tester.tap(reset);
    await waitFor(tester, find.widgetWithText(forui.FButton, '清空'));
    await tester.tap(find.widgetWithText(forui.FButton, '清空'));
    await waitFor(tester, find.text('本机记录已清空'), rounds: 400);
    expect(find.textContaining('清空全部记录没有完成'), findsNothing);
  });

  testWidgets('匿名统计开关保存失败时退回原位；用户须知与对话风格两个入口', (tester) async {
    await openSettings(
      tester,
      account: (base) => AccountServices(
        account: base.account,
        backups: base.backups,
        sync: base.sync,
        activeReport: _FailingActiveReport(base.activeReport),
        updates: base.updates,
        feedback: base.feedback,
      ),
    );

    final reporting = find.ancestor(
      of: find.text('匿名使用统计与崩溃报告'),
      matching: find.byType(ZhixinSwitch),
    );
    await scrollSettingsTo(tester, reporting);
    expect(tester.widget<ZhixinSwitch>(reporting).value, isFalse);
    await tester.tap(find.text('匿名使用统计与崩溃报告'));
    await waitFor(tester, find.textContaining('设置没有保存，可以再试一次'));
    expect(
      tester.widget<ZhixinSwitch>(reporting).value,
      isFalse,
      reason: '失败时退回原值',
    );
    await tester.tap(find.text('匿名使用统计与崩溃报告'));
    await waitForGone(tester, find.textContaining('设置没有保存，可以再试一次'));
    expect(tester.widget<ZhixinSwitch>(reporting).value, isTrue);

    // 用户须知入口按当前是否同意显示状态，点开是文档页；对话与学习风格只在“我的”保留。
    await scrollSettingsTo(tester, find.text('用户须知与隐私政策'));
    expect(find.text('已同意'), findsOneWidget);
    await tester.tap(find.text('用户须知与隐私政策'));
    await waitFor(tester, find.byType(LegalDocumentPage), rounds: 300);
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    // 设置页还在栈里，文档页的返回键是后建的那一个。
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')).last);
    await tester.pumpAndSettle();

    expect(find.text('对话与学习风格'), findsNothing);
  });
}
