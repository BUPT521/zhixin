// 云端整库备份的回归用例：上传、下载校验、删除与失败回滚。
//
// `cloud_backup_page.dart` 把上传、下载、删除分别交给
// `application/cloud_backup_service.dart`，恢复交给 `data/backup` 里的预检与
// 整库恢复。这里用假服务端与文件库走同一条组合，核对四件事：上传之后服务端
// 记录与返回的元数据一致；失败路径给出能照着做的说明、本机与服务端都不留半截
// 状态；下载按校验值拒绝被截断或被改写的内容，结构版本不符时预检拒绝恢复；
// 删除只动选中的那一份，本机数据不受影响，失败时服务端备份不被误删。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/account_service.dart';
import 'package:zhixin/application/cloud_backup_service.dart';
import 'package:zhixin/application/failure_notice.dart';
import 'package:zhixin/application/trash_service.dart';
import 'package:zhixin/application/undo_service.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/cloud/account_store.dart';
import 'package:zhixin/data/cloud/device_preferences_store.dart';
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/data/cloud/sync_preferences_store.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/database_gate.dart';
import 'package:zhixin/data/db/guarded_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/action_receipt_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

import '../support/fake_server.dart';
import '../support/restore_helpers.dart';
import '../support/test_db.dart';

/// 用例账号的设备名带中文，上传时走百分号编码，服务端记录里应当是原文。
const String _deviceName = '备份测试机';

void main() {
  late FakeServer server;
  late MutableTestClock clock;
  late _BackupFixture fixture;

  setUp(() async {
    server = FakeServer();
    clock = MutableTestClock();
    fixture = await _openFixture(server, clock);
  });

  tearDown(() async {
    await fixture.close();
  });

  group('上传', () {
    test('上传成功时服务端记录与返回的元数据一致，临时包不留在本机', () async {
      await fixture.addMemory('m1', '喜欢先看例子');

      final uploaded = await fixture.backups.upload();

      final records = server.backups[fixture.userId] ?? const <FakeBackup>[];
      expect(records, hasLength(1), reason: '上传成功之后服务端应当只有一份备份');
      final record = records.single;
      expect(uploaded.id, record.meta['id']);
      expect(uploaded.sha256, record.meta['sha256']);
      expect(uploaded.size, record.meta['size']);
      expect(uploaded.schemaVersion, zhixinSchemaVersion);
      expect(uploaded.deviceName, _deviceName, reason: '中文设备名应当按原文保存');
      expect(
        uploaded.createdAt?.toUtc(),
        DateTime.utc(2026, 11, 17, 10),
        reason: '返回的创建时间取服务端记录',
      );

      // 服务端保存的字节就是本机生成的数据包：哈希、字节数与清单都对得上。
      final bytes = record.bytes;
      expect(sha256.convert(bytes).toString(), uploaded.sha256);
      expect(bytes.length, uploaded.size);
      final archive = ZipDecoder().decodeBytes(bytes);
      expect(archive.findFile('index.html'), isNull);
      final manifest = jsonDecode(
        utf8.decode(archive.findFile('manifest.json')!.content as List<int>),
      ) as Map<String, Object?>;
      expect(manifest['schema_version'], zhixinSchemaVersion);
      expect(manifest['asset_count'], isA<int>());

      // 列表读回来的字段与上传返回、服务端记录一致。
      final listed = await fixture.backups.list();
      expect(listed, hasLength(1));
      expect(listed.single.id, uploaded.id);
      expect(listed.single.sha256, uploaded.sha256);
      expect(listed.single.size, uploaded.size);
      expect(listed.single.schemaVersion, uploaded.schemaVersion);
      expect(listed.single.deviceName, _deviceName);

      // 备份只读本机库，不改动用例里的数据，也不留下上传临时包。
      expect(await fixture.memoryIds(), ['m1']);
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('上传遇到服务端错误时说明可行动、不留半截状态，重试可以成功', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      server.backupUploadFailures = 1;

      final error = await _expectUploadFailure(fixture);

      expect(error, isA<ServerProblem>());
      expect((error as ServerProblem).code, 'unavailable');
      expect((error).status, 503);
      expect(
        failureNotice(
          error,
          action: '上传云端备份',
          kept: '本机数据与已有备份没有改动',
          next: '可以检查网络后重试',
        ),
        '服务端暂时不可用，请稍后再试，本机数据与已有备份没有改动。可以检查网络后重试。',
        reason: '页面用的就是这组动作、保留状态与下一步，说明必须包含三者',
      );
      expect(
        server.backups[fixture.userId] ?? const <FakeBackup>[],
        isEmpty,
        reason: '服务端拒绝上传时不能留下一条备份记录',
      );
      await _expectNoTemporaryFiles(fixture.filesDir);
      expect(await fixture.memoryIds(), ['m1'], reason: '上传失败不改动本机数据');

      // 失败之后重试：同一次会话里直接再上传一次应当成功。
      final uploaded = await fixture.backups.upload();
      expect(
        (server.backups[fixture.userId] ?? const <FakeBackup>[]),
        hasLength(1),
      );
      expect(uploaded.id, isNotEmpty);
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('上传遇到网络中断时按离线说明处理，重试可以成功', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      server.dropNextBackupUpload = true;

      final error = await _expectUploadFailure(fixture);

      expect(error, isA<ServerProblem>());
      expect((error as ServerProblem).code, 'offline');
      expect(
        failureNotice(
          error,
          action: '上传云端备份',
          kept: '本机数据与已有备份没有改动',
          next: '可以检查网络后重试',
        ),
        '无法连接服务端，请检查网络与服务地址，本机数据与已有备份没有改动。可以检查网络后重试。',
      );
      expect(server.backups[fixture.userId] ?? const <FakeBackup>[], isEmpty);
      await _expectNoTemporaryFiles(fixture.filesDir);
      expect(await fixture.memoryIds(), ['m1']);

      final uploaded = await fixture.backups.upload();
      expect(uploaded.id, isNotEmpty);
      expect(server.backups[fixture.userId]!, hasLength(1));
    });
  });

  group('另存云端原包', () {
    test('旧版包按列表校验后原样交付，当前记录和同步状态不变', () async {
      await fixture.addMemory('m1', '备份时的记录');
      await fixture.backups.upload();
      await fixture.addMemory('m2', '后来补充的记录');
      final record = server.backups[fixture.userId]!.single;
      final oldVersion = zhixinSchemaVersion - 1;
      final original = await _rewriteManifestVersion(
        original: record.bytes,
        key: 'schema_version',
        version: oldVersion,
        outputPath: p.join(fixture.home.path, 'old.zip'),
      );
      final old = FakeBackup(
        meta: {
          ...record.meta,
          'schema_version': oldVersion,
          'sha256': sha256.convert(original).toString(),
          'size': original.length,
        },
        bytes: original,
      );
      server.backups[fixture.userId] = [old];
      final selected = (await fixture.backups.list()).single;
      final copy = File(p.join(fixture.home.path, 'saved.zhixin.zip'));

      await fixture.backups.withDownloadedPackage(
        selected,
        (path) => File(path).copy(copy.path),
      );

      expect(await copy.readAsBytes(), original);
      expect(await fixture.memoryIds(), ['m1', 'm2']);
      expect(await fixture.needsRebaseline(), isFalse);
      expect(server.backups[fixture.userId]!.single, same(old));
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('选中后备份内容变化，响应头与新内容一致也不能交付', () async {
      final selected = await fixture.backups.upload();
      final record = server.backups[fixture.userId]!.single;
      record.bytes[0] ^= 1;
      record.meta['sha256'] = sha256.convert(record.bytes).toString();
      await expectLater(
        fixture.backups.withDownloadedPackage<void>(
          selected,
          (_) async => fail('摘要和列表不一致时不应调用保存器'),
        ),
        throwsFormatException,
      );
      expect(server.backups[fixture.userId]!.single, same(record));
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('列表中超出接收上限的包不下载、不交给保存器', () async {
      await fixture.backups.upload();
      final record = server.backups[fixture.userId]!.single;
      record.meta['size'] = dataPackageMaxBytes + 1;
      final selected = (await fixture.backups.list()).single;
      server.backupDownloadFailures = 1;
      await expectLater(
        fixture.backups.withDownloadedPackage<void>(
          selected,
          (_) async => fail('超限文件不应交付'),
        ),
        throwsA(isA<DataPackageTooLarge>()),
      );
      expect(server.backupDownloadFailures, 1, reason: '发出请求前就应拒绝超限包');
      expect(server.backups[fixture.userId]!.single, same(record));
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('选择保存位置期间退出账号，系统无法再打开旧账号的临时原包', () async {
      final selected = await fixture.backups.upload();
      await expectLater(
        fixture.backups.withDownloadedPackage<void>(selected, (path) async {
          final source = File(path);
          expect(await source.exists(), isTrue);
          await fixture.account.logout();
          expect(await source.exists(), isFalse);
        }),
        throwsA(isA<AccountSignedOut>()),
      );
      expect(server.backups[fixture.userId]!, hasLength(1));
      await _expectNoTemporaryFiles(fixture.filesDir);
    });
  });

  group('下载与恢复', () {
    test('同一毫秒内的两次下载不共用临时文件', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final uploaded = await fixture.backups.upload();

      final first = await fixture.backups.download(uploaded.id);
      final second = await fixture.backups.download(uploaded.id);

      expect(first.path, isNot(second.path));
      expect(await first.readAsBytes(), await second.readAsBytes());
      await first.delete();
      await second.delete();
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('只清理过期的云端临时包，保留同前缀的其他文件', () async {
      final old = clock().subtract(const Duration(days: 2));
      Future<File> writeOld(String name) async {
        final file = File(p.join(fixture.filesDir, name));
        await file.writeAsString('old');
        await file.setLastModified(old);
        return file;
      }

      final stale = await writeOld('cloud_download_123_0123abcd.zip');
      final partial = await writeOld('cloud_backup_123_0123abcd.zip.partial');
      final other = await writeOld('cloud_backup_notes.zip');
      await fixture.backups.upload();
      expect(await stale.exists(), isFalse);
      expect(await partial.exists(), isFalse);
      expect(await other.readAsString(), 'old');
    });

    test('下载校验值不一致时拒绝恢复，当前库不变且服务端备份还在', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final uploaded = await fixture.backups.upload();
      final record = server.backups[fixture.userId]!.single;

      // 服务端声明的哈希与保存的字节对不上：传输中被截断或被改写时就是这样。
      server.backups[fixture.userId] = [
        FakeBackup(
          meta: {...record.meta, 'sha256': '0' * 64},
          bytes: record.bytes,
        ),
      ];

      Object? error;
      try {
        await fixture.backups.download(uploaded.id);
      } catch (caught) {
        error = caught;
      }
      expect(error, isA<FormatException>());
      expect((error! as FormatException).message, contains('校验值不一致'));
      expect(
        failureNotice(
          error,
          action: '从云端备份恢复',
          kept: '当前数据保留',
          next: '可以重新选择另一份备份',
        ),
        '从云端备份恢复没有完成，当前数据保留。可以重新选择另一份备份。',
      );

      // 失败路径不留下半个包，本机库没有动，服务端那份备份仍可再试。
      await _expectNoTemporaryFiles(fixture.filesDir);
      expect(await fixture.memoryIds(), ['m1']);
      expect(server.backups[fixture.userId], hasLength(1));
      expect(server.backups[fixture.userId]!.single.meta['id'], uploaded.id);
    });

    for (final (key, version, hint) in [
      (
        'schema_version',
        zhixinSchemaVersion + 1,
        'schema v${zhixinSchemaVersion + 1}',
      ),
      ('format_version', 2, '请先更新应用'),
    ]) {
      test('$key 过高时下载之后预检拒绝恢复，当前库与服务端备份都不变', () async {
        await fixture.addMemory('m1', '喜欢先看例子');
        await fixture.backups.upload();
        await fixture.addMemory('m2', '备份之后才有的记忆');
        final record = server.backups[fixture.userId]!.single;

        // 用当前版本应用签发的备份，把清单里的版本改成更新的一版：字节的
        // 哈希仍然自洽，所以下载能通过校验，恢复必须在预检这一步拒绝。
        final tampered = await _rewriteManifestVersion(
          original: record.bytes,
          key: key,
          version: version,
          outputPath: p.join(fixture.home.path, 'schema_mismatch.zip'),
        );
        final tamperedRecord = FakeBackup(
          meta: {
            ...record.meta,
            'sha256': sha256.convert(tampered).toString(),
            'size': tampered.length,
          },
          bytes: tampered,
        );
        server.backups[fixture.userId] = [tamperedRecord];

        final package = await fixture.backups.download(
          tamperedRecord.meta['id']! as String,
        );
        final bytes = await package.readAsBytes();
        await package.delete();

        await expectLater(
          fixture.packages.inspectPackage(bytes),
          throwsA(
            isA<BackupException>().having(
              (error) => error.message,
              'message',
              contains(hint),
            ),
          ),
          reason: '版本不符的备份不能通过预检',
        );

        // 预检拒绝之后恢复没有被调用：库不变，服务端备份保留。
        expect(await fixture.memoryIds(), ['m1', 'm2']);
        expect(server.backups[fixture.userId], hasLength(1));
        expect(
          server.backups[fixture.userId]!.single.meta['id'],
          tamperedRecord.meta['id'],
        );
        await _expectNoTemporaryFiles(fixture.filesDir);
      });
    }
    test('下载校验通过后可以恢复，恢复后标为等待重建且服务端备份不被误删', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final uploaded = await fixture.backups.upload();
      await fixture.addMemory('m2', '备份之后才有的记忆');

      final package = await fixture.backups.download(uploaded.id);
      final bytes = await package.readAsBytes();
      await package.delete();

      final restored = await restoreFromBytes(fixture.dataServices, bytes);
      expect(
        restored.isSuccess,
        isTrue,
        reason: '刚上传的备份应当能恢复：${restored.failureOrNull?.message}',
      );
      expect(await fixture.memoryIds(), ['m1'], reason: '恢复之后回到备份里的内容');
      expect(await fixture.needsRebaseline(), isTrue, reason: '整库恢复后等待确认重建云端');
      expect(server.backups[fixture.userId], hasLength(1));
      expect(
        server.backups[fixture.userId]!.single.meta['id'],
        uploaded.id,
        reason: '恢复不删除云端备份',
      );
      await _expectNoTemporaryFiles(fixture.filesDir);
    });
  });

  group('删除', () {
    test('删除只移除选中的一份，本机与服务端状态一致', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final first = await fixture.backups.upload();
      clock.advance(const Duration(minutes: 1));
      final second = await fixture.backups.upload();
      expect(first.id, isNot(second.id));

      await fixture.backups.delete(first.id, password: 'password123');

      final ids = [
        for (final backup in server.backups[fixture.userId]!) backup.meta['id'],
      ];
      expect(ids, [second.id], reason: '服务端只删除选中的那一份');
      final listed = await fixture.backups.list();
      expect([for (final backup in listed) backup.id], [second.id]);
      expect(await fixture.memoryIds(), ['m1'], reason: '删除云端备份不改动本机数据');
      await _expectNoTemporaryFiles(fixture.filesDir);

      // 已经删掉的那份再下载会得到服务端的 not_found，而不是留下半个文件。
      await expectLater(
        fixture.backups.download(first.id),
        throwsA(
          isA<ServerProblem>().having(
            (error) => error.code,
            'code',
            'not_found',
          ),
        ),
      );
      await _expectNoTemporaryFiles(fixture.filesDir);
    });

    test('删除失败时服务端备份还在，重试可以删掉', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final uploaded = await fixture.backups.upload();
      server.backupDeleteFailures = 1;

      Object? error;
      try {
        await fixture.backups.delete(uploaded.id, password: 'password123');
      } catch (caught) {
        error = caught;
      }
      expect(error, isA<ServerProblem>());
      expect((error! as ServerProblem).code, 'unavailable');
      expect(
        failureNotice(error, action: '删除云端备份', kept: '云端备份还在', next: '可以再试一次'),
        '服务端暂时不可用，请稍后再试，云端备份还在。可以再试一次。',
      );
      expect(
        [for (final backup in await fixture.backups.list()) backup.id],
        [uploaded.id],
        reason: '删除失败时服务端备份不能被当成已删除',
      );
      expect(await fixture.memoryIds(), ['m1']);

      await fixture.backups.delete(uploaded.id, password: 'password123');
      expect(await fixture.backups.list(), isEmpty);
      expect(server.backups[fixture.userId] ?? const <FakeBackup>[], isEmpty);
    });
  });

  group('临时文件清理', () {
    test('上传只回收超过宽限期且仅含导出半成品的暂存目录', () async {
      final root = Directory(fixture.filesDir);
      Directory stage() => root.createTempSync('.zhixin_export_');
      File partial(Directory dir) =>
          File(p.join(dir.path, 'package.partial'))
            ..writeAsStringSync('partial');
      final stale = stage();
      partial(stale);
      final other = partial(
        Directory(p.join(root.path, '.zhixin_export_other-dir'))..createSync(),
      );
      final mixed = partial(stage());
      final extra = File(p.join(mixed.parent.path, 'notes'))..createSync();
      final empty = stage();
      final recent = partial(stage());
      clock.now = DateTime.now().add(const Duration(days: 2));
      await recent.setLastModified(clock.now);

      await fixture.backups.upload();

      expect(await stale.exists(), isFalse);
      for (final kept in [other, mixed, extra, empty, recent]) {
        expect(await kept.exists(), isTrue, reason: kept.path);
      }
    });

    test('后台维护不跟随导出目录或半成品的符号链接', () async {
      final outside = await fixture.home.createTemp();
      final target = File(p.join(outside.path, 'package.partial'))
        ..writeAsStringSync('keep');
      final linkedDir = await Link(
        p.join(fixture.filesDir, '.zhixin_export_abcdef'),
      ).create(outside.path);
      final stage = await Directory(fixture.filesDir)
          .createTemp('.zhixin_export_');
      final linkedFile = await Link(p.join(stage.path, 'package.partial'))
          .create(target.path);
      clock.now = DateTime.now().add(const Duration(days: 2));

      final stale = Directory(
        p.join(fixture.filesDir, '.zhixin_export_Abc123Z'),
      )..createSync();
      File(p.join(stale.path, 'package.partial')).createSync();
      expect(
        await fixture.packages.cleanStaleStagingDirectories(root: fixture.home),
        1,
      );
      expect(await stale.exists(), isFalse);

      expect(await linkedDir.exists(), isTrue);
      expect(await linkedFile.exists(), isTrue);
      expect(await target.readAsString(), 'keep');
    }, skip: Platform.isWindows);

    test('保留宽限期内文件，只清理超过 24 小时的残留临时包', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final fresh = File(
        p.join(fixture.filesDir, 'cloud_download_123_31415926.zip'),
      )..writeAsStringSync('fresh');
      await fresh.setLastModified(
        clock.call().subtract(const Duration(hours: 1)),
      );
      final stale = File(
        p.join(fixture.filesDir, 'cloud_backup_123_01234567.zip'),
      )..writeAsStringSync('stale');
      await stale.setLastModified(
        clock.call().subtract(const Duration(hours: 25)),
      );

      await fixture.backups.upload();

      expect(await fresh.exists(), isTrue, reason: '宽限期内的下载文件可能仍在检视或恢复中');
      expect(await stale.exists(), isFalse, reason: '超过 24 小时的残留临时包应当清理');
    });

    test('并发上传与下载不会误删彼此正在使用的临时文件', () async {
      await fixture.addMemory('m1', '喜欢先看例子');
      final uploaded = await fixture.backups.upload();
      final downloadFuture = fixture.backups.download(uploaded.id);
      final uploadFuture = fixture.backups.upload();
      final downloaded = await downloadFuture;
      final uploaded2 = await uploadFuture;
      expect(uploaded2.id, isNotEmpty);
      expect(await downloaded.exists(), isTrue);
      await downloaded.delete();
    });
  });
}

/// 上传一次并确认失败；失败时要检查的“没有半截状态”由调用方接着断言。
Future<Object> _expectUploadFailure(_BackupFixture fixture) async {
  try {
    await fixture.backups.upload();
  } catch (error) {
    return error;
  }
  fail('上传应当失败，实际成功');
}

/// 一次备份的失败路径上不应当留下 `cloud_backup_` 或 `cloud_download_` 临时包。
Future<void> _expectNoTemporaryFiles(String filesDir) async {
  final directory = Directory(filesDir);
  if (!await directory.exists()) return;
  final left = [
    await for (final entity in directory.list())
      if (entity is File &&
          (p.basename(entity.path).startsWith('cloud_backup_') ||
              p.basename(entity.path).startsWith('cloud_download_')))
        p.basename(entity.path),
  ];
  expect(left, isEmpty, reason: '失败路径与成功路径都应当删掉临时包，实际留下 $left');
}

/// 修改备份清单中的指定版本号，其余条目原样写回；返回新的 zip 字节。
Future<Uint8List> _rewriteManifestVersion({
  required Uint8List original,
  required String key,
  required int version,
  required String outputPath,
}) async {
  final archive = ZipDecoder().decodeBytes(original);
  final manifest = jsonDecode(
    utf8.decode(archive.findFile('manifest.json')!.content as List<int>),
  ) as Map<String, Object?>;
  manifest[key] = version;
  final encoder = ZipFileEncoder()..create(outputPath);
  for (final file in archive.files) {
    if (file.isDirectory) continue;
    final content = file.name == 'manifest.json'
        ? utf8.encode(jsonEncode(manifest))
        : file.content as List<int>;
    encoder.addArchiveFile(ArchiveFile.bytes(file.name, content));
  }
  await encoder.close();
  return File(outputPath).readAsBytes();
}

/// 云端备份用例的装配：文件库（`VACUUM INTO` 生成的快照需要文件库）、
/// 登录到假服务端的账号、数据版本服务与备份服务。
///
/// 恢复会换掉库连接，[reopen] 与生产一致地重新打开文件库并通知
/// [GuardedDatabase] 换库；偏好与会话目录放在库外，恢复之后仍然有效。
class _BackupFixture {
  _BackupFixture({
    required this.home,
    required this.filesDir,
    required this.dbPath,
    required this.clock,
  });

  final Directory home;
  final String filesDir;
  final String dbPath;
  final MutableTestClock clock;
  late RawDatabase raw;
  late GuardedDatabase db;
  late AccountService account;
  late DataPackageService packages;
  late DataServices dataServices;
  late CloudBackupService backups;
  late String userId;

  Future<RawDatabase> reopen() async {
    raw = await openZhixinDatabase(path: dbPath, clock: clock.call);
    db.connectionReplaced();
    return raw;
  }

  Future<void> addMemory(String id, String content) =>
      MemoryRepository(db, clock: clock.call).create(id: id, content: content);

  Future<bool> needsRebaseline() =>
      SyncRepository(db, clock: clock.call).needsRebaseline();

  Future<List<Object?>> memoryIds() async => [
    for (final row in await raw.rawQuery('SELECT id FROM memory ORDER BY id'))
      row['id'],
  ];

  Future<void> close() async {
    account.dispose();
    await raw.close();
    if (await home.exists()) await home.delete(recursive: true);
  }
}

Future<_BackupFixture> _openFixture(
  FakeServer server,
  MutableTestClock clock,
) async {
  final home = await Directory.systemTemp.createTemp('zhixin_cloud_backup');
  final filesDir = p.join(home.path, 'files');
  await Directory(filesDir).create(recursive: true);
  final dbPath = p.join(home.path, zhixinDbFileName);

  final fixture = _BackupFixture(
    home: home,
    filesDir: filesDir,
    dbPath: dbPath,
    clock: clock,
  );
  fixture.raw = await openZhixinDatabase(path: dbPath, clock: clock.call);
  fixture.db = GuardedDatabase(
    gate: DatabaseGate(),
    resolve: () => fixture.raw,
  );
  fixture.account = AccountService(
    store: AccountStore(
      MemorySecretStore({AccountStore.deviceIdKey: 'device-backup'}),
    ),
    devicePreferences: DevicePreferencesStore(filesDir: home.path),
    syncPreferences: SyncPreferencesStore(filesDir: home.path),
    deviceName: _deviceName,
    now: clock.call,
    clientFactory: (baseUrl) =>
        ServerClient(baseUrl: baseUrl, httpClient: server.client),
  );
  await fixture.account.setServerBaseUrl('http://server.test');
  await fixture.account.register(
    identifier: 'cloud-backup@example.com',
    password: 'password123',
    code: '123456',
  );
  fixture.userId = (await fixture.account.snapshot()).session!.userId;
  fixture.packages = DataPackageService(
    filesDir: filesDir,
    dbPath: dbPath,
    appVersion: 'test',
    schemaVersion: zhixinSchemaVersion,
    clock: clock.call,
  );
  final receipts = ActionReceiptRepository(fixture.db, clock: clock.call);
  fixture.dataServices = DataServices(
    packages: fixture.packages,
    receipts: receipts,
    undo: UndoService(
      receipts: receipts,
      transactions: WriteTransactions(fixture.db, clock: clock.call),
      clock: clock.call,
    ),
    trash: TrashService(
      fixture.db,
      WriteTransactions(fixture.db, clock: clock.call),
      receipts,
      AssetStore(),
      () async => false,
    ),
    restorePackage: (inspection) async {
      fixture.raw = await fixture.packages.restorePackage(
        inspection,
        currentDb: fixture.raw,
        openDb: fixture.reopen,
      );
    },
  );
  fixture.backups = CloudBackupService(
    account: fixture.account,
    packages: fixture.packages,
    filesDir: filesDir,
    clock: clock.call,
  );
  return fixture;
}
