import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/app_scope.dart';
import 'package:zhixin/platform/share_intake_channel.dart';
import 'package:zhixin/plugins/share/share_intake_plugin.dart';
import 'package:zhixin/ui/capture_entry.dart' show CapturePhotoStrip;
import 'package:zhixin/ui/discussion_page.dart';
import 'package:zhixin/ui/home_shell.dart';
import 'package:zhixin/ui/materials_page.dart';
import 'package:zhixin/ui/theme.dart';
import 'package:zhixin/ui/theme_accent_controller.dart';
import 'package:zhixin/ui/theme_mode_controller.dart';

import '../support/app_scope_teardown.dart';
import '../support/app_settle.dart';
import '../support/telemetry.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  AppScopeState? scope;
  Map<String, Object?>? initialShare;

  setUp(() async {
    initialShare = null;
    directory = await Directory.systemTemp.createTemp('zhixin-share-intake-');
    await disableTelemetryForTests(directory.path);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (_) async => directory.path,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel(ShareIntakeChannel.channelName),
      (call) async {
        if (call.method == 'takeInitialShare') {
          final current = initialShare;
          initialShare = null;
          return current;
        }
        return null;
      },
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel(ShareIntakeChannel.channelName),
          null,
        );
    await closeAppScope(scope, directory);
    scope = null;
  });

  Future<void> waitFor(
    WidgetTester tester,
    Finder finder, {
    int rounds = 100,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('等待界面出现超时：$finder');
  }

  Future<void> pumpShell(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.runAsync(() async {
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
            child: forui.FToaster(
              child: AppScope(
                themeAccent: ThemeAccentController(),
                themeMode: ThemeModeController(),
                child: child!,
              ),
            ),
          ),
          home: const HomeShell(),
        ),
      );
      scope = tester.state<AppScopeState>(find.byType(AppScope));
      await scope!.ready;
    });
  }

  testWidgets('冷启动收到文本分享时弹出确认面板并可导入为材料', (tester) async {
    initialShare = {'text': '泰勒公式带佩亚诺余项展开条件'};
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));

    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('带入新讨论'), findsOneWidget);
    expect(find.text('导入为材料'), findsOneWidget);

    await tester.ensureVisible(find.text('导入为材料'));
    await tester.tap(find.text('导入为材料'));
    await waitFor(tester, find.byType(MaterialDetailPage));

    late List<String> titles;
    await tester.runAsync(() async {
      final list = await scope!.services.library.material.list();
      titles = [for (final m in list) m.title];
    });
    expect(titles, contains('泰勒公式带佩亚诺余项展开条件'));
  });

  testWidgets('分享图片带入新讨论时把图片放进输入区', (tester) async {
    final photo = File('${directory.path}${Platform.pathSeparator}shared.jpg');
    photo.writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    initialShare = {
      'text': '帮我看下这一题',
      'imagePaths': [photo.path],
    };
    await pumpShell(tester);
    await waitFor(tester, find.text('分享到知新'));
    await tester.pump(const Duration(milliseconds: 400));

    await tester.ensureVisible(find.text('带入新讨论'));
    await tester.tap(find.text('带入新讨论'));
    await waitFor(tester, find.byType(DiscussionPage));
    expect(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.text('帮我看下这一题'),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: find.byType(DiscussionPage),
        matching: find.byType(CapturePhotoStrip),
      ),
      findsOneWidget,
    );
  });

  testWidgets('插件停用后收到分享不再弹出确认面板', (tester) async {
    await pumpShell(tester);
    await waitFor(tester, find.byType(HomeShell));

    await tester.runAsync(() async {
      await scope!.services.plugins.runtime.setEnabled(
        shareIntakeManifest.id,
        false,
      );
    });

    await tester.runAsync(() async {
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final codec = const StandardMethodCodec();
      await messenger.handlePlatformMessage(
        ShareIntakeChannel.channelName,
        codec.encodeMethodCall(
          const MethodCall('onShare', {'text': '停用期间的分享'}),
        ),
        (_) {},
      );
    });

    for (var round = 0; round < 10; round++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(find.text('分享到知新'), findsNothing);
  });
}
