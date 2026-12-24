import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:zhixin/platform/theme_preference_store.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/theme_preference_controller.dart';

class _RejectLightStore extends ThemePreferenceStore {
  _RejectLightStore(super.filesDir) : super.mode();

  @override
  Future<void> write(String value) async {
    if (value == 'light') throw const FileSystemException('无法保存');
    await super.write(value);
  }
}

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin-theme-pref-');
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  group('深浅色偏好', () {
    test('外观默认跟随系统，选择后写进本机文件', () async {
      final store = ThemePreferenceStore.mode(directory.path);
      final controller = await ThemePreferenceController.loadMode(store);
      expect(controller.value, ThemeMode.system);

      await controller.select(ThemeMode.dark);
      expect(controller.value, ThemeMode.dark);
      expect(await store.read(), 'dark');
      expect(
        (await ThemePreferenceController.loadMode(store)).value,
        ThemeMode.dark,
      );

      await controller.select(ThemeMode.light);
      expect(
        (await ThemePreferenceController.loadMode(store)).value,
        ThemeMode.light,
      );
    });

    test('文件内容不认识时回到跟随系统', () async {
      await File(ThemePreferenceStore.mode(directory.path).path)
          .writeAsString('midnight');

      final controller = await ThemePreferenceController.loadMode(
        ThemePreferenceStore.mode(directory.path),
      );
      expect(controller.value, ThemeMode.system);
    });

    test('没有保存动作时只换当前外观', () async {
      final controller = ThemePreferenceController.mode();

      await controller.select(ThemeMode.dark);

      expect(controller.value, ThemeMode.dark);
    });

    test('连续两次写入同时进行时留下完整的一次', () async {
      final store = ThemePreferenceStore.mode(directory.path);

      await Future.wait([store.write('dark'), store.write('light')]);

      expect(await store.read(), 'light');
      expect(await File('${store.path}.partial').exists(), isFalse);
    });
  });

  group('主题色偏好', () {
    test('主题色默认蓝色，选择后写进本机文件', () async {
      final store = ThemePreferenceStore.accent(directory.path);
      final controller = await ThemePreferenceController.loadAccent(store);
      expect(controller.value, ZhixinAccent.blue);

      await controller.select(ZhixinAccent.violet);
      expect(controller.value, ZhixinAccent.violet);
      expect(await store.read(), 'violet');
      expect(
        (await ThemePreferenceController.loadAccent(store)).value,
        ZhixinAccent.violet,
      );

      await controller.select(ZhixinAccent.graphite);
      expect(
        (await ThemePreferenceController.loadAccent(store)).value,
        ZhixinAccent.graphite,
      );
    });

    test('六个主题色都能存下来，再读回来是同一个', () async {
      final store = ThemePreferenceStore.accent(directory.path);
      for (final accent in ZhixinAccent.values) {
        await store.write(accent.name);
        expect(
          (await ThemePreferenceController.loadAccent(store)).value,
          accent,
        );
      }
    });

    test('文件内容不认识时回到蓝色', () async {
      await File(ThemePreferenceStore.accent(directory.path).path)
          .writeAsString('teal');

      final controller = await ThemePreferenceController.loadAccent(
        ThemePreferenceStore.accent(directory.path),
      );
      expect(controller.value, ZhixinAccent.blue);
    });

    test('文件为空时回到蓝色', () async {
      await File(ThemePreferenceStore.accent(directory.path).path)
          .writeAsString('  ');

      final controller = await ThemePreferenceController.loadAccent(
        ThemePreferenceStore.accent(directory.path),
      );
      expect(controller.value, ZhixinAccent.blue);
    });

    test('没有保存动作时只换当前主题色', () async {
      final controller = ThemePreferenceController.accent();

      await controller.select(ZhixinAccent.rose);

      expect(controller.value, ZhixinAccent.rose);
    });

    test('主题色与深浅色各存一个文件，互不覆盖', () async {
      final mode = File('${directory.path}/theme_mode');
      await mode.writeAsString('dark');
      final store = ThemePreferenceStore.accent(directory.path);

      await store.write('moss');

      expect(store.path, isNot(mode.path));
      expect(await mode.readAsString(), 'dark');
      expect(
        (await ThemePreferenceController.loadAccent(store)).value,
        ZhixinAccent.moss,
      );
    });
  });

  group('等动效走完再换主题', () {
    test('写入完成前切回原外观，文件和界面都保留最后的选择', () async {
      final store = ThemePreferenceStore.mode(directory.path);
      final controller = ThemePreferenceController.mode(store: store);
      addTearDown(controller.dispose);
      final seen = <ThemeMode>[];
      controller.addListener(() => seen.add(controller.value));
      await Future.wait([
        controller.select(ThemeMode.dark),
        controller.select(ThemeMode.system),
      ]);
      expect(await store.read(), 'system');
      expect(controller.value, ThemeMode.system);
      expect(seen, isEmpty);
    });

    test('旧选择写入失败时不触发界面回退', () async {
      final store = _RejectLightStore(directory.path);
      final controller = ThemePreferenceController.mode(store: store);
      addTearDown(controller.dispose);
      await Future.wait([
        controller.select(ThemeMode.light),
        controller.select(ThemeMode.dark),
      ]);
      expect(controller.value, ThemeMode.dark);
      expect(await store.read(), 'dark');
    });

    testWidgets('旧选择的延迟回调不会覆盖新外观', (tester) async {
      final controller = ThemePreferenceController.mode();
      addTearDown(controller.dispose);
      await Future.wait([
        controller.select(ThemeMode.dark, delay: const Duration(seconds: 1)),
        controller.select(ThemeMode.light),
      ]);
      await tester.pump(const Duration(seconds: 2));
      expect(controller.value, ThemeMode.light);
    });

    test('等待动效时新选择写入失败，显示上一次成功保存的外观', () async {
      final store = _RejectLightStore(directory.path);
      final controller = ThemePreferenceController.mode(store: store);
      addTearDown(controller.dispose);
      await controller.select(
        ThemeMode.dark,
        delay: const Duration(seconds: 5),
      );
      await expectLater(
        controller.select(ThemeMode.light),
        throwsA(isA<FileSystemException>()),
      );
      expect(controller.value, ThemeMode.dark);
      expect(await store.read(), 'dark');
      await controller.select(ThemeMode.system);
      expect(controller.value, ThemeMode.system);
    });

    test('文件先写完，值等延迟到点才换', () async {
      final store = ThemePreferenceStore.mode(directory.path);
      final controller = await ThemePreferenceController.loadMode(store);
      addTearDown(controller.dispose);

      await controller.select(
        ThemeMode.dark,
        delay: const Duration(milliseconds: 60),
      );

      // 返回时只写完了文件：应用根还没收到通知，界面仍在浅色。
      expect(controller.value, ThemeMode.system);
      expect(await store.read(), 'dark');

      await Future<void>.delayed(const Duration(milliseconds: 140));
      expect(controller.value, ThemeMode.dark);
    });

    test('等待期间又选了别的，只换最后选的那一档', () async {
      final store = ThemePreferenceStore.accent(directory.path);
      final controller = await ThemePreferenceController.loadAccent(store);
      addTearDown(controller.dispose);

      await controller.select(
        ZhixinAccent.violet,
        delay: const Duration(milliseconds: 60),
      );
      await controller.select(
        ZhixinAccent.moss,
        delay: const Duration(milliseconds: 60),
      );
      await Future<void>.delayed(const Duration(milliseconds: 140));

      expect(controller.value, ZhixinAccent.moss);
      expect(await store.read(), 'moss');
    });

    test('等待期间控制器被释放时不再换值', () async {
      final controller = ThemePreferenceController.mode();

      await controller.select(
        ThemeMode.dark,
        delay: const Duration(milliseconds: 40),
      );
      controller.dispose();
      // 延迟到点之后不改值；改的话 ValueNotifier 会报已释放。
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
  });
}
