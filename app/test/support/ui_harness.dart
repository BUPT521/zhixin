// UI 用例共用的脚手架：应用根宿主、假安全存储、界面轮询与单页宿主。
//
// 这几段写法原先在每个用例文件里各抄一份，容器结构或推进方式改一次就要逐份
// 同步；收到这里之后，用例只保留自己的前置状态与断言。

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_preference_controller.dart';

/// 把安全存储换成内存里的一张表，返回这张表。
///
/// 用例在 setUp 里写初始会话、嵌入配置或模型配置，界面保存之后也读这张表核对
/// 写进去的值；不传初始值时从空表开始。
Map<String, String> useFakeSecureStorage([Map<String, String>? initial]) {
  final values = <String, String>{...?initial};
  FlutterSecureStorage.setMockInitialValues(values);
  return values;
}

/// 只装应用根：Forui 主题、中文本地化、短提示宿主与应用根，首页默认留空。
///
/// 返回装好的应用根（首读已完成）；页面用 [navigator] 推进去，与真实应用的
/// 层级一致。各用例的尺寸、服务端、联网开关、首页与提示样式不一样，用可选参数
/// 留出：[home] 给直接把页面当首页挂的用例，[repaintKey] 给要截图的预览用例。
Future<AppScopeState> pumpAppScope(
  WidgetTester tester, {
  GlobalKey<NavigatorState>? navigator,
  Size size = const Size(390, 2600),
  ServerClient Function(String baseUrl)? serverClientFactory,
  ValueNotifier<bool>? networkAllowed,
  Widget? home,
  forui.FToasterStyleDelta? toasterStyle,
  Key? repaintKey,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final themeMode = ThemePreferenceController.mode();
  final themeAccent = ThemePreferenceController.accent();
  addTearDown(themeMode.dispose);
  addTearDown(themeAccent.dispose);
  late AppScopeState scope;
  await tester.runAsync(() async {
    Widget app = MaterialApp(
      navigatorKey: navigator,
      theme: zhixinTheme,
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: const [
        ...GlobalMaterialLocalizations.delegates,
        forui.FLocalizations.delegate,
      ],
      // FTheme 放在 AppScope 外面：应用根自己的加载与出错页也要用同一套主题。
      builder: (context, child) => forui.FTheme(
        data: zhixinForuiTheme,
        child: forui.FToaster(
          style: toasterStyle ?? const forui.FToasterStyleDelta.context(),
          child: AppScope(
            themeAccent: themeAccent,
            themeMode: themeMode,
            serverClientFactory: serverClientFactory,
            networkAllowed: networkAllowed,
            child: child!,
          ),
        ),
      ),
      home: home ?? const SizedBox.shrink(),
    );
    if (repaintKey != null) {
      app = RepaintBoundary(key: repaintKey, child: app);
    }
    await tester.pumpWidget(app);
    scope = tester.state<AppScopeState>(find.byType(AppScope));
    await scope.ready;
  });
  await tester.pump();
  return scope;
}

/// 轮询到 [finder] 在界面上出现。
///
/// 页面首读要过数据库与假服务端，读写都排在真异步区里，所以每轮画一帧的同时
/// 让真实时间走一小段；[rounds] 决定最多推进几轮，等不到时把 finder 写进失败
/// 信息。
Future<void> waitFor(WidgetTester tester, Finder finder, {int rounds = 240}) =>
    _pumpUntil(
      tester,
      () => finder.evaluate().isNotEmpty,
      rounds: rounds,
      message: '等待界面出现超时：$finder',
    );

/// 轮询到 [finder] 从界面上消失；写下与 [waitFor] 相同的推进方式。
Future<void> waitForGone(
  WidgetTester tester,
  Finder finder, {
  int rounds = 240,
}) => _pumpUntil(
  tester,
  () => finder.evaluate().isEmpty,
  rounds: rounds,
  message: '等待界面消失超时：$finder',
);

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() done, {
  required int rounds,
  required String message,
}) async {
  for (var round = 0; round < rounds; round++) {
    // 先画一帧，再把真实时间放行一小段：数据库与假服务端的读写排在真异步区里，
    // 只画帧不会让它们推进。两段都放在 runAsync 之外，避免与测试的假时钟混在
    // 一起，导致同一份等待在不同机器上松紧不一。
    await tester.pump(const Duration(milliseconds: 100));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    if (done()) return;
  }
  fail(message);
}

/// 等界面稳定：各页收尾的 pumpAndSettle 参数收在一处。
///
/// 每帧推进 [pump]，语义更新在帧里发出，最多等 5 秒；页面读取与回填本身在
/// 真异步区里，需要时先走访问队列的推进或 [waitFor] 再收尾。
Future<void> settleApp(
  WidgetTester tester, {
  Duration pump = const Duration(milliseconds: 100),
}) => tester.pumpAndSettle(
  pump,
  EnginePhase.sendSemanticsUpdate,
  const Duration(seconds: 5),
);

/// 单独构建页面时的宿主：Forui 主题与中文本地化。
///
/// 页面自己带骨架时不用 [scaffold]；只给一块内容（说明条、分隔线这类）时
/// 传 [scaffold]，宿主给它补一层 Scaffold。[dark] 换成深色一套主题，需要看
/// 深色表现的用例用它。
Widget pageHost(Widget child, {bool scaffold = false, bool dark = false}) =>
    forui.FTheme(
      data: dark ? zhixinDarkForuiTheme : zhixinForuiTheme,
      child: MaterialApp(
        theme: dark ? zhixinDarkTheme : zhixinTheme,
        locale: const Locale('zh', 'CN'),
        supportedLocales: const [Locale('zh', 'CN')],
        localizationsDelegates: const [
          ...GlobalMaterialLocalizations.delegates,
          forui.FLocalizations.delegate,
        ],
        home: scaffold ? Scaffold(body: child) : child,
      ),
    );
