// 首次同意对话框：两份文件以书名号出现在正文里，点开走应用内的文档页；回来
// 之后对话框还在，已经勾选的状态不丢。同意按钮只有在勾选之后才能按，匿名上报
// 开关的取值随同意一起返回给调用方；须知更新过时标题与说明换成另一套说法。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/ui/features/legal_document.dart';
import 'package:zhixin/ui/features/legal_links.dart';
import 'package:zhixin/ui/features/onboarding_consent.dart';
import 'package:zhixin/ui/shared/markdown_text.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  late GlobalKey<NavigatorState> navigator;
  late ({bool reportingEnabled})? choice;

  setUp(() {
    useFakeSecureStorage();
    navigator = GlobalKey<NavigatorState>();
    choice = null;
  });

  /// 装应用根，首页上放一颗按钮打开同意对话框；对话框打开的文档页要能读到
  /// 应用内的用户须知，所以宿主必须是真实的应用根。
  Future<void> pumpDialog(
    WidgetTester tester, {
    bool update = false,
    bool reportingEnabled = false,
    Size size = const Size(390, 1600),
  }) async {
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: size,
      home: Builder(
        builder: (context) => Center(
          child: TextButton(
            onPressed: () async {
              choice = await showOnboardingConsent(
                context,
                update: update,
                reportingEnabled: reportingEnabled,
              );
            },
            child: const Text('打开同意对话框'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开同意对话框'));
    await tester.pumpAndSettle();
  }

  forui.FButton agreeButton(WidgetTester tester) =>
      tester.widget<forui.FButton>(find.widgetWithText(forui.FButton, '同意并继续'));

  Future<void> tapSwitch(WidgetTester tester, String label) async {
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  testWidgets('同意按钮只有勾选之后才能按，匿名上报开关的取值随同意返回', (tester) async {
    await pumpDialog(tester);

    expect(find.text('用户须知与隐私政策'), findsOneWidget);
    expect(find.textContaining('同意后即可登录、使用在线讲解、云同步与自动检查更新'), findsOneWidget);
    expect(find.text('本人已阅读并同意《用户须知》与《隐私政策》'), findsOneWidget);
    expect(find.text('匿名使用统计与崩溃报告'), findsOneWidget);
    expect(agreeButton(tester).onPress, isNull, reason: '没有勾选就不同意');
    expect(find.widgetWithText(forui.FButton, '暂时退出'), findsOneWidget);

    await tapSwitch(tester, '本人已阅读并同意《用户须知》与《隐私政策》');
    expect(agreeButton(tester).onPress, isNotNull, reason: '勾选之后可以同意');
    // 分项：勾选同意不等于打开匿名上报，两个开关各自取值。
    await tapSwitch(tester, '匿名使用统计与崩溃报告');

    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await tester.pumpAndSettle();
    expect(choice, isNotNull);
    expect(choice!.reportingEnabled, isTrue, reason: '打开匿名上报之后同意，返回的是打开');
    expect(find.text('用户须知与隐私政策'), findsNothing, reason: '同意之后对话框收起');
    expect(tester.takeException(), isNull);
  });

  testWidgets('统计范围直接显示在开关下方，点说明不会开启统计或同意隐私政策', (tester) async {
    await pumpDialog(tester);
    final explanation = find.textContaining('不含学习内容，不关联账号');
    expect(explanation, findsOneWidget);
    expect(find.textContaining('每天最多发送一次'), findsOneWidget);
    expect(find.textContaining('错误类型与代码位置'), findsOneWidget);
    expect(find.textContaining('设置 → 隐私与更新'), findsOneWidget);
    expect(find.text('收集哪些信息？'), findsNothing);
    expect(
      tester.getTopLeft(explanation).dy,
      greaterThan(tester.getBottomLeft(find.text('匿名使用统计与崩溃报告')).dy),
    );
    await tester.tapAt(tester.getCenter(explanation));
    await tester.pumpAndSettle();
    expect(agreeButton(tester).onPress, isNull);
    await tapSwitch(tester, '本人已阅读并同意《用户须知》与《隐私政策》');
    await tester.tap(find.widgetWithText(forui.FButton, '同意并继续'));
    await tester.pumpAndSettle();
    expect(choice!.reportingEnabled, isFalse);
  });

  testWidgets('须知更新过的设备上标题与说明换成更新的一套', (tester) async {
    await pumpDialog(tester, update: true);

    expect(find.text('用户须知与隐私政策已更新'), findsOneWidget);
    expect(find.textContaining('同意后可继续使用'), findsOneWidget);
    expect(
      find.textContaining('暂时退出会关闭应用，下次启动时再确认'),
      findsOneWidget,
      reason: '更新之后同样只有同意与暂时退出两个出口',
    );
    expect(agreeButton(tester).onPress, isNull);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 568), const Size(568, 320)]) {
    testWidgets('大字号同意弹窗避开系统栏，按钮靠右，正文能滚动到底 $size', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.6;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final landscape = size.width > size.height;
      final padding = landscape
          ? const FakeViewPadding(left: 40, bottom: 20)
          : const FakeViewPadding(top: 44, bottom: 24);
      tester.view.padding = padding;
      tester.view.viewPadding = padding;
      addTearDown(tester.view.resetPadding);
      addTearDown(tester.view.resetViewPadding);
      await pumpDialog(tester, size: size);

      final title = tester.getRect(find.text('用户须知与隐私政策'));
      final confirm = tester.getRect(
        find.widgetWithText(forui.FButton, '同意并继续'),
      );
      expect(title.top, greaterThanOrEqualTo(padding.top));
      expect(title.left, greaterThanOrEqualTo(padding.left));
      if (!landscape) {
        expect(title.width, greaterThanOrEqualTo(264));
      }
      expect(confirm.bottom, lessThanOrEqualTo(size.height - padding.bottom));
      final body = find.textContaining('错误类型与代码位置');
      await tester.ensureVisible(body);
      await tester.pumpAndSettle();
      final rect = tester.getRect(body);
      expect(confirm.right, closeTo(rect.right, 1));
      expect(
        rect.bottom,
        lessThanOrEqualTo(
          landscape
              ? size.height - padding.bottom
              : tester
                    .getTopLeft(find.widgetWithText(forui.FButton, '暂时退出'))
                    .dy,
        ),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('对话框里打开用户须知，回来之后勾选状态不丢', (tester) async {
    await pumpDialog(tester);
    await tapSwitch(tester, '本人已阅读并同意《用户须知》与《隐私政策》');

    Rect linkRect(String label) =>
        tester.getRect(find.widgetWithText(LegalTextLink, label));
    final terms = linkRect('《用户须知》');
    final privacy = linkRect('《隐私政策》');
    for (final rect in [terms, privacy]) {
      expect(rect.height, greaterThanOrEqualTo(44));
      expect(rect.width, greaterThanOrEqualTo(44));
    }
    expect(terms.overlaps(privacy), isFalse);
    // 点文字之外的上下留白也应打开对应文档。
    await tester.tapAt(terms.topCenter + const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    // 正文从当前实例读，读不到时回退到随包内置的那一份，离线也能读到全文。
    await waitFor(tester, find.byType(MarkdownText), rounds: 150);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('用户须知与隐私政策'), findsOneWidget, reason: '回来之后对话框还在');
    expect(agreeButton(tester).onPress, isNotNull, reason: '看过文件回来，刚才的勾选不丢');

    await tester.tapAt(privacy.bottomCenter - const Offset(0, 2));
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.text('用户须知与隐私政策'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
