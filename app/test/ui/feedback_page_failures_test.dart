// 反馈页在失败与降级时的说法：带上诊断摘要时列出具体的几条错误、提交被同意
// 状态拒绝、服务端按 code 给出的几种说明、未知异常留重试，以及没有注入提交实现
// 时确实走账号服务里的反馈入口。

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/feedback_service.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/diagnostics/crash_log.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/ui/features/feedback_page.dart';
import 'package:zhixin/ui/features/legal_document.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  late FakeServer server;

  setUp(() {
    server = FakeServer();
  });

  Future<void> pumpPage(
    WidgetTester tester,
    FeedbackSubmitter submit, {
    ValueNotifier<bool>? networkAllowed,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1600),
      networkAllowed: networkAllowed,
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
      home: FeedbackPage(submit: submit),
    );
    await waitFor(tester, find.text('提交反馈'), rounds: 150);
  }

  Finder contentField() => find.byType(EditableText).first;

  Future<void> submit(WidgetTester tester) async {
    final button = find.text('提交反馈');
    await tester.ensureVisible(button);
    await tester.pump();
    await tester.tap(button);
    await tester.pump();
  }

  testWidgets('诊断摘要列出最近几条错误，提交时带的就是预览里的几行', (tester) async {
    // 本机诊断写在应用根使用的同一个目录里：反馈页读的是这份记录，前缀由模拟的
    // 路径提供方给出。
    final log = CrashLog(filesDir: directory.path);
    log.recordLaunch();
    log.record(StateError('同步里的一条错误'), StackTrace.current, kind: 'sync');
    log.record(ArgumentError('数据库里的一条错误'), StackTrace.current, kind: 'db');

    FeedbackDraft? submitted;
    await pumpPage(tester, (draft) async {
      submitted = draft;
      return ServerFeedbackReceipt(id: 'feedback-1');
    });

    await tester.enterText(contentField(), '带上本机诊断的反馈');
    await tester.pump();
    await tester.tap(find.text('附带本机诊断摘要'));
    await tester.pumpAndSettle();

    expect(find.textContaining('启动次数：2'), findsOneWidget);
    expect(find.textContaining('最近 2 条错误（最多带 5 条）'), findsOneWidget);
    expect(find.textContaining('同步里的一条错误'), findsOneWidget);
    expect(find.textContaining('数据库里的一条错误'), findsOneWidget);

    await submit(tester);
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);
    expect(submitted!.diagnostics, contains('启动次数：2'));
    expect(submitted!.diagnostics, contains('最近 2 条错误'));
    expect(submitted!.diagnostics, contains('同步里的一条错误'));
    expect(submitted!.diagnostics, isNot(contains('stack')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交被拒绝时按服务端给的原因说明，未知异常留重试按钮', (tester) async {
    final failures = <Object>[
      const FeedbackConsentRequired(),
      const ServerProblem(code: 'payload_too_large', status: 413),
      const ServerProblem(code: 'unavailable', status: 503),
      StateError('测试注入：提交实现炸了'),
    ];
    var attempts = 0;
    await pumpPage(tester, (draft) async {
      attempts++;
      if (failures.isEmpty) return ServerFeedbackReceipt(id: 'feedback-2');
      throw failures.removeAt(0);
    });

    await tester.enterText(contentField(), '提交失败也要留下内容');
    await tester.pump();

    // 同意状态要求重新同意：说明里带上已经填写的内容还在。
    await submit(tester);
    await waitFor(
      tester,
      find.text('同意《用户须知》与《隐私政策》之后才能提交反馈。已经填写的内容还在'),
      rounds: 100,
    );
    expect(
      find.widgetWithText(forui.FButton, '重试'),
      findsNothing,
      reason: '同意状态的问题不是重试能解决的',
    );

    // 服务端拒绝的几种原因各有一句说明，按钮都还能再点。
    await submit(tester);
    await waitFor(tester, find.text('反馈内容超过服务端允许的大小，请精简之后再提交'), rounds: 100);
    await submit(tester);
    await waitFor(tester, find.text('服务端暂时不可用，反馈没有提交。可以稍后再试'), rounds: 100);

    // 未知异常给统一说明，原提交按钮可重试。
    await submit(tester);
    await waitFor(tester, find.textContaining('提交反馈没有完成'), rounds: 100);
    expect(find.textContaining('已经填写的内容还在'), findsOneWidget);
    expect(
      tester.widget<EditableText>(contentField()).controller.text,
      '提交失败也要留下内容',
      reason: '失败不丢已经填写的内容',
    );

    await tester.ensureVisible(find.widgetWithText(forui.FButton, '重试'));
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);
    expect(attempts, 5);
    expect(find.text('回执编号：feedback-2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提交途中撤销同意后禁用重试按钮并保留同意提示，不再发请求', (tester) async {
    final allowed = ValueNotifier(true);
    addTearDown(allowed.dispose);
    var attempts = 0;
    await pumpPage(tester, (draft) async {
      attempts++;
      throw const ServerProblem.offline('测试断网');
    }, networkAllowed: allowed);

    await tester.enterText(contentField(), '断网之后又撤销同意');
    await tester.pump();
    await submit(tester);
    await waitFor(tester, find.textContaining('无法连接服务端'), rounds: 100);
    expect(find.widgetWithText(forui.FButton, '重试'), findsOneWidget);

    // 撤销同意之后，即使此前处于可重试状态，提交按钮也必须禁用，避免静默无响应。
    allowed.value = false;
    await tester.pump();
    final retryButton = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '重试'),
    );
    expect(retryButton.onPress, isNull);
    await tester.ensureVisible(find.widgetWithText(forui.FButton, '重试'));
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await tester.pumpAndSettle();
    expect(find.textContaining('同意《用户须知》与《隐私政策》之后才能提交反馈'), findsWidgets);
    expect(attempts, 1, reason: '没有同意时不再发请求');

    // 没有同意时页面给出打开用户须知的入口，点开就是应用内的文档页。
    await tester.ensureVisible(find.text('查看用户须知'));
    await tester.tap(find.text('查看用户须知'));
    await tester.pumpAndSettle();
    expect(find.byType(LegalDocumentPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('不注入提交实现时走账号服务，回执编号来自服务端', (tester) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1600),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: server.client),
      home: const FeedbackPage(),
    );
    await waitFor(tester, find.text('提交反馈'), rounds: 150);

    await tester.enterText(contentField(), '不注入提交实现的反馈');
    await tester.pump();
    await submit(tester);
    await waitFor(tester, find.text('反馈已提交'), rounds: 150);

    expect(find.text('回执编号：feedback-1'), findsOneWidget);
    expect(server.feedbacks, hasLength(1));
    expect(server.feedbacks.single['content'], '不注入提交实现的反馈');
    expect(find.textContaining('提交时间：'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
