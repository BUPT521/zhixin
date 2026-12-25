part of 'server_client.dart';

/// 连接复用账号的 HTTP 客户端，沿用令牌续期和取消机制。SSE 只提示云端有
/// 新游标，业务数据仍由 pull 在完成校验之后写入本机。
extension SyncEvents on ServerClient {
  Stream<({int generation, int head})> syncEvents(
    String token, {
    required RequestCancelToken cancelToken,
  }) async* {
    if (cancelToken.isCancelled) return;
    final request =
        _buildRequest('GET', _uri('/v2/sync/events'), cancelToken: cancelToken)
          ..followRedirects = false
          ..headers.addAll({
            ..._syncHeaders(''),
            'Accept': 'text/event-stream',
            'Authorization': 'Bearer $token',
          });
    final response = await _sendStreamedRequest(
      request,
      cancelToken: cancelToken,
    );
    final type = response.headers['content-type']?.split(';').first.trim();
    if (response.statusCode != 200 || type != 'text/event-stream') {
      await response.stream.listen(null).cancel();
      throw ServerProblem(
        status: response.statusCode,
        code: 'sync_events_unavailable',
        retryAfterSeconds: int.tryParse(response.headers['retry-after'] ?? ''),
      );
    }

    // 每帧只有一行 data。以空行确认帧完整，连接半途断开时忽略残帧。
    final line = <int>[];
    var sync = false;
    String? data;
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 45),
    )) {
      if (cancelToken.isCancelled) return;
      for (final byte in chunk) {
        if (byte != 10) {
          if (line.length >= 2048) throw const FormatException('同步通知过长');
          line.add(byte);
          continue;
        }
        final field = utf8.decode(line).trimRight();
        line.clear();
        if (field.startsWith('event:')) {
          sync = field.substring(6).trim() == 'sync';
        } else if (field.startsWith('data:')) {
          data = field.substring(5);
        } else if (field.isEmpty) {
          if (sync && data != null) {
            final body = jsonDecode(data);
            if (body case {'generation': int generation, 'head': int head}
                when generation > 0 && head >= 0) {
              yield (generation: generation, head: head);
            } else {
              throw const FormatException('同步通知游标无效');
            }
          }
          sync = false;
          data = null;
        }
      }
    }
  }
}
