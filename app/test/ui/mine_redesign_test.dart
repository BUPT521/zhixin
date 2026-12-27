import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/mine_page.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 我的页账号卡：账号、同步状态与今日积分三行，免费额度剩余与购买余额分开写；
/// 下方按常用、数据与备份、其他三组排列，未登录时给出简短说明与登录入口。
void main() {
  registerWorkspaceTests();

  const email = 'mine-redesign@example.com';

  late FakeServer server;
  late ValueNotifier<int> active;
  Completer<void>? quotaGate;
  var requests = 0;
  late GlobalKey<NavigatorState> navigator;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    quotaGate = null;
    requests = 0;
    navigator = GlobalKey<NavigatorState>();
  });

  /// 在 FakeServer 前面接一层只改 `/v1/llm/quota` 的客户端：其余注册、资料与
  /// 同步请求仍交给 FakeServer，额度响应按用例给的 JSON 返回。
  http.Client quotaClient(
    Map<String, Object?> quota, {
    Future<http.Response> Function(http.Request request)? onBalance,
  }) {
    final inner = server.client;
    return MockClient((request) async {
      if (request.url.path == '/v1/llm/quota') {
        requests++;
        await quotaGate?.future;
        if (quota.isEmpty) return http.Response('{}', 503);
        return http.Response(
          jsonEncode(quota),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }
      if (request.url.path == '/v1/me/model-quota-purchases/quota' &&
          onBalance != null) {
        return onBalance(request);
      }
      final forwarded = http.Request(request.method, request.url)
        ..headers.addAll(request.headers)
        ..bodyBytes = request.bodyBytes;
      final response = await inner.send(forwarded);
      return http.Response.fromStream(response);
    });
  }

  Future<void> openMine(
    WidgetTester tester, {
    bool signedIn = false,
    Map<String, Object?>? quota,
    Future<http.Response> Function(http.Request request)? onBalance,
    Size size = const Size(390, 2600),
    double textScale = 1,
  }) async {
    if (textScale != 1) {
      tester.platformDispatcher.textScaleFactorTestValue = textScale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    }
    final client = quota == null
        ? server.client
        : quotaClient(quota, onBalance: onBalance);
    scope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: size,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: client),
    );
    if (signedIn) {
      await tester.runAsync(() async {
        await scope!.accountServices.account.register(
          identifier: email,
          password: 'password123',
          code: '123456',
        );
        await scope!.accountServices.account.setAutoSync(false);
      });
    }
    active = ValueNotifier<int>(3);
    addTearDown(active.dispose);
    navigator.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => MinePage(activeTab: active)),
    );
    await waitFor(tester, find.byType(MinePage), rounds: 150);
    await waitFor(
      tester,
      signedIn ? find.text('立即同步') : find.text('未登录'),
      rounds: 300,
    );
    await settle(tester);
  }

  Finder inAccountCard(Finder finder) =>
      find.descendant(of: find.byType(forui.FCard), matching: finder);

  testWidgets('同一账号切回我的时保留两列积分，刷新完成后原位更新', (tester) async {
    final quota = {
      'day': '2026-12-17',
      'used_points': 23,
      'free_points': 50,
      'chat_used_points': 23,
      'embedding_used_points': 0,
      'pdf_used_points': 0,
      'charged_points': 0,
      'remaining_points': 1280,
    };
    await openMine(tester, signedIn: true, quota: quota);
    await waitFor(tester, find.text('27 积分'), rounds: 300);
    await settle(tester);
    final before = requests;
    final balance = find.byKey(const ValueKey('mine-purchase-balance'));
    final rect = tester.getRect(balance);
    quotaGate = Completer<void>();
    active.value = 0;
    active.value = 3;
    for (var i = 0; i < 150 && requests == before; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
    }
    await tester.pump();
    expect(requests, greaterThan(before));
    expect(find.text('27 积分'), findsOneWidget);
    expect(find.text('1,280 积分'), findsOneWidget);
    expect(tester.getRect(balance), rect);
    quota['used_points'] = 24;
    quotaGate!.complete();
    await waitFor(tester, find.text('26 积分'), rounds: 300);
    quota.clear();
    active.value = 0;
    active.value = 3;
    await waitFor(tester, find.text('上次购买余额'), rounds: 300);
    expect(find.text('26 积分'), findsOneWidget);
    expect(find.text('1,280 积分'), findsOneWidget);
    expect(tester.getRect(balance), rect);
  });

  testWidgets('账号卡显示账号、同步状态，免费额度剩余与购买余额分开两列', (tester) async {
    await openMine(
      tester,
      signedIn: true,
      quota: const {
        'day': '2026-12-17',
        'used_points': 23,
        'free_points': 50,
        'chat_used_points': 23,
        'embedding_used_points': 0,
        'pdf_used_points': 0,
        'charged_points': 0,
        'remaining_points': 1280,
      },
    );
    await waitFor(tester, find.text('27 积分'), rounds: 300);
    await settle(tester);

    // 账号行：头像旁的账号名与右侧同步状态标。
    expect(inAccountCard(find.text(email)), findsOneWidget);
    expect(inAccountCard(find.text('待首次同步')), findsOneWidget);
    // 同步状态行：上次同步时间；还没有同步过时写说明，不写“已同步”。
    expect(inAccountCard(find.text('上次同步')), findsOneWidget);
    expect(inAccountCard(find.text('还没有同步过')), findsOneWidget);
    expect(find.text('已同步'), findsNothing);

    // 今日积分：免费剩余 = 免费额度 50 - 已用 23 = 27；购买余额取 remaining_points。
    expect(inAccountCard(find.text('今日免费额度剩余')), findsOneWidget);
    expect(
      find.ancestor(
        of: find.byKey(const ValueKey('mine-free-quota')),
        matching: find.byType(IntrinsicHeight),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mine-free-quota')),
        matching: find.text('27 积分'),
      ),
      findsOneWidget,
    );
    expect(inAccountCard(find.text('购买余额')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mine-purchase-balance')),
        matching: find.text('1,280 积分'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('未开通购买积分'), findsNothing);
    expect(find.textContaining('只显示免费额度'), findsNothing);
    // 旧文案把免费与已用混成一行，不再出现。
    expect(find.text('今日模型额度'), findsNothing);

    // 两个按钮仍在。
    expect(inAccountCard(find.text('立即同步')), findsOneWidget);
    expect(inAccountCard(find.text('账号管理')), findsOneWidget);

    // 三组入口与去重后的入口标题都按优先级排列，不再重复出现“账号与同步管理”和双“关于”。
    for (final heading in const ['常用', '数据与备份', '其他']) {
      expect(find.text(heading), findsOneWidget, reason: heading);
    }
    expect(find.widgetWithText(GroupRow, '账号与同步管理'), findsNothing);
    await waitFor(tester, find.text('温和讲题'), rounds: 300);
    expect(
      find.descendant(
        of: find.widgetWithText(GroupRow, '对话与学习风格'),
        matching: find.text('温和讲题'),
      ),
      findsOneWidget,
    );
    final settingsChevron = tester.getRect(
      find.descendant(
        of: find.widgetWithText(GroupRow, '设置'),
        matching: find.byIcon(FLucideIcons.chevronRight),
      ),
    );
    final styleRow = find.widgetWithText(GroupRow, '对话与学习风格');
    final styleChevron = tester.getRect(
      find.descendant(
        of: styleRow,
        matching: find.byIcon(FLucideIcons.chevronRight),
      ),
    );
    final styleValue = tester.getRect(
      find.descendant(of: styleRow, matching: find.text('温和讲题')),
    );
    expect(styleChevron.right, closeTo(settingsChevron.right, 0.1));
    expect(styleValue.right, lessThanOrEqualTo(styleChevron.left));
    expect(styleChevron.left - styleValue.right, closeTo(8, 0.5));
    for (final title in const [
      '学习记忆',
      '对话与学习风格',
      '设置',
      '云端备份',
      '导出本地备份',
      '从本地备份恢复',
      '另存阅读副本',
      '回收站',
      '反馈',
      '关于',
    ]) {
      expect(
        find.widgetWithText(GroupRow, title),
        findsOneWidget,
        reason: '入口「$title」应仍在',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('未开通购买积分时不显示购买余额一列，也不额外说明未开通', (tester) async {
    await openMine(
      tester,
      signedIn: true,
      quota: const {
        'day': '2026-12-17',
        'used_points': 10,
        'free_points': 40,
        'chat_used_points': 10,
        'embedding_used_points': 0,
        'pdf_used_points': 0,
      },
    );
    await waitFor(tester, find.text('30 积分'), rounds: 300);
    await settle(tester);

    expect(inAccountCard(find.text('今日免费额度剩余')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mine-free-quota')),
        matching: find.text('30 积分'),
      ),
      findsOneWidget,
    );
    expect(find.text('购买余额'), findsNothing);
    expect(find.byKey(const ValueKey('mine-purchase-balance')), findsNothing);
    expect(find.textContaining('未开通购买积分'), findsNothing);
    expect(find.textContaining('只显示免费额度'), findsNothing);
    // 没有余额字段时不编造 0 积分。
    expect(find.text('0 积分'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未登录时给出简短说明与登录入口，三组入口都在', (tester) async {
    await openMine(tester);

    expect(inAccountCard(find.text('未登录')), findsOneWidget);
    expect(inAccountCard(find.text('登录后可云同步与使用模型额度')), findsOneWidget);
    expect(
      inAccountCard(find.widgetWithText(forui.FButton, '登录')),
      findsOneWidget,
    );
    expect(find.text('立即同步'), findsNothing);
    expect(find.text('账号管理'), findsNothing);
    expect(find.text('今日免费额度剩余'), findsNothing);
    expect(find.text('购买余额'), findsNothing);
    expect(find.textContaining('只显示免费额度'), findsNothing);
    // 未登录不提供云端备份入口，其余入口都在。
    expect(find.widgetWithText(GroupRow, '云端备份'), findsNothing);
    expect(find.widgetWithText(GroupRow, '账号与同步管理'), findsNothing);
    for (final heading in const ['常用', '数据与备份', '其他']) {
      expect(find.text(heading), findsOneWidget, reason: heading);
    }
    for (final title in const [
      '学习记忆',
      '对话与学习风格',
      '设置',
      '导出本地备份',
      '从本地备份恢复',
      '另存阅读副本',
      '回收站',
      '反馈',
      '关于',
    ]) {
      expect(
        find.widgetWithText(GroupRow, title),
        findsOneWidget,
        reason: '入口「$title」应仍在',
      );
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄屏大字号时风格名称在入口标题下方左对齐', (tester) async {
    await openMine(tester, size: const Size(320, 640), textScale: 1.6);
    await waitFor(tester, find.text('温和讲题'), rounds: 300);
    final title = tester.getRect(find.text('对话与学习风格'));
    final value = tester.getRect(find.text('温和讲题'));
    expect(value.top, greaterThanOrEqualTo(title.bottom));
    expect(value.left, closeTo(title.left, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('账号卡在窄屏大字号下不溢出', (tester) async {
    await openMine(
      tester,
      signedIn: true,
      size: const Size(320, 700),
      textScale: 1.6,
      quota: const {
        'day': '2026-12-17',
        'used_points': 12,
        'free_points': 50,
        'charged_points': 0,
        'remaining_points': 1280,
      },
    );
    await waitFor(tester, find.text('38 积分'), rounds: 300);
    await settle(tester);
    expect(tester.takeException(), isNull, reason: '账号卡首屏');
    final scroll = find
        .descendant(
          of: find.byType(MinePage),
          matching: find.byType(Scrollable),
        )
        .first;
    for (var step = 0; step < 8; step++) {
      expect(tester.takeException(), isNull, reason: '第 ${step + 1} 屏');
      await tester.drag(scroll, const Offset(0, -300));
      await tester.pumpAndSettle();
    }
    expect(find.widgetWithText(GroupRow, '关于'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未打开过账号管理且缺少余额副本时补查余额并保持两列积分', (tester) async {
    final quota = <String, Object?>{
      'day': '2026-12-24',
      'used_points': 10,
      'free_points': 50,
      'charged_points': 0,
    };
    var balanceCalls = 0;
    await openMine(
      tester,
      signedIn: true,
      quota: quota,
      onBalance: (_) async {
        balanceCalls++;
        quota['remaining_points'] = 0;
        return http.Response(
          jsonEncode({'remaining': 0, 'total': 0, 'used': 0}),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      },
    );
    await waitFor(tester, find.text('40 积分'), rounds: 300);
    await settle(tester);

    expect(balanceCalls, 1);
    final freeRect = tester.getRect(
      find.byKey(const ValueKey('mine-free-quota')),
    );
    final balanceRect = tester.getRect(
      find.byKey(const ValueKey('mine-purchase-balance')),
    );
    expect(freeRect.top, balanceRect.top);
    expect(balanceRect.left, greaterThan(freeRect.right));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mine-purchase-balance')),
        matching: find.text('0 积分'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('购买积分余额暂时无法读取'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已开通购买积分但余额暂不可用时保留两列布局且窄屏不溢出', (tester) async {
    await openMine(
      tester,
      signedIn: true,
      size: const Size(320, 700),
      textScale: 1.6,
      quota: const {
        'day': '2026-12-24',
        'used_points': 12,
        'free_points': 50,
        'charged_points': 0,
      },
      onBalance: (_) async => http.Response(
        jsonEncode({
          'type': 'about:blank',
          'title': 'unavailable',
          'status': 503,
          'code': 'unavailable',
        }),
        503,
        headers: {'content-type': 'application/problem+json'},
      ),
    );
    await waitFor(tester, find.text('38 积分'), rounds: 300);
    await settle(tester);

    final freeRect = tester.getRect(
      find.byKey(const ValueKey('mine-free-quota')),
    );
    final balanceRect = tester.getRect(
      find.byKey(const ValueKey('mine-purchase-balance')),
    );
    expect(freeRect.top, balanceRect.top);
    expect(balanceRect.left, greaterThan(freeRect.right));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('mine-purchase-balance')),
        matching: find.text('暂时无法读取'),
      ),
      findsOneWidget,
    );
    expect(find.textContaining('购买积分余额暂时无法读取'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带右侧摘要文字的分组行把摘要与箭头贴齐右边缘', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: forui.FTheme(
          data: zhixinForuiTheme,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: GroupCard(
              children: [
                GroupRow(
                  icon: FLucideIcons.sparkles,
                  title: '对话与学习风格',
                  trailingText: '温和讲题',
                  onPress: () {},
                ),
                GroupRow(
                  icon: FLucideIcons.info,
                  title: '关于',
                  trailingText: '1.0.0',
                  onPress: () {},
                ),
                GroupRow(
                  icon: FLucideIcons.settings,
                  title: '设置',
                  onPress: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    Rect chevronOf(String title) => tester.getRect(
      find.descendant(
        of: find.widgetWithText(GroupRow, title),
        matching: find.byIcon(FLucideIcons.chevronRight),
      ),
    );
    final baseRight = chevronOf('设置').right;
    for (final (title, value) in const [('对话与学习风格', '温和讲题'), ('关于', '1.0.0')]) {
      final chevron = chevronOf(title);
      final trailing = tester.getRect(find.text(value));
      expect(chevron.right, closeTo(baseRight, 0.1), reason: '$title 箭头右对齐');
      expect(
        chevron.left - trailing.right,
        closeTo(8, 0.5),
        reason: '$title 摘要紧邻箭头',
      );
    }
    expect(tester.takeException(), isNull);
  });
}
