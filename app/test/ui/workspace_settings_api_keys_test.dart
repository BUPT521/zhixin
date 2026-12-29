// 知新 API Key 页：列表、申请、撤销与几处失败说明。
//
// 签发与撤销由服务端 Go 用例覆盖；这里在假服务端前面加一层 API Key 接口，
// 只核对页面把哪些动作发出去、拿回来的结果怎么显示。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/features/model_api_keys_page.dart';
import 'package:zhixin/ui/features/model_usage_page.dart';
import 'package:zhixin/ui/design/zhixin_dialog.dart';
import 'package:zhixin/ui/design/zhixin_header.dart';
import 'package:zhixin/ui/design/zhixin_list_actions.dart';
import 'package:zhixin/ui/shared/workspace_widgets.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 一把假服务端记着的密钥；字段与服务端返回的形状一致。
class _KeyRecord {
  _KeyRecord({
    required this.id,
    required this.name,
    required this.prefix,
    this.lastUsedAt,
  });

  final String id;
  final String name;
  final String prefix;
  final String? lastUsedAt;
  bool revoked = false;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'prefix': prefix,
    'revoked': revoked,
    'created_at': '2026-12-01T09:00:00Z',
    'last_used_at': lastUsedAt,
  };
}

/// 在假服务端前面加一层 API Key 接口：账号与就绪检查仍然走 [FakeServer]。
class _ApiKeyBackend {
  _ApiKeyBackend(this.server);

  final FakeServer server;
  final List<_KeyRecord> keys = [];
  Map<String, Object?> policy = {
    'mode': 'ask',
    'daily_paid_limit': 0,
    'foreground_reserve': 2,
    'background_paid': false,
    'key_limits': {'key-a': 12},
  };

  /// 签发时回一份没有完整密钥的响应，走“没有拿到完整密钥”的说明。
  bool issueWithoutKey = false;

  /// 下一次签发按服务端的上限拒绝。
  bool conflictOnIssue = false;

  int usageReads = 0;
  double remaining = 3.5;
  bool failUsage = false;
  bool apiUsage = false;
  Completer<void>? usageGate;
  int _nextId = 1;

  http.Client get client => MockClient((request) async {
    if (request.url.path == '/v1/llm/quota' && apiUsage) {
      return _json({
        'day': '2026-12-24',
        'used_points': 39,
        'free_points': 60,
        'free_remaining': remaining,
        'chat_used_points': 24.1,
        'embedding_used_points': 1.4,
        'pdf_used_points': 13,
        'charged_points': 3,
        'remaining_points': 7240,
      });
    }
    if (request.url.path == '/v1/llm/usage') {
      await usageGate?.future;
      usageReads++;
      if (failUsage) return _json({'code': 'unavailable'}, status: 503);
      return _json({
        'policy': policy,
        'free_remaining': remaining,
        'paid_used_points': 1.1,
        'reserved_points': 2,
        'prices': {
          'version': 'v1',
          'input_points': 10,
          'cached_input_points': 1,
          'output_points': 20,
          'peak_multiplier': 2,
          'embedding_points': 5,
          'pdf_page_points': 1.25,
          'image_tokens': 500,
        },
        'tasks': [
          {
            'task_id': 'task-a',
            'purpose': apiUsage ? 'open' : 'chat',
            'is_key': apiUsage,
            'outcome': 'success',
            'points': 1.25,
            'free_points': 1,
            'paid_points': 0.25,
            'created_at': '2026-12-10T09:00:00Z',
          },
        ],
      });
    }
    if (request.url.path == '/v1/llm/policy' && request.method == 'PUT') {
      policy = jsonDecode(request.body) as Map<String, Object?>;
      return _json(policy);
    }
    if (request.url.path.startsWith('/v1/me/api-keys')) {
      return _apiKeys(request);
    }
    final copy = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..bodyBytes = request.bodyBytes;
    return http.Response.fromStream(await server.client.send(copy));
  });

  Future<http.Response> _apiKeys(http.Request request) async {
    final method = request.method;
    final path = request.url.path;
    if (method == 'GET') {
      return _json({
        'keys': [for (final key in keys) key.toJson()],
      });
    }
    if (method == 'POST') {
      if (conflictOnIssue) {
        conflictOnIssue = false;
        return _json({'code': 'conflict'}, status: 409);
      }
      if (issueWithoutKey) {
        issueWithoutKey = false;
        return _json({'key': ''});
      }
      final name = (jsonDecode(request.body) as Map)['name'] as String;
      final id = 'key-${_nextId++}';
      final secret = 'zk_live_${id}_secret_value';
      keys.insert(
        0,
        _KeyRecord(id: id, name: name, prefix: secret.substring(0, 10)),
      );
      return _json({'key': secret});
    }
    // DELETE：带编号撤销一把，不带编号撤销全部。
    if (path == '/v1/me/api-keys') {
      for (final key in keys) {
        key.revoked = true;
      }
    } else {
      final id = Uri.decodeComponent(path.substring('/v1/me/api-keys/'.length));
      for (final key in keys) {
        if (key.id == id) key.revoked = true;
      }
    }
    return http.Response('', 204);
  }

  http.Response _json(Object body, {int status = 200}) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  registerWorkspaceTests();
  late FakeServer server;
  late _ApiKeyBackend backend;
  late List<String> copied;
  bool clipboardThrows = false;

  setUp(() {
    useFakeSecureStorage();
    server = FakeServer();
    backend = _ApiKeyBackend(server);
    copied = [];
    clipboardThrows = false;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method != 'Clipboard.setData') return null;
      if (clipboardThrows) {
        throw PlatformException(code: 'clipboard_unavailable');
      }
      copied.add((call.arguments as Map)['text']! as String);
      return null;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// 装应用根，（可选）登录之后推入 API Key 页，等首读结束。
  Future<void> openKeys(
    WidgetTester tester, {
    required bool signIn,
    bool usage = false,
  }) async {
    final navigator = GlobalKey<NavigatorState>();
    final appScope = await pumpAppScope(
      tester,
      navigator: navigator,
      size: const Size(400, 1700),
      serverClientFactory: (baseUrl) =>
          ServerClient(baseUrl: baseUrl, httpClient: backend.client),
    );
    scope = appScope;
    if (signIn) {
      await tester.runAsync(
        () => appScope.accountServices.account.register(
          identifier: 'keys@example.com',
          password: 'password123',
          code: '123456',
        ),
      );
    }
    navigator.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) =>
            usage ? const ModelUsagePage() : const ModelApiKeysPage(),
      ),
    );
    await waitFor(
      tester,
      find.text(usage ? '积分明细与消费设置' : '模型代理密钥'),
      rounds: 200,
    );
  }

  Finder button(String label) => find.widgetWithText(forui.FButton, label);

  /// 明细与额度分别经过账号读取。真实读写结束、刷新入口重新可用后，
  /// 再检查原来的正文、展开状态和未提交的编辑。
  Future<void> refreshUsage(WidgetTester tester) async {
    final before = backend.usageReads;
    await tester.tap(button('刷新用量'));
    await waitFor(
      tester,
      find.byWidgetPredicate(
        (widget) =>
            widget is BusyActionLabel &&
            widget.label == '刷新用量' &&
            !widget.busy &&
            backend.usageReads > before,
        description: '新一轮读取完成，刷新用量按钮恢复',
      ),
    );
    await tester.pumpAndSettle();
    expect(backend.usageReads, before + 1);
  }

  /// 申请对话框里的两个输入框：先名称、后当前密码。
  Finder dialogFields() => find.descendant(
    of: find.byType(ZhixinDialogLayout),
    matching: find.byType(EditableText),
  );

  testWidgets('积分明细在大字号下的占位和首行都位于标题下方', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final gate = Completer<void>();
    backend.usageGate = gate;
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });
    await openKeys(tester, signIn: true, usage: true);
    final skeleton = find.byType(DelayedListSkeleton);
    await waitFor(tester, skeleton);
    await tester.pump(const Duration(milliseconds: 450));
    final header = find.byType(ZhixinHeader);
    expect(
      tester.getTopLeft(skeleton).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(header).dy),
    );
    gate.complete();
    await waitFor(tester, find.text('今日用量'), rounds: 200);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('今日用量')).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(header).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('积分明细集中显示分类合计和实际扣款，个人 API 用途只写一次', (tester) async {
    backend.apiUsage = true;
    await openKeys(tester, signIn: true, usage: true);
    await waitFor(tester, find.text('免费剩余 3.50 分'), rounds: 200);
    expect(find.text('今日已用 39 积分 · 每日免费额度 60.00 积分'), findsOneWidget);
    expect(
      find.text('对话 24.1 分 · 语义检索 1.4 分 · 图片与 PDF 识别 13 分'),
      findsOneWidget,
    );
    expect(find.text('今天已从积分扣除 3 分。'), findsOneWidget);
    expect(find.text('已预留 2 分，暂未扣除'), findsOneWidget);
    expect(find.text('个人 API · 已完成 · 1.25 分'), findsOneWidget);
    expect(find.textContaining('个人 API · 个人 API'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新相同用量时只更新操作入口，失败保留上次结果，重试接收变化', (tester) async {
    await openKeys(tester, signIn: true, usage: true);
    final amount = find.text('免费剩余 3.50 分');
    await waitFor(tester, amount, rounds: 200);
    await tester.pumpAndSettle();
    final old = tester.widget<Text>(amount);
    await refreshUsage(tester);
    expect(tester.widget<Text>(amount), same(old));
    backend.failUsage = true;
    await tester.tap(button('刷新用量'));
    await waitFor(tester, find.text('未能刷新，以下是上次读取的积分和价目。'), rounds: 200);
    expect(amount, findsOneWidget);
    backend.failUsage = false;
    backend.remaining = 0;
    await tester.pumpAndSettle();
    await tester.tap(button('重试'));
    await waitFor(tester, find.text('免费剩余 0.00 分'), rounds: 200);
    await tester.pumpAndSettle();
    expect(find.text('未能刷新，以下是上次读取的积分和价目。'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('积分明细显示本次用量、统一价目与任务回执，保存时保留密钥限额', (tester) async {
    await openKeys(tester, signIn: true, usage: true);
    await waitFor(tester, find.text('免费剩余 3.50 分'), rounds: 200);
    expect(find.text('已用购买积分 1.1 分'), findsOneWidget);
    expect(find.text('已预留 2 分，暂未扣除'), findsOneWidget);
    expect(find.text('图片与 PDF 识别每页 1.25 分'), findsOneWidget);
    expect(find.textContaining('复用结果不扣分'), findsOneWidget);
    expect(find.text('问答 · 已完成 · 1.25 分'), findsOneWidget);
    expect(find.text('任务号 task-a').hitTestable(), findsNothing);
    await tester.tap(find.text('问答 · 已完成 · 1.25 分'));
    await tester.pumpAndSettle();
    expect(find.text('任务号 task-a'), findsOneWidget);
    final daily = find.descendant(
      of: find.widgetWithText(forui.FTextField, '每日购买积分上限（0 表示不限）'),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(daily).controller.text, '0');
    await tester.enterText(daily, '20');
    await tester.pumpAndSettle();
    await refreshUsage(tester);
    expect(tester.widget<EditableText>(daily).controller.text, '20');
    expect(find.text('任务号 task-a').hitTestable(), findsOneWidget);
    await tester.tap(button('保存消费设置'));
    await waitFor(tester, find.text('消费设置已保存'), rounds: 200);
    expect(backend.policy['daily_paid_limit'], 20);
    expect(backend.policy['foreground_reserve'], 2);
    expect(backend.policy['key_limits'], {'key-a': 12});
  });

  testWidgets('密钥每日上限能读取并修改，应用消费授权保持原样', (tester) async {
    backend.keys.add(
      _KeyRecord(id: 'key-a', name: '测试脚本', prefix: 'zk_live_aa'),
    );
    await openKeys(tester, signIn: true);
    await waitFor(tester, find.text('测试脚本'), rounds: 200);
    await tester.tap(find.text('测试脚本'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('每日消费上限'));
    await waitFor(tester, dialogFields(), rounds: 200);
    expect(tester.widget<EditableText>(dialogFields()).controller.text, '12');
    await tester.enterText(dialogFields(), '25');
    await tester.tap(button('保存'));
    await waitFor(tester, find.text('已设置这把密钥的每日上限'), rounds: 200);
    expect(backend.policy['key_limits'], {'key-a': 25});
    expect(backend.policy['mode'], 'ask');
  });

  testWidgets('未登录时说明要先登录，列表与密钥操作都不出现', (tester) async {
    await openKeys(tester, signIn: false);

    await waitFor(tester, find.text('请登录知新账号后管理 API Key'), rounds: 200);
    expect(find.text('还没有 API Key'), findsNothing, reason: '没有读成功时不给空状态');
    expect(button('申请 API Key'), findsNothing);
    expect(button('刷新列表'), findsNothing);
    expect(button('撤销全部'), findsNothing, reason: '未登录时没有可撤销的密钥');

    expect(button('去登录'), findsOneWidget);
    expect(
      find.widgetWithText(InlineNotice, '请登录知新账号后管理 API Key'),
      findsOneWidget,
    );
    expect(button('重试'), findsNothing, reason: '未登录时没有可重试的请求');
  });

  testWidgets('空密钥列表说明仅扣购买积分，对话与嵌入均复制开放接口地址', (tester) async {
    await openKeys(tester, signIn: true);

    await waitFor(tester, find.text('还没有 API Key'), rounds: 200);
    expect(
      find.text('密钥仅在签发时显示一次，撤销后立即失效。'),
      findsOneWidget,
      reason: '空状态说明完整密钥只显示一次',
    );
    expect(button('撤销全部'), findsNothing);
    expect(find.widgetWithText(SectionHeading, '调用地址'), findsOneWidget);
    expect(find.textContaining('仅扣除购买积分，不使用每日免费额度'), findsOneWidget);
    final chatUrl = 'https://zhixin.chensiyuan.work/v1/open/responses';
    final embeddingUrl = 'https://zhixin.chensiyuan.work/v1/open/embeddings';
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == chatUrl,
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is SelectableText && widget.data == embeddingUrl,
      ),
      findsOneWidget,
    );

    await tester.tap(button('复制对话地址'));
    await waitFor(tester, find.text('已复制对话地址'));
    expect(copied, [chatUrl]);
    await clearToasts(tester);
    await tester.tap(button('复制嵌入地址'));
    await waitFor(tester, find.text('已复制嵌入地址'));
    expect(copied, [chatUrl, embeddingUrl]);

    // 剪贴板不可用时改说明手动复制，不弹到别处。
    await clearToasts(tester);
    clipboardThrows = true;
    await tester.tap(button('复制对话地址'));
    await waitFor(tester, find.text('复制失败，可以长按地址手动复制'));
    expect(copied, [chatUrl, embeddingUrl], reason: '失败时没有多记一次复制');
  });

  testWidgets('申请密钥先校验名称与密码，签发之后只显示一次完整密钥', (tester) async {
    await openKeys(tester, signIn: true);
    await waitFor(tester, find.text('还没有 API Key'), rounds: 200);

    await tester.tap(button('申请 API Key'));
    await waitFor(tester, find.byType(ZhixinDialogLayout));
    await tester.pumpAndSettle();
    await tester.tap(button('确认申请'));
    await tester.pumpAndSettle();
    expect(find.text('先写一个密钥名称再申请。'), findsOneWidget);
    expect(find.text('请输入当前密码。'), findsOneWidget);

    // 名称超过 64 个字符时单独说明，对话框不关闭。
    await tester.enterText(
      dialogFields().at(0),
      List<String>.filled(65, 'n').join(),
    );
    await tester.enterText(dialogFields().at(1), 'password123');
    await tester.tap(button('确认申请'));
    await tester.pumpAndSettle();
    expect(find.text('密钥名称最多 64 个字符。'), findsOneWidget);
    expect(find.text('密钥名称'), findsOneWidget, reason: '校验失败时对话框留着');

    // 密码框上按完成也要能提交，不必再点一次按钮。
    await tester.enterText(dialogFields().at(0), '本机脚本');
    await tester.enterText(dialogFields().at(1), 'password123');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await waitFor(tester, find.text('API Key 已签发'), rounds: 200);
    final secret = backend.keys.single.prefix;
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is SelectableText &&
            widget.data == 'zk_live_key-1_secret_value',
      ),
      findsOneWidget,
      reason: '完整密钥只在这一处显示一次',
    );

    // 剪贴板不可用时说明可以手动选中密钥文本复制。
    clipboardThrows = true;
    await tester.tap(button('复制 API Key'));
    await waitFor(tester, find.text('复制失败，可以选择密钥文本后复制'));
    expect(copied, isEmpty);
    await clearToasts(tester);

    clipboardThrows = false;
    await tester.tap(button('复制 API Key'));
    await waitFor(tester, find.text('已复制 API Key'));
    expect(copied, ['zk_live_key-1_secret_value']);
    await tester.tap(button('完成'));
    await waitForGone(tester, find.text('API Key 已签发'));

    // 回到列表：只有掩码前缀与状态，完整密钥不再出现在页面上。
    await waitFor(tester, find.text('本机脚本'), rounds: 200);
    expect(find.textContaining('$secret… · 创建于'), findsOneWidget);
    expect(find.textContaining('尚未使用'), findsOneWidget);
    expect(find.textContaining('zk_live_key-1_secret_value'), findsNothing);
    expect(button('撤销全部'), findsOneWidget);
  });

  testWidgets('撤销单把与全部都要先确认，确认之后列表跟着变', (tester) async {
    backend.keys.addAll([
      _KeyRecord(
        id: 'key-a',
        name: '本机脚本',
        prefix: 'zk_live_aa',
        lastUsedAt: '2026-12-10T09:00:00Z',
      ),
      _KeyRecord(id: 'key-b', name: '服务器脚本', prefix: 'zk_live_bb'),
    ]);
    await openKeys(tester, signIn: true);
    await waitFor(tester, find.text('本机脚本'), rounds: 200);
    await waitFor(tester, find.text('服务器脚本'));
    expect(find.textContaining('最近使用'), findsOneWidget, reason: '用过的密钥写最近使用时间');
    expect(find.textContaining('尚未使用'), findsOneWidget);

    // 滑动不撤销，点行或更多先打开菜单。
    await tester.drag(find.text('本机脚本'), const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(find.text('撤销 API Key'), findsNothing);
    await tester.tap(find.text('本机脚本'));
    await tester.pumpAndSettle();
    expect(find.text('撤销 API Key'), findsNothing);
    await tester.tap(find.text('撤销'));
    await waitFor(tester, find.text('撤销 API Key'));
    expect(find.textContaining('“本机脚本”会立即失效'), findsOneWidget);
    await tester.tap(button('取消'));
    await waitForGone(tester, find.text('撤销 API Key'));
    await tester.pumpAndSettle();
    expect(backend.keys.first.revoked, isFalse);

    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('api-key-row-key-a')),
        matching: find.byType(ZhixinRowMenuButton),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await waitFor(tester, find.text('撤销 API Key'));
    await tester.tap(button('撤销'));
    await waitFor(tester, find.text('已撤销'));
    expect(backend.keys.first.revoked, isTrue);
    expect(find.text('已撤销'), findsOneWidget);
    expect(button('撤销全部'), findsOneWidget, reason: '还有一把有效密钥');

    // 撤销全部：确认之后列表里都记成已撤销，这一枚按钮随之收起。
    await tester.tap(button('撤销全部'));
    await waitFor(tester, find.text('撤销全部 API Key'));
    await tester.tap(button('撤销'));
    await waitForGone(tester, find.text('撤销全部 API Key'));
    // 前缀在撤销前就已显示，等最后一把密钥变成已撤销后再核对服务端。
    await waitForGone(tester, button('撤销全部'));
    expect(find.textContaining('zk_live_bb… · 创建于'), findsOneWidget);
    expect(backend.keys.every((key) => key.revoked), isTrue);
    expect(find.text('已撤销'), findsNWidgets(2));
    expect(button('撤销全部'), findsNothing);
  });

  testWidgets('签发失败时说明没有拿到完整密钥，列表保持原样', (tester) async {
    backend.keys.add(
      _KeyRecord(id: 'key-a', name: '本机脚本', prefix: 'zk_live_aa'),
    );
    backend.issueWithoutKey = true;
    await openKeys(tester, signIn: true);
    await waitFor(tester, find.text('本机脚本'), rounds: 200);

    Future<void> issue(String name) async {
      await tester.tap(button('申请 API Key'));
      await waitFor(tester, find.byType(ZhixinDialogLayout));
      await tester.enterText(dialogFields().at(0), name);
      await tester.enterText(dialogFields().at(1), 'password123');
      await tester.tap(button('确认申请'));
    }

    await issue('没有拿到密钥的一把');
    await waitFor(tester, find.textContaining('未取得完整 API Key'));
    expect(find.textContaining('未取得完整 API Key'), findsOneWidget);
    expect(find.text('本机脚本'), findsOneWidget, reason: '失败时列表不动');
    expect(backend.keys, hasLength(1));

    // 服务端按上限拒绝时换成另一句说明，已发出的密钥不受影响。
    await clearToasts(tester);
    backend.conflictOnIssue = true;
    await issue('超过上限的一把');
    await waitFor(tester, find.textContaining('有效密钥已达上限'));
    expect(find.textContaining('有效密钥已达上限，请先撤销一把再申请'), findsOneWidget);
    expect(backend.keys, hasLength(1));

    // 列表里还有一把有效密钥，撤销全部仍然可点。
    await tester.tap(find.text('本机脚本'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('撤销'));
    await waitFor(tester, find.text('撤销 API Key'));
  });
}
