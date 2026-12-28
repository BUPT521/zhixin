// 本地恢复入口：预检确认框里的条数与附件、两条取消出口、确认之后的整库替换。
//
// 恢复是唯一会整库替换本机数据的入口，用户点错一次就丢掉本机最近的记录。这里
// 直接调 runPackageRestore 走完预检、确认与恢复：确认之前取消时本机一条都不变，
// 预检失败只给说明不给恢复，选择器给不出本地路径时按流复制到临时包再预检。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

// 用实际插件的路径结果走本地预检，文件均由本例创建。
// ignore: depend_on_referenced_packages
import 'package:android_file_picker/android_file_picker.dart';
import 'package:archive/archive.dart';
// cross_file 由 file_picker 带入：用例要实现 PlatformFile 才需要 XFile 这个类型。
// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';
import 'package:zhixin/ui/features/restore_flow.dart';

import '../support/app_settle.dart';
import '../support/ui_harness.dart';
import 'workspace_support.dart';

/// 恢复入口一次调用的结果：返回说明、状态行与是否已经结束。
class _RestoreProbe {
  String? result;
  bool finished = false;
  final List<String> statuses = <String>[];
}

/// 直接调用恢复入口的宿主；[presetPath] 为空的用例走系统文件选择器。
class _RestoreLauncher extends StatelessWidget {
  const _RestoreLauncher({required this.probe, this.presetPath, this.origin});

  final _RestoreProbe probe;
  final String? Function()? presetPath;
  final String? origin;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: forui.FButton(
        onPress: () async {
          final message = await runPackageRestore(
            context,
            presetPath: presetPath?.call(),
            origin: origin,
            onStatus: probe.statuses.add,
          );
          probe
            ..result = message
            ..finished = true;
        },
        child: const Text('开始恢复'),
      ),
    ),
  );
}

/// 选择器给出的结果没有本地路径：按流读取的副本，否则无法覆盖流复制那一段。
final class _BlobPickedFile extends PlatformFile {
  _BlobPickedFile({
    required this.name,
    required this.bytes,
    this.failAfterFirstChunk = false,
  });

  @override
  final String name;

  @override
  Uri get uri => Uri.parse('blob:zhixin/$name');

  final Uint8List bytes;

  /// 读出一小段之后报错：模拟选择器给出的流中途失败，半成品包要删掉。
  final bool failAfterFirstChunk;

  @override
  XFile get xFile => XFile(uri.toString(), name: name);

  @override
  int? lengthSync() => bytes.length;

  @override
  Future<int?> length() async => bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => bytes;

  @override
  Stream<Uint8List> readAsByteStream() async* {
    if (failAfterFirstChunk) {
      yield Uint8List.sublistView(bytes, 0, 8);
      throw const FileSystemException('读取选择器给出的文件失败');
    }
    for (var start = 0; start < bytes.length; start += 4096) {
      final end = start + 4096 < bytes.length ? start + 4096 : bytes.length;
      yield Uint8List.sublistView(bytes, start, end);
    }
  }
}

/// 按顺序返回预设结果的文件选择器；用完之后的调用按用户取消处理。
class _ScriptedFilePicker extends FilePickerPlatform {
  _ScriptedFilePicker(this.results);

  final List<PlatformFile?> results;
  int calls = 0;

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    calls++;
    return results.isEmpty ? null : results.removeAt(0);
  }
}

void main() {
  registerWorkspaceTests();

  late _RestoreProbe probe;
  late FilePickerPlatform previousPicker;

  setUp(() {
    probe = _RestoreProbe();
    previousPicker = FilePickerPlatform.instance;
  });

  tearDown(() {
    FilePickerPlatform.instance = previousPicker;
  });

  /// 挂上应用根，页面里只有“开始恢复”一枚按钮。
  Future<void> pumpRestoreHost(
    WidgetTester tester, {
    String? Function()? presetPath,
    String? origin,
  }) async {
    scope = await pumpAppScope(
      tester,
      size: const Size(390, 1200),
      home: _RestoreLauncher(
        probe: probe,
        presetPath: presetPath,
        origin: origin,
      ),
    );
    await settleFrames(tester, scope);
  }

  /// 推进帧与真异步，直到界面出现；恢复要过隔离区里的解包与换库。
  Future<void> pumpUntil(
    WidgetTester tester,
    Finder finder, {
    int rounds = 300,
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

  /// 反过来的等待：推进到这一次恢复调用返回。
  Future<void> pumpUntilFinished(
    WidgetTester tester, {
    int rounds = 300,
  }) async {
    for (var round = 0; round < rounds; round++) {
      await tester.pump(const Duration(milliseconds: 100));
      await advanceAsync(
        tester,
        scope?.testing.gate,
        const Duration(milliseconds: 20),
      );
      if (probe.finished) return;
    }
    fail('等待恢复调用返回超时');
  }

  /// 本机当前的材料标题，按列表顺序返回。
  Future<List<String>> materialTitles(WidgetTester tester) async {
    final titles = await tester.runAsync(
      () async => [
        for (final material in await scope!.library.material.list())
          material.title,
      ],
    );
    return titles!;
  }

  /// 造一份带悬空引用的库并导出成包：文件里写的是容器路径，用例自己读字节。
  Future<String> writePackageWithDanglingReferences(WidgetTester tester) async {
    final path = await tester.runAsync(() async {
      final source = Directory(p.join(directory.path, 'ref-source'))
        ..createSync(recursive: true);
      final dbPath = p.join(source.path, 'zhixin.db');
      final db = await openZhixinDatabase(path: dbPath);
      try {
        await insertRow(db, 'material', {
          'id': 'mat-dangling',
          'title': '概率论讲义',
          'source_kind': 'pdf',
          'created_at': '2026-12-20 09:00:00',
          'updated_at': '2026-12-20 09:00:00',
        });
        // 拉取时外键检查是关着的，本机本来就可能留下悬空引用：造数据时也关掉。
        await db.withoutForeignKeys(() async {
          await insertRow(db, 'attempt', {
            'id': 'attempt-dangling',
            'question_id': 'question-missing',
            'created_at': '2026-12-20 09:00:00',
            'updated_at': '2026-12-20 09:00:00',
          });
        });
        await insertRow(db, 'link', {
          'id': 'link-dangling',
          'kind': 'about',
          'source_table': 'question',
          'source_id': 'question-missing',
          'target_table': 'material',
          'target_id': 'mat-dangling',
          'created_at': '2026-12-20 09:00:00',
          'updated_at': '2026-12-20 09:00:00',
        });
        await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
      } finally {
        await db.close();
      }
      final bytes = await DataPackageService(
        filesDir: source.path,
        dbPath: dbPath,
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
      ).exportPackage();
      final file = File(p.join(directory.path, 'with-references.zhixin.zip'));
      await file.writeAsBytes(bytes, flush: true);
      return file.path;
    });
    return path!;
  }

  /// 把一份已导出的包的清单换成“导出时有引用问题”的版本，包内库本身是干净的。
  Future<String> writePackageWithManifestReportOnly(
    WidgetTester tester,
    String sourcePath,
  ) async {
    final target = await tester.runAsync(() async {
      final archive = ZipDecoder().decodeBytes(
        await File(sourcePath).readAsBytes(),
      );
      final entries = <String, List<int>>{
        for (final file in archive.files) file.name: file.content,
      };
      final manifest = jsonDecode(
        utf8.decode(entries[manifestEntryName]!),
      ) as Map<String, Object?>;
      manifest['reference_report'] = {
        'issues': [
          {
            'kind': 'foreign_key',
            'table': 'attempt',
            'id': 'attempt-1',
            'detail': 'question/q-1 不存在',
          },
        ],
        'total': 1,
        'truncated': false,
      };
      final repacked = <String, List<int>>{
        ...entries,
        manifestEntryName: utf8.encode(jsonEncode(manifest)),
      };
      final out = Archive();
      for (final entry in repacked.entries) {
        out.addFile(ArchiveFile.bytes(entry.key, entry.value));
      }
      final path = p.join(directory.path, 'manifest-report.zhixin.zip');
      await File(path).writeAsBytes(ZipEncoder().encodeBytes(out), flush: true);
      return path;
    });
    return target!;
  }

  testWidgets('预检确认框列出记录与附件条数，取消之后本机材料一项不少', (tester) async {
    late String packagePath;
    await pumpRestoreHost(tester, presetPath: () => packagePath);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '导出前的材料');
      packagePath = p.join(directory.path, 'before-cancel.zhixin.zip');
      await scope!.data.exportPackageTo(packagePath);
      // 导出之后又新建了一份：这次不恢复，它必须还在。
      await scope!.library.material.create(title: '导出之后新增的材料');
    });

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('确认整库恢复？'));

    final inspection = await tester.runAsync(
      () => scope!.data.inspectRestorePackageFile(packagePath),
    );
    final rowCount = inspection!.rowCount;
    final assetCount = inspection.assets.length;
    await tester.runAsync(inspection.dispose);
    expect(rowCount, greaterThan(0));

    expect(find.text('来源：本地备份包'), findsOneWidget);
    expect(find.textContaining('版本：v'), findsOneWidget);
    expect(
      find.textContaining(RegExp(r'导出时间：\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$')),
      findsOneWidget,
    );
    expect(
      find.text('共包含 $rowCount 条记录与 $assetCount 个附件。'),
      findsOneWidget,
      reason: '确认之前先让用户看清这次要恢复多少内容',
    );
    expect(find.text('备份将替换本机当前空间的全部数据。尚未同步的改动和撤销记录不会保留。'), findsOneWidget);
    expect(find.textContaining('引用检查'), findsNothing);
    expect(
      find.textContaining('恢复后会暂停同步，确认后才会替换云端记录。'),
      findsOneWidget,
      reason: '确认框要说明恢复之后同步停在哪里',
    );

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await pumpUntilFinished(tester);

    expect(probe.result, isNull, reason: '取消恢复不给恢复结论');
    expect(probe.statuses, ['正在检查备份…'], reason: '取消时还没有开始替换本机数据');
    expect(
      await materialTitles(tester),
      unorderedEquals(['导出前的材料', '导出之后新增的材料']),
      reason: '取消恢复不改本机数据',
    );
  });

  testWidgets('确认之后整库替换并返回恢复条数与引用检查结论', (tester) async {
    late String packagePath;
    await pumpRestoreHost(
      tester,
      presetPath: () => packagePath,
      origin: '云端备份（2026-12-20 10:00，Pixel 7）',
    );
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '导出前的材料');
      packagePath = p.join(directory.path, 'confirm.zhixin.zip');
      await scope!.data.exportPackageTo(packagePath);
      await scope!.library.material.create(title: '导出之后新增的材料');
    });

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('确认整库恢复？'));
    expect(find.text('来源：云端备份（2026-12-20 10:00，Pixel 7）'), findsOneWidget);

    final inspection = await tester.runAsync(
      () => scope!.data.inspectRestorePackageFile(packagePath),
    );
    final rowCount = inspection!.rowCount;
    final assetCount = inspection.assets.length;
    await tester.runAsync(inspection.dispose);
    expect(
      find.textContaining('共包含 $rowCount 条记录与 $assetCount 个附件'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(forui.FButton, '恢复'));
    await pumpUntilFinished(tester);

    expect(probe.result, '备份已恢复');
    expect(probe.statuses, ['正在检查备份…', '正在恢复到本机…']);
    expect(
      await materialTitles(tester),
      unorderedEquals(['导出前的材料']),
      reason: '整库替换之后，导出之后新增的那一份不在包里也就不在本机',
    );
  });

  testWidgets('包内引用有问题时确认框列出两处明细，恢复照常完成', (tester) async {
    late String packagePath;
    await pumpRestoreHost(tester, presetPath: () => packagePath);
    packagePath = await writePackageWithDanglingReferences(tester);

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('确认整库恢复？'));

    expect(find.text('备份中有 2 处引用找不到对应记录，恢复后仍可能无法打开。'), findsOneWidget);
    expect(
      find.textContaining('· 外键：attempt/attempt-dangling').hitTestable(),
      findsNothing,
    );
    await tester.tap(find.text('引用检查详情'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('导出时引用检查：发现 2 处引用问题（外键 1 处、关联 1 处）'),
      findsOneWidget,
    );
    expect(
      find.textContaining('包内引用检查：发现 2 处引用问题（外键 1 处、关联 1 处）'),
      findsOneWidget,
    );
    expect(
      find.textContaining('· 外键：attempt/attempt-dangling'),
      findsOneWidget,
      reason: '明细只列最近一份报告的前两处',
    );
    expect(find.textContaining('· 关联：link/link-dangling'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '恢复'));
    await pumpUntilFinished(tester);

    expect(probe.result, endsWith('，2 处引用异常'), reason: '引用问题只说明，不影响恢复本身');
    expect(await materialTitles(tester), ['概率论讲义']);
  });

  testWidgets('只有导出时的引用报告时说明一句，包内重查干净就不列包内结果', (tester) async {
    late String packagePath;
    late String exported;
    await pumpRestoreHost(tester, presetPath: () => packagePath);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '导出前的材料');
      exported = p.join(directory.path, 'clean-export.zhixin.zip');
      await scope!.data.exportPackageTo(exported);
    });
    packagePath = await writePackageWithManifestReportOnly(tester, exported);

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('确认整库恢复？'));

    expect(find.text('导出时有 1 处引用异常，本次检查未发现异常。'), findsOneWidget);
    await tester.tap(find.text('引用检查详情'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('导出时引用检查：发现 1 处引用问题（外键 1 处、关联 0 处）'),
      findsOneWidget,
    );
    expect(
      find.textContaining('包内引用检查'),
      findsNothing,
      reason: '包里重查没有问题时不再写第二行',
    );

    await tester.tap(find.widgetWithText(forui.FButton, '恢复'));
    await pumpUntilFinished(tester);
    expect(probe.result, endsWith('，导出时有 1 处引用异常'));
  });

  testWidgets('预检失败时说明无法恢复这份备份，点“知道了”不改本机数据', (tester) async {
    late String brokenPath;
    await pumpRestoreHost(tester, presetPath: () => brokenPath);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '本机材料');
      brokenPath = p.join(directory.path, 'not-a-package.txt');
      await File(brokenPath).writeAsString('这不是一个 zip 数据包', flush: true);
    });

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('无法恢复这份备份'));

    expect(find.text('数据包缺少备份清单，请重新下载或选择另一份备份。'), findsOneWidget);
    expect(
      find.widgetWithText(forui.FButton, '重新选择'),
      findsNothing,
      reason: '恢复入口自带路径时只给“知道了”，不再让用户重选',
    );

    await tester.tap(find.widgetWithText(forui.FButton, '知道了'));
    await pumpUntilFinished(tester);

    expect(probe.result, isNull);
    expect(await materialTitles(tester), ['本机材料']);
  });

  testWidgets('确认之后换库失败时给出失败说明，本机数据退回恢复前', (tester) async {
    late String packagePath;
    await pumpRestoreHost(tester, presetPath: () => packagePath);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '恢复前保留的材料');
      packagePath = p.join(directory.path, 'restore-fails.zhixin.zip');
      await scope!.data.exportPackageTo(packagePath);
      // 恢复写入这一步换成必然失败的替身：换库中途失败时入口要给出说明，
      // 而不是把失败当成已经恢复完成。
      final current = scope!.services;
      final data = current.data;
      scope!.testing.replaceServices(
        AppServices(
          chat: current.chat,
          study: current.study,
          library: current.library,
          memory: current.memory,
          settings: current.settings,
          data: DataServices(
            packages: data.packages,
            receipts: data.receipts,
            undo: data.undo,
            trash: data.trash,
            restorePackage: (_) async =>
                throw const BackupException('恢复失败，已退回原来的数据。'),
          ),
          account: current.account,
        ),
      );
    });

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('确认整库恢复？'));
    await tester.tap(find.widgetWithText(forui.FButton, '恢复'));
    await pumpUntilFinished(tester);

    expect(probe.result, '恢复失败，已退回原来的数据，请重试。');
    expect(await materialTitles(tester), ['恢复前保留的材料']);
  });

  testWidgets('选错本地备份再重选，取消时保留原文件与当前库', (tester) async {
    await pumpRestoreHost(tester);
    final broken = File(p.join(directory.path, '试读.zhixin.zip'));
    final original = File(p.join(directory.path, '课程备份.zhixin.zip'));
    await tester.runAsync(() async {
      await broken.writeAsString('失效的包');
      await scope!.library.material.create(title: '原有课程');
      await scope!.data.exportPackageTo(original.path);
      await scope!.library.material.create(title: '后来增加');
    });
    final picker = _ScriptedFilePicker([
      for (final file in [broken, original])
        AndroidPlatformFile.fromMap({
          'path': file.path,
          'name': p.basename(file.path),
          'size': file.lengthSync(),
        }),
    ]);
    FilePickerPlatform.instance = picker;
    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('无法恢复这份备份'));
    await tester.tap(find.widgetWithText(forui.FButton, '重新选择'));
    await pumpUntil(tester, find.text('确认整库恢复？'));
    expect(find.text('来源：课程备份.zhixin.zip'), findsOneWidget);
    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await pumpUntilFinished(tester);
    expect(picker.calls, 2);
    expect(probe.result, isNull);
    expect(broken.readAsStringSync(), '失效的包');
    expect(original.existsSync(), isTrue);
    expect(await materialTitles(tester), unorderedEquals(['原有课程', '后来增加']));
  });

  testWidgets('选择器给不出本地路径时按流复制到临时包再预检', (tester) async {
    late Uint8List packageBytes;
    await pumpRestoreHost(tester);
    await tester.runAsync(() async {
      await scope!.library.material.create(title: '导出前的材料');
      final path = p.join(directory.path, 'blob-source.zhixin.zip');
      await scope!.data.exportPackageTo(path);
      packageBytes = await File(path).readAsBytes();
    });
    FilePickerPlatform.instance = _ScriptedFilePicker([
      _BlobPickedFile(name: '测试备份包.zhixin.zip', bytes: packageBytes),
    ]);

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('确认整库恢复？'));

    expect(
      find.text('来源：测试备份包.zhixin.zip'),
      findsOneWidget,
      reason: '流复制之后包名仍取用户选中的文件名',
    );
    expect(probe.statuses, ['正在读取备份…', '正在检查备份…']);

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await pumpUntilFinished(tester);
    expect(probe.result, isNull);
  });

  testWidgets('复制流中途失败时删掉半成品包，重新选择可以取消', (tester) async {
    // 复制的包超过本机接收上限时按包大小拒绝：构造一个只认 1 KiB 的包服务，
    // 免去为了让真实上限 256 MiB 生效而写一个巨大的包。
    final picker = _ScriptedFilePicker([
      _BlobPickedFile(
        name: '超出上限的备份包.zhixin.zip',
        bytes: Uint8List.fromList(List<int>.filled(2048, 3)),
      ),
      _BlobPickedFile(
        name: '断开的备份包.zhixin.zip',
        bytes: Uint8List.fromList(List<int>.filled(64, 7)),
        failAfterFirstChunk: true,
      ),
      null,
    ]);
    await pumpRestoreHost(tester);
    await tester.runAsync(() async {
      final current = scope!.services;
      final data = current.data;
      scope!.testing.replaceServices(
        AppServices(
          chat: current.chat,
          study: current.study,
          library: current.library,
          memory: current.memory,
          settings: current.settings,
          data: DataServices(
            packages: DataPackageService(
              filesDir: directory.path,
              dbPath: p.join(directory.path, 'zhixin.db'),
              appVersion: 'test',
              schemaVersion: zhixinSchemaVersion,
              budget: const PackageBudget(maxPackageBytes: 1024),
            ),
            receipts: data.receipts,
            undo: data.undo,
            trash: data.trash,
            restorePackage: data.restorePackage,
          ),
          account: current.account,
        ),
      );
    });
    FilePickerPlatform.instance = picker;

    await tester.tap(find.text('开始恢复'));
    await pumpUntil(tester, find.text('无法恢复这份备份'));

    expect(
      find.textContaining('超过本机接收的上限'),
      findsOneWidget,
      reason: '超过接收上限时按包大小拒绝，不再读取整包',
    );
    expect(find.widgetWithText(forui.FButton, '重新选择'), findsOneWidget);

    await tester.tap(find.widgetWithText(forui.FButton, '重新选择'));
    await pumpUntil(tester, find.textContaining('读取备份包没有完成'));

    await tester.tap(find.widgetWithText(forui.FButton, '取消'));
    await pumpUntilFinished(tester);

    expect(picker.calls, 2, reason: '重新选择要再开一次选择器');
    expect(probe.result, isNull);
    expect(probe.statuses, everyElement('正在读取备份…'), reason: '复制失败后不进入校验');
  });
}
