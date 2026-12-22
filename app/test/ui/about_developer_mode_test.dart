import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/platform/app_info.dart';
import 'package:zhixin/ui/features/about_page.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 关于页的开发者模式开关与项目主页入口：连点版本号七次解锁，第四次起提示还差
/// 几次；项目主页打不开时说明没有可用的浏览器。
void main() {
  registerWorkspaceTests();

  late List<String> launchedUrls;
  String? launchFailure;
  bool launchResult = true;

  setUp(() {
    launchedUrls = [];
    launchFailure = null;
    launchResult = true;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        if (call.method == 'launch') {
          if (launchFailure case final message?) {
            throw PlatformException(code: 'launch_failed', message: message);
          }
          launchedUrls.add((call.arguments as Map)['url']! as String);
          return launchResult;
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/url_launcher'),
          null,
        );
  });

  Future<void> pumpAbout(WidgetTester tester) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 900),
      home: const AboutPage(),
    );
    await tester.pump();
    // 开发者模式是在页面读起来之后才回填的，等它读完再点版本号。
    for (var round = 0; round < 6; round++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
  }

  Future<void> tapVersion(WidgetTester tester) async {
    await tester.tap(find.text('版本 $appVersionLabel'));
    await tester.pump();
  }

  testWidgets('连点版本号到第四次起提示还差几次', (tester) async {
    await pumpAbout(tester);

    for (var tap = 1; tap <= 3; tap++) {
      await tapVersion(tester);
      expect(find.textContaining('再点'), findsNothing, reason: '第 $tap 次还不提示');
    }
    await tapVersion(tester);
    expect(find.text('再点 3 次开启开发者模式'), findsOneWidget);
    await tapVersion(tester);
    expect(find.text('再点 2 次开启开发者模式'), findsOneWidget);
    await tapVersion(tester);
    expect(find.text('再点 1 次开启开发者模式'), findsOneWidget);
    await tester.pump(const Duration(seconds: 8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('连点七次开启开发者模式并写到这台设备', (tester) async {
    await pumpAbout(tester);

    for (var tap = 0; tap < 7; tap++) {
      await tapVersion(tester);
    }
    // 写入设备文件在真异步区里完成，等它落盘再核对。
    for (var round = 0; round < 10; round++) {
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
    }
    expect(find.text('已开启开发者模式，可以在设置页底部进入'), findsOneWidget);
    bool? enabled;
    await tester.runAsync(() async {
      enabled = await scope!.accountServices.account.developerMode();
    });
    expect(enabled, isTrue);

    // 已经解锁之后连点不再重复解锁，也不再数次数；先把前面几条提示收起来。
    await tester.pump(const Duration(seconds: 8));
    for (var tap = 0; tap < 4; tap++) {
      await tapVersion(tester);
    }
    await tester.pump();
    expect(find.textContaining('再点'), findsNothing);
    expect(find.text('已开启开发者模式，可以在设置页底部进入'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pump(const Duration(seconds: 8));
  });

  testWidgets('项目主页打不开时说明没有可用的浏览器', (tester) async {
    launchResult = false;
    await pumpAbout(tester);

    await tester.tap(find.text('项目主页'));
    await tester.pump();
    await tester.pump();
    expect(launchedUrls, ['https://github.com/BUPT521/zhixin']);
    expect(find.text('没有可以打开项目主页的浏览器'), findsOneWidget);
    await tester.pump(const Duration(seconds: 8));
  });

  testWidgets('拉起浏览器报错时给同一句说明，不把平台原文露出来', (tester) async {
    launchFailure = 'Android error: no activity found';
    await pumpAbout(tester);

    await tester.tap(find.text('项目主页'));
    await tester.pump();
    await tester.pump();
    expect(find.text('没有可以打开项目主页的浏览器'), findsOneWidget);
    expect(find.textContaining('no activity found'), findsNothing);
    await tester.pump(const Duration(seconds: 8));
    expect(tester.takeException(), isNull);
  });
}
