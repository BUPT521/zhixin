import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// 两份法律文件：用户须知与隐私政策。
enum LegalDocumentKind {
  terms('legal/terms', '用户须知', 'assets/legal/terms.md'),
  privacy('legal/privacy', '隐私政策', 'assets/legal/privacy.md');

  const LegalDocumentKind(this.path, this.title, this.assetPath);

  /// 服务端上的相对路径，拼在当前实例的服务地址后面。
  final String path;

  /// 页面标题。
  final String title;

  /// 随包内置副本的 asset 路径；断网回退时读取它（ADR-0154 决定 4）。
  final String assetPath;
}

/// 读取随包内置正文的入口；应用层不引 Flutter，由界面层传入平台实现，
/// 测试可以直接给一段固定文本。
typedef BundledLegalText = Future<String?> Function(LegalDocumentKind kind);

/// 正文读不出来时抛出的错误；界面据此显示“重新加载”，不退回本机保存的旧文本。
class LegalDocumentUnavailable implements Exception {
  const LegalDocumentUnavailable(
    this.message, {
    this.needsServerAddress = false,
  });

  /// 给界面看的说明，例如“请求超时”。
  final String message;

  /// 失败原因是服务地址没有配置或格式不对：下一步是检查服务地址，而不是只重试加载。
  final bool needsServerAddress;

  @override
  String toString() => 'LegalDocumentUnavailable: $message';
}

/// 读取两份文件正文的入口。页面只认这个接口，测试替换成直接返回正文或抛出
/// [LegalDocumentUnavailable] 的实现，不必起一个 HTTP 服务。
abstract class LegalDocumentSource {
  Future<String> load(LegalDocumentKind kind);

  /// 最近一次读取用的地址；读取之前为空。失败页据此给出“用浏览器打开”。
  Uri? get lastUri;
}

/// 从当前知新实例读取用户须知与隐私政策的正文。
///
/// 优先读取当前实例的正文，核对文件名称和版本后按地址缓存。
/// 请求失败时回退随包内置副本（[bundled]），离线或没有配置服务地址时也能读到
/// 全文（ADR-0154 决定 4，部分取代 ADR-0110 与 ADR-0111 的纯服务端正文做法）。
///
/// 读取发生在同意之前，所以这里不经过账号令牌与网络开关，请求里也不带账号、
/// 安装标识或版本号，只取两份公开文档本身（ADR-0110）。
class LegalDocumentService implements LegalDocumentSource {
  LegalDocumentService({
    required this.serverBaseUrl,
    required this.minimumVersion,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 12),
    this.bundled,
  }) : _http = httpClient ?? http.Client();

  /// 当前实例的服务地址；读取时才取，切换实例之后自动跟着换。
  final Future<String> Function() serverBaseUrl;

  /// 不能让旧服务端的正文替代本次启动需要确认的版本。
  final int minimumVersion;
  final Duration timeout;
  final BundledLegalText? bundled;
  final http.Client _http;

  Uri? _last;
  bool _usingBundled = false;

  /// 本次可读正文来自本机时，页面注明来源。
  bool get usingBundled => _usingBundled;

  /// 本次运行里已经读到的正文；同一版本的服务端十分钟内不再重复取。
  ///
  /// 服务端已经声明 `Cache-Control: public, max-age=600`，但这里的 HTTP 客户端
  /// 不实现缓存，打开设置页或同意对话框时每次都会多一次往返。只缓存成功的结果，
  /// 失败仍然走“重新加载”。
  final Map<LegalDocumentKind, ({Uri uri, String text, DateTime at})> _cache =
      {};
  static const Duration cacheTtl = Duration(minutes: 10);

  @override
  Uri? get lastUri => _last;

  @override
  Future<String> load(LegalDocumentKind kind) async {
    _usingBundled = false;
    try {
      return await _loadFromServer(kind);
    } on LegalDocumentUnavailable {
      // 断网、超时或服务地址未配置时回退随包正文：内置副本与副本对应的服务端
      // 版本逐字节一致，读它比留在打不开的一页更符合“离线也能读到全文”的
      // 兜底承诺（ADR-0154 决定 4）。
      final offline = await _loadBundled(kind);
      if (offline == null) rethrow;
      _usingBundled = true;
      return offline;
    }
  }

  /// 从服务端取一次正文；成功时写入十分钟缓存。
  Future<String> _loadFromServer(LegalDocumentKind kind) async {
    // 地址读不出来时不留下上一次的链接；失败页据此决定是否给出“用浏览器打开”。
    _last = null;
    final uri = (await _baseUri()).resolve(kind.path);
    _last = uri;
    final cached = _cache[kind];
    if (cached != null &&
        cached.uri == uri &&
        DateTime.now().difference(cached.at) < cacheTtl) {
      return cached.text;
    }
    final http.Response response;
    try {
      response = await _http
          .get(uri, headers: const {'Accept': 'text/markdown'})
          .timeout(timeout);
    } on TimeoutException {
      throw const LegalDocumentUnavailable('请求超时');
    } on http.ClientException {
      throw const LegalDocumentUnavailable('网络不可用');
    } on FormatException {
      throw const LegalDocumentUnavailable(
        '服务地址格式不对',
        needsServerAddress: true,
      );
    }
    if (response.statusCode != 200) {
      throw LegalDocumentUnavailable('服务端返回 ${response.statusCode}');
    }
    final String text;
    try {
      text = utf8.decode(response.bodyBytes);
    } on FormatException {
      throw const LegalDocumentUnavailable('正文无法读取');
    }
    final prefix = kind == LegalDocumentKind.terms ? '本协议为第' : '本政策为第';
    final match = RegExp('$prefix ([0-9]+) 版').firstMatch(text);
    final version = int.tryParse(match?.group(1) ?? '');
    final title = LineSplitter.split(text.trimLeft()).firstOrNull;
    if (title?.trimRight() != '# ${kind.title}' ||
        version == null ||
        version < minimumVersion) {
      throw const LegalDocumentUnavailable('服务端正文与当前版本不符');
    }
    _cache[kind] = (uri: uri, text: text, at: DateTime.now());
    return text;
  }

  /// 读随包内置副本；没有注入读取入口、读不出来或正文为空时返回 null。
  Future<String?> _loadBundled(LegalDocumentKind kind) async {
    final read = bundled;
    if (read == null) return null;
    try {
      final text = await read(kind);
      return text == null || text.trim().isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// 把当前服务地址拼成结尾带斜杠的基地址，保留自建实例的路径前缀。
  Future<Uri> _baseUri() async {
    final raw = (await serverBaseUrl()).trim();
    if (raw.isEmpty) {
      throw const LegalDocumentUnavailable(
        '服务地址还没有配置',
        needsServerAddress: true,
      );
    }
    final parsed = Uri.tryParse(raw);
    if (parsed == null ||
        (parsed.scheme != 'http' && parsed.scheme != 'https') ||
        parsed.host.isEmpty ||
        parsed.userInfo.isNotEmpty) {
      throw const LegalDocumentUnavailable(
        '服务地址格式不对',
        needsServerAddress: true,
      );
    }
    return parsed.path.endsWith('/')
        ? parsed
        : parsed.replace(path: '${parsed.path}/');
  }

  void dispose() => _http.close();
}
