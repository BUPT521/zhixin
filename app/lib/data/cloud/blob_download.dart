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
  String? etag;
  int? total;
  int offset = 0;

  Future<void> load() async {
    final saved = await sidecar?.read();
    if (saved == null) return;
    ticket = _validTicket(saved['ticket']);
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
  String validator,
) {
  final range = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$')
      .firstMatch(response.headers['content-range'] ?? '');
  final total = int.tryParse(range?.group(3) ?? '');
  if (total == null ||
      total <= offset ||
      (originalSize != null && originalSize != total) ||
      int.tryParse(range!.group(1)!) != offset ||
      int.tryParse(range.group(2)!) != total - 1 ||
      (response.contentLength != null &&
          response.contentLength != total - offset) ||
      response.headers['etag'] != validator) {
    throw const ServerProblem.offline('下载续传区间不匹配');
  }
  return total;
}
