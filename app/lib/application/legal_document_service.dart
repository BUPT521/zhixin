import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

/// 两份法律文件：用户须知与隐私政策。
enum LegalDocumentKind {
  terms('legal/terms', '用户须知'),
  privacy('legal/privacy', '隐私政策');

  const LegalDocumentKind(this.path, this.title);

  /// 服务端上的相对路径，拼在当前实例的服务地址后面。
  final String path;

  /// 页面标题。
  final String title;
}

/// 正文读不出来时抛出的错误；界面据此显示“重新加载”，不退回本机保存的旧文本。
class LegalDocumentUnavailable implements Exception {
  const LegalDocumentUnavailable(this.message);

  /// 给界面看的说明，例如“请求超时”。
  final String message;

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
/// 正文只在服务端保存一份：改文案不用发版，用户读到的就是当前生效的那一版。
/// 读取发生在同意之前，所以这里不经过账号令牌与网络开关，请求里也不带账号、
/// 安装标识或版本号，只取两份公开文档本身（ADR-0110）。读取失败不退回内置
/// 副本，由页面给出“重新加载”，避免用户同意的是应用里一份过期的文本。
class LegalDocumentService implements LegalDocumentSource {
  LegalDocumentService({
    required this.serverBaseUrl,
    http.Client? httpClient,
    this.timeout = const Duration(seconds: 12),
  }) : _http = httpClient ?? http.Client();

  /// 当前实例的服务地址；读取时才取，切换实例之后自动跟着换。
  final Future<String> Function() serverBaseUrl;
  final Duration timeout;
  final http.Client _http;

  Uri? _last;

  @override
  Uri? get lastUri => _last;

  @override
  Future<String> load(LegalDocumentKind kind) async {
    final uri = (await _baseUri()).resolve(kind.path);
    _last = uri;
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
      throw const LegalDocumentUnavailable('服务地址格式不对');
    }
    if (response.statusCode != 200) {
      throw LegalDocumentUnavailable('服务端返回 ${response.statusCode}');
    }
    final text = utf8.decode(response.bodyBytes);
    if (text.trim().isEmpty) {
      throw const LegalDocumentUnavailable('正文为空');
    }
    return text;
  }

  /// 把当前服务地址拼成结尾带斜杠的基地址，保留自建实例的路径前缀。
  Future<Uri> _baseUri() async {
    final raw = (await serverBaseUrl()).trim();
    if (raw.isEmpty) throw const LegalDocumentUnavailable('服务地址还没有配置');
    final parsed = Uri.tryParse(raw);
    if (parsed == null || !parsed.hasScheme) {
      throw const LegalDocumentUnavailable('服务地址格式不对');
    }
    return parsed.path.endsWith('/')
        ? parsed
        : parsed.replace(path: '${parsed.path}/');
  }

  void dispose() => _http.close();
}
