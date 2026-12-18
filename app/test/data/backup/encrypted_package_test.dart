import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/backup/encrypted_package.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

/// 认证加密包（`ZHIXIN-ENC-1`）：格式、认证失败与从导出到预检的完整路径。
///
/// 格式用例用小 KDF 参数与短分块，把全部字节的篡改、截断与追加都走一遍；
/// 服务用例用默认参数，核对加密导出复用现有 zip 导出与预检。
void main() {
  late Directory dir;
  late String dbPath;
  late RawDatabase db;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_encrypted_');
    dbPath = p.join(dir.path, 'zhixin.db');
    db = await openZhixinDatabase(path: dbPath);
  });

  tearDown(() async {
    try {
      await db.close();
    } catch (_) {
      // 用例中途关过库时不再重复关闭。
    }
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } on FileSystemException {
      // Windows 上句柄稍后释放，清理报错不影响断言。
    }
  });

  DataPackageService service({PackageBudget budget = const PackageBudget()}) =>
      DataPackageService(
        filesDir: dir.path,
        dbPath: dbPath,
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
        budget: budget,
      );

  Future<void> seedQuestion() async {
    final questions = QuestionRepository(db, tags: KnowledgeTagRepository(db));
    final id = await questions.create(stem: '加密备份里的题目');
    await AttemptRepository(db).ensureOpen(id);
    await db.rawQuery('PRAGMA wal_checkpoint(TRUNCATE)');
  }

  Future<Uint8List> encryptPlain(
    Uint8List plain, {
    String password = 'test-password-8',
    int chunkBytes = encryptedPackageMinChunkBytes,
    int memoryKib = 8,
    int iterations = 1,
    int parallelism = 1,
  }) async {
    final work = await Directory.systemTemp.createTemp('zhixin_enc_case_');
    try {
      final source = File(p.join(work.path, 'plain.bin'));
      final target = File(p.join(work.path, 'out.enc'));
      await source.writeAsBytes(plain, flush: true);
      await EncryptedPackage(
        memoryKib: memoryKib,
        iterations: iterations,
        parallelism: parallelism,
        chunkBytes: chunkBytes,
      ).encryptFile(
        sourcePath: source.path,
        targetPath: target.path,
        password: password,
      );
      return await target.readAsBytes();
    } finally {
      try {
        await work.delete(recursive: true);
      } on FileSystemException {
        // 临时目录清理失败不影响断言。
      }
    }
  }

  Future<Uint8List> decryptWith(
    Uint8List bytes, {
    String password = 'test-password-8',
    int maxPlaintextBytes = dataPackageMaxBytes,
  }) => const EncryptedPackage().decrypt(
    bytes,
    password: password,
    maxPlaintextBytes: maxPlaintextBytes,
  );

  Matcher corrupt() => throwsA(
    isA<BackupException>().having(
      (error) => error.message,
      'message',
      encryptedPackageCorruptMessage,
    ),
  );

  Uint8List mutate(Uint8List source, void Function(ByteData data) patch) {
    final copy = Uint8List.fromList(source);
    patch(ByteData.sublistView(copy));
    return copy;
  }

  Uint8List pattern(int length, {int seed = 0}) => Uint8List.fromList(
    List<int>.generate(length, (i) => (i * 31 + seed) & 0xFF),
  );

  test('默认参数与格式常量保持导出用的那一组', () {
    const package = EncryptedPackage();
    expect(package.memoryKib, 19456);
    expect(package.iterations, 2);
    expect(package.parallelism, 1);
    expect(package.chunkBytes, 1024 * 1024);
    expect(encryptedPackageHeaderBytes, 63);
    expect(encryptedPackageMagic.codeUnits.length, 13);
  });

  test('往返解密得到相同明文，文件头记录约定的参数', () async {
    final plain = pattern(9000);
    final bytes = await encryptPlain(
      plain,
      chunkBytes: 4096,
      memoryKib: 8,
      iterations: 1,
      parallelism: 1,
    );

    expect(bytes.length, encryptedPackageHeaderBytes + 9000 + 3 * 16);
    expect(EncryptedPackage.hasMagic(bytes), isTrue);
    expect(EncryptedPackage.hasMagic(plain), isFalse);
    final data = ByteData.sublistView(bytes);
    expect(bytes.sublist(0, 13), utf8.encode(encryptedPackageMagic));
    expect(data.getUint8(13), encryptedPackageVersion);
    expect(data.getUint8(14), encryptedPackageKdfArgon2id);
    expect(data.getUint32(15, Endian.big), 8);
    expect(data.getUint32(19, Endian.big), 1);
    expect(data.getUint32(23, Endian.big), 1);
    expect(data.getUint64(51, Endian.big), 9000);
    expect(data.getUint32(59, Endian.big), 4096);

    final clear = await decryptWith(bytes);
    expect(clear, plain);
  });

  test('按文件流解密多分块与空明文，结果和整包解密一致', () async {
    for (final length in [0, 1, 4096, 9000]) {
      final plain = pattern(length);
      final bytes = await encryptPlain(plain, chunkBytes: 4096);
      final work = await Directory.systemTemp.createTemp('zhixin_decfile_');
      try {
        final source = File(p.join(work.path, 'package.enc'));
        final target = File(p.join(work.path, 'package.zip'));
        await source.writeAsBytes(bytes, flush: true);
        await const EncryptedPackage().decryptFile(
          sourcePath: source.path,
          targetPath: target.path,
          password: 'test-password-8',
          maxPlaintextBytes: dataPackageMaxBytes,
        );
        expect(await target.readAsBytes(), plain, reason: '明文长度 $length');
        expect(await source.readAsBytes(), bytes);
      } finally {
        await work.delete(recursive: true);
      }
    }
  });

  test('按文件流解密在末块认证失败时删除写出的半成品', () async {
    final bytes = await encryptPlain(pattern(9000), chunkBytes: 4096);
    final tampered = Uint8List.fromList(bytes);
    tampered[tampered.length - 1] ^= 0x01;
    final work = await Directory.systemTemp.createTemp('zhixin_decbad_');
    addTearDown(() async {
      if (await work.exists()) await work.delete(recursive: true);
    });
    final source = File(p.join(work.path, 'package.enc'));
    final target = File(p.join(work.path, 'package.zip'));
    await source.writeAsBytes(tampered, flush: true);

    await expectLater(
      const EncryptedPackage().decryptFile(
        sourcePath: source.path,
        targetPath: target.path,
        password: 'test-password-8',
        maxPlaintextBytes: dataPackageMaxBytes,
      ),
      corrupt(),
    );
    expect(await target.exists(), isFalse);
    expect(await source.readAsBytes(), tampered);

    // 明文超过调用方给出的上限时在写出目标文件之前就按损坏拒绝。
    await expectLater(
      const EncryptedPackage().decryptFile(
        sourcePath: source.path,
        targetPath: target.path,
        password: 'test-password-8',
        maxPlaintextBytes: 8999,
      ),
      corrupt(),
    );
    expect(await target.exists(), isFalse);
  });

  test('每次导出的 salt 与基础 nonce 都不同', () async {
    final plain = pattern(64);
    final first = await encryptPlain(plain);
    final second = await encryptPlain(plain);

    expect(first.sublist(27, 43), isNot(second.sublist(27, 43)));
    expect(first.sublist(43, 51), isNot(second.sublist(43, 51)));
    expect(first, isNot(second));
    expect(await decryptWith(first), plain);
    expect(await decryptWith(second), plain);
  });

  test('错误口令抛统一提示', () async {
    final bytes = await encryptPlain(pattern(300), password: 'right-password');
    await expectLater(
      decryptWith(bytes, password: 'wrong-password'),
      corrupt(),
    );
    await expectLater(decryptWith(bytes, password: ''), corrupt());
  });

  test('篡改任意一个字节都按损坏拒绝', () async {
    final plain = pattern(200);
    final bytes = await encryptPlain(plain);
    expect(bytes.length, encryptedPackageHeaderBytes + 200 + 16);

    for (var offset = 0; offset < bytes.length; offset++) {
      final tampered = Uint8List.fromList(bytes);
      tampered[offset] ^= 0x01;
      await expectLater(
        decryptWith(tampered),
        corrupt(),
        reason: '第 $offset 个字节被改动后应拒绝',
      );
    }
  });

  test('截断与追加字节都按损坏拒绝', () async {
    final plain = pattern(9000);
    final bytes = await encryptPlain(plain, chunkBytes: 4096);
    expect(await decryptWith(bytes), plain);

    final truncatedCases = <String, Uint8List>{
      '去掉最后一个字节': bytes.sublist(0, bytes.length - 1),
      '去掉最后一个标签': bytes.sublist(0, bytes.length - 16),
      '去掉最后一个分块': bytes.sublist(
        0,
        encryptedPackageHeaderBytes + 2 * (4096 + 16),
      ),
      '只留文件头': bytes.sublist(0, encryptedPackageHeaderBytes),
      '空数据': Uint8List(0),
    };
    for (final entry in truncatedCases.entries) {
      await expectLater(
        decryptWith(entry.value),
        corrupt(),
        reason: '${entry.key}后应拒绝',
      );
    }

    final appendedCases = <String, Uint8List>{
      '追加一个字节': Uint8List.fromList([...bytes, 0]),
      '追加一整个标签': Uint8List.fromList([...bytes, ...List.filled(16, 7)]),
      '追加一段密文': Uint8List.fromList([...bytes, ...pattern(64)]),
    };
    for (final entry in appendedCases.entries) {
      await expectLater(
        decryptWith(entry.value),
        corrupt(),
        reason: '${entry.key}后应拒绝',
      );
    }
  });

  test('KDF 参数越界、版本不符与参数被改都按损坏拒绝', () async {
    final bytes = await encryptPlain(pattern(256));

    final cases = <String, Uint8List>{
      'memory 超过上限': mutate(
        bytes,
        (data) =>
            data.setUint32(15, encryptedPackageMaxMemoryKib + 1, Endian.big),
      ),
      'iterations 超过上限': mutate(
        bytes,
        (data) =>
            data.setUint32(19, encryptedPackageMaxIterations + 1, Endian.big),
      ),
      'parallelism 超过上限': mutate(
        bytes,
        (data) =>
            data.setUint32(23, encryptedPackageMaxParallelism + 1, Endian.big),
      ),
      'memory 为 0': mutate(bytes, (data) => data.setUint32(15, 0, Endian.big)),
      'iterations 为 0': mutate(
        bytes,
        (data) => data.setUint32(19, 0, Endian.big),
      ),
      'parallelism 为 0': mutate(
        bytes,
        (data) => data.setUint32(23, 0, Endian.big),
      ),
      'memory 小于 8 倍 parallelism': mutate(
        bytes,
        (data) => data.setUint32(15, 4, Endian.big),
      ),
      '版本号不是 1': mutate(bytes, (data) => data.setUint8(13, 2)),
      'KDF 编号不是 1': mutate(bytes, (data) => data.setUint8(14, 2)),
      '分块小于下限': mutate(bytes, (data) => data.setUint32(59, 1024, Endian.big)),
      '分块超过上限': mutate(
        bytes,
        (data) => data.setUint32(59, 16 * 1024 * 1024 + 1, Endian.big),
      ),
      '分块为 0': mutate(bytes, (data) => data.setUint32(59, 0, Endian.big)),
    };
    for (final entry in cases.entries) {
      await expectLater(
        decryptWith(entry.value),
        corrupt(),
        reason: '${entry.key}时应拒绝',
      );
    }

    // 只改长度字段：块数与总长度对不上，不必派生密钥就能拒绝。
    final wrongLength = mutate(
      bytes,
      (data) => data.setUint64(51, 256 + 16, Endian.big),
    );
    await expectLater(decryptWith(wrongLength), corrupt());
    // 明文长度超过调用方给的上限时同样拒绝。
    final valid = await encryptPlain(pattern(600));
    await expectLater(decryptWith(valid, maxPlaintextBytes: 100), corrupt());
    // magic 不对时不按加密包处理，直接解密也拒绝。
    final badMagic = mutate(bytes, (data) => data.setUint8(0, 0x58));
    expect(EncryptedPackage.hasMagic(badMagic), isFalse);
    await expectLater(decryptWith(badMagic), corrupt());
  });

  test('isEncryptedPackage 只认 magic 前缀', () {
    expect(DataPackageService.isEncryptedPackage(Uint8List(0)), isFalse);
    expect(
      DataPackageService.isEncryptedPackage(
        Uint8List.fromList(utf8.encode('ZHIXIN-ENC-')),
      ),
      isFalse,
    );
    expect(
      DataPackageService.isEncryptedPackage(
        Uint8List.fromList(utf8.encode('ZHIXIN-ENC-1\n')),
      ),
      isTrue,
    );
    expect(
      DataPackageService.isEncryptedPackage(
        Uint8List.fromList(utf8.encode('PK\x03\x04')),
      ),
      isFalse,
    );
  });

  test('从导出到预检：加密包可被识别、解密并走现有 zip 校验', () async {
    await seedQuestion();
    final password = 'zhixin-password-8';
    final bytes = await service().exportEncryptedPackage(password: password);

    expect(DataPackageService.isEncryptedPackage(bytes), isTrue);
    expect(EncryptedPackage.hasMagic(bytes), isTrue);
    final inspection = await service().inspectEncryptedPackage(
      bytes,
      password: password,
    );
    addTearDown(inspection.dispose);
    expect(inspection.schemaVersion, zhixinSchemaVersion);
    expect(inspection.appVersion, 'test');
    expect(inspection.rowCount, greaterThan(0));
    expect(inspection.databaseByteLength, greaterThan(0));

    await expectLater(
      service().inspectEncryptedPackage(bytes, password: 'wrong-password'),
      corrupt(),
    );
  });

  test('按路径导出只留下最终包，普通 zip 仍按原路径预检', () async {
    await seedQuestion();
    final password = 'zhixin-password-8';
    final out = Directory(p.join(dir.path, 'out'));
    await out.create();
    final target = File(p.join(out.path, 'package.zhixin.enc'));

    await service().exportEncryptedPackageTo(target.path, password: password);

    expect(await target.exists(), isTrue);
    expect(await File('${target.path}.partial').exists(), isFalse);
    expect(await out.list().map((entity) => p.basename(entity.path)).toList(), [
      'package.zhixin.enc',
    ]);
    expect(
      await DataPackageService.isEncryptedPackageFile(target.path),
      isTrue,
    );
    final inspection = await service().inspectEncryptedPackageFile(
      target.path,
      password: password,
    );
    addTearDown(inspection.dispose);
    expect(inspection.rowCount, greaterThan(0));
    await expectLater(
      service().inspectEncryptedPackageFile(
        target.path,
        password: 'wrong-password',
      ),
      corrupt(),
    );

    final plain = await service().exportPackage();
    expect(DataPackageService.isEncryptedPackage(plain), isFalse);
    final plainInspection = await service().inspectPackage(plain);
    addTearDown(plainInspection.dispose);
    expect(plainInspection.rowCount, inspection.rowCount);
  });

  test('加密导出沿用现有包预算，失败时不留下半成品', () async {
    await seedQuestion();
    final out = Directory(p.join(dir.path, 'out'));
    await out.create();
    final target = File(p.join(out.path, 'package.zhixin.enc'));

    await expectLater(
      service(budget: const PackageBudget(maxPackageBytes: 10))
          .exportEncryptedPackageTo(target.path, password: 'zhixin-password-8'),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('超过本机接收的上限'),
        ),
      ),
    );
    expect(await target.exists(), isFalse);
    expect(await File('${target.path}.partial').exists(), isFalse);
    expect(await out.list().isEmpty, isTrue);
  });

  test('解密成功但明文不是 zip 时仍由现有预检拒绝', () async {
    final notZip = await encryptPlain(
      Uint8List.fromList(utf8.encode('这不是一个 zip 数据包')),
    );
    await expectLater(
      service().inspectEncryptedPackage(notZip, password: 'test-password-8'),
      throwsA(
        isA<BackupException>().having(
          (error) => error.message,
          'message',
          contains('数据包中没有 manifest.json'),
        ),
      ),
    );
  });
}
