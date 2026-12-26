part of 'server_client.dart';

// 分片长度在创建 OSS 会话时确定，续传以服务端布局为准。中转上传和下载每批可调整。
const _mib = 1024 * 1024;

class _TransferTuning {
  int bytes = 8 * _mib;
  int lanes = 2;

  void slowDown() {
    bytes = (bytes ~/ 2).clamp(2 * _mib, 16 * _mib);
    lanes = 1;
  }

  void sample(int count, Duration elapsed) {
    if (count < _mib) return;
    final ms = elapsed.inMilliseconds;
    if (ms > 12000) {
      slowDown();
    } else if (ms < 3000) {
      bytes = (bytes * 2).clamp(2 * _mib, 16 * _mib);
      lanes = 2;
    }
  }
}

/// 同一文件的补签、断线恢复、偏移修正和切换线路共用预算，避免各层反复重试。
class _FileRetries {
  static const int maxTotal = 6;
  int used = 0;
  int totalUsed = 0;
  // 等待时间过长时将原响应交回同步调度，避免长期占用文件传输名额。
  bool canWait(ServerProblem error) =>
      used < 2 &&
      totalUsed < maxTotal &&
      !error.isCancelled &&
      !error.deferTransferRetry;

  /// 服务端确认偏移量前移后重置连续失败计数，仍受整文件总重试上限约束。
  void recordProgress() {
    used = 0;
  }

  ServerProblem mark(ServerProblem error) {
    if (totalUsed == 0 || error.isCancelled) return error;
    return ServerProblem(
      code: error.code,
      status: error.status,
      detail: error.detail,
      retryAfterSeconds: error.retryAfterSeconds,
      extra: {...error.extra, 'transfer_retry_exhausted': true},
    );
  }

  Future<void> wait(RequestCancelToken? cancel, {int? retryAfter}) async {
    if (cancel?.isCancelled == true) throw const ServerProblem.cancelled();
    final delay = (retryAfter ?? 0) > 0
        ? Duration(seconds: retryAfter!)
        : Duration(milliseconds: 250 << used);
    used++;
    totalUsed++;
    final done = Completer<void>();
    final timer = Timer(delay, done.complete);
    try {
      await Future.any([done.future, if (cancel != null) cancel.whenCancelled]);
    } finally {
      timer.cancel();
    }
    if (cancel?.isCancelled == true) throw const ServerProblem.cancelled();
  }
}

typedef _UploadPart = ({int offset, int size, Uri uri});

extension _ResumableUpload on ServerClient {
  Future<void> _blobUploadResumable(
    String token,
    String hash,
    File file,
    int fileSize, {
    int? backupSchema,
    String? device,
    void Function(int sent, int total)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    final budget = _FileRetries();
    var direct = backupSchema == null;
    String? uploadId;
    String? fallback;
    var lastOffset = -1;
    var advancedOffset = -1;
    var proposed = fileSize <= 16 * _mib ? 2 * _mib : _uploadTuning.bytes;
    try {
      while (true) {
        var obtaining = true;
        var sendingToOss = false;
        try {
          final start = await _json(
            'POST',
            '/v1/blobs/uploads',
            accessToken: token,
            body: {
              'sha256': hash,
              'size': fileSize,
              if (backupSchema == null) 'direct': direct,
              if (direct) ...{'multipart': true, 'part_size': proposed},
              'fallback_upload_id': ?fallback,
              'backup_schema': ?backupSchema,
              'device_name': ?device,
            },
            cancelToken: cancelToken,
          );
          obtaining = false;
          if (start['exists'] == true) {
            onProgress?.call(fileSize, fileSize);
            return;
          }
          final id = start['upload_id'];
          if (id is! String || !RegExp(r'^[\w-]+$').hasMatch(id)) {
            throw const FormatException('附件上传缺少会话编号');
          }
          uploadId = id;
          var offset = start['offset'] as int? ?? 0;
          if (offset < 0 || offset > fileSize) {
            throw const FormatException('附件上传偏移量无效');
          }
          if (offset > advancedOffset) {
            if (advancedOffset >= 0) budget.recordProgress();
            advancedOffset = offset;
          }
          final chunkSize =
              start['chunk_size'] as int? ??
              ServerClient.defaultUploadChunkBytes;
          if (chunkSize <= 0) throw const FormatException('分片大小无效');
          onProgress?.call(offset, fileSize);
          final parts = start['parts'];
          final url = start['direct_url'];
          if (parts != null && parts is! List ||
              (url != null && (url is! String || parts != null || !direct))) {
            throw const FormatException('直传会话格式无效');
          }
          final referer = ServerClient._validatedDirectReferer(
            start['direct_referer'] as String?,
          );
          if (parts is List && parts.isNotEmpty) {
            if (!direct || offset <= lastOffset) {
              throw const FormatException('直传会话偏移量未推进');
            }
            final jobs = _uploadPlan(
              parts,
              chunkSize,
              fileSize,
              offset,
              start['more_parts'] == true,
            );
            lastOffset = offset;
            proposed = chunkSize;
            sendingToOss = true;
            await _sendParts(jobs, file, referer, cancelToken, (sent) {
              onProgress?.call(offset + sent, fileSize);
            });
            sendingToOss = false;
            if (start['more_parts'] == true) continue;
            offset = fileSize;
          } else if (url is String) {
            if (offset != 0) throw const FormatException('直传会话偏移量无效');
            sendingToOss = true;
            await _sendParts(
              [(offset: 0, size: fileSize, uri: _directUri(url))],
              file,
              referer,
              cancelToken,
              (sent) => onProgress?.call(sent, fileSize),
            );
            sendingToOss = false;
            offset = fileSize;
          } else if (start['more_parts'] == true ||
              (parts != null && offset != fileSize)) {
            throw const FormatException('缺少直传分片');
          }
          await _sendPatches(
            token,
            id,
            file,
            fileSize,
            offset,
            chunkSize,
            budget,
            cancelToken,
            onProgress,
            (confirmed) {
              if (confirmed > advancedOffset) {
                advancedOffset = confirmed;
                budget.recordProgress();
              }
            },
          );
          return;
        } on ServerProblem catch (error) {
          if (error.isCancelled || cancelToken?.isCancelled == true) {
            throw const ServerProblem.cancelled();
          }
          final retry =
              error.status == 0 ||
              error.isTimeout ||
              error.status >= 500 ||
              (error.status == 404 && !obtaining) ||
              (error.status == 400 &&
                  error.detail == 'chunk checksum mismatch');
          if (!retry || !budget.canWait(error)) {
            throw budget.mark(error);
          }
          _uploadTuning.slowDown();
          // 首次拒绝重新签发未完成的分片；持续失败带原会话编号降级，不重复预扣。
          if (direct &&
              ((obtaining && error.status >= 500) ||
                  (sendingToOss && budget.used >= 1))) {
            direct = false;
            fallback = uploadId;
          }
          lastOffset = -1;
          await budget.wait(cancelToken, retryAfter: error.retryAfterSeconds);
        }
      }
    } on ServerProblem catch (error) {
      if (error.isCancelled &&
          uploadId != null &&
          cancelToken?.isPaused != true) {
        unawaited(_deleteUploadQuietly(token, uploadId));
      }
      rethrow;
    }
  }

  List<_UploadPart> _uploadPlan(
    List<dynamic> parts,
    int length,
    int total,
    int done,
    bool more,
  ) {
    if (parts.length > 8 || length < 2 * _mib || length > 16 * _mib) {
      throw const FormatException('直传分片数量或长度无效');
    }
    final numbers = <int>{};
    final result = <_UploadPart>[];
    var end = done;
    for (final entry in parts) {
      if (entry is! Map) throw const FormatException('直传分片格式无效');
      final number = entry['number'],
          offset = entry['offset'],
          size = entry['size'],
          url = entry['url'];
      if (number is! int ||
          !numbers.add(number) ||
          number < 1 ||
          offset is! int ||
          offset != (number - 1) * length ||
          size is! int ||
          size <= 0 ||
          offset >= total ||
          size != (total - offset).clamp(0, length) ||
          url is! String) {
        throw const FormatException('直传分片位置或长度无效');
      }
      result.add((offset: offset, size: size, uri: _directUri(url)));
      end += size;
    }
    if (more ? end >= total : end != total) {
      throw const FormatException('直传分片总量无效');
    }
    return result;
  }

  Future<void> _sendParts(
    List<_UploadPart> parts,
    File file,
    String? referer,
    RequestCancelToken? cancel,
    void Function(int) report,
  ) async {
    var next = 0, sent = 0;
    var failed = false;
    Future<void> worker() async {
      while (next < parts.length && !failed) {
        final part = parts[next++];
        var previous = 0;
        final clock = Stopwatch()..start();
        try {
          final response = await _sendStreamChunk(
            'PUT',
            '',
            directUri: part.uri,
            streamFactory: () =>
                file.openRead(part.offset, part.offset + part.size),
            length: part.size,
            headers: {
              'Content-Type': 'application/octet-stream',
              'Referer': ?referer,
            },
            onProgress: (bytes) {
              sent += bytes - previous;
              previous = bytes;
              report(sent);
            },
            cancelToken: cancel,
          );
          await response.stream.listen(null).cancel();
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw ServerProblem(
              code: 'upstream_failed',
              status: 502,
              retryAfterSeconds: int.tryParse(
                response.headers['retry-after'] ?? '',
              ),
            );
          }
          _uploadTuning.sample(part.size, clock.elapsed);
        } catch (_) {
          failed = true;
          rethrow;
        }
      }
    }

    await Future.wait([
      worker(),
      if (_uploadTuning.lanes > 1 && parts.length > 1) worker(),
    ]);
  }

  Future<void> _sendPatches(
    String token,
    String uploadId,
    File file,
    int fileSize,
    int offset,
    int chunkSize,
    _FileRetries budget,
    RequestCancelToken? cancel,
    void Function(int, int)? report,
    void Function(int)? onConfirmedOffset,
  ) async {
    while (true) {
      if (cancel?.isCancelled == true) throw const ServerProblem.cancelled();
      final maxChunk = _uploadTuning.bytes.clamp(
        1,
        ServerClient.defaultUploadChunkBytes,
      );
      final size = (fileSize - offset).clamp(0, chunkSize.clamp(1, maxChunk));
      final end = offset + size;
      final clock = Stopwatch()..start();
      // 一次只缓存一个中转分片，以相同字节计算摘要和发送，避免两次磁盘读取。
      final Uint8List bytes;
      if (size > 0) {
        final reader = await file.open();
        try {
          await reader.setPosition(offset);
          bytes = await reader.read(size);
          if (bytes.length != size) throw const FormatException('上传文件长度已改变');
        } finally {
          await reader.close();
        }
      } else {
        bytes = Uint8List(0);
      }
      final response = await _sendStreamChunk(
        'PATCH',
        '/v1/blobs/uploads/$uploadId',
        accessToken: token,
        streamFactory: () =>
            bytes.isEmpty ? const Stream.empty() : Stream.value(bytes),
        length: size,
        headers: {
          'Content-Type': 'application/offset+octet-stream',
          'Upload-Offset': '$offset',
          if (size != 0) 'X-Chunk-SHA256': sha256.convert(bytes).toString(),
        },
        onProgress: (n) => report?.call(offset + n, fileSize),
        cancelToken: cancel,
      );
      if (response.statusCode == 201 || response.statusCode == 204) {
        await response.stream.listen(null).cancel();
        if (response.statusCode == 201) {
          if (end != fileSize) throw const FormatException('附件上传提前完成');
          report?.call(fileSize, fileSize);
          return;
        }
        if (end == offset ||
            int.tryParse(response.headers['upload-offset'] ?? '') != end) {
          throw const FormatException('附件上传偏移量未按分片长度推进');
        }
        _uploadTuning.sample(size, clock.elapsed);
        offset = end;
        onConfirmedOffset?.call(offset);
        report?.call(offset, fileSize);
        continue;
      }
      final problem = await _downloadProblem(response, cancel);
      if (problem.isConflict && budget.canWait(problem) && size != 0) {
        final corrected =
            int.tryParse(response.headers['upload-offset'] ?? '') ??
            (problem.extra['offset'] as num?)?.toInt();
        if (corrected != null && corrected >= 0 && corrected <= fileSize) {
          await budget.wait(cancel, retryAfter: problem.retryAfterSeconds);
          offset = corrected;
          continue;
        }
      }
      throw problem;
    }
  }
}
