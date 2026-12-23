import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/atomic_file.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('zhixin_atomic_file');
  });

  tearDown(() async {
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  String filePath(String name) => p.join(directory.path, 'nested', name);

  void expectNoTemporaryFiles() {
    expect(
      directory
          .listSync(recursive: true)
          .where((entry) => entry.path.endsWith(AtomicFile.temporarySuffix)),
      isEmpty,
    );
  }

  test('多个引擎并发写空间标签时各自改名，最终文件是某一次完整写入', () async {
    final path = filePath('space_label');
    final labels = [for (var i = 0; i < 4; i++) '账号空间 $i' * 100];
    await Future.wait([
      for (final label in labels)
        Isolate.run(() async {
          final file = AtomicFile(path);
          for (var i = 0; i < 6; i++) {
            await file.writeText(label);
          }
        }),
    ]);
    expect(labels, contains(await AtomicFile(path).readText()));
    expectNoTemporaryFiles();
  });

  test('异步读写走同一个入口，临时文件用同一种后缀', () async {
    final file = AtomicFile(filePath('settings'));
    expect(await file.readText(), isNull);

    await file.writeText('first');
    expect(await file.readText(), 'first');
    await file.writeText('second');
    expect(await file.readText(), 'second');
    expectNoTemporaryFiles();
  });

  test('同步读写给不等异步的调用方使用，失败时按没有这个文件处理', () async {
    final file = AtomicFile(filePath('crash'));
    expect(file.readTextSync(), isNull);

    file.writeTextSync('record');
    expect(file.readTextSync(), 'record');
    expectNoTemporaryFiles();

    // 内容不是合法文本时按读不出来处理，由调用方给兜底值。
    File(file.path).writeAsBytesSync([255, 255]);
    expect(file.readTextSync(), isNull);
    expect(await file.readText(), isNull);
  });

  test('写字节与写文本共用一条队列与同一种临时后缀', () async {
    final file = AtomicFile(filePath('attachment'));
    await file.writeBytes([1, 2, 3]);
    expect(await File(file.path).readAsBytes(), [1, 2, 3]);
    expectNoTemporaryFiles();

    // 写入失败时同样不留半份临时文件。
    final blocked = AtomicFile(filePath('blocked'));
    await Directory(blocked.path).create(recursive: true);
    await expectLater(
      blocked.writeBytes([4, 5]),
      throwsA(isA<FileSystemException>()),
    );
    expectNoTemporaryFiles();
  });

  test('JSON 对象文件复用同一份读取与原子替换', () async {
    final file = AtomicJsonFile(filePath('prefs'));
    expect(await file.read(), isEmpty);

    await file.update((data) {
      data['stage'] = 'login';
    });
    expect((await file.read())['stage'], 'login');

    await File(file.path).writeAsString('不是 JSON');
    expect(await file.read(), isEmpty);
    expectNoTemporaryFiles();
  });
}
