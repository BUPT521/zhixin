part of 'material_service.dart';

class _EmptyPage implements Exception {
  const _EmptyPage();
}

/// 任务归材料服务持有，离开阅读页后仍能继续。重启后只恢复进度，等待用户确认。
class PdfRangeJob {
  final _changes = StreamController<void>.broadcast();
  Stream<void> get changes => _changes.stream;

  PdfRangeJob._(
    this._service,
    this._id,
    this._hash,
    this.limit,
    this._epoch,
    this._identity,
    this._file,
  );
  final MaterialService _service;
  final String _id, _hash;
  final int limit, _epoch, _identity;
  final File _file;
  late final Future<void> _ready = _restore();
  File? _source;
  final _batch = <int, ServerPdfParseResult>{};
  final _original = <int, MaterialPage>{};
  final _chapters = <int>{};
  final _receiptByPage = <int, (int, int)>{};
  final _receiptPending = <(int, int), Set<int>>{};
  final _pendingBatchCosts = <(int, int), double>{};
  final _reusedFromDisk = <int>{};
  RequestCancelToken? _cancelToken;

  int uploadSent = 0;
  int uploadTotal = 0;

  void _registerReceipt(
    int from,
    int to,
    Set<int> pages, {
    double costPoints = 0,
  }) {
    final span = (from, to);
    if (pages.isEmpty) return;
    _receiptPending[span] = pages;
    if (costPoints > 0) {
      _pendingBatchCosts[span] = costPoints;
    }
    for (final page in pages) {
      _receiptByPage[page] = span;
    }
  }

  double? _takePendingBatchCost(int pageNo) {
    final span = _receiptByPage[pageNo];
    if (span == null) return null;
    return _pendingBatchCosts.remove(span) ?? 0;
  }

  Future<void> _consumeReceipt(
    String userId,
    String hash,
    int pageNo,
    PdfParseCache cache,
  ) async {
    final span = _receiptByPage.remove(pageNo);
    if (span == null) {
      await cache.remove(userId, hash, pageNo, pageNo);
      return;
    }
    final pendingPages = _receiptPending[span];
    if (pendingPages == null) {
      await cache.remove(userId, hash, span.$1, span.$2);
      return;
    }
    pendingPages.remove(pageNo);
    if (pendingPages.isEmpty) {
      _receiptPending.remove(span);
      await cache.remove(userId, hash, span.$1, span.$2);
    }
  }

  void _setUploadProgress(int sent, int total) {
    if (uploadSent == sent && uploadTotal == total) return;
    uploadSent = sent;
    uploadTotal = total;
    _changes.add(null);
  }

  void _readChapters(String? outline) {
    if (outline == null || outline.isEmpty) return;
    void visit(Object? nodes) {
      if (nodes is! List) return;
      for (final node in nodes.whereType<Map>()) {
        final page = node['page'];
        if (page is int && page > 1 && page <= limit) _chapters.add(page);
        visit(node['children']);
      }
    }

    try {
      visit(jsonDecode(outline));
    } on FormatException {
      /* Ignore damaged outlines. */
    }
  }

  int _end(int first) {
    // At most 32 gaps even when every other page is already cached.
    var last = (first + 63).clamp(first, to);
    if (last < to) {
      for (var n = last + 1; n > first + 32; n--) {
        if (_chapters.contains(n)) {
          last = n - 1;
          break;
        }
      }
    }
    return last;
  }

  bool _uploaded = false;
  UsageTask? _usageTask;
  int? _maxPoints;
  final _done = <int>{};
  int get completed => _done.length;
  int get total => to - from + 1;
  bool get pending => from > 0 && completed < total;
  int from = 0, to = 0, current = 0;
  bool running = false, cancelling = false;

  /// 本次已实际结算的积分；复用此前已扣费回执的页不增加。
  double cost = 0;

  /// 本次复用此前解析结果的页数；这些页没有再次计费。
  int reused = 0;
  String? notice;
  bool canPurchasePoints = false;

  void _check() {
    final auth = _service.account;
    if (auth == null ||
        auth.disposed ||
        auth.identityEpoch != _identity ||
        _service.dataEpoch != _epoch) {
      throw const UserFailure('账号或学习空间已变更，请重新打开材料');
    }
  }

  Future<void> _restore() async {
    if (!await _file.exists()) return;
    try {
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is! Map) {
        throw const FormatException('进度文件不是 JSON 对象');
      }
      final savedFrom = decoded['from'];
      final savedTo = decoded['to'];
      final savedCost = decoded['cost'];
      final savedReused = decoded['reused'];
      final savedDone = decoded['done'];
      if (savedFrom is! int ||
          savedTo is! int ||
          savedCost is! num ||
          (savedReused != null && savedReused is! num) ||
          savedDone is! List) {
        throw const FormatException('进度文件字段类型不正确');
      }
      from = savedFrom;
      to = savedTo;
      cost = savedCost.toDouble();
      reused = savedReused?.toInt() ?? 0;
      _done.addAll(savedDone.cast<int>());
    } on FormatException {
      await _resetCorruptedProgress();
      return;
    } on TypeError {
      await _resetCorruptedProgress();
      return;
    }
    if (from < 1 ||
        to < from ||
        to > limit ||
        _done.any((n) => n < from || n > to)) {
      throw const UserFailure('页码范围已失效，请检查原文件');
    }
  }

  Future<void> _resetCorruptedProgress() async {
    from = 0;
    to = 0;
    cost = 0;
    reused = 0;
    _done.clear();
    try {
      if (await _file.exists()) await _file.delete();
    } catch (_) {}
  }

  Future<void> _save() async {
    await _file.parent.create(recursive: true);
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(
      jsonEncode({
        'from': from,
        'to': to,
        'cost': cost,
        'reused': reused,
        'done': _done.toList(),
      }),
      flush: true,
    );
    await temp.rename(_file.path);
  }

  Future<void> _success(
    int page,
    double chargedPoints, {
    required bool wasReused,
  }) async {
    _done.add(page);
    cost += chargedPoints;
    if (wasReused) reused++;
    await _save();
    _changes.add(null);
  }

  void cancel() {
    if (!running) return;
    cancelling = true;
    _cancelToken?.cancel();
    _changes.add(null);
  }

  Future<void> run(int first, int last) async {
    if (running) return;
    if (first < 1 || last < first || last > limit) {
      throw const UserFailure('页码范围无效');
    }
    if (!_service._busy.add(_id)) {
      notice = '这份材料正在精细解析';
      _changes.add(null);
      return;
    }
    running = true;
    _usageTask = UsageTask('pdf');
    _maxPoints = null;
    cancelling = false;
    _cancelToken = RequestCancelToken();
    uploadSent = 0;
    uploadTotal = 0;
    notice = null;
    canPurchasePoints = false;
    try {
      _check();
      if (!pending || first != from || last != to) {
        from = first;
        to = last;
        cost = 0;
        reused = 0;
        _done.clear();
      }
      _changes.add(null);
      await _save();
      for (var page = first; page <= last && !cancelling; page++) {
        if (_done.contains(page)) continue;
        _check();
        current = page;
        _changes.add(null);
        if (cancelling) break;
        try {
          await _service._refine(_id, page, _epoch, this);
        } on _EmptyPage {
          // 空正文不计费，继续处理后面的页，续取时只补缺页。
          continue;
        }
      }
      if (pending) {
        notice = cancelling
            ? '已取消，可继续未完成页'
            : '有 ${total - completed} 页未识别出正文，可重试';
      }
    } on ServerProblem catch (e) {
      canPurchasePoints = !cancelling && e.canPurchasePoints;
      notice = (e.isCancelled || cancelling) ? '已取消，可继续未完成页' : e.userMessage;
    } on UserFailure catch (e) {
      notice = e.message;
    } catch (_) {
      notice = cancelling ? '已取消，可继续未完成页' : '解析中断，请检查网络、积分或本机存储后继续';
    } finally {
      _cancelToken = null;
      uploadSent = 0;
      uploadTotal = 0;
      _source = null;
      _batch.clear();
      _original.clear();
      _receiptByPage.clear();
      _receiptPending.clear();
      _pendingBatchCosts.clear();
      _reusedFromDisk.clear();
      _uploaded = false;
      _usageTask = null;
      _maxPoints = null;
      _service._busy.remove(_id);
      running = false;
      current = 0;
      cancelling = false;
      _changes.add(null);
    }
  }
}
