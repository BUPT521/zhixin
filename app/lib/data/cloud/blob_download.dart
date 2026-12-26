part of 'server_client.dart';

/// 直连地址只在当前进程中使用。原件的 SHA-256 仍来自已同步的行。
final class BlobDownloadTicket {
  const BlobDownloadTicket._(
    this.hash,
    this.size,
    this._uri,
    this._ticket,
    this._referer,
  );

  BlobDownloadTicket._denied(this.hash)
    : size = 0,
      _uri = Uri(),
      _ticket = '',
      _referer = null;

  bool get denied => _ticket.isEmpty;
  final String hash;
  final int size;
  final Uri _uri;
  final String _ticket;
  final String? _referer;
}

final _blobHash = RegExp(r'^[0-9a-f]{64}$');

String? _validTicket(Object? value) =>
    value is String && RegExp(r'^[0-9a-f]{32}$').hasMatch(value) ? value : null;

Uri _directUri(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      !(uri.scheme == 'https' ||
          (!serverRequiresHttps && uri.scheme == 'http'))) {
    throw const ServerProblem(
      code: 'redirect_blocked',
      status: 307,
      detail: '拒绝使用不安全的直连地址',
    );
  }
  return uri;
}

/// 记录强 ETag 和可在短期内重签的票据，实际偏移以已写入的文件长度为准。
/// 文件和元数据均留在调用方指定的账号目录，不保存访问令牌和直连地址。
final class _BlobResume {
  _BlobResume(this.file, this.sidecar);

  factory _BlobResume.inDirectory(Directory directory, String hash) {
    if (!_blobHash.hasMatch(hash)) throw const FormatException('附件哈希无效');
    final base = p.join(directory.path, hash);
    return _BlobResume(File('$base.part'), AtomicJsonFile('$base.json'));
  }

  final File file;
  final AtomicJsonFile? sidecar;
  String? ticket;
  bool proxy = false;
  String? etag;
  int? total;
  int offset = 0;

  Future<void> load() async {
    final saved = await sidecar?.read();
    if (saved == null) return;
    ticket = _validTicket(saved['ticket']);
    proxy = ticket != null && saved['proxy'] == true;
    final savedTag = saved['etag'];
    final savedSize = saved['size'];
    if (savedTag is String &&
        RegExp(r'^"[!#-~]*"$').hasMatch(savedTag) &&
        savedSize is int &&
        savedSize > 0 &&
        savedSize <= dataPackageMaxAttachmentBytes) {
      etag = savedTag;
      total = savedSize;
      await measure();
    }
  }

  Future<void> measure() async {
    offset = 0;
    if (etag == null || total == null || !await file.exists()) return;
    final length = await file.length();
    if (length <= total!) offset = length;
  }

  Future<void> save() async {
    await sidecar?.writeText(
      jsonEncode({
        if (ticket != null) 'ticket': ticket,
        if (proxy) 'proxy': true,
        if (etag != null) 'etag': etag,
        if (total != null) 'size': total,
      }),
    );
  }
}

int _checkedRange(
  http.StreamedResponse response,
  int offset,
  int? originalSize,
  String validator, {
  int? end,
}) {
  final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
      .firstMatch(response.headers['content-range'] ?? '');
  final total = int.tryParse(range?.group(3) ?? '');
  if (total == null ||
      total <= offset ||
      (originalSize != null && originalSize != total) ||
      int.tryParse(range!.group(1)!) != offset ||
      (end != null && (end > total || end <= offset)) ||
      int.tryParse(range.group(2)!) != (end ?? total) - 1 ||
      (response.contentLength != null &&
          response.contentLength != (end ?? total) - offset) ||
      response.headers['etag'] != validator) {
    throw const ServerProblem.offline('下载续传区间不匹配');
  }
  return total;
}

/// 单次最多两个区间在途。按偏移顺序写入同一断点文件，未落盘的区间不计入进度。
extension _RangeDownloads on ServerClient {
  Future<BackupDownload> _downloadRanges(
    Uri uri,
    String token,
    http.StreamedResponse first,
    int firstEnd,
    _BlobResume resume,
    _FileRetries retries,
    Map<String, String> extraHeaders,
    String? expected,
    RequestCancelToken? cancel,
    void Function(int, int)? onProgress,
  ) async {
    final total = resume.total!;
    final validator = resume.etag!;
    final declared = first.headers['x-content-sha256'] ?? expected;
    var offset = resume.offset;
    http.StreamedResponse? initial = first;
    Future<Uint8List> read(
      int start,
      int end,
      http.StreamedResponse? response,
    ) async {
      if (response == null) {
        final (req, abort) = _buildRequest('GET', uri, cancelToken: cancel);
        req.headers.addAll({
          if (token.isNotEmpty) 'Authorization': 'Bearer $token',
          ...extraHeaders,
          'Range': 'bytes=$start-${end - 1}',
          'If-Range': validator,
        });
        response = await _sendStreamedRequest(
          req,
          abort: abort,
          cancelToken: cancel,
        );
      }
      if (response.statusCode != 206) {
        if (response.statusCode == 200) {
          await response.stream.listen(null).cancel();
          throw const ServerProblem.offline('文件已改变，无法拼接下载区间');
        }
        if (token.isEmpty &&
            (response.statusCode == 401 || response.statusCode == 403)) {
          await response.stream.listen(null).cancel();
          throw const ServerProblem(code: 'direct_expired', status: 403);
        }
        throw await _downloadProblem(response, cancel);
      }
      try {
        _checkedRange(response, start, total, validator, end: end);
      } catch (_) {
        await response.stream.listen(null).cancel();
        rethrow;
      }
      final data = Uint8List(end - start);
      var at = 0;
      try {
        await for (final chunk in response.stream.timeout(timeout)) {
          if (cancel?.isCancelled == true) {
            throw const ServerProblem.cancelled();
          }
          if (at + chunk.length > data.length) {
            throw const FormatException('下载区间超出声明长度');
          }
          data.setRange(at, at + chunk.length, chunk);
          at += chunk.length;
        }
      } on http.RequestAbortedException {
        throw const ServerProblem.cancelled();
      } on TimeoutException {
        if (cancel?.isCancelled == true) {
          throw const ServerProblem.cancelled();
        }
        throw const ServerProblem.timeout('分段下载超时');
      } on SocketException {
        throw const ServerProblem.offline('分段下载中断');
      } on http.ClientException {
        throw const ServerProblem.offline('分段下载中断');
      }
      if (at != data.length) throw const ServerProblem.offline('下载区间不完整');
      return data;
    }

    try {
      if (offset == 0) await ServerClient._deleteQuietly(resume.file);
      await resume.save();
      final file = await resume.file.open(
        mode: offset == 0 ? FileMode.write : FileMode.append,
      );
      try {
        if (await file.length() != offset) {
          throw const FormatException('断点文件长度已改变');
        }
        Future<void> append(Uint8List bytes) async {
          if (cancel?.isCancelled == true) {
            throw const ServerProblem.cancelled();
          }
          await file.writeFrom(bytes);
          offset += bytes.length;
          resume.offset = offset;
          onProgress?.call(offset, total);
        }

        while (offset < total) {
          if (cancel?.isCancelled == true) {
            throw const ServerProblem.cancelled();
          }
          final clock = Stopwatch()..start();
          final length = _downloadTuning.bytes.clamp(2 * _mib, 8 * _mib);
          final end = initial != null
              ? firstEnd
              : (offset + length).clamp(offset, total);
          final last = (end + length).clamp(end, total);
          final parallel = _downloadTuning.lanes > 1 && end < total;
          final firstResponse = initial;
          initial = null;
          try {
            // 首段校验完成就按序落盘。后段即使先失败，也要等首段结束后再从实际断点继续。
            final start = offset;
            Uint8List? tail;
            await Future.wait<void>([
              read(start, end, firstResponse).then(append),
              if (parallel)
                read(end, last, null).then((bytes) {
                  tail = bytes;
                }),
            ]);
            if (tail != null) await append(tail!);
            _downloadTuning.sample(end - start, clock.elapsed);
          } on ServerProblem catch (error) {
            if (cancel?.isCancelled == true) {
              throw const ServerProblem.cancelled();
            }
            if (!retries.canWait(error) ||
                (error.status != 0 && error.status < 500)) {
              rethrow;
            }
            _downloadTuning.slowDown();
            await retries.wait(cancel, retryAfter: error.retryAfterSeconds);
          }
        }
        await file.flush();
      } finally {
        await file.close();
      }
    } finally {
      if (initial != null) await initial.stream.listen(null).cancel();
    }
    final actual = (await sha256.bind(resume.file.openRead()).first).toString();
    if (declared != null && actual != declared ||
        expected != null && actual != expected) {
      throw const FormatException('下载文件的摘要与原件不符');
    }
    return BackupDownload(
      length: offset,
      sha256: actual,
      declaredSha256: declared,
    );
  }
}
