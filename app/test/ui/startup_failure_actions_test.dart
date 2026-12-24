import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/startup_failure_page.dart';
import 'package:zhixin/ui/design/theme.dart';

/// 启动失败页的三个入口：重试、发送诊断反馈、复制诊断信息。
///
/// 反馈走页面自带的最小提交入口，服务地址是编译时的默认值；这里用
/// [HttpOverrides] 换掉底层 HttpClient，按用例给出成功回执、服务端拒绝与连接
/// 异常，页面本身不改。剪贴板走平台通道，同样在测试里接住。

/// 一次请求的应答；方法名与路径都给出来，便于核对没有别的请求混进来。
typedef _FakeResponse = Future<http.Response> Function(String method, Uri url);

class _FakeHttpOverrides extends HttpOverrides {
  _FakeHttpOverrides(this.respond);

  final _FakeResponse respond;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      _FakeHttpClient(respond);
}

class _FakeHttpClient implements HttpClient {
  _FakeHttpClient(this.respond);

  final _FakeResponse respond;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _FakeHttpClientRequest(method, url, respond);

  @override
  void close({bool force = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientRequest implements HttpClientRequest {
  _FakeHttpClientRequest(this.method, this.url, this.respond);

  @override
  final String method;

  final Uri url;
  final _FakeResponse respond;

  @override
  bool followRedirects = true;

  @override
  int maxRedirects = 5;

  @override
  int contentLength = -1;

  @override
  bool persistentConnection = true;

  @override
  final HttpHeaders headers = _FakeRequestHeaders();

  @override
  Future<void> addStream(Stream<List<int>> stream) => stream.forEach((_) {});

  @override
  Future<HttpClientResponse> close() async =>
      _FakeHttpClientResponse(await respond(method, url));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeRequestHeaders implements HttpHeaders {
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeHttpClientResponse implements HttpClientResponse {
  _FakeHttpClientResponse(this._response)
    : statusCode = _response.statusCode,
      contentLength = _response.bodyBytes.length,
      headers = _FakeResponseHeaders(_response.headers);

  final http.Response _response;

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  final HttpHeaders headers;

  @override
  final List<RedirectInfo> redirects = const [];

  @override
  bool get isRedirect => false;

  @override
  bool get persistentConnection => false;

  @override
  String get reasonPhrase => '';

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int> event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => Stream<List<int>>.value(_response.bodyBytes).listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeResponseHeaders implements HttpHeaders {
  _FakeResponseHeaders(this._values);

  final Map<String, String> _values;

  @override
  void forEach(void Function(String name, List<String> values) action) =>
      _values.forEach((name, value) => action(name, [value]));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _host({
  required bool networkAllowed,
  bool retrying = false,
  Future<void> Function()? onRetry,
  String diagnostics = '诊断摘要',
}) => MaterialApp(
  theme: zhixinTheme,
  builder: (context, home) =>
      forui.FTheme(data: zhixinForuiTheme, child: home!),
  home: StartupFailurePage(
    error: StateError('disk full'),
    stack: StackTrace.current,
    retrying: retrying,
    onRetry: onRetry ?? () async {},
    diagnostics: diagnostics,
    networkAllowed: networkAllowed,
  ),
);

void main() {
  late HttpOverrides? previousOverrides;

  setUp(() => previousOverrides = HttpOverrides.current);
  tearDown(() => HttpOverrides.global = previousOverrides);

  testWidgets('发送诊断反馈期间按钮显示正在提交且不重复请求，成功后给出回执编号', (tester) async {
    final requests = <String>[];
    final reply = Completer<http.Response>();
    HttpOverrides.global = _FakeHttpOverrides((method, url) {
      requests.add('$method ${url.path}');
      return reply.future;
    });

    await tester.pumpWidget(_host(networkAllowed: true));
    await tester.tap(find.text('发送诊断反馈'));
    await tester.pump();

    expect(requests, ['POST /v1/feedback']);
    expect(find.text('正在提交'), findsOneWidget);
    expect(find.text('发送诊断反馈'), findsNothing);

    // 提交途中再点一次：按钮已经置灰，方法本身也拦住了重复提交。
    await tester.tap(find.text('正在提交'), warnIfMissed: false);
    await tester.pump();
    expect(requests, hasLength(1));

    reply.complete(
      http.Response(
        jsonEncode({'id': 'fb-20260101'}),
        201,
        headers: const {'content-type': 'application/json'},
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('反馈已提交，回执编号 fb-20260101。'), findsOneWidget);
    expect(find.text('发送诊断反馈'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('服务端拒绝反馈时显示服务端给出的说明', (tester) async {
    HttpOverrides.global = _FakeHttpOverrides(
      // 服务端的问题说明按 UTF-8 的 problem+json 返回，正文含中文。
      (method, url) async => http.Response.bytes(
        utf8.encode(jsonEncode({'code': 'unavailable', 'detail': '维护中'})),
        503,
        headers: const {
          'content-type': 'application/problem+json; charset=utf-8',
        },
      ),
    );

    await tester.pumpWidget(_host(networkAllowed: true));
    await tester.tap(find.text('发送诊断反馈'));
    await tester.pump();
    await tester.pump();

    expect(find.text('服务端暂时不可用，请稍后再试'), findsOneWidget);
    expect(find.text('反馈已提交，回执编号 fb-20260101。'), findsNothing);
    // 失败之后按钮恢复可点，用户还能再试一次。
    expect(find.text('发送诊断反馈'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('提交抛出服务端异常之外的错误时提示检查网络或复制诊断信息', (tester) async {
    HttpOverrides.global = _FakeHttpOverrides(
      (method, url) async => throw StateError('底层连接被提前关掉'),
    );

    await tester.pumpWidget(_host(networkAllowed: true));
    await tester.tap(find.text('发送诊断反馈'));
    await tester.pump();
    await tester.pump();

    expect(find.text('反馈没有提交成功。请检查网络后再试，或者先复制诊断信息发给开发。'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('复制诊断信息写入剪贴板期间不重复复制，完成后在页面上给出提示', (tester) async {
    final copies = <String>[];
    final pending = Completer<void>();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copies.add((call.arguments as Map)['text'] as String);
        await pending.future;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(
      _host(networkAllowed: true, diagnostics: '版本与错误摘要'),
    );
    await tester.tap(find.text('复制诊断信息'));
    await tester.pump();

    expect(copies, ['版本与错误摘要']);
    final copy = find.widgetWithText(forui.FButton, '复制诊断信息');
    expect(tester.widget<forui.FButton>(copy).onPress, isNull);
    await tester.tap(find.text('复制诊断信息'), warnIfMissed: false);
    await tester.pump();
    expect(copies, hasLength(1), reason: '复制尚未完成时再点不应写第二次');

    pending.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('诊断信息已复制，可以粘贴到反馈正文里。'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  testWidgets('系统拒绝写入剪贴板时读屏可获知失败，重试成功后清除错误', (tester) async {
    var attempts = 0;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData' && ++attempts == 1) {
        throw PlatformException(code: 'clipboard_unavailable');
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await tester.pumpWidget(_host(networkAllowed: false));
    await tester.tap(find.text('复制诊断信息'));
    await tester.pumpAndSettle();
    final error = find.text('诊断信息未能复制到剪贴板，请重试。');
    expect(error, findsOneWidget);
    expect(
      find.ancestor(
        of: error,
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.liveRegion == true,
        ),
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('复制诊断信息'));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(error, findsNothing);
    expect(find.text('诊断信息已复制，可以粘贴到反馈正文里。'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('重试进行中时重试按钮不可点', (tester) async {
    var retried = 0;
    await tester.pumpWidget(
      _host(
        networkAllowed: false,
        retrying: true,
        onRetry: () async => retried++,
      ),
    );
    expect(find.text('正在重试'), findsOneWidget);
    await tester.tap(find.text('正在重试'), warnIfMissed: false);
    await tester.pump();
    expect(retried, 0);

    await tester.pumpWidget(
      _host(networkAllowed: false, onRetry: () async => retried++),
    );
    await tester.tap(find.text('重试打开'));
    await tester.pump();
    expect(retried, 1);
    await tester.pumpAndSettle();
  });

  test('启动失败诊断摘要写明版本、平台、时间与错误，调用栈过长时截断', () {
    final error = StateError('数据库文件被占用');
    final summary = startupDiagnostics(
      error,
      StackTrace.fromString('#' * 2000),
    );

    expect(summary, contains('应用：知新 '));
    expect(summary, contains('平台：${Platform.operatingSystem} '));
    expect(summary, contains('时间：'));
    expect(summary, contains('错误：'));
    expect(summary, contains('（调用栈已截断）'));
    // 截断保留前 1500 个字符，加上说明行。
    expect(summary, contains('#' * 1500));
    expect(summary, isNot(contains('#' * 1501)));

    final withoutStack = startupDiagnostics(error, null);
    expect(withoutStack, contains('调用栈：（无）'));
    expect(withoutStack, isNot(contains('（调用栈已截断）')));
  });
}
