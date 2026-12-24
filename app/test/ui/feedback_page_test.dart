import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/feedback_service.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/platform/app_info.dart';
import 'package:zhixin/ui/features/feedback_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 反馈表单：必填、邮箱格式、成功回执、限流与网络失败；不要求登录。
void main() {
  registerWorkspaceTests();

  setUp(() async {
    useFakeSecureStorage();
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
      home: FeedbackPage(submit: submit),
    );
  }

  Finder contentField() => find.byType(EditableText).first;

  Finder contactField() => find.byType(EditableText).at(1);

  String fieldText(WidgetTester tester, Finder finder) =>
      tester.widget<EditableText>(finder).controller.text;

  Future<void> fill(
    WidgetTester tester, {
    String? content,
    String? contact,
  }) async {
    if (content != null) await tester.enterText(contentField(), content);
    if (contact != null) await tester.enterText(contactField(), contact);
    await tester.pump();
  }

  Future<void> tapSubmit(WidgetTester tester) async {
    await tester.ensureVisible(find.text('提交反馈'));
    await tester.pump();
    await tester.tap(find.text('提交反馈'));
    await tester.pump();
  }

  testWidgets('正文必填，联系邮箱要做格式校验', (tester) async {
    await pumpPage(
      tester,
      (draft) async => ServerFeedbackReceipt(id: 'feedback-1'),
    );
    await waitFor(tester, find.text('提交反馈'), rounds: 100);

    await tapSubmit(tester);
    expect(find.text('请先写反馈内容'), findsOneWidget);

    await fill(tester, content: '在记录页按下一步没有反应', contact: 'not-an-email');
    await tapSubmit(tester);
    await tester.pump();
    expect(find.text('联系邮箱格式不正确，请检查或留空'), findsOneWidget);

    // 清掉不合法的邮箱之后就通过本地校验，交给提交实现。
    await fill(tester, contact: '');
    await tapSubmit(tester);
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);
    expect(find.text('联系邮箱格式不正确，请检查或留空'), findsNothing);
  });

  testWidgets('提交成功后显示回执编号与时间，并自动带上版本与平台', (tester) async {
    FeedbackDraft? submitted;
    await pumpPage(tester, (draft) async {
      submitted = draft;
      return ServerFeedbackReceipt(
        id: 'feedback-9',
        createdAt: DateTime(2026, 11, 18, 10, 30),
      );
    });
    await waitFor(tester, find.text('提交反馈'), rounds: 100);

    await fill(
      tester,
      content: '  在记录页按“下一步”没有反应  ',
      contact: 'me@example.com',
    );
    await tapSubmit(tester);
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);

    expect(find.text('回执编号：feedback-9'), findsOneWidget);
    expect(
      find.text('提交时间：${formatDateTime(DateTime(2026, 11, 18, 10, 30))}'),
      findsOneWidget,
    );
    expect(submitted, isNotNull);
    expect(submitted!.content, '在记录页按“下一步”没有反应');
    expect(submitted!.contact, 'me@example.com');
    expect(submitted!.appVersion, appVersion);
    expect(submitted!.platform, 'android');
    expect(submitted!.diagnostics, isEmpty);
    // 提交成功之后清空输入，回执留在页面上。
    expect(fieldText(tester, contentField()), isEmpty);
  });

  testWidgets('第二条反馈离线失败时只保留新草稿，重试成功后显示新回执', (tester) async {
    final sent = <String>[];
    await pumpPage(tester, (draft) async {
      sent.add(draft.content);
      if (sent.length == 2) throw const ServerProblem.offline('测试断网');
      return ServerFeedbackReceipt(id: 'feedback-${sent.length}');
    });
    await waitFor(tester, find.text('提交反馈'), rounds: 100);
    await fill(tester, content: '第一条反馈');
    await tapSubmit(tester);
    await tester.pumpAndSettle();
    expect(find.text('回执编号：feedback-1'), findsOneWidget);

    await fill(tester, content: '第二条反馈', contact: 'reply@example.com');
    await tapSubmit(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('无法连接服务端'), findsOneWidget);
    expect(find.text('反馈已提交'), findsNothing);
    expect(find.text('回执编号：feedback-1'), findsNothing);
    expect(fieldText(tester, contentField()), '第二条反馈');
    expect(fieldText(tester, contactField()), 'reply@example.com');

    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitFor(tester, find.text('回执编号：feedback-3'), rounds: 100);
    expect(sent, ['第一条反馈', '第二条反馈', '第二条反馈']);
    expect(find.textContaining('无法连接服务端'), findsNothing);
  });

  testWidgets('限流期间保留草稿并禁止重复提交，到期后可以提交修改后的内容', (tester) async {
    final attempts = <String>[];
    await pumpPage(tester, (draft) async {
      attempts.add(draft.content);
      if (attempts.length == 1) {
        throw const ServerProblem(
          code: 'rate_limited',
          status: 429,
          retryAfterSeconds: 30,
        );
      }
      return ServerFeedbackReceipt(id: 'feedback-after-limit');
    });
    await waitFor(tester, find.text('提交反馈'), rounds: 100);

    await fill(tester, content: '提交太快也要保住内容');
    await tapSubmit(tester);
    await waitFor(tester, find.textContaining('请 30 秒后再试'), rounds: 100);

    expect(find.textContaining('已经填写的内容还在'), findsOneWidget);
    expect(fieldText(tester, contentField()), '提交太快也要保住内容');
    expect(find.widgetWithText(forui.FButton, '重试'), findsNothing);
    final button = find.widgetWithText(forui.FButton, '提交反馈');
    expect(tester.widget<forui.FButton>(button).onPress, isNull);
    await fill(tester, content: '等待期间补充的说明');
    await tester.pump(const Duration(seconds: 29));
    expect(tester.widget<forui.FButton>(button).onPress, isNull);
    expect(attempts, ['提交太快也要保住内容']);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.widget<forui.FButton>(button).onPress, isNotNull);
    await tapSubmit(tester);
    await waitFor(tester, find.text('回执编号：feedback-after-limit'), rounds: 100);
    expect(attempts, ['提交太快也要保住内容', '等待期间补充的说明']);
  });

  testWidgets('网络失败保留输入并给重试，重试成功后显示回执', (tester) async {
    var attempts = 0;
    await pumpPage(tester, (draft) async {
      attempts++;
      if (attempts == 1) throw const ServerProblem.offline('测试断网');
      return ServerFeedbackReceipt(
        id: 'feedback-10',
        createdAt: DateTime(2026, 11, 18, 11),
      );
    });
    await waitFor(tester, find.text('提交反馈'), rounds: 100);

    await fill(tester, content: '断网时也不丢内容');
    final before = tester.getRect(find.widgetWithText(forui.FButton, '提交反馈'));
    await tapSubmit(tester);
    await waitFor(tester, find.textContaining('无法连接服务端'), rounds: 100);

    expect(find.textContaining('已经填写的内容还在'), findsOneWidget);
    expect(fieldText(tester, contentField()), '断网时也不丢内容');

    expect(tester.getRect(find.widgetWithText(forui.FButton, '重试')), before);
    await tester.tap(find.widgetWithText(forui.FButton, '重试'));
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);
    expect(attempts, 2);
    expect(find.text('回执编号：feedback-10'), findsOneWidget);
  });

  testWidgets('附带诊断摘要时先展示要提交的片段', (tester) async {
    FeedbackDraft? submitted;
    await pumpPage(tester, (draft) async {
      submitted = draft;
      return ServerFeedbackReceipt(id: 'feedback-11');
    });
    await waitFor(tester, find.text('提交反馈'), rounds: 100);

    await fill(tester, content: '带上本机诊断');
    await tester.tap(find.text('附带本机诊断摘要'));
    await tester.pump();
    expect(find.textContaining('启动次数：'), findsOneWidget);
    expect(find.textContaining('本机诊断里没有记录到错误。'), findsOneWidget);

    await tapSubmit(tester);
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);
    expect(submitted!.diagnostics, contains('启动次数：'));
    expect(submitted!.diagnostics, isNot(contains('stack')));
  });

  testWidgets('未同意用户须知时禁用提交并提示，同意后恢复且保留已填内容', (tester) async {
    final allowed = ValueNotifier(false);
    addTearDown(allowed.dispose);
    var attempts = 0;
    await pumpPage(tester, (draft) async {
      attempts++;
      return ServerFeedbackReceipt(id: 'feedback-12');
    }, networkAllowed: allowed);
    await waitFor(tester, find.text('提交反馈'), rounds: 100);

    expect(find.textContaining('同意《用户须知》与《隐私政策》之后才能提交反馈'), findsOneWidget);
    expect(find.text('查看用户须知'), findsOneWidget);
    final terms = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '查看用户须知'),
    );
    expect(terms.onPress, isNotNull, reason: '未同意时提供打开用户须知的入口');
    final disabled = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '提交反馈'),
    );
    expect(disabled.onPress, isNull, reason: '未同意用户须知时提交按钮停用');

    // 先把内容写好，再同意须知：已填内容保留，按钮恢复可提交。
    await fill(tester, content: '同意之后再提交');
    allowed.value = true;
    await tester.pump();
    expect(find.textContaining('同意《用户须知》与《隐私政策》之后才能提交反馈'), findsNothing);
    expect(fieldText(tester, contentField()), '同意之后再提交');
    final enabled = tester.widget<forui.FButton>(
      find.widgetWithText(forui.FButton, '提交反馈'),
    );
    expect(enabled.onPress, isNotNull);

    await tapSubmit(tester);
    await waitFor(tester, find.text('反馈已提交'), rounds: 100);
    expect(attempts, 1);
    expect(find.text('回执编号：feedback-12'), findsOneWidget);
  });
}
