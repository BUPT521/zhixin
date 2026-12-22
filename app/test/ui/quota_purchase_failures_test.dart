// “模型额度”购买卡片读不到的失败分支：概览读取失败、余额查询失败与登录态变化、
// 购买链接失败的补救（重试、复制链接、重新打开）以及商品不可售时的状态说明。
//
// 面板只依赖账号服务的三个购买方法，这里用继承 AccountService 的替身直接给出
// 概览、链接与余额，不经过假服务端。

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/domain/models/quota_purchase.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/features/quota_purchase_panel.dart';

import '../support/fake_server.dart';

class _FakeAccount extends AccountService {
  _FakeAccount({required this.overview})
    : super(
        store: AccountStore(MemorySecretStore()),
        devicePreferences: DevicePreferencesStore(
          filesDir: 'quota-failures-test',
        ),
        syncPreferences: SyncPreferencesStore(filesDir: 'quota-failures-test'),
      );

  QuotaPurchaseOverview overview;

  /// 概览、购买链接与余额三处各自的失败；非空时对应的调用抛出它。
  Object? overviewError;
  Object? purchaseError;
  Object? balanceError;

  QuotaPurchaseLink? purchaseLink;
  QuotaBalance balance = const QuotaBalance(remaining: 0, total: 0, used: 0);

  /// 给“登录状态在往返里变了”的用例用：取链接的同时换一次身份代次。
  bool bumpEpochOnPurchase = false;

  int _epoch = 1;

  final purchaseRequests = <({String? skuId, String? clientRequestNo})>[];

  @override
  int get identityEpoch => _epoch;

  @override
  Future<QuotaPurchaseOverview> quotaPurchases() async {
    if (overviewError case final error?) throw error;
    return overview;
  }

  @override
  Future<QuotaPurchaseLink> quotaPurchaseLink({
    String? skuId,
    String? clientRequestNo,
  }) async {
    purchaseRequests.add((skuId: skuId, clientRequestNo: clientRequestNo));
    if (bumpEpochOnPurchase) _epoch++;
    if (purchaseError case final error?) throw error;
    return purchaseLink!;
  }

  @override
  Future<QuotaBalance> quotaBalance() async {
    if (balanceError case final error?) throw error;
    return balance;
  }
}

QuotaPurchaseOption _option({String skuId = 'sku-1', int points = 100}) =>
    QuotaPurchaseOption(
      skuId: skuId,
      displayName: '基础包',
      price: '6.00',
      quotaAmount: points,
    );

QuotaPurchaseProduct _product({
  String status = 'ENABLED',
  List<QuotaPurchaseOption>? options,
}) => QuotaPurchaseProduct(
  capabilityStatus: status,
  billingMode: 'QUANTITY',
  quotaUnit: 'POINT',
  options: options ?? [_option()],
);

QuotaPurchaseOverview _overview({
  int balancePoints = 100,
  bool balanceUnavailable = false,
  QuotaPurchaseProduct? product,
  QuotaPurchaseLink? latestPurchase,
}) => QuotaPurchaseOverview(
  balancePoints: balancePoints,
  balanceUnavailable: balanceUnavailable,
  product: product ?? _product(),
  latestPurchase: latestPurchase,
);

QuotaPurchaseLink _link({
  String url = 'https://example.test/pay',
  Duration remaining = const Duration(minutes: 10),
}) => QuotaPurchaseLink(
  outRequestNo: 'req-1',
  skuId: 'sku-1',
  purchaseUrl: url,
  expiresAt: DateTime.now().add(remaining),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAccount account;
  late List<String> launchedUrls;
  bool launchResult = true;

  setUp(() {
    account = _FakeAccount(overview: _overview());
    launchedUrls = [];
    launchResult = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        if (call.method == 'launch') {
          launchedUrls.add((call.arguments as Map)['url']! as String);
          return launchResult;
        }
        return null;
      },
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      return null;
    });
  });

  tearDown(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      null,
    );
    messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    account.dispose();
  });

  Future<void> pumpPanel(WidgetTester tester, {int? freePoints}) async {
    tester.view.physicalSize = const Size(390, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        theme: zhixinTheme,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          forui.FLocalizations.delegate,
        ],
        builder: (context, child) => forui.FTheme(
          data: zhixinForuiTheme,
          child: forui.FToaster(child: child!),
        ),
        home: Scaffold(
          body: SingleChildScrollView(
            child: QuotaPurchasePanel(
              // 每换一份概览都换一个键：卡片重开一次，读到的是这一次给的商品。
              key: ValueKey(account.overview.product?.capabilityStatus),
              account: account,
              enabled: true,
              freePoints: freePoints,
              onPaid: () async {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Finder purchaseButton() => find.widgetWithText(forui.FButton, '购买');

  Future<void> settle(WidgetTester tester) =>
      tester.pump(const Duration(milliseconds: 300));

  /// 点一次档位并等到说明出来。
  Future<void> tapPurchase(WidgetTester tester) async {
    await tester.tap(purchaseButton());
    await tester.pump();
    await tester.pump();
  }

  testWidgets('概览读取遇到未知错误时给一句稍后重试，重试之后恢复', (tester) async {
    account.overviewError = StateError('测试注入：概览读取失败');
    await pumpPanel(tester);

    expect(find.text('暂时无法读取购买信息，请稍后重试。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    account.overviewError = null;
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('可用积分'), findsOneWidget);
    expect(find.text('重试'), findsNothing);
    await settle(tester);
  });

  testWidgets('余额查询时登录状态已经变化，提示重新登录之后再看', (tester) async {
    account.balanceError = const AccountSignedOut();
    await pumpPanel(tester);

    await tester.tap(find.text('刷新余额'));
    await tester.pump();
    await tester.pump();
    expect(find.text('登录状态已经变化，请重新登录之后再查询余额。'), findsOneWidget);
    await settle(tester);
  });

  testWidgets('余额查询失败按限流与其它原因分开说明', (tester) async {
    account.balanceError = const QuotaPurchaseFailure(
      QuotaPurchaseFailureKind.rateLimited,
      retryAfter: Duration(seconds: 12),
    );
    await pumpPanel(tester);
    await tester.tap(find.text('刷新余额'));
    await tester.pump();
    await tester.pump();
    expect(find.text('余额查询过于频繁，请 12 秒后再试。'), findsOneWidget);

    account.balanceError = StateError('测试注入：余额查询失败');
    await tester.tap(find.text('刷新余额'));
    await tester.pump();
    await tester.pump();
    expect(find.text('暂时无法查询余额，请稍后再试。'), findsOneWidget);
    await settle(tester);
  });

  testWidgets('购买链接遇到未知错误时保留这一档，重试沿用同一个幂等键', (tester) async {
    account.purchaseError = StateError('测试注入：购买链接失败');
    account.purchaseLink = _link();
    await pumpPanel(tester);

    await tapPurchase(tester);
    expect(find.text('暂时无法获取购买链接，请稍后重试。'), findsOneWidget);
    expect(account.purchaseRequests, hasLength(1));
    final first = account.purchaseRequests.first.clientRequestNo;
    expect(first, isNotNull);

    await tester.pump(const Duration(milliseconds: 250));
    account.purchaseError = null;
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump();
    expect(account.purchaseRequests, hasLength(2));
    expect(account.purchaseRequests[1].clientRequestNo, first);
    expect(launchedUrls, ['https://example.test/pay']);
    await settle(tester);
  });

  testWidgets('服务端暂时不可用时说明稍后再试，并保留重试入口', (tester) async {
    account.purchaseError = const QuotaPurchaseFailure(
      QuotaPurchaseFailureKind.unavailable,
    );
    account.purchaseLink = _link();
    await pumpPanel(tester);

    await tapPurchase(tester);
    expect(find.text('服务端暂时无法查询即刻收商品，请稍后再试。'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    await settle(tester);
  });

  testWidgets('购买页地址为空时不给可以打开的说明', (tester) async {
    account.purchaseLink = _link(url: '   ');
    await pumpPanel(tester);

    await tapPurchase(tester);
    expect(find.text('服务端没有返回可以打开的购买页，请稍后重试。'), findsOneWidget);
    expect(launchedUrls, isEmpty);
    await settle(tester);
  });

  testWidgets('没能拉起支付宝时留下那一张链接，重试打开沿用同一张', (tester) async {
    launchResult = false;
    account.purchaseLink = _link();
    await pumpPanel(tester);

    await tapPurchase(tester);
    expect(find.text('没能打开支付宝，确认已安装后重试。'), findsOneWidget);
    expect(launchedUrls, hasLength(1));

    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('重试'));
    await tester.pump();
    await tester.pump();
    // 重试重新打开上次那一张，不再向服务端要新链接。
    expect(launchedUrls, hasLength(2));
    expect(account.purchaseRequests, hasLength(1));
    await settle(tester);
  });

  testWidgets('取到链接时身份已经变化，不再拉起支付宝', (tester) async {
    account.bumpEpochOnPurchase = true;
    account.purchaseLink = _link();
    await pumpPanel(tester);

    await tapPurchase(tester);
    expect(find.text('登录状态已经变化，请重新登录之后再购买。'), findsOneWidget);
    expect(launchedUrls, isEmpty);
    await settle(tester);
  });

  testWidgets('商品不可售时按状态说明原因，档位不再列出', (tester) async {
    const cases = {
      'NOT_CONFIGURED': '商品还没有配置，暂时不能购买。',
      'PENDING': '商品正在审核，暂时不能购买。',
      'ACTION_REQUIRED': '商品还需要商户处理，暂时不能购买。',
      'DISABLED': '商品已下架，已有积分仍可使用。',
      'TERMINATED': '商品已归档，已有积分仍可使用。',
      'SOMETHING_NEW': '暂时不能购买。',
    };
    for (final entry in cases.entries) {
      account.overview = _overview(
        product: _product(status: entry.key),
        balancePoints: 0,
      );
      await pumpPanel(tester);
      expect(find.text(entry.value), findsOneWidget, reason: entry.key);
      expect(purchaseButton(), findsNothing, reason: entry.key);
      expect(find.text('基础包'), findsNothing, reason: entry.key);
    }
    await settle(tester);
  });

  testWidgets('没有商品、没有积分也读得到余额时整张卡片不出现', (tester) async {
    account.overview = const QuotaPurchaseOverview(
      balancePoints: 0,
      product: null,
    );
    await pumpPanel(tester);

    expect(find.text('购买积分'), findsNothing);
    expect(find.textContaining('暂时查不到余额'), findsNothing);
    await settle(tester);
  });
}
