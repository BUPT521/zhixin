import 'dart:async';
import 'dart:io';

// 用项目锁定的 Android 插件构造选择结果，只读取用例生成的文件。
// ignore: depend_on_referenced_packages
import 'package:android_file_picker/android_file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/platform/picked_file.dart';

void main() {
  const first = '7cba4c55-fd85-4d5e-8333-e17fc54995e8';
  const second = 'c0b07419-eaff-4f41-afc3-6f8884929457';
  const name = '复习资料.zhixin.zip';
  late Directory cache;
  late Directory picker;
  late Directory current;

  Directory directory(String path) {
    final created = Directory(path)..createSync();
    addTearDown(() async {
      if (await created.exists()) await created.delete();
    });
    return created;
  }

  File copy(Directory parent, [String fileName = name]) {
    final file = File(p.join(parent.path, fileName))..writeAsStringSync('示例内容');
    addTearDown(() async {
      if (await file.exists()) await file.delete();
    });
    return file;
  }

  AndroidPlatformFile picked(File file, {String? label}) =>
      AndroidPlatformFile.fromMap({
        'path': file.path,
        'name': label ?? p.basename(file.path),
        'size': file.lengthSync(),
      });

  Future<Directory> androidCache() async => cache;

  setUp(() {
    final root = Directory.systemTemp.createTempSync('zhixin-picker-');
    cache = Directory(root.resolveSymbolicLinksSync());
    addTearDown(cache.delete);
    picker = directory(p.join(cache.path, 'file_picker'));
    current = directory(p.join(picker.path, first));
  });

  test('读取完成后只删本次副本，同目录其他文件、同名并发选择和原件都保留', () async {
    final file = copy(current);
    final original = copy(cache);
    final other = copy(directory(p.join(picker.path, second)));
    final sibling = copy(current, '另一份.md');
    final ready = Completer<void>();
    final finish = Completer<void>();
    final result = readWithPickerCache(picked(file), (source) async {
      ready.complete();
      await finish.future;
      return source.readAsByteStream().expand((chunk) => chunk).toList();
    }, androidCache: androidCache);
    await ready.future;
    expect(file.existsSync(), isTrue);
    finish.complete();
    expect(await result, original.readAsBytesSync());
    expect(file.existsSync(), isFalse);
    expect(current.existsSync(), isTrue);
    for (final kept in [original, other, sibling]) {
      expect(kept.readAsStringSync(), '示例内容');
    }
  });

  test('取消、校验拒绝或读取中断均清理本次副本，保留原有返回值和错误', () async {
    final file = copy(current);
    final result = await readWithPickerCache<String>(
      picked(file),
      (_) async => null,
      androidCache: androidCache,
    );
    expect(result, isNull);
    expect(file.existsSync(), isFalse);
    expect(current.existsSync(), isFalse);
    final next = copy(directory(p.join(picker.path, second)), '文件.md');
    final failure = StateError('读取中断');
    await expectLater(
      readWithPickerCache(picked(next), (source) async {
        await for (final _ in source.readAsByteStream()) {
          throw failure;
        }
      }, androidCache: androidCache),
      throwsA(same(failure)),
    );
    expect(next.existsSync(), isFalse);
    expect(next.parent.existsSync(), isFalse);
    expect(picker.existsSync(), isTrue);
  });

  test('缓存根以外、相似目录、非随机目录、嵌套路径和名称不符时均不删除', () async {
    final vendor = directory(p.join(cache.path, 'file_picker_other'));
    final wrongPicker = directory(p.join(vendor.path, second));
    final outside = Directory.systemTemp.createTempSync('zhixin-other-');
    addTearDown(outside.delete);
    final nestedPicker = directory(p.join(outside.path, 'file_picker'));
    final unowned = [
      copy(wrongPicker),
      copy(directory(p.join(nestedPicker.path, first))),
      copy(directory(p.join(picker.path, 'custom'))),
      copy(directory(p.join(current.path, second))),
      copy(current),
    ];
    for (final file in unowned) {
      await readWithPickerCache(
        picked(file, label: file == unowned.last ? '错误的名称' : null),
        (_) async => null,
        androidCache: androidCache,
      );
      expect(file.existsSync(), isTrue);
    }
  });

  test('目录链接指向的同名文件不能当成插件副本', () async {
    final target = directory(p.join(cache.path, 'documents'));
    final file = copy(target);
    final link = Link(p.join(picker.path, second))..createSync(target.path);
    addTearDown(link.delete);
    final alias = File(p.join(link.path, name));
    await readWithPickerCache(
      picked(alias),
      (_) async => null,
      androidCache: androidCache,
    );
    expect(link.existsSync(), isTrue);
    expect(file.readAsStringSync(), '示例内容');
  });

  if (!Platform.isWindows) {
    test('插件文件本身为链接时，链接和目标都保留', () async {
      final original = copy(cache);
      final link = Link(p.join(current.path, name))..createSync(original.path);
      addTearDown(link.delete);
      await readWithPickerCache(
        picked(File(link.path)),
        (_) async => null,
        androidCache: androidCache,
      );
      expect(link.existsSync(), isTrue);
      expect(original.readAsStringSync(), '示例内容');
    });
  }

  test('非 Android、选择取消、拿不到缓存目录或文件已变更时不做清理', () async {
    final file = copy(current);
    final selected = picked(file);
    await readWithPickerCache(selected, (_) async => null, androidCache: null);
    expect(file.existsSync(), isTrue);
    await readWithPickerCache(
      null,
      (_) async => fail('取消选择后不应读取'),
      androidCache: androidCache,
    );
    expect(
      await readWithPickerCache(
        selected,
        (_) async => '完成',
        androidCache: () async => throw StateError('无权限'),
      ),
      '完成',
    );
    await readWithPickerCache(selected, (_) async {
      await file.writeAsString('另一份文件');
      return null;
    }, androidCache: androidCache);
    expect(file.readAsStringSync(), '另一份文件');
  });
}
