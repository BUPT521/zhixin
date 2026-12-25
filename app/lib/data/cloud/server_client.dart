import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../../domain/models/user_format_exception.dart';
import '../../domain/models/model_api_key.dart';
import '../../domain/models/quota_purchase.dart';
import '../../domain/models/server_models.dart';
import '../../domain/rules/package_budget.dart';
import '../../domain/rules/schema_version.dart';

/// 可传给上传、下载与精细解析请求的取消信号；调用 [cancel] 后会立即中止
/// 仍在进行的 HTTP 请求，而不是等当前请求超时。
class RequestCancelToken {
  final _completer = Completer<void>();

  bool get isCancelled => _completer.isCompleted;

  Future<void> get whenCancelled => _completer.future;

  void cancel() {
    if (!_completer.isCompleted) _completer.complete();
  }
}

/// 创建服务端客户端的工厂类型；生产默认构造 [ServerClient]，测试可注入假服务。
typedef ServerClientFactory = ServerClient Function(String baseUrl);

/// 一次遥测写入成功的回执：服务端采用的自然日与距离该自然日结束的剩余时间。
class TelemetryReceipt {
  const TelemetryReceipt({required this.day, required this.remaining});

  final String day;
  final Duration remaining;
}

/// 使用一个临时 [ServerClient] 执行单次请求并在结束时关闭；由调用方注入的客户端
/// 默认由调用方管理生命周期，[disposeProvided] 为真时同样关闭。
Future<T> withServerClient<T>(
  String baseUrl,
  Future<T> Function(ServerClient client) action, {
  ServerClientFactory? clientFactory,
  Duration timeout = const Duration(seconds: 30),
  bool disposeProvided = false,
}) async {
  final client =
      clientFactory?.call(baseUrl) ??
      ServerClient(baseUrl: baseUrl, timeout: timeout);
  try {
    return await action(client);
  } finally {
    if (clientFactory == null || disposeProvided) {
      client.dispose();
    }
  }
}

/// 自建 API 服务的最小客户端：只拼 HTTP、解 JSON 与把错误统一成
/// [ServerProblem]，令牌的保存、刷新与重试由账号服务负责。
///
/// 地址只填域名时补 `https://`；路径按契约拼在服务地址之后，服务端部署在
/// 反向代理的子路径下时也能用。
class ServerClient {
  ServerClient({
    required String baseUrl,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 30),
  }) : baseUrl = normalizeBaseUrl(baseUrl),
       _http = httpClient ?? http.Client(),
       _ownsHttpClient = httpClient == null;

  final String baseUrl;
  final Duration timeout;
  final http.Client _http;
  final bool _ownsHttpClient;

  /// 规范化服务地址：去掉末尾斜杠，只接受 http 与 https。
  ///
  /// 正式构建默认只接受 https；http 需要构建时显式打开联调开关。
  /// [requireHttps] 只给测试核对正式包的判定，生产调用不传。
  static String normalizeBaseUrl(String raw, {bool? requireHttps}) {
    var value = raw.trim();
    if (value.isEmpty) throw const UserFormatException('服务地址不能为空');
    if (!value.contains('://')) value = 'https://$value';
    final uri = Uri.tryParse(value);
    if (uri == null || uri.host.isEmpty) {
      throw const UserFormatException('服务地址格式不正确');
    }
    if (uri.userInfo.isNotEmpty) {
      // 地址里带用户名或密码会随请求与日志外泄，服务地址只接受不含凭据的地址。
      throw const UserFormatException('服务地址不能包含用户名或密码');
    }
    if (uri.scheme != 'http' && uri.scheme != 'https') {
      throw const UserFormatException('服务地址只支持 http 与 https');
    }
    if ((requireHttps ?? serverRequiresHttps) && uri.scheme != 'https') {
      throw const UserFormatException('正式版只接受 HTTPS 服务地址，请检查地址开头是否为 https://');
    }
    final normalized = uri.toString().replaceAll(RegExp(r'/+$'), '');
    return normalized;
  }

  /// 服务地址的来源（协议、主机与端口）；账号会话与同步游标按它区分实例。
  static String originOf(String baseUrl) {
    final uri = Uri.tryParse(baseUrl.trim());
    if (uri == null || uri.host.isEmpty) return baseUrl.trim();
    return uri.origin;
  }

  /// 读一次就绪检查；依赖不可用时服务端返回 503，客户端按 [ServerProblem] 抛出。
  Future<ServerReady> ready() async {
    final json = await _json('GET', '/readyz');
    return ServerReady.fromJson(json);
  }

  /// 申请注册验证码。受理结果不区分邮箱是否已注册。
  Future<void> requestRegisterVerification(String identifier) => _send(
    'POST',
    '/v1/auth/register/verification',
    body: {'identifier': identifier},
  );

  /// 用邮箱验证码注册并登录当前设备；这种登录方式已经被占用时抛出 `identifier_taken`。
  ///
  /// [identifier] 是登录方式的值，服务端负责识别种类并规范化，现在只接受邮箱；
  /// [code] 是 [requestRegisterVerification] 发到这枚邮箱的六位验证码，不对或过期
  /// 时抛出 `invalid_code`，账号不会被创建。
  Future<ServerTokens> register({
    required String identifier,
    required String password,
    required String code,
    String deviceName = '',
  }) async {
    final json = await _json(
      'POST',
      '/v1/auth/register',
      body: {
        'identifier': identifier,
        'password': password,
        'code': code,
        if (deviceName.isNotEmpty) 'device_name': deviceName,
      },
    );
    return ServerTokens.fromJson(json);
  }

  Future<ServerTokens> login({
    required String identifier,
    required String password,
    String deviceName = '',
  }) async {
    final json = await _json(
      'POST',
      '/v1/auth/login',
      body: {
        'identifier': identifier,
        'password': password,
        if (deviceName.isNotEmpty) 'device_name': deviceName,
      },
    );
    return ServerTokens.fromJson(json);
  }

  /// 申请登录验证码。受理结果不区分邮箱是否已注册。
  Future<void> requestLoginVerification(String identifier) => _send(
    'POST',
    '/v1/auth/login/verification',
    body: {'identifier': identifier},
  );

  /// 用发到邮箱的六位验证码登录当前设备。
  ///
  /// [code] 是 [requestLoginVerification] 发到这枚邮箱的验证码，不对、过期或输错
  /// 次数过多时服务端返回 400 `invalid_code`，账号不存在时也是同一个错误码。
  Future<ServerTokens> loginWithCode({
    required String identifier,
    required String code,
    String deviceName = '',
  }) async {
    final json = await _json(
      'POST',
      '/v1/auth/login/code',
      body: {
        'identifier': identifier,
        'code': code,
        if (deviceName.isNotEmpty) 'device_name': deviceName,
      },
    );
    return ServerTokens.fromJson(json);
  }

  /// 用刷新令牌换一组新令牌；旧的两枚立即失效。
  ///
  /// [requestId] 是这次逻辑刷新的标识，网络在响应回来之前断开时用同一个标识与
  /// 旧刷新令牌重试，服务端才按重试处理；换一个标识重试会被当成盗用并撤销会话。
  Future<ServerTokens> refresh(
    String refreshToken, {
    String? requestId,
    Duration? timeout,
  }) async {
    final json = await _json(
      'POST',
      '/v1/auth/refresh',
      body: {
        'refresh_token': refreshToken,
        if (requestId != null && requestId.trim().isNotEmpty)
          'request_id': requestId.trim(),
      },
      timeout: timeout,
    );
    return ServerTokens.fromJson(json);
  }

  Future<void> logout(String accessToken) =>
      _send('POST', '/v1/auth/logout', accessToken: accessToken);

  Future<ServerAccount> me(String accessToken) async {
    final json = await _json('GET', '/v1/me', accessToken: accessToken);
    return ServerAccount.fromJson(json);
  }

  static const _apiKeysPath = '/v1/me/api-keys';

  Future<List<ModelApiKey>> apiKeys(String accessToken) async {
    final json = await _json('GET', _apiKeysPath, accessToken: accessToken);
    return [
      for (final row in (json['keys'] as List).cast<Map<String, Object?>>())
        ModelApiKey(
          id: row['id'] as String,
          name: row['name'] as String,
          prefix: row['prefix'] as String,
          revoked: row['revoked'] as bool,
          createdAt: DateTime.parse(row['created_at'] as String),
          lastUsedAt: DateTime.tryParse(row['last_used_at'] as String? ?? ''),
        ),
    ];
  }

  Future<String> createApiKey(
    String accessToken, {
    required String name,
    required String password,
  }) async {
    final json = await _json(
      'POST',
      _apiKeysPath,
      accessToken: accessToken,
      body: {'name': name, 'password': password},
    );
    final key = json['key'];
    if (key is! String || key.isEmpty) {
      throw const FormatException('签发响应中缺少完整密钥');
    }
    return key;
  }

  Future<void> revokeApiKey(String accessToken, String id) => _send(
    'DELETE',
    '$_apiKeysPath/${Uri.encodeComponent(id)}',
    accessToken: accessToken,
  );

  Future<void> revokeAllApiKeys(String accessToken) =>
      _send('DELETE', _apiKeysPath, accessToken: accessToken);

  /// 删除账号，连同同步序列、附件、备份与用量；删除前必须重新提交当前密码。
  ///
  /// 密码错误返回 401 `invalid_credentials`，与其他失败共用账号的失败预算。
  Future<void> deleteMe(String accessToken, {required String password}) =>
      _send(
        'DELETE',
        '/v1/me',
        accessToken: accessToken,
        body: {'password': password},
      );

  /// 向账号登记的登录方式发送重设验证码；账号不存在时服务端同样返回 204。
  Future<void> requestPasswordReset(String identifier) => _send(
    'POST',
    '/v1/auth/password/forgot',
    body: {'identifier': identifier.trim().toLowerCase()},
  );

  /// 用验证码重设密码；成功后这个账号的全部会话都被作废。
  Future<void> resetPassword({
    required String identifier,
    required String code,
    required String newPassword,
  }) => _send(
    'POST',
    '/v1/auth/password/reset',
    body: {
      'identifier': identifier.trim().toLowerCase(),
      'code': code,
      'new_password': newPassword,
    },
  );

  /// 删除该账号的全部云端备份，账号保留。
  Future<void> deleteAllBackups(
    String accessToken, {
    required String password,
  }) => _send(
    'DELETE',
    '/v1/backups',
    accessToken: accessToken,
    body: {'password': password},
  );

  /// 一次清空该账号的全部云端数据：备份、提交序列、附件与对象存储里遗留的字节。
  ///
  /// 可重复调用；上一次清除还没结束时服务端返回 409 `conflict`，稍后重试即可。
  Future<void> deleteCloud(String accessToken, {required String password}) =>
      _send(
        'DELETE',
        '/v1/cloud',
        accessToken: accessToken,
        body: {'password': password},
      );

  Future<ServerSyncState> syncState(
    String token, {
    String deviceId = '',
  }) async => ServerSyncState.fromJson(
    await _json(
      'GET',
      '/v2/sync/state',
      accessToken: token,
      headers: _syncHeaders(deviceId),
    ),
  );

  Future<ServerSyncPullResult> pullRows(
    String token, {
    required int generation,
    required int afterSeq,
    String deviceId = '',
  }) async => ServerSyncPullResult.fromJson(
    await _json(
      'GET',
      '/v2/sync/pull',
      accessToken: token,
      headers: _syncHeaders(deviceId),
      query: {'after_seq': '$afterSeq', 'generation': '$generation'},
    ),
  );

  Future<ServerSyncPushResult> pushRows(
    String token, {
    required int generation,
    required List<SyncPushRowInput> rows,
    String deviceId = '',
  }) async => ServerSyncPushResult.fromJson(
    await _json(
      'POST',
      '/v2/sync/push',
      accessToken: token,
      headers: _syncHeaders(deviceId),
      body: {
        'generation': generation,
        'rows': rows.map((r) => r.toJson()).toList(),
      },
    ),
  );

  Future<ServerSyncRebaselineResult> rebaseline(
    String token, {
    required ServerSyncState expected,
    required List<SyncPushRowInput> rows,
    String deviceId = '',
  }) async => ServerSyncRebaselineResult.fromJson(
    await _json(
      'POST',
      '/v2/sync/rebaseline',
      accessToken: token,
      headers: _syncHeaders(deviceId),
      body: expected.rebaselineBody(rows),
    ),
  );

  Future<List<ServerDevice>> devices(
    String accessToken, {
    String deviceId = '',
  }) async {
    final json = await _json(
      'GET',
      '/v1/sync/devices',
      accessToken: accessToken,
      headers: _syncHeaders(deviceId),
    );
    return [
      for (final item in (json['devices'] as List? ?? const []))
        if (item is Map) ServerDevice.fromJson(item.cast<String, Object?>()),
    ];
  }

  /// 改一台设备的别名，返回服务端保存之后的设备对象。
  ///
  /// 别名去掉首尾空白之后 0–64 字符，空串表示清除；只能改本账号名册里已有的
  /// 设备，未知设备返回 404 `not_found`。改名不改写已经推送的提交（ADR-0048）。
  Future<ServerDevice> renameDevice(
    String accessToken, {
    required String deviceId,
    required String alias,
  }) async {
    final json = await _json(
      'PUT',
      '/v1/sync/devices',
      accessToken: accessToken,
      body: {'device_id': deviceId, 'alias': alias.trim()},
    );
    return ServerDevice.fromJson(json);
  }

  Future<List<ServerBackup>> backupList(String accessToken) async {
    final json = await _json('GET', '/v1/backups', accessToken: accessToken);
    return [
      for (final item in (json['backups'] as List? ?? const []))
        if (item is Map) ServerBackup.fromJson(item.cast<String, Object?>()),
    ];
  }

  /// 上传整库备份：请求体从文件流读，内存占用不随备份大小增长。
  ///
  /// [sha256] 由调用方先在同一个文件上分块算出，服务端按它与字节数记账。请求体
  /// 只能消费一次，所以这里不跟随重定向：备份接口固定在服务地址上，出现重定向
  /// 按服务地址配置错误拒绝。
  Future<ServerBackup> backupUpload(
    String accessToken, {
    required File file,
    required String sha256,
    required int schemaVersion,
    required String deviceName,
    void Function(int sent, int total)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    final length = await file.length();
    if (length > resumableUploadThreshold) {
      try {
        await _blobUploadResumable(
          accessToken,
          sha256,
          file,
          length,
          backupSchema: schemaVersion,
          device: deviceName,
          onProgress: onProgress,
          cancelToken: cancelToken,
        );
      } on ServerProblem catch (e) {
        if (e.status != 404 && e.status != 0) rethrow;
        final list = await backupList(accessToken);
        for (final item in list) {
          if (item.sha256 == sha256 &&
              item.size == length &&
              item.schemaVersion == schemaVersion) {
            return item;
          }
        }
        rethrow;
      }
      final list = await backupList(accessToken);
      return list.firstWhere(
        (b) =>
            b.sha256 == sha256 &&
            b.size == length &&
            b.schemaVersion == schemaVersion,
        orElse: () => throw const FormatException('未找到校验一致的备份回执'),
      );
    }
    final response = await _sendFile(
      'POST',
      '/v1/backups',
      accessToken: accessToken,
      file: file,
      onProgress: onProgress,
      cancelToken: cancelToken,
      headers: {
        'Content-Type': 'application/zip',
        'X-Content-SHA256': sha256,
        'X-Schema-Version': '$schemaVersion',
        if (deviceName.isNotEmpty)
          // HTTP 头只接受 ASCII：设备名默认带中文，按 UTF-8 百分号编码再发，
          // 服务端解码后保存原文。
          'X-Device-Name': Uri.encodeComponent(deviceName),
      },
    );
    final bytes = await response.stream.toBytes();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problemFrom(response.statusCode, response.headers, bytes);
    }
    if (bytes.isEmpty) return ServerBackup.fromJson(const {});
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map) {
      throw ServerProblem(code: 'invalid_request', status: response.statusCode);
    }
    return ServerBackup.fromJson(decoded.cast<String, Object?>());
  }

  /// 把一份备份下载到 [target]：边收边写、边算 SHA-256，不在内存里攒整包。
  ///
  /// 成功时保留 [target] 并返回字节数与哈希；服务端拒绝、超时、连接中断、写入
  /// 失败或校验值不一致时删掉 [target]，调用方在失败路径上不会拿到半个包。
  /// [maxBytes] 给出本机接收上限时，声明长度或已收字节超过它就在写完整包之前
  /// 抛 [DataPackageTooLarge]，并删掉已经写出的部分。服务端支持 `Accept-Ranges`
  /// 时，传输中途断连会自动按 `Range` 断点续传最多两次。
  Future<({Uri uri, http.StreamedResponse response})>
  _getStreamFollowingSameOriginRedirects(
    Uri initialUri,
    String accessToken, {
    int offset = 0,
    String? validator,
    RequestCancelToken? cancelToken,
  }) async {
    final origin = Uri.parse(baseUrl).origin;
    var uri = initialUri;
    for (var redirects = 0; ; redirects++) {
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      final request = _buildRequest('GET', uri, cancelToken: cancelToken)
        ..followRedirects = false;
      if (accessToken.trim().isNotEmpty) {
        request.headers['Authorization'] = 'Bearer ${accessToken.trim()}';
      }
      if (offset > 0 && validator != null) {
        request.headers['Range'] = 'bytes=$offset-';
        request.headers['If-Range'] = validator;
      }
      final response = await _sendStreamedRequest(
        request,
        cancelToken: cancelToken,
      );
      final location = response.headers['location'];
      final isRedirect = const {
        301,
        302,
        303,
        307,
        308,
      }.contains(response.statusCode);
      if (isRedirect && location != null && location.trim().isNotEmpty) {
        await response.stream.drain<void>();
        if (redirects >= _maxRedirects) {
          throw ServerProblem(
            code: 'redirect_blocked',
            status: response.statusCode,
            detail: '重定向次数超过上限',
          );
        }
        final next = uri.resolve(location.trim());
        if (next.origin != origin) {
          throw ServerProblem(
            code: 'redirect_blocked',
            status: response.statusCode,
            detail: '拒绝跟随跨域重定向',
          );
        }
        uri = next;
        continue;
      }
      if (offset > 0 && response.statusCode == 416) {
        await response.stream.listen(null).cancel();
        offset = 0;
        continue;
      }
      if (offset > 0 && response.statusCode == 206) {
        _checkRange(response, offset, validator!, null);
      } else if (response.statusCode != 200) {
        throw await _downloadProblem(response, cancelToken);
      }
      return (uri: uri, response: response);
    }
  }

  static int _checkRange(
    http.StreamedResponse response,
    int offset,
    String validator,
    int? length,
  ) {
    final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
        .firstMatch(response.headers['content-range'] ?? '');
    final total = int.tryParse(range?.group(3) ?? '');
    if (total == null ||
        total <= offset ||
        (length != null && length != total) ||
        int.tryParse(range!.group(1)!) != offset ||
        int.tryParse(range.group(2)!) != total - 1 ||
        (response.contentLength != null &&
            response.contentLength != total - offset) ||
        response.headers['etag'] != validator) {
      unawaited(response.stream.listen(null).cancel());
      throw const ServerProblem.offline('下载续传区间不匹配');
    }

    return total;
  }

  Future<BackupDownload> backupDownloadTo(
    String accessToken,
    String id,
    File target, {
    int? maxBytes,
    void Function(int received, int total)? onProgress,
    RequestCancelToken? cancelToken,
    ServerBackup? expected,
    Directory? resumeDir,
  }) => _download(
    _uri('/v1/backups/$id'),
    accessToken,
    target,
    maxBytes: maxBytes,
    onProgress: onProgress,
    cancelToken: cancelToken,
    hash: expected?.sha256,
    size: expected?.size,
    resumeDir: resumeDir,
  );

  static final _writers = <String>{};
  static Future<void> cleanPartials(Directory dir) async {
    if (!await dir.exists()) return;
    final cutoff = DateTime.now().subtract(const Duration(days: 1));
    await for (final file in dir.list(followLinks: false)) {
      if (file is File &&
          file.path.endsWith('.part') &&
          !_writers.contains(file.path) &&
          (await file.stat()).modified.isBefore(cutoff)) {
        await _deleteQuietly(file);
      }
    }
  }

  Future<BackupDownload> _download(
    Uri uri,
    String token,
    File target, {
    int? maxBytes,
    void Function(int, int)? onProgress,
    RequestCancelToken? cancelToken,
    String? hash,
    int? size,
    Directory? resumeDir,
  }) async {
    if (hash != null && !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      throw const FormatException('文件摘要无效');
    }
    final durable = resumeDir != null && hash != null;
    final part = durable
        ? File(
            '${resumeDir.path}/${sha256.convert(utf8.encode('$uri|$hash'))}.part',
          )
        : target;
    if (!_writers.add(part.path)) throw StateError('文件正在下载');
    var keep = durable;
    try {
      if (durable) await resumeDir.create(recursive: true);
      var offset = durable && await part.exists() ? await part.length() : 0;
      if (offset >= (size ?? maxBytes ?? dataPackageMaxBytes)) offset = 0;
      final fetched = await _getStreamFollowingSameOriginRedirects(
        uri,
        token,
        offset: offset,
        validator: '"$hash"',
        cancelToken: cancelToken,
      );
      keep =
          durable &&
          fetched.response.headers['etag'] == '"$hash"' &&
          (fetched.response.headers['accept-ranges']?.toLowerCase().contains(
                'bytes',
              ) ??
              false);
      final result = await _writeDownloadResumable(
        fetched.uri,
        token,
        fetched.response,
        part,
        initialOffset: offset,
        maxBytes: maxBytes,
        onProgress: onProgress,
        cancelToken: cancelToken,
        expectedSha256: hash,
      );
      if ((hash != null && result.sha256 != hash) ||
          (size != null && result.length != size)) {
        throw const FormatException('文件与清单的长度或摘要不一致');
      }
      if (durable) {
        await part.copy(target.path);
        if ((await sha256.bind(target.openRead()).first).toString() != hash) {
          throw const FormatException('文件落盘校验失败');
        }
        await _deleteQuietly(part);
      }
      return result;
    } catch (e) {
      await _deleteQuietly(target);
      if (durable &&
          (!keep ||
              !(e is ServerProblem &&
                  (e.status == 0 && !e.isCancelled ||
                      e.status == 401 ||
                      e.status == 429 ||
                      e.status >= 500)))) {
        await _deleteQuietly(part);
      }
      rethrow;
    } finally {
      _writers.remove(part.path);
    }
  }

  Future<void> backupDelete(
    String accessToken,
    String id, {
    required String password,
  }) => _send(
    'DELETE',
    '/v1/backups/$id',
    accessToken: accessToken,
    body: {'password': password},
  );

  /// 批量查询附件存在性的单批上限，与契约 `/v1/blobs/exists` 的 `maxItems` 一致。
  static const int blobExistsBatchLimit = 1000;

  /// 附件是否已经上传；已存在时返回字节数。
  Future<int?> blobExists(String accessToken, String sha256) async {
    final response = await _raw(
      'HEAD',
      '/v1/blobs/$sha256',
      accessToken: accessToken,
    );
    if (response.statusCode == 404) return null;
    if (response.statusCode != 200) throw _problem(response);
    return int.tryParse(response.headers['content-length'] ?? '');
  }

  /// 批量查询一组附件哈希是否已经存在于当前账号下，按 [blobExistsBatchLimit]
  /// 分批请求 `POST /v1/blobs/exists`，返回服务端确认已存在的哈希集合。
  Future<Set<String>> blobsExist(
    String accessToken,
    Iterable<String> hashes,
  ) async {
    final unique = {
      for (final hash in hashes)
        if (hash.trim().isNotEmpty) hash.trim(),
    }.toList(growable: false);
    if (unique.isEmpty) return const {};
    final existing = <String>{};
    for (var start = 0; start < unique.length; start += blobExistsBatchLimit) {
      final end = (start + blobExistsBatchLimit).clamp(0, unique.length);
      final json = await _json(
        'POST',
        '/v1/blobs/exists',
        accessToken: accessToken,
        body: {'hashes': unique.sublist(start, end)},
      );
      for (final item in (json['existing'] as List? ?? const [])) {
        if (item is String) existing.add(item);
      }
    }
    return existing;
  }

  Future<void> blobDownloadFile(
    String token,
    String hash,
    File target, {
    void Function(int received, int total)? onProgress,
    RequestCancelToken? cancelToken,
    Directory? resumeDir,
  }) async {
    await _download(
      _uri('/v1/blobs/$hash'),
      token,
      target,
      hash: hash,
      maxBytes: dataPackageMaxAttachmentBytes,
      onProgress: onProgress,
      cancelToken: cancelToken,
      resumeDir: resumeDir,
    );
  }

  Future<Uint8List> blobDownload(String accessToken, String sha256) async {
    final response = await _raw(
      'GET',
      '/v1/blobs/$sha256',
      accessToken: accessToken,
    );
    if (response.statusCode != 200) throw _problem(response);
    return response.bodyBytes;
  }

  /// 超过该阈值的附件使用分片续传，每片默认 8 MiB。
  static const int resumableUploadThreshold = 16 * 1024 * 1024;
  static const int defaultUploadChunkBytes = 8 * 1024 * 1024;

  Future<void> blobUploadFile(
    String token,
    String hash,
    File file, {
    void Function(int sent, int total)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    final fileSize = await file.length();
    if (fileSize > resumableUploadThreshold) {
      return _blobUploadResumable(
        token,
        hash,
        file,
        fileSize,
        onProgress: onProgress,
        cancelToken: cancelToken,
      );
    }
    await _blobUploadSingle(
      token,
      hash,
      file,
      onProgress: onProgress,
      cancelToken: cancelToken,
    );
  }

  Future<void> _blobUploadSingle(
    String token,
    String hash,
    File file, {
    void Function(int sent, int total)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    final response = await _sendFile(
      'PUT',
      '/v1/blobs/$hash',
      accessToken: token,
      file: file,
      onProgress: onProgress,
      cancelToken: cancelToken,
      headers: const {'Content-Type': 'application/octet-stream'},
    );
    final body = await response.stream.toBytes();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problemFrom(response.statusCode, response.headers, body);
    }
  }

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
    final start = await _json(
      'POST',
      '/v1/blobs/uploads',
      accessToken: token,
      body: {
        'sha256': hash,
        'size': fileSize,
        'backup_schema': ?backupSchema,
        'device_name': ?device,
      },
      cancelToken: cancelToken,
    );
    if (start['exists'] == true) {
      onProgress?.call(fileSize, fileSize);
      return;
    }
    final uploadId = start['upload_id'];
    if (uploadId is! String || uploadId.isEmpty) {
      throw const FormatException('附件上传缺少会话编号');
    }
    var offset = (start['offset'] as num?)?.toInt() ?? 0;
    if (offset < 0 || offset > fileSize) {
      throw const FormatException('附件上传偏移量无效');
    }
    final chunkSize =
        ((start['chunk_size'] as num?)?.toInt() ?? defaultUploadChunkBytes)
            .clamp(64 * 1024, defaultUploadChunkBytes);
    onProgress?.call(offset, fileSize);

    var retries = 0;
    while (offset < fileSize) {
      if (cancelToken?.isCancelled == true) {
        unawaited(_deleteUploadQuietly(token, uploadId));
        throw const ServerProblem.cancelled();
      }
      final end = (offset + chunkSize).clamp(offset, fileSize);
      final chunkLength = end - offset;
      final chunkHash = (await sha256.bind(file.openRead(offset, end)).first)
          .toString();
      try {
        final response = await _sendStreamChunk(
          'PATCH',
          '/v1/blobs/uploads/$uploadId',
          accessToken: token,
          streamFactory: () => file.openRead(offset, end),
          length: chunkLength,
          headers: {
            'Content-Type': 'application/offset+octet-stream',
            'Upload-Offset': '$offset',
            'X-Chunk-SHA256': chunkHash,
          },
          onProgress: (sent) => onProgress?.call(offset + sent, fileSize),
          cancelToken: cancelToken,
        );
        final body = await response.stream.toBytes();
        if (response.statusCode == 201) {
          onProgress?.call(fileSize, fileSize);
          return;
        }
        if (response.statusCode == 204) {
          if (int.tryParse(response.headers['upload-offset'] ?? '') != end) {
            throw const FormatException('附件上传偏移量未按分片长度推进');
          }
          offset = end;
          onProgress?.call(offset, fileSize);
          retries = 0;
          continue;
        }
        if (response.statusCode == 409) {
          final problem = _problemFrom(
            response.statusCode,
            response.headers,
            body,
          );
          final serverOffset =
              int.tryParse(response.headers['upload-offset'] ?? '') ??
              (problem.extra['offset'] as num?)?.toInt();
          if (serverOffset != null &&
              serverOffset >= 0 &&
              serverOffset <= fileSize &&
              retries < 3) {
            offset = serverOffset;
            retries++;
            continue;
          }
          throw problem;
        }
        final problem = _problemFrom(
          response.statusCode,
          response.headers,
          body,
        );
        if ((_isTransientStatus(problem.status) ||
                problem.detail == 'chunk checksum mismatch') &&
            retries < 2) {
          retries++;
          await Future<void>.delayed(Duration(milliseconds: 250 * retries));
          offset = await _syncUploadOffset(
            token,
            uploadId,
            fallback: offset,
            cancelToken: cancelToken,
          );
          continue;
        }
        throw problem;
      } on ServerProblem catch (error) {
        if (error.isCancelled) {
          unawaited(_deleteUploadQuietly(token, uploadId));
          rethrow;
        }
        if (error.code == 'offline' && retries < 2) {
          retries++;
          await Future<void>.delayed(Duration(milliseconds: 250 * retries));
          offset = await _syncUploadOffset(
            token,
            uploadId,
            fallback: offset,
            cancelToken: cancelToken,
          );
          continue;
        }
        rethrow;
      }
    }
    // All bytes already staged on server (e.g. final commit previously returned 5xx).
    final response = await _raw(
      'PATCH',
      '/v1/blobs/uploads/$uploadId',
      accessToken: token,
      headers: {
        'Content-Type': 'application/offset+octet-stream',
        'Upload-Offset': '$offset',
      },
      bodyBytes: Uint8List(0),
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problem(response);
    }
    onProgress?.call(fileSize, fileSize);
  }

  Future<int> _syncUploadOffset(
    String token,
    String uploadId, {
    required int fallback,
    RequestCancelToken? cancelToken,
  }) async {
    try {
      final state = await _json(
        'GET',
        '/v1/blobs/uploads/$uploadId',
        accessToken: token,
        cancelToken: cancelToken,
      );
      return (state['offset'] as num?)?.toInt() ?? fallback;
    } catch (_) {
      return fallback;
    }
  }

  Future<void> _deleteUploadQuietly(String token, String uploadId) async {
    try {
      await _send('DELETE', '/v1/blobs/uploads/$uploadId', accessToken: token);
    } catch (_) {
      // Best-effort cleanup; server sweeps idle sessions after 30 minutes.
    }
  }

  static bool _isTransientStatus(int status) =>
      status == 502 || status == 503 || status == 504;

  Future<void> blobUpload(
    String accessToken,
    String sha256,
    Uint8List bytes,
  ) async {
    await _send(
      'PUT',
      '/v1/blobs/$sha256',
      accessToken: accessToken,
      bodyBytes: bytes,
      headers: {'Content-Type': 'application/octet-stream'},
    );
  }

  Future<ServerQuota> quota(String accessToken) async {
    final json = await _json('GET', '/v1/llm/quota', accessToken: accessToken);
    return ServerQuota.fromJson(json);
  }

  /// 云端 PDF 精细解析默认等待 12 分钟，高于生产 `ZHIXIN_PDF_PARSER_TIMEOUT=10m`，
  /// 避免大范围拆成多个分片时客户端提前断开而服务端继续完成并结算。
  static const Duration pdfParseTimeout = Duration(minutes: 12);

  /// 云端精细解析已上传 PDF 的指定页范围并计入共享积分。
  Future<ServerPdfParseResult> parsePdf(
    String accessToken, {
    required String sha256,
    required int pageFrom,
    required int pageTo,
    RequestCancelToken? cancelToken,
  }) async {
    final json = await _json(
      'POST',
      '/v1/materials/pdf/parse',
      accessToken: accessToken,
      headers: const {'X-Zhixin-PDF-Reuse': '1'},
      body: {'sha256': sha256, 'page_from': pageFrom, 'page_to': pageTo},
      timeout: pdfParseTimeout,
      cancelToken: cancelToken,
    );
    return ServerPdfParseResult.fromJson(json);
  }

  static const _quotaPurchasePath = '/v1/me/model-quota-purchases';

  Future<QuotaPurchaseOverview> quotaPurchases(String accessToken) async {
    final json = await _json(
      'GET',
      _quotaPurchasePath,
      accessToken: accessToken,
    );
    final product = json['product'] as Map<String, Object?>?;
    final latest = json['latest_purchase'] as Map<String, Object?>?;
    return QuotaPurchaseOverview(
      balancePoints: (json['balance_points'] as num?)?.toInt() ?? 0,
      balanceUnavailable: json['balance_unavailable'] == true,
      product: product == null ? null : _quotaProduct(product),
      latestPurchase: latest == null ? null : _quotaLink(latest),
    );
  }

  /// 取一张托管购买页的链接。传 skuId 锁定档位，不传由用户在购买页选择。
  ///
  /// [clientRequestNo] 是客户端每次点击生成的幂等键：同一个键重试复用同一张链接，
  /// 换一次点击换一个键就一定拿新链接；不传时服务端每次生成随机键，等同每次新链接
  /// （ADR-0074）。键最长 64 个字符，这里只发去掉首尾空白之后非空的值。
  Future<QuotaPurchaseLink> quotaPurchaseLink(
    String accessToken, {
    String? skuId,
    String? clientRequestNo,
  }) async {
    final requestNo = clientRequestNo?.trim() ?? '';
    final json = await _json(
      'POST',
      _quotaPurchasePath,
      accessToken: accessToken,
      body: {
        'sku_id': ?skuId,
        if (requestNo.isNotEmpty) 'client_request_no': requestNo,
      },
    );
    return _quotaLink(json);
  }

  Future<QuotaBalance> quotaBalance(String accessToken) async {
    final json = await _json(
      'GET',
      '$_quotaPurchasePath/quota',
      accessToken: accessToken,
    );
    return QuotaBalance(
      remaining: json['remaining'] as int,
      total: json['total'] as int,
      used: json['used'] as int,
    );
  }

  static QuotaPurchaseProduct _quotaProduct(Map<String, Object?> json) =>
      QuotaPurchaseProduct(
        capabilityStatus: json['capability_status'] as String,
        billingMode: json['billing_mode'] as String,
        quotaUnit: json['quota_unit'] as String,
        options: [
          for (final option in (json['options'] as List? ?? const []))
            if (option is Map<String, Object?>)
              QuotaPurchaseOption(
                skuId: option['sku_id'] as String,
                displayName: option['display_name'] as String,
                price: option['price'] as String,
                quotaAmount: option['quota_amount'] as int,
              ),
        ],
      );

  static QuotaPurchaseLink _quotaLink(Map<String, Object?> json) =>
      QuotaPurchaseLink(
        outRequestNo: json['out_request_no'] as String,
        purchaseUrl: json['purchase_url'] as String,
        skuId: json['sku_id'] as String?,
        expiresAt: DateTime.parse(json['expires_at'] as String),
      );

  Future<List<ServerModel>> models(String accessToken) async {
    final json = await _json('GET', '/v1/llm/models', accessToken: accessToken);
    final models = <ServerModel>[];
    for (final item in (json['data'] as List? ?? const [])) {
      if (item is! Map || item['id'] is! String) continue;
      final kind = ServerModelKind.fromValue(item['kind']);
      if (kind == null) continue;
      final dimensions = item['dimensions'];
      models.add(
        ServerModel(
          item['id']! as String,
          kind: kind,
          dimensions: dimensions is int && dimensions > 0 ? dimensions : null,
        ),
      );
    }
    return models;
  }

  /// 读发布清单；不需要登录，没有配置清单时返回空列表。界面按平台取一项，
  /// 再比较 [ServerRelease.version] 与 [ServerRelease.build] 决定是否提示更新。
  Future<List<ServerRelease>> releases() async {
    final json = await _json('GET', '/v1/app/releases');
    return [
      for (final item in (json['releases'] as List? ?? const []))
        if (item is Map) ServerRelease.fromJson(item.cast<String, Object?>()),
    ];
  }

  /// 提交一条应用内反馈；不需要登录，也不会带上访问令牌。联系邮箱、版本、
  /// 平台与诊断摘要都可以留空，服务端只在非空时保存。
  Future<ServerFeedbackReceipt> sendFeedback({
    required String content,
    String contact = '',
    String appVersion = '',
    String platform = 'android',
    String diagnostics = '',
  }) async {
    final json = await _json(
      'POST',
      '/v1/feedback',
      body: {
        'content': content,
        if (contact.trim().isNotEmpty) 'contact': contact.trim(),
        if (appVersion.isNotEmpty) 'app_version': appVersion,
        if (platform.isNotEmpty) 'platform': platform,
        if (diagnostics.trim().isNotEmpty) 'diagnostics': diagnostics,
      },
    );
    return ServerFeedbackReceipt.fromJson(json);
  }

  /// 未登录设备每天上报一次活跃，同时写入匿名安装活跃与全设备日活（ADR-0019、
  /// ADR-0138、ADR-0139）；可选的版本、平台与当天进入过入口的功能位不含学习
  /// 内容。服务端按自然日去重，安装标识由调用方生成并保存在应用私有目录，属于
  /// 统计分析，不进入学习记录与备份。
  Future<TelemetryReceipt> reportActive({
    required String installId,
    String appVersion = '',
    String platform = '',
    List<String> features = const [],
  }) => _reportInstallActive(
    '/v1/telemetry/active',
    installId: installId,
    appVersion: appVersion,
    platform: platform,
    features: features,
  );

  /// 登录设备每天上报一次全设备日活与当天功能位：只写 `device_active` 与功能表，
  /// 不写匿名安装活跃或账号活跃，也不与账号关联（ADR-0139）。
  Future<TelemetryReceipt> reportDevice({
    required String installId,
    String appVersion = '',
    String platform = '',
    List<String> features = const [],
  }) => _reportInstallActive(
    '/v1/telemetry/device',
    installId: installId,
    appVersion: appVersion,
    platform: platform,
    features: features,
  );

  Future<TelemetryReceipt> _reportInstallActive(
    String path, {
    required String installId,
    required String appVersion,
    required String platform,
    required List<String> features,
  }) async {
    final response = await _raw(
      'POST',
      path,
      body: {
        'install_id': installId,
        if (appVersion.isNotEmpty) 'app_version': appVersion,
        if (platform.isNotEmpty) 'platform': platform,
        if (features.isNotEmpty) 'features': features,
      },
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problem(response);
    }
    return _telemetryReceipt(response);
  }

  /// 只上报当天新进入功能入口产生的功能位增量；不写匿名活跃、全设备日活、
  /// 登录活跃或版本、平台，也不会把设备补进日活分母。
  Future<TelemetryReceipt> reportFeatures({
    required String installId,
    required List<String> features,
  }) async {
    final response = await _raw(
      'POST',
      '/v1/telemetry/features',
      body: {
        'install_id': installId,
        if (features.isNotEmpty) 'features': features,
      },
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problem(response);
    }
    return _telemetryReceipt(response);
  }

  static final RegExp _telemetryDayPattern = RegExp(r'^\d{4}-\d{2}-\d{2}$');

  /// 只有服务端确认本次写入的自然日及剩余时间后，客户端才记录上报成功。
  static TelemetryReceipt _telemetryReceipt(http.Response response) {
    final day = response.headers['x-zhixin-day']?.trim();
    final seconds = int.tryParse(
      response.headers['x-zhixin-day-remaining-seconds']?.trim() ?? '',
      radix: 10,
    );
    if (day == null ||
        !_telemetryDayPattern.hasMatch(day) ||
        DateTime.tryParse('${day}T00:00:00Z')
                ?.toIso8601String()
                .substring(0, 10) !=
            day ||
        seconds == null ||
        seconds < 0) {
      throw const FormatException('遥测响应缺少有效的服务端日期或剩余秒数');
    }
    return TelemetryReceipt(
      day: day,
      remaining: Duration(seconds: seconds),
    );
  }

  void dispose() {
    if (_ownsHttpClient) _http.close();
  }

  Map<String, String> _syncHeaders(String deviceId) {
    final id = deviceId.trim();
    return {
      'X-Schema-Version': '$zhixinSchemaVersion',
      if (id.isNotEmpty) 'X-Device-Id': id,
    };
  }

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri.parse('$baseUrl$path').replace(queryParameters: query);

  Future<Map<String, Object?>> _json(
    String method,
    String path, {
    String? accessToken,
    Object? body,
    Uint8List? bodyBytes,
    Map<String, String> headers = const {},
    Map<String, String>? query,
    Duration? timeout,
    RequestCancelToken? cancelToken,
  }) async {
    final response = await _raw(
      method,
      path,
      accessToken: accessToken,
      body: body,
      bodyBytes: bodyBytes,
      headers: headers,
      query: query,
      timeout: timeout,
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problem(response);
    }
    if (response.bodyBytes.isEmpty) return const {};
    final decoded = jsonDecode(utf8.decode(response.bodyBytes));
    if (decoded is! Map) {
      throw const ServerProblem(code: 'invalid_request', status: 200);
    }
    return decoded.cast<String, Object?>();
  }

  Future<void> _send(
    String method,
    String path, {
    String? accessToken,
    Object? body,
    Uint8List? bodyBytes,
    Map<String, String> headers = const {},
    Map<String, String>? query,
    Duration? timeout,
    RequestCancelToken? cancelToken,
  }) async {
    final response = await _raw(
      method,
      path,
      accessToken: accessToken,
      body: body,
      bodyBytes: bodyBytes,
      headers: headers,
      query: query,
      timeout: timeout,
      cancelToken: cancelToken,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _problem(response);
    }
  }

  /// 一次跳转的上限，与 package:http 的默认值一致。
  static const int _maxRedirects = 5;

  http.Request _buildRequest(
    String method,
    Uri uri, {
    RequestCancelToken? cancelToken,
  }) {
    if (cancelToken == null) return http.Request(method, uri);
    return http.AbortableRequest(
      method,
      uri,
      abortTrigger: cancelToken.whenCancelled,
    );
  }

  Future<http.Response> _raw(
    String method,
    String path, {
    String? accessToken,
    Object? body,
    Uint8List? bodyBytes,
    Map<String, String> headers = const {},
    Map<String, String>? query,
    Duration? timeout,
    RequestCancelToken? cancelToken,
  }) async {
    final serverOrigin = Uri.parse(baseUrl).origin;
    var currentMethod = method;
    var currentUri = _uri(path, query);
    var currentBody = body;
    var currentBytes = bodyBytes;
    for (var redirects = 0; ; redirects++) {
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      final request = _buildRequest(
        currentMethod,
        currentUri,
        cancelToken: cancelToken,
      );
      if (accessToken != null && accessToken.trim().isNotEmpty) {
        request.headers['Authorization'] = 'Bearer ${accessToken.trim()}';
      }
      request.headers.addAll(headers);
      if (currentBody != null) {
        request.headers['Content-Type'] = 'application/json';
        request.bodyBytes = utf8.encode(jsonEncode(currentBody));
      } else if (currentBytes != null) {
        request.bodyBytes = currentBytes;
      }
      // 不交给 http 自动跟随：带令牌的请求只在同源跳转上继续，跨域一律当作失败。
      request.followRedirects = false;
      final response = await _sendRequest(
        request,
        timeout: timeout,
        cancelToken: cancelToken,
      );
      final location = response.headers['location'];
      final isRedirect = const {
        301,
        302,
        303,
        307,
        308,
      }.contains(response.statusCode);
      if (!isRedirect || location == null || location.trim().isEmpty) {
        return response;
      }
      if (redirects >= _maxRedirects) {
        throw ServerProblem(
          code: 'redirect_blocked',
          status: response.statusCode,
          detail: '重定向次数超过上限',
        );
      }
      final target = currentUri.resolve(location.trim());
      if (target.origin != serverOrigin) {
        throw ServerProblem(
          code: 'redirect_blocked',
          status: response.statusCode,
          detail: '拒绝跟随跨域重定向',
        );
      }
      // 301、302、303 按浏览器惯例改成 GET；307、308 保留方法与请求体。
      if (response.statusCode != 307 && response.statusCode != 308) {
        currentMethod = currentMethod == 'HEAD' ? 'HEAD' : 'GET';
        currentBody = null;
        currentBytes = null;
      }
      currentUri = target;
    }
  }

  Future<http.Response> _sendRequest(
    http.Request request, {
    Duration? timeout,
    RequestCancelToken? cancelToken,
  }) async {
    final limit = timeout ?? this.timeout;
    var receivedHeaders = false;
    try {
      final streamed = await _http.send(request).timeout(limit);
      receivedHeaders = true;
      return await http.Response.fromStream(streamed).timeout(limit);
    } on http.RequestAbortedException catch (_) {
      throw const ServerProblem.cancelled();
    } on TimeoutException catch (_) {
      throw const ServerProblem.offline('请求超时');
    } on SocketException catch (error) {
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      throw _offlineProblem(error, receivedHeaders: receivedHeaders);
    } on http.ClientException catch (error) {
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      throw _offlineProblem(error, receivedHeaders: receivedHeaders);
    }
  }

  static ServerProblem _offlineProblem(
    Object error, {
    bool receivedHeaders = false,
  }) {
    final detail = switch (error) {
      SocketException(:final message) => message,
      http.ClientException(:final message) => message,
      _ => error.toString(),
    };
    // 已收到响应头时，服务端可能已轮换令牌，读响应体失败仍须复用刷新标识。
    if (!receivedHeaders && _isPreConnectError(error)) {
      return ServerProblem(
        code: 'offline',
        status: 0,
        detail: detail,
        extra: const {'unsent': true},
      );
    }
    return ServerProblem.offline(detail);
  }

  /// 判断失败是否发生在请求发出之前（DNS 解析失败、拒绝连接或网络不可达）。
  ///
  /// 只有能确认服务端未收到请求时才标记 `unsent`，供刷新逻辑安全撤回挂起标识。
  static bool _isPreConnectError(Object error) {
    if (error is SocketException) {
      final code = error.osError?.errorCode;
      if (const {
        51,
        61,
        65,
        101,
        111,
        113,
        10051,
        10061,
        10065,
        11001,
        11002,
      }.contains(code)) {
        return true;
      }
    }
    final lower = (switch (error) {
      SocketException(:final message) => message,
      http.ClientException(:final message) => message,
      _ => '',
    }).toLowerCase();
    return lower.contains('failed host lookup') ||
        lower.contains('connection refused') ||
        lower.contains('network is unreachable') ||
        lower.contains('no route to host') ||
        lower.contains('socket is not connected');
  }

  /// 发送一个请求体来自文件的请求。响应头与请求体并行处理：边读文件边发，
  /// 按空闲停滞时限与总时长保护，支持进度回调和主动取消。
  Future<http.StreamedResponse> _sendFile(
    String method,
    String path, {
    String? accessToken,
    required File file,
    Map<String, String> headers = const {},
    void Function(int sent, int total)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    final total = await file.length();
    return _sendStreamChunk(
      method,
      path,
      accessToken: accessToken,
      streamFactory: file.openRead,
      length: total,
      headers: headers,
      onProgress: onProgress == null ? null : (sent) => onProgress(sent, total),
      cancelToken: cancelToken,
    );
  }

  Future<http.StreamedResponse> _sendStreamChunk(
    String method,
    String path, {
    String? accessToken,
    required Stream<List<int>> Function() streamFactory,
    required int length,
    Map<String, String> headers = const {},
    void Function(int sent)? onProgress,
    RequestCancelToken? cancelToken,
  }) async {
    if (cancelToken?.isCancelled == true) {
      throw const ServerProblem.cancelled();
    }
    final abortCompleter = Completer<void>();
    final cancelSub = cancelToken?.whenCancelled.asStream().listen((_) {
      if (!abortCompleter.isCompleted) abortCompleter.complete();
    });
    var sent = 0;
    var lastReport = DateTime.fromMillisecondsSinceEpoch(0);
    // 由 HTTP 客户端按需读取文件，进度表示交给传输层的字节数。写入空闲由服务端按实际收包时间判断。
    final request = _FileRequest(
      method,
      _uri(path),
      abortCompleter.future,
      streamFactory().map((chunk) {
        if (abortCompleter.isCompleted) throw const ServerProblem.cancelled();
        sent += chunk.length;
        final now = DateTime.now();
        if (sent >= length ||
            now.difference(lastReport).inMilliseconds >= 100) {
          lastReport = now;
          onProgress?.call(sent);
        }
        return chunk;
      }),
    )..contentLength = length;
    if (accessToken != null && accessToken.trim().isNotEmpty) {
      request.headers['Authorization'] = 'Bearer ${accessToken.trim()}';
    }
    request.headers.addAll(headers);
    try {
      final response = await _sendStreamedRequest(
        request,
        totalTimeout: const Duration(minutes: 30),
        cancelToken: cancelToken,
      );
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      return response;
    } catch (_) {
      if (!abortCompleter.isCompleted) abortCompleter.complete();
      rethrow;
    } finally {
      await cancelSub?.cancel();
    }
  }

  Future<http.StreamedResponse> _sendStreamedRequest(
    http.BaseRequest request, {
    Duration? totalTimeout,
    RequestCancelToken? cancelToken,
  }) async {
    final limit =
        totalTimeout ??
        (request.contentLength != null &&
                request.contentLength! > 32 * 1024 * 1024
            ? const Duration(minutes: 30)
            : timeout);
    try {
      return await _http.send(request).timeout(limit);
    } on http.RequestAbortedException catch (_) {
      throw const ServerProblem.cancelled();
    } on TimeoutException catch (_) {
      throw const ServerProblem.offline('请求超时');
    } on SocketException catch (error) {
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      throw _offlineProblem(error);
    } on http.ClientException catch (error) {
      if (cancelToken?.isCancelled == true) {
        throw const ServerProblem.cancelled();
      }
      throw _offlineProblem(error);
    }
  }

  // 错误正文同样可能在响应头之后断流，初次请求和续传都要交给同步的离线重试。
  Future<ServerProblem> _downloadProblem(
    http.StreamedResponse response,
    RequestCancelToken? cancelToken,
  ) async {
    try {
      final bytes = await http.ByteStream(response.stream.timeout(timeout))
          .toBytes();
      return _problemFrom(response.statusCode, response.headers, bytes);
    } on http.RequestAbortedException {
      return const ServerProblem.cancelled();
    } on TimeoutException {
      return cancelToken?.isCancelled == true
          ? const ServerProblem.cancelled()
          : const ServerProblem.offline('请求超时');
    } on SocketException catch (error) {
      return cancelToken?.isCancelled == true
          ? const ServerProblem.cancelled()
          : _offlineProblem(error, receivedHeaders: true);
    } on http.ClientException catch (error) {
      return cancelToken?.isCancelled == true
          ? const ServerProblem.cancelled()
          : _offlineProblem(error, receivedHeaders: true);
    }
  }

  static String? _strongEtag(String? raw) {
    final trimmed = raw?.trim();
    if (trimmed == null || trimmed.isEmpty || trimmed.startsWith('W/')) {
      return null;
    }
    return trimmed;
  }

  /// 把响应体写到 [target]，同时算 SHA-256 与字节数；服务端提供强 `ETag` 且声明
  /// `Accept-Ranges: bytes` 时，传输中途断连会自动发 `Range` 请求续传最多两次。
  Future<BackupDownload> _writeDownloadResumable(
    Uri uri,
    String accessToken,
    http.StreamedResponse initialResponse,
    File target, {
    int? maxBytes,
    void Function(int received, int total)? onProgress,
    RequestCancelToken? cancelToken,
    String? expectedSha256,
    int initialOffset = 0,
  }) async {
    var response = initialResponse;
    var declared = response.headers['x-content-sha256'] ?? expectedSha256;
    var validator = _strongEtag(response.headers['etag']);
    var supportsRange =
        (response.headers['accept-ranges']?.toLowerCase().contains('bytes') ??
            false) &&
        validator != null;
    var totalLength = response.contentLength;
    if (maxBytes != null && totalLength != null && totalLength > maxBytes) {
      await response.stream.listen(null).cancel();
      throw DataPackageTooLarge(totalLength);
    }
    var offset = response.statusCode == 206 ? initialOffset : 0;
    var resumed = offset > 0;
    if (resumed) {
      totalLength = _checkRange(response, offset, '"$expectedSha256"', null);
      if (maxBytes != null && totalLength > maxBytes) {
        await response.stream.listen(null).cancel();
        throw DataPackageTooLarge(totalLength);
      }
    }
    var retries = 0;
    while (true) {
      final append = response.statusCode == 206 && offset > 0;
      if (!append) {
        offset = 0;
        resumed = false;
        declared = response.headers['x-content-sha256'] ?? expectedSha256;
        totalLength = response.contentLength;
        if (maxBytes != null && totalLength != null && totalLength > maxBytes) {
          throw DataPackageTooLarge(totalLength);
        }
        validator = _strongEtag(response.headers['etag']);
        supportsRange =
            (response.headers['accept-ranges']?.toLowerCase().contains(
                  'bytes',
                ) ??
                false) &&
            validator != null;
      }
      final digest = (!append) ? _DigestSink() : null;
      final input = digest == null
          ? null
          : sha256.startChunkedConversion(digest);
      final sink = target.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      var lastReport = DateTime.fromMillisecondsSinceEpoch(0);
      Object? streamError;
      try {
        await for (final chunk in response.stream.timeout(timeout)) {
          if (cancelToken?.isCancelled == true) {
            throw const ServerProblem.cancelled();
          }
          offset += chunk.length;
          if (maxBytes != null && offset > maxBytes) {
            throw DataPackageTooLarge(offset);
          }
          input?.add(chunk);
          sink.add(chunk);
          if (onProgress != null) {
            final now = DateTime.now();
            if ((totalLength != null && offset >= totalLength) ||
                now.difference(lastReport).inMilliseconds >= 100) {
              lastReport = now;
              onProgress(offset, totalLength ?? -1);
            }
          }
          if (offset % (4 * 1024 * 1024) < chunk.length) {
            await sink.flush();
          }
        }
        input?.close();
        await sink.flush();
      } on ServerProblem catch (_) {
        rethrow;
      } on DataPackageTooLarge catch (_) {
        rethrow;
      } on http.RequestAbortedException {
        throw const ServerProblem.cancelled();
      } on TimeoutException {
        streamError = const ServerProblem.offline('请求超时');
      } on SocketException catch (error) {
        streamError = cancelToken?.isCancelled == true
            ? const ServerProblem.cancelled()
            : ServerProblem.offline(error.message);
      } on http.ClientException catch (error) {
        streamError = cancelToken?.isCancelled == true
            ? const ServerProblem.cancelled()
            : ServerProblem.offline(error.message);
      } finally {
        try {
          await sink.close();
        } catch (_) {}
      }
      if (streamError != null) {
        if (streamError is ServerProblem && streamError.isCancelled) {
          throw streamError;
        }
        if (!supportsRange || offset == 0 || retries >= 2) throw streamError;
        while (true) {
          retries++;
          resumed = true;
          final resumeReq = _buildRequest('GET', uri, cancelToken: cancelToken)
            ..followRedirects = false;
          if (accessToken.trim().isNotEmpty) {
            resumeReq.headers['Authorization'] = 'Bearer ${accessToken.trim()}';
          }
          resumeReq.headers['Range'] = 'bytes=$offset-';
          resumeReq.headers['If-Range'] = validator!;
          try {
            response = await _sendStreamedRequest(
              resumeReq,
              cancelToken: cancelToken,
            );
          } on ServerProblem catch (error) {
            if (error.code == 'offline' && retries < 2) continue;
            rethrow;
          }
          if (response.statusCode == 206) {
            final total = _checkRange(response, offset, validator, totalLength);
            totalLength = total;
            break;
          }
          if (response.statusCode == 200) break;
          if (_isTransientStatus(response.statusCode) && retries < 2) {
            await response.stream.listen(null).cancel();
            continue;
          }
          throw await _downloadProblem(response, cancelToken);
        }
        continue;
      }
      if (totalLength != null && totalLength != offset) {
        throw const ServerProblem.offline('下载不完整：字节数与服务端声明不一致');
      }
      final actual = (!resumed && digest != null)
          ? digest.value.toString()
          : (await sha256.bind(target.openRead()).first).toString();
      if (declared != null && declared.isNotEmpty && declared != actual) {
        throw FormatException(
          expectedSha256 == null ? '云端备份下载不完整，校验值不一致' : '附件下载不完整，校验值不一致',
        );
      }
      onProgress?.call(offset, totalLength ?? offset);
      return BackupDownload(
        length: offset,
        sha256: actual,
        declaredSha256: declared,
      );
    }
  }

  static Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) await file.delete();
    } catch (_) {
      // 删不掉不影响这次调用的结果，调用方下次会覆盖同名临时文件。
    }
  }

  ServerProblem _problem(http.Response response) =>
      _problemFrom(response.statusCode, response.headers, response.bodyBytes);

  ServerProblem _problemFrom(
    int status,
    Map<String, String> headers,
    List<int> bodyBytes,
  ) {
    var code = status == 401 ? 'unauthorized' : 'internal';
    var detail = 'HTTP $status';
    Map<String, Object?> extra = const {};
    int? retryAfter;
    try {
      final decoded = jsonDecode(utf8.decode(bodyBytes));
      if (decoded is Map) {
        final map = decoded.cast<String, Object?>();
        if (map['code'] is String) code = map['code']! as String;
        if (map['detail'] is String) detail = map['detail']! as String;
        if (map['extra'] is Map) {
          extra = (map['extra']! as Map).cast<String, Object?>();
        }
      }
    } catch (_) {
      // 非 problem+json 的响应保留状态码。
    }
    final retry = headers['retry-after'];
    if (retry != null) retryAfter = int.tryParse(retry.trim());
    return ServerProblem(
      code: code,
      status: status,
      detail: detail,
      extra: extra,
      retryAfterSeconds: retryAfter,
    );
  }
}

/// 收下 [sha256.startChunkedConversion] 在 `close` 时产出的唯一摘要。
class _DigestSink implements Sink<Digest> {
  Digest? _value;

  Digest get value {
    final digest = _value;
    if (digest == null) throw StateError('摘要还没有产出');
    return digest;
  }

  @override
  void add(Digest data) => _value = data;

  @override
  void close() {}
}

class _FileRequest extends http.BaseRequest with http.Abortable {
  _FileRequest(super.method, super.url, this.abortTrigger, this._stream);

  @override
  final Future<void> abortTrigger;
  final Stream<List<int>> _stream;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(_stream);
  }
}
