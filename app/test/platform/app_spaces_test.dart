import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/db/app_database.dart' show zhixinDbFileName;
import 'package:zhixin/domain/rules/attachments.dart'
    show assetsDirName, questionImagesDirName;
import 'package:zhixin/platform/app_paths.dart';

/// 应用私有目录下的空间目录、空间指针与模型设置文件。
///
/// 这里用真实临时目录：路径拼接、改名与删除本身就是被测行为，内存文件系统替身
/// 看不出 Windows 上“目录被占用”的降级。
void main() {
  late Directory root;
  late AppSpaces spaces;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('zhixin_app_spaces_');
    spaces = AppSpaces(
      AppPaths(root.path, cacheDir: p.join(root.path, 'cache')),
    );
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  test('设备目录与空间目录按标识分开，非法标识在解析路径时就报错', () {
    final device = spaces.device;
    expect(device.dbPath, p.join(root.path, zhixinDbFileName));
    expect(device.imagesDir, p.join(root.path, questionImagesDirName));
    expect(device.imagePath('q1.png'), p.join(device.imagesDir, 'q1.png'));
    expect(device.assetsDir, p.join(root.path, assetsDirName));
    expect(
      device.vectorIndexPath,
      p.join(root.path, AppPaths.vectorIndexDirName),
    );
    expect(device.vectorLogPath, p.join(root.path, 'cache', 'zvec_logs'));

    final local = spaces.pathsFor(AppSpaces.local);
    expect(
      local.filesDir,
      p.join(root.path, AppPaths.spacesDirName, AppSpaces.local),
    );
    expect(local.cacheDir, p.join(root.path, 'cache'));

    final account = List.filled(32, 'a').join();
    expect(
      spaces.pathsFor(account).filesDir,
      p.join(root.path, AppPaths.spacesDirName, account),
    );

    // 大写十六进制、长度不对、带空白与上跳的标识都不认，避免拼出别的目录。
    for (final invalid in [
      'Local',
      'A' * 32,
      'a' * 31,
      'a' * 33,
      'local ',
      '../local',
      '',
    ]) {
      expect(
        () => spaces.pathsFor(invalid),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.toString(),
            'toString()',
            contains('无效的本机空间标识'),
          ),
        ),
        reason: '标识“$invalid”不该被当成空间目录名',
      );
    }
  });

  test('上次打开的空间从指针文件读取，文件缺失或内容不合法时回到本机空间', () async {
    // 从没打开过空间：指针文件不存在，按本机空间处理。
    expect(await spaces.lastOpened(), AppSpaces.local);

    final account = List.filled(32, 'b').join();
    await spaces.open(account);
    expect(await spaces.lastOpened(), account);

    final pointer = File(p.join(root.path, AppPaths.activeSpaceFileName));
    await pointer.writeAsString('\n  $account  \n');
    expect(await spaces.lastOpened(), account, reason: '指针文件里的换行与空白应被去掉');

    await pointer.writeAsString('not-a-space');
    expect(await spaces.lastOpened(), AppSpaces.local);

    await pointer.writeAsString('C' * 32);
    expect(await spaces.lastOpened(), AppSpaces.local, reason: '大写十六进制不是合法标识');
  });

  test('打开空间写入标签与指针，列出时按标签文件或默认说明并统计占用字节', () async {
    await spaces.open(AppSpaces.local);
    final accountA = List.filled(32, 'a').join();
    final accountB = List.filled(32, 'b').join();
    await spaces.open(accountA);
    // 空标签不写标签文件，列出时按账号标识给默认说明。
    expect(
      await File(
        p.join(spaces.pathsFor(accountA).filesDir, AppPaths.spaceLabelFileName),
      ).exists(),
      isFalse,
    );
    await spaces.open(accountB, label: '账号空间乙');

    // 本机空间里放一个已知大小的文件：占用字节按递归文件累加。
    await File(p.join(spaces.pathsFor(AppSpaces.local).filesDir, 'a.bin'))
        .writeAsBytes(List.filled(7, 1));
    await File(p.join(spaces.pathsFor(accountB).filesDir, 'nested', 'b.bin'))
        .create(recursive: true);
    await File(p.join(spaces.pathsFor(accountB).filesDir, 'nested', 'b.bin'))
        .writeAsBytes(List.filled(5, 2));

    // 根下不是目录的条目与名字不合法的目录都不算空间。
    await File(p.join(root.path, AppPaths.spacesDirName, 'junk.txt'))
        .writeAsString('x');
    await Directory(p.join(root.path, AppPaths.spacesDirName, 'not-a-space'))
        .create();

    final listed = {for (final space in await spaces.list()) space.id: space};
    expect(listed.keys.toSet(), {AppSpaces.local, accountA, accountB});
    expect(listed[AppSpaces.local]!.label, '本机空间');
    expect(listed[AppSpaces.local]!.bytes, 7);
    expect(listed[accountA]!.label, '账号空间 ${accountA.substring(0, 8)}');
    expect(listed[accountA]!.bytes, 0);
    expect(listed[accountB]!.label, '账号空间乙');
    // 占用字节含空间内的全部文件，标签文件本身也算在内。
    expect(listed[accountB]!.bytes, utf8.encode('账号空间乙').length + 5);
  });

  test('还没有打开过任何空间时列出空列表', () async {
    expect(await spaces.list(), isEmpty);
    expect(
      await Directory(p.join(root.path, AppPaths.spacesDirName)).exists(),
      isFalse,
    );
  });

  test('第一次登录把本机空间整目录改名为账号空间，随后重建空的本机空间', () async {
    await spaces.open(AppSpaces.local);
    final localDir = spaces.pathsFor(AppSpaces.local).filesDir;
    await File(p.join(localDir, 'keep.txt')).writeAsString('本机数据');

    final account = List.filled(32, 'd').join();
    await spaces.open(account, adoptLocal: true);

    final accountDir = spaces.pathsFor(account).filesDir;
    expect(await File(p.join(accountDir, 'keep.txt')).readAsString(), '本机数据');
    expect(await Directory(localDir).exists(), isTrue, reason: '本机空间目录要重新建出来');
    expect(await Directory(localDir).list().toList(), isEmpty);
    expect(await spaces.lastOpened(), account);
  });

  test('改名失败时按退避重试，仍然失败才把文件错误抛给调用方', () async {
    await spaces.open(AppSpaces.local);
    // 目标路径被一个同名文件占住：Directory.exists 仍为假，于是进入改名分支，
    // 而改名本身在 Windows 与 POSIX 上都会失败。
    final account = List.filled(32, 'e').join();
    final occupied = File(p.join(root.path, AppPaths.spacesDirName, account));
    await occupied.writeAsString('占位');

    final stopwatch = Stopwatch()..start();
    await expectLater(
      spaces.open(account, adoptLocal: true),
      throwsA(isA<FileSystemException>()),
    );
    stopwatch.stop();

    expect(
      stopwatch.elapsedMilliseconds,
      greaterThanOrEqualTo(1400),
      reason: '100+200+400+800 毫秒的四次退避应当走完才放弃',
    );
    expect(
      await Directory(spaces.pathsFor(account).filesDir).exists(),
      isFalse,
      reason: '改名失败之后不应继续建出目标空间目录',
    );
    expect(await occupied.readAsString(), '占位', reason: '占位文件不应被改名覆盖');
  });

  test('删除被占用的空间目录时按退避重试，释放之后可以再删除', () async {
    final account = List.filled(32, 'f').join();
    await spaces.open(account);
    final dir = Directory(spaces.pathsFor(account).filesDir);
    final busy = File(p.join(dir.path, 'busy.bin'));
    await busy.writeAsBytes([1, 2, 3]);

    RandomAccessFile? handle;
    if (Platform.isWindows) {
      // Windows 上打开的文件句柄会阻止删除，与后台线程晚一步释放句柄时一致。
      handle = await busy.open(mode: FileMode.append);
    } else {
      // POSIX 上下掉父目录的写权限就删不掉里面的条目。
      await Process.run('chmod', ['500', dir.path]);
    }
    try {
      final stopwatch = Stopwatch()..start();
      await expectLater(
        spaces.delete(account),
        throwsA(isA<FileSystemException>()),
      );
      stopwatch.stop();
      expect(
        stopwatch.elapsedMilliseconds,
        greaterThanOrEqualTo(1400),
        reason: '占用时应按退避重试四次再报错',
      );
      expect(await dir.exists(), isTrue, reason: '删除失败时目录仍在');
    } finally {
      await handle?.close();
      if (!Platform.isWindows) {
        await Process.run('chmod', ['700', dir.path]);
      }
    }

    await spaces.delete(account);
    expect(await dir.exists(), isFalse);
  });

  test('删除不存在的空间目录直接返回，不新建目录', () async {
    final account = List.filled(32, '9').join();
    await spaces.delete(account);
    expect(
      await Directory(spaces.pathsFor(account).filesDir).exists(),
      isFalse,
    );
  });

  test('空间模型设置读写同一个 JSON 文件，删除只去掉对应键', () async {
    final paths = spaces.pathsFor(AppSpaces.local);
    final settings = SpaceModelSettings(paths);

    expect(await settings.read('chat_model'), isNull);
    await settings.write('chat_model', 'model-a');
    await settings.write('embedding_model', 'model-b');
    expect(await settings.read('chat_model'), 'model-a');
    expect(await settings.read('embedding_model'), 'model-b');

    await settings.delete('chat_model');
    expect(await settings.read('chat_model'), isNull);
    expect(await settings.read('embedding_model'), 'model-b');

    final file = File(p.join(paths.filesDir, 'model_settings.json'));
    expect(await file.exists(), isTrue);
    expect(await file.readAsString(), contains('model-b'));
  });

  test('数据库里存的文件名换成可读路径，图片与附件目录在启动时建好', () async {
    final paths = spaces.pathsFor(AppSpaces.local);
    expect(paths.resolveImage('q1.png'), p.join(paths.imagesDir, 'q1.png'));
    expect(paths.resolveImage('  '), '');

    final hash = 'ab' * 32;
    expect(paths.resolveAsset(hash), p.join(paths.assetsDir, 'ab', hash));

    await paths.ensureDirectories();
    expect(await Directory(paths.imagesDir).exists(), isTrue);
    expect(await Directory(paths.assetsDir).exists(), isTrue);
  });

  test('解析应用目录时按平台给出的支持目录与缓存目录分开放', () async {
    // path_provider 走平台通道：测试里按真实插件同样的方法名回一个临时目录。
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => call.method == 'getApplicationCacheDirectory'
          ? p.join(root.path, 'cache')
          : root.path,
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        null,
      ),
    );

    final resolved = await AppPaths.resolve();
    expect(resolved.filesDir, root.path);
    expect(resolved.cacheDir, p.join(root.path, 'cache'));
  });
}
