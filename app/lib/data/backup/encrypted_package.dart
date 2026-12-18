import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../domain/models/backup_error.dart';

/// `ZHIXIN-ENC-1` 认证加密包：口令经 Argon2id 派生密钥，正文按块用 AES-256-GCM
/// 加密，格式规则与取舍见 [ADR-0128](../../../../docs/adr/0128-本地备份包的认证加密.md)
/// 与 01 第 7 章。
///
/// 文件头（大端）依次是 magic（13 字节 ASCII `ZHIXIN-ENC-1\n`）、格式版本 u8、
/// KDF 编号 u8、memory KiB u32、iterations u32、parallelism u32、salt 16 字节、
/// 基础 nonce 8 字节、明文总长 u64 与分块大小 u32，合计 63 字节。每个分块用
/// nonce = 基础 nonce + 分块序号 u32 加密，密文后附 16 字节认证标签；AAD 绑定
/// 整个文件头、分块序号 u32、本块明文长度 u32 与最后一块标志 u8，因此改头、换
/// 顺序、截断或追加都过不了认证。
///
/// 实现只做格式与加解密，不负责预算与包结构校验：调用方用文件流把导出的 zip
/// 逐块读进来，再按现有的数据包预算核对解出来的 zip。

/// 文件头 magic，恢复入口用它区分加密包与普通 `.zhixin.zip`。
const String encryptedPackageMagic = 'ZHIXIN-ENC-1\n';

/// 当前格式版本；解密只接受这一版，其余按“数据包已损坏”处理。
const int encryptedPackageVersion = 1;

/// KDF 编号：1 表示 Argon2id。
const int encryptedPackageKdfArgon2id = 1;

/// 默认 KDF 参数：memory 19456 KiB、iterations 2、parallelism 1。
const int encryptedPackageDefaultMemoryKib = 19456;
const int encryptedPackageDefaultIterations = 2;
const int encryptedPackageDefaultParallelism = 1;

/// 默认分块大小：1 MiB。
const int encryptedPackageDefaultChunkBytes = 1024 * 1024;

/// 分块大小的允许范围：太小会把包拆成极多块拖慢解密，太大则在内存里多留一块。
const int encryptedPackageMinChunkBytes = 4096;
const int encryptedPackageMaxChunkBytes = 16 * 1024 * 1024;

/// salt、基础 nonce、密钥、认证标签与文件头的长度（字节）。
const int encryptedPackageSaltBytes = 16;
const int encryptedPackageBaseNonceBytes = 8;
const int encryptedPackageKeyBytes = 32;
const int encryptedPackageTagBytes = 16;
const int encryptedPackageHeaderBytes = 63;

/// 解密时接受的 KDF 参数上限，防止恶意文件头耗尽内存或长时间占用。
const int encryptedPackageMaxMemoryKib = 262144;
const int encryptedPackageMaxIterations = 10;
const int encryptedPackageMaxParallelism = 16;

/// 认证解密失败（口令不对、包被改过或损坏）时统一给用户的一句话。
const String encryptedPackageCorruptMessage = '密码不正确或数据包已损坏';

const int _magicOffset = 0;
const int _versionOffset = 13;
const int _kdfOffset = 14;
const int _memoryOffset = 15;
const int _iterationsOffset = 19;
const int _parallelismOffset = 23;
const int _saltOffset = 27;
const int _baseNonceOffset = 43;
const int _plaintextLengthOffset = 51;
const int _chunkBytesOffset = 59;

const List<int> _magicBytes = [
  0x5A, // Z
  0x48, // H
  0x49, // I
  0x58, // X
  0x49, // I
  0x4E, // N
  0x2D, // -
  0x45, // E
  0x4E, // N
  0x43, // C
  0x2D, // -
  0x31, // 1
  0x0A, // \n
];

typedef _Header = ({
  Uint8List raw,
  Uint8List salt,
  Uint8List baseNonce,
  int memoryKib,
  int iterations,
  int parallelism,
  int plaintextLength,
  int chunkBytes,
});

/// `ZHIXIN-ENC-1` 包的写入与读取。
///
/// KDF 参数与分块大小做成构造参数，默认值就是导出用的那一组；测试用小参数构造
/// 短包，生产侧只经 [const EncryptedPackage()] 使用默认值。实例只带四个整数，
/// 可以直接放进 `Isolate.run` 的闭包里，加解密因此不占界面线程。
class EncryptedPackage {
  const EncryptedPackage({
    this.memoryKib = encryptedPackageDefaultMemoryKib,
    this.iterations = encryptedPackageDefaultIterations,
    this.parallelism = encryptedPackageDefaultParallelism,
    this.chunkBytes = encryptedPackageDefaultChunkBytes,
  });

  final int memoryKib;
  final int iterations;
  final int parallelism;
  final int chunkBytes;

  /// 前 13 个字节是否为 magic；更短的数据不算加密包。
  static bool hasMagic(Uint8List bytes) {
    if (bytes.length < _magicBytes.length) return false;
    for (var index = 0; index < _magicBytes.length; index++) {
      if (bytes[index] != _magicBytes[index]) return false;
    }
    return true;
  }

  /// 把 [sourcePath] 的明文按块读进来加密，写到 [targetPath]。
  ///
  /// 只保留一个分块大小的缓冲区，257 MiB 的包也不必整份读进内存。写入先落在
  /// 调用方给定的目标上，失败时删掉它；调用方还要负责临时文件与原子改名。
  Future<void> encryptFile({
    required String sourcePath,
    required String targetPath,
    required String password,
  }) async {
    if (chunkBytes < encryptedPackageMinChunkBytes ||
        chunkBytes > encryptedPackageMaxChunkBytes) {
      throw ArgumentError.value(chunkBytes, 'chunkBytes');
    }
    if (memoryKib <= 0 ||
        iterations <= 0 ||
        parallelism <= 0 ||
        memoryKib < 8 * parallelism) {
      throw ArgumentError('KDF 参数不合法');
    }
    final source = File(sourcePath);
    final target = File(targetPath);
    final plaintextLength = await source.length();
    final random = Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(encryptedPackageSaltBytes, (_) => random.nextInt(256)),
    );
    final baseNonce = Uint8List.fromList(
      List<int>.generate(
        encryptedPackageBaseNonceBytes,
        (_) => random.nextInt(256),
      ),
    );
    final header = _encodeHeader(
      plaintextLength: plaintextLength,
      salt: salt,
      baseNonce: baseNonce,
    );
    final key = await _deriveKey(
      password: password,
      salt: salt,
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
    );
    final algorithm = AesGcm.with256bits();
    final chunkCount = _chunkCount(plaintextLength, chunkBytes);
    final buffer = Uint8List(
      plaintextLength < chunkBytes ? plaintextLength : chunkBytes,
    );
    RandomAccessFile? input;
    RandomAccessFile? output;
    var written = false;
    try {
      input = source.openSync(mode: FileMode.read);
      output = target.openSync(mode: FileMode.write);
      output.writeFromSync(header);
      for (var index = 0; index < chunkCount; index++) {
        final length = _chunkLength(plaintextLength, chunkBytes, index);
        _readFully(input, buffer, length);
        final box = await algorithm.encrypt(
          Uint8List.sublistView(buffer, 0, length),
          secretKey: key,
          nonce: _nonce(baseNonce, index),
          aad: _aad(header, index, length, last: index == chunkCount - 1),
        );
        output.writeFromSync(box.cipherText);
        output.writeFromSync(box.mac.bytes);
      }
      written = true;
    } finally {
      _closeQuietly(input);
      _closeQuietly(output);
      if (!written) {
        try {
          if (target.existsSync()) target.deleteSync();
        } catch (_) {
          // 删不掉半成品不影响错误结果，调用方还会清临时目录。
        }
      }
    }
  }

  /// 解出整包明文，并核对文件头、总长度、块数与 KDF 参数上限。
  ///
  /// [maxPlaintextBytes] 是调用方的包上限：明文超过它就按损坏处理，不先分配
  /// 那么大的缓冲区。任何认证失败、长度不符或参数越界都抛
  /// [BackupException]（[encryptedPackageCorruptMessage]），不区分是口令不对
  /// 还是包被改过，避免把认证细节暴露给界面。
  Future<Uint8List> decrypt(
    Uint8List bytes, {
    required String password,
    required int maxPlaintextBytes,
  }) async {
    final header = _parseHeader(bytes, maxPlaintextBytes: maxPlaintextBytes);
    final chunkCount = _chunkCount(header.plaintextLength, header.chunkBytes);
    final expected =
        encryptedPackageHeaderBytes +
        header.plaintextLength +
        chunkCount * encryptedPackageTagBytes;
    if (bytes.length != expected) throw _corrupt();
    final key = await _deriveKey(
      password: password,
      salt: header.salt,
      memoryKib: header.memoryKib,
      iterations: header.iterations,
      parallelism: header.parallelism,
    );
    final algorithm = AesGcm.with256bits();
    final clear = Uint8List(header.plaintextLength);
    var offset = encryptedPackageHeaderBytes;
    for (var index = 0; index < chunkCount; index++) {
      final length = _chunkLength(
        header.plaintextLength,
        header.chunkBytes,
        index,
      );
      final cipherText = Uint8List.sublistView(bytes, offset, offset + length);
      final tag = Uint8List.sublistView(
        bytes,
        offset + length,
        offset + length + encryptedPackageTagBytes,
      );
      offset += length + encryptedPackageTagBytes;
      final List<int> chunk;
      try {
        chunk = await algorithm.decrypt(
          SecretBox(
            cipherText,
            nonce: _nonce(header.baseNonce, index),
            mac: Mac(tag),
          ),
          secretKey: key,
          aad: _aad(header.raw, index, length, last: index == chunkCount - 1),
        );
      } catch (_) {
        // 这里只可能是认证失败或密文长度不对，两者对用户是同一件事。
        throw _corrupt();
      }
      clear.setAll(index * header.chunkBytes, chunk);
    }
    return clear;
  }

  /// 按文件流解密到 [targetPath]，一次只保留一个分块大小的密文和明文。
  ///
  /// 调用方在加密包之外另行给出明文上限；文件长度、分块数与每块的认证标签
  /// 都必须相符，任何不符或认证失败都按 [encryptedPackageCorruptMessage] 拒绝。
  /// 失败时删除写了一半的目标文件，成功与否都不修改来源加密包。
  Future<void> decryptFile({
    required String sourcePath,
    required String targetPath,
    required String password,
    required int maxPlaintextBytes,
  }) async {
    final source = File(sourcePath);
    final target = File(targetPath);
    RandomAccessFile? input;
    RandomAccessFile? output;
    var written = false;
    try {
      final sourceLength = source.lengthSync();
      if (sourceLength < encryptedPackageHeaderBytes) throw _corrupt();
      input = source.openSync(mode: FileMode.read);
      final headerBytes = Uint8List(encryptedPackageHeaderBytes);
      _readFullyOrCorrupt(input, headerBytes, headerBytes.length);
      final header = _parseHeader(
        headerBytes,
        maxPlaintextBytes: maxPlaintextBytes,
      );
      final chunkCount = _chunkCount(header.plaintextLength, header.chunkBytes);
      final expected =
          encryptedPackageHeaderBytes +
          header.plaintextLength +
          chunkCount * encryptedPackageTagBytes;
      if (sourceLength != expected) throw _corrupt();

      final key = await _deriveKey(
        password: password,
        salt: header.salt,
        memoryKib: header.memoryKib,
        iterations: header.iterations,
        parallelism: header.parallelism,
      );
      final algorithm = AesGcm.with256bits();
      final buffer = Uint8List(
        header.plaintextLength < header.chunkBytes
            ? header.plaintextLength
            : header.chunkBytes,
      );
      final tagBytes = Uint8List(encryptedPackageTagBytes);
      output = target.openSync(mode: FileMode.write);
      for (var index = 0; index < chunkCount; index++) {
        final length = _chunkLength(
          header.plaintextLength,
          header.chunkBytes,
          index,
        );
        _readFullyOrCorrupt(input, buffer, length);
        _readFullyOrCorrupt(input, tagBytes, tagBytes.length);
        final List<int> chunk;
        try {
          chunk = await algorithm.decrypt(
            SecretBox(
              Uint8List.sublistView(buffer, 0, length),
              nonce: _nonce(header.baseNonce, index),
              mac: Mac(tagBytes),
            ),
            secretKey: key,
            aad: _aad(header.raw, index, length, last: index == chunkCount - 1),
          );
        } catch (_) {
          // 口令不对、标签不符与被改过的密文对用户是同一件事。
          throw _corrupt();
        }
        output.writeFromSync(chunk);
      }
      written = true;
    } finally {
      _closeQuietly(input);
      _closeQuietly(output);
      if (!written) {
        try {
          if (target.existsSync()) target.deleteSync();
        } catch (_) {
          // 删不掉半成品不影响错误结果，调用方还会清临时目录。
        }
      }
    }
  }

  /// 读文件头并核对 magic、版本、KDF 编号与参数上限。
  _Header _parseHeader(Uint8List bytes, {required int maxPlaintextBytes}) {
    if (!hasMagic(bytes) || bytes.length < encryptedPackageHeaderBytes) {
      throw _corrupt();
    }
    final data = ByteData.sublistView(bytes);
    if (data.getUint8(_versionOffset) != encryptedPackageVersion ||
        data.getUint8(_kdfOffset) != encryptedPackageKdfArgon2id) {
      throw _corrupt();
    }
    final memoryKib = data.getUint32(_memoryOffset, Endian.big);
    final iterations = data.getUint32(_iterationsOffset, Endian.big);
    final parallelism = data.getUint32(_parallelismOffset, Endian.big);
    if (memoryKib == 0 ||
        memoryKib > encryptedPackageMaxMemoryKib ||
        iterations == 0 ||
        iterations > encryptedPackageMaxIterations ||
        parallelism == 0 ||
        parallelism > encryptedPackageMaxParallelism ||
        memoryKib < 8 * parallelism) {
      throw _corrupt();
    }
    final plaintextLength = data.getUint64(_plaintextLengthOffset, Endian.big);
    if (plaintextLength > maxPlaintextBytes) throw _corrupt();
    final chunkBytes = data.getUint32(_chunkBytesOffset, Endian.big);
    if (chunkBytes < encryptedPackageMinChunkBytes ||
        chunkBytes > encryptedPackageMaxChunkBytes) {
      throw _corrupt();
    }
    return (
      raw: Uint8List.sublistView(bytes, 0, encryptedPackageHeaderBytes),
      salt: Uint8List.fromList(
        bytes.sublist(_saltOffset, _saltOffset + encryptedPackageSaltBytes),
      ),
      baseNonce: Uint8List.fromList(
        bytes.sublist(
          _baseNonceOffset,
          _baseNonceOffset + encryptedPackageBaseNonceBytes,
        ),
      ),
      memoryKib: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      plaintextLength: plaintextLength,
      chunkBytes: chunkBytes,
    );
  }

  Uint8List _encodeHeader({
    required int plaintextLength,
    required Uint8List salt,
    required Uint8List baseNonce,
  }) {
    final header = Uint8List(encryptedPackageHeaderBytes);
    header.setAll(_magicOffset, _magicBytes);
    final data = ByteData.sublistView(header);
    data.setUint8(_versionOffset, encryptedPackageVersion);
    data.setUint8(_kdfOffset, encryptedPackageKdfArgon2id);
    data.setUint32(_memoryOffset, memoryKib, Endian.big);
    data.setUint32(_iterationsOffset, iterations, Endian.big);
    data.setUint32(_parallelismOffset, parallelism, Endian.big);
    header.setAll(_saltOffset, salt);
    header.setAll(_baseNonceOffset, baseNonce);
    data.setUint64(_plaintextLengthOffset, plaintextLength, Endian.big);
    data.setUint32(_chunkBytesOffset, chunkBytes, Endian.big);
    return header;
  }

  Future<SecretKey> _deriveKey({
    required String password,
    required Uint8List salt,
    required int memoryKib,
    required int iterations,
    required int parallelism,
  }) {
    final algorithm = Argon2id(
      memory: memoryKib,
      iterations: iterations,
      parallelism: parallelism,
      hashLength: encryptedPackageKeyBytes,
    );
    return algorithm.deriveKey(
      secretKey: SecretKey(utf8.encode(password)),
      nonce: salt,
    );
  }

  /// nonce = 基础 nonce（8 字节）+ 分块序号 u32 大端。
  Uint8List _nonce(Uint8List baseNonce, int index) {
    final nonce = Uint8List(encryptedPackageBaseNonceBytes + 4)
      ..setAll(0, baseNonce);
    ByteData.sublistView(nonce)
        .setUint32(encryptedPackageBaseNonceBytes, index, Endian.big);
    return nonce;
  }

  /// AAD = 文件头 + 分块序号 u32 + 本块明文长度 u32 + 最后一块标志 u8。
  Uint8List _aad(
    Uint8List header,
    int index,
    int length, {
    required bool last,
  }) {
    final aad = Uint8List(encryptedPackageHeaderBytes + 9);
    aad.setAll(0, header);
    final data = ByteData.sublistView(aad);
    data.setUint32(encryptedPackageHeaderBytes, index, Endian.big);
    data.setUint32(encryptedPackageHeaderBytes + 4, length, Endian.big);
    data.setUint8(encryptedPackageHeaderBytes + 8, last ? 1 : 0);
    return aad;
  }

  int _chunkCount(int plaintextLength, int chunkBytes) => plaintextLength == 0
      ? 0
      : (plaintextLength + chunkBytes - 1) ~/ chunkBytes;

  int _chunkLength(int plaintextLength, int chunkBytes, int index) {
    final remaining = plaintextLength - index * chunkBytes;
    return remaining < chunkBytes ? remaining : chunkBytes;
  }

  /// 从 [file] 读满 [length] 字节；读不满说明源文件在加密期间被改过。
  void _readFully(RandomAccessFile file, Uint8List buffer, int length) {
    var read = 0;
    while (read < length) {
      final count = file.readIntoSync(buffer, read, length);
      if (count <= 0) {
        throw const BackupException('导出失败，备份文件在加密期间被改动。');
      }
      read += count;
    }
  }

  /// 解密时读不满说明加密包在读取期间被截断或改动，统一按损坏处理。
  void _readFullyOrCorrupt(
    RandomAccessFile file,
    Uint8List buffer,
    int length,
  ) {
    var read = 0;
    while (read < length) {
      final count = file.readIntoSync(buffer, read, length);
      if (count <= 0) throw _corrupt();
      read += count;
    }
  }

  void _closeQuietly(RandomAccessFile? file) {
    if (file == null) return;
    try {
      file.closeSync();
    } catch (_) {
      // 已经关过或关闭失败都不影响结果。
    }
  }

  BackupException _corrupt() =>
      const BackupException(encryptedPackageCorruptMessage);
}
