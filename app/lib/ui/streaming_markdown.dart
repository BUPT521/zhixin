import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/widgets.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart' show Material, MaterialType;

/// 流式 Markdown 正文渲染：按段缓存已落定内容，对中文及中英混排正文做逐字/词组
/// 柔和渐显，并对代码块、表格、公式块与分隔线做平滑展开入场。
///
/// 与全篇完成态共用同一套 [Plusparse] 解析器与 [GptMarkdownConfig] 配置，
/// 确保流式收尾切到正式消息时字号、间距与排版完全一致；系统开启“减少动态效果”
/// 时直接走静态展示，不启动任何帧调度。
class StreamingMarkdownBody extends StatefulWidget {
  const StreamingMarkdownBody({
    super.key,
    required this.text,
    required this.config,
    this.useDollarSignsForLatex = true,
    this.fadeDuration = const Duration(milliseconds: 220),
  });

  final String text;
  final GptMarkdownConfig config;
  final bool useDollarSignsForLatex;
  final Duration fadeDuration;

  @override
  State<StreamingMarkdownBody> createState() => _StreamingMarkdownBodyState();
}

class _StreamingMarkdownBodyState extends State<StreamingMarkdownBody>
    with SingleTickerProviderStateMixin {
  final Map<(int, String), List<InlineSpan>> _spans = {};
  final Map<String, MdDocument> _documents = {};
  final Map<(int, String), int> _characterCounts = {};
  final Map<(int, String), Widget> _settled = {};
  final Map<String, Set<String>> _lookups = {};
  final Map<(int, String), String> _plainText = {};
  final _segmentCache = MarkdownSegmentCache();
  final List<ValueNotifier<int>> _segmentFrames = [];

  MarkdownDefinitions _definitions = MarkdownDefinitions.empty;
  List<String> _segments = const [];
  List<List<InlineSpan>> _rendered = const [];
  List<int> _starts = const [];
  List<int> _counts = const [];
  int _total = 0;
  bool _prepared = false;

  late final _RevealStamps _stamps = _RevealStamps(
    fadeSeconds: widget.fadeDuration.inMicroseconds / 1e6,
  );
  Ticker? _ticker;
  Duration _lastElapsed = Duration.zero;
  bool _snapPending = true;
  int _mountOffset = 0;

  Timer? _holdRelease;
  bool _holdExpired = false;
  int _holdHighWater = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _dropCaches();
  }

  @override
  void didUpdateWidget(covariant StreamingMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.text != oldWidget.text ||
        widget.useDollarSignsForLatex != oldWidget.useDollarSignsForLatex) {
      _prepared = false;
      _holdRelease?.cancel();
      _holdRelease = null;
      _holdExpired = false;
    }
    if (!oldWidget.config.isSame(widget.config)) {
      _dropCaches();
    }
    if (widget.fadeDuration != oldWidget.fadeDuration) {
      _stamps.fadeSeconds = widget.fadeDuration.inMicroseconds / 1e6;
    }
    // 只有换了完全不同的一条回复时才复位，常规追加与末尾公式闭合延续原进度。
    if (!_looksLikeContinuation(oldWidget.text, widget.text)) {
      _stamps.reset();
      _mountOffset = 0;
      _holdHighWater = 0;
    }
  }

  static bool _looksLikeContinuation(String previous, String next) {
    if (previous.isEmpty || next.startsWith(previous)) return true;
    final limit = math.min(previous.length, next.length);
    var shared = 0;
    while (shared < limit &&
        previous.codeUnitAt(shared) == next.codeUnitAt(shared)) {
      shared++;
    }
    if (shared > 0 && previous.length - shared <= markupDelimiterHold + 8) {
      return true;
    }
    // 开头就是公式块并在这一帧闭合（$$ -> \[）时保留进度，不让已看部分重闪。
    return shared < previous.length &&
        shared < next.length &&
        next.length >= previous.length &&
        previous.codeUnitAt(shared) == 0x24 &&
        next.codeUnitAt(shared) == 0x5C;
  }

  void _dropCaches() {
    _prepared = false;
    _spans.clear();
    _characterCounts.clear();
    _settled.clear();
    _plainText.clear();
  }

  @override
  void dispose() {
    _holdRelease?.cancel();
    _ticker?.dispose();
    for (final frame in _segmentFrames) {
      frame.dispose();
    }
    super.dispose();
  }

  void _startTicking() {
    if (_ticker?.isActive ?? false) return;
    _ticker ??= createTicker(_onTick);
    _lastElapsed = Duration.zero;
    _ticker!.start();
  }

  void _stopTicking() {
    if (_ticker?.isActive ?? false) _ticker!.stop();
  }

  void _onTick(Duration elapsed) {
    final dt = (elapsed - _lastElapsed).inMicroseconds / 1e6;
    _lastElapsed = elapsed;
    if (dt <= 0) return;

    final fadingStartBefore = _stamps.settledBelow;
    final keepGoing = _stamps.tick(dt);
    final fadingStartAfter = _stamps.settledBelow;
    if (!keepGoing) _stopTicking();

    final fromSeg = math.max(0, _segmentIndexOf(fadingStartBefore));
    final toSeg = _segments.length;
    for (var i = fromSeg; i < toSeg && i < _segmentFrames.length; i++) {
      // 前面的段若在上一帧刚完全落定，这一帧还要再刷一次让它切回无拆分稳态。
      final segStart = _starts[i];
      final segEnd = segStart + _counts[i];
      if (segEnd <= fadingStartBefore && segEnd <= fadingStartAfter) continue;
      _segmentFrames[i].value++;
    }
  }

  int _segmentIndexOf(int charOffset) {
    var low = 0;
    var high = _starts.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_starts[mid] + _counts[mid] <= charOffset) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  GptMarkdownConfig get _renderConfig =>
      widget.config.copyWith(blocksRenderDirectly: true);

  void _prepareDocument(BuildContext context) {
    if (_prepared) return;
    final raw = _wellFormed(
      (widget.text.contains('\r')
              ? widget.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
              : widget.text)
          .trim(),
    );
    final normalized = widget.useDollarSignsForLatex
        ? _rewriteClosedBlockDollarMath(raw)
        : raw;
    final rawSegments = _segmentCache.update(
      normalized,
      html: MarkdownHtml.none,
    );
    _segments = _visibleSegments(normalized, rawSegments);
    _updateDefinitions(
      MarkdownDefinitions.collect(normalized, html: MarkdownHtml.none),
    );
    final live = _segments.toSet();
    _documents.removeWhere((key, _) => !live.contains(key));
    _lookups.removeWhere((key, _) => !live.contains(key));
    bool removed((int, String) key) =>
        key.$1 >= _segments.length || _segments[key.$1] != key.$2;
    _spans.removeWhere((key, _) => removed(key));
    _characterCounts.removeWhere((key, _) => removed(key));
    _settled.removeWhere((key, _) => removed(key));
    _plainText.removeWhere((key, _) => removed(key));

    _rendered = [];
    _starts = [];
    _counts = [];
    var offset = 0;
    for (var i = 0; i < _segments.length; i++) {
      final segment = _segments[i];
      final spans = _spans[(i, segment)] ??= PlusparseRenderer.renderDocument(
        context,
        _documents[segment] ??= Plusparse.parse(
          segment,
          useDollarSignsForLatex: widget.useDollarSignsForLatex,
          html: MarkdownHtml.none,
          definitions: _definitions.recording(_lookups[segment] = <String>{}),
        ),
        _renderConfig,
      );
      final count = _characterCounts[(i, segment)] ??= countRevealCharacters(
        spans,
      );
      _rendered.add(spans);
      _starts.add(offset);
      _counts.add(count);
      offset += count;
    }
    _total = offset;
    while (_segmentFrames.length < _segments.length) {
      _segmentFrames.add(ValueNotifier<int>(0));
    }
    while (_segmentFrames.length > _segments.length) {
      _segmentFrames.removeLast().dispose();
    }
    if (_snapPending) {
      _snapPending = false;
      _mountOffset = _total;
      _stamps.snapToEnd(_total);
    } else {
      _stamps.updateTotal(_total);
    }
    _prepared = true;
  }

  void _updateDefinitions(MarkdownDefinitions definitions) {
    if (definitions == _definitions) return;
    final changed = definitions.changedKeys(_definitions);
    _definitions = definitions;
    final stale = <String>{
      for (final entry in _lookups.entries)
        if (entry.value.any(changed.contains)) entry.key,
    };
    if (stale.isEmpty) return;
    _documents.removeWhere((key, _) => stale.contains(key));
    _lookups.removeWhere((key, _) => stale.contains(key));
    bool hit((int, String) key) => stale.contains(key.$2);
    _spans.removeWhere((key, _) => hit(key));
    _characterCounts.removeWhere((key, _) => hit(key));
    _settled.removeWhere((key, _) => hit(key));
    _plainText.removeWhere((key, _) => hit(key));
  }

  List<String> _visibleSegments(String source, List<String> segments) {
    if (segments.isEmpty) return segments;
    final last = segments.last;
    List<String> withTail(String tail) => [
      ...segments.sublist(0, segments.length - 1),
      if (tail.trim().isNotEmpty) tail,
    ];

    if (!_holdExpired) {
      final opener = _partialFenceOpener(last);
      if (opener != null) {
        _armHoldRelease();
        return withTail(last.substring(0, opener));
      }
    }
    final fenceInfo = _scanFences(last);
    if (fenceInfo.hasOpen) {
      final lineStart = last.lastIndexOf('\n') + 1;
      if (!_holdExpired && _fenceRun.hasMatch(last.substring(lineStart))) {
        _armHoldRelease();
        return withTail(last.substring(0, lineStart));
      }
      return segments;
    }
    if (!_holdExpired) {
      // 表格表头刚到、分隔行还没闭合时先暂存，等分隔行落地再一起平滑展开。
      final pendingHeader = _partialTableHeaderStart(last);
      if (pendingHeader != null) {
        _armHoldRelease();
        return withTail(last.substring(0, pendingHeader));
      }
    }

    final scanFrom = fenceInfo.afterLastClose;
    final openMath = _completeOpenMath(
      last.substring(scanFrom),
      dollarsAreMath: widget.useDollarSignsForLatex,
    );
    final mathStart = openMath == null
        ? last.length
        : scanFrom + openMath.start;
    String completedTail() =>
        last.substring(0, mathStart) + openMath!.completed;

    // 块级公式只有 \[ 还没有可画内容时先等一下，不闪裸符号。
    if (openMath == null &&
        last.trimLeft().startsWith(r'\[') &&
        !last.contains(r'\]')) {
      _armHoldRelease();
      return segments.sublist(0, segments.length - 1);
    }

    var safe =
        scanFrom +
        inlineSafeLength(
          last.substring(scanFrom, mathStart),
          holdMathDollars: widget.useDollarSignsForLatex,
          html: MarkdownHtml.none,
        );
    final tailStart = source.lastIndexOf(last);
    if (tailStart >= 0) {
      final floor = _holdHighWater - tailStart;
      if (floor > safe) safe = math.min(floor, last.length);
      safe = math.min(safe, mathStart);
      _holdHighWater = tailStart + safe;
    }
    if (openMath != null && safe >= mathStart) {
      return withTail(completedTail());
    }
    if (safe >= last.length) return segments;
    _armHoldRelease();
    return withTail(last.substring(0, safe));
  }

  void _armHoldRelease() {
    _holdRelease ??= Timer(const Duration(milliseconds: 1500), () {
      if (!mounted) return;
      setState(() {
        _holdExpired = true;
        _prepared = false;
      });
    });
  }

  Widget _buildSegment(BuildContext context, int index) {
    final segment = _segments[index];
    final spans = _rendered[index];
    final start = _starts[index];
    final end = start + _counts[index];
    final settledBelow = _stamps.settledBelow;

    final Widget paragraph;
    if (end <= settledBelow) {
      paragraph = _settled[(index, segment)] ??= RepaintBoundary(
        child: _paragraph(spans),
      );
    } else {
      final textColor =
          widget.config.style?.color ??
          DefaultTextStyle.of(context).style.color;
      final fallbackColor = textColor ?? const Color(0xFF111111);
      final revealedSpans = _applyCjkReveal(
        spans: spans,
        settledBelow: settledBelow - start,
        progressFor: (offset) => _stamps.progressFor(start + offset),
        defaultColor: fallbackColor,
      );
      paragraph = _paragraph(revealedSpans);
    }

    if (start < _mountOffset || !_isAtomic(spans)) {
      return paragraph;
    }
    return GptMarkdownBlockEntrance(
      key: ValueKey<int>(index),
      animation: GptMarkdownBlockAnimation.growIn,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
      child: paragraph,
    );
  }

  Widget _paragraph(List<InlineSpan> spans) {
    final block = _unwrapBlock(spans);
    if (block != null) return block;
    final blocks = _unwrapBlocks(spans);
    if (blocks != null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: blocks,
      );
    }
    return widget.config.getRich(
      TextSpan(children: spans, style: widget.config.style?.copyWith()),
      isRoot: true,
    );
  }

  static Widget? _unwrapBlock(List<InlineSpan> spans) {
    if (spans.length != 1) return null;
    var span = spans.first;
    if (span is RevealableSpan) {
      final children = span.children;
      if (children == null || children.length != 1) return null;
      span = children.first;
    }
    if (span is TextSpan && span.text == null) {
      final children = span.children;
      if (children == null || children.length != 1) return null;
      span = children.first;
    }
    if (span is! BlockWidgetSpan) return null;
    return span.bare ?? span.child;
  }

  static List<Widget>? _unwrapBlocks(List<InlineSpan> spans) {
    if (spans.length < 2) return null;
    final widgets = <Widget>[];
    for (final span in spans) {
      final block = _unwrapBlock(<InlineSpan>[span]);
      if (block != null) {
        widgets.add(block);
        continue;
      }
      if (span is TextSpan &&
          span.toPlainText(includeSemanticsLabels: false).trim().isEmpty) {
        continue;
      }
      return null;
    }
    return widgets.length < 2 ? null : widgets;
  }

  static bool _isAtomic(List<InlineSpan> spans) {
    var text = 0;
    var placeholders = 0;
    void walk(InlineSpan span) {
      if (span is RevealableSpan) {
        span.content.forEach(walk);
        return;
      }
      if (span is! TextSpan) {
        placeholders += 1;
        return;
      }
      text += span.text?.length ?? 0;
      span.children?.forEach(walk);
    }

    spans.forEach(walk);
    return placeholders > 0 && text <= placeholders;
  }

  double _blockGap(BuildContext context) {
    final scaler = widget.config.textScaler ?? MediaQuery.textScalerOf(context);
    final fontSize = widget.config.style?.fontSize ?? 14;
    final spacing =
        (widget.config.styleSheet?.blockSpacing) ??
        GptMarkdownTheme.of(context).styleSheet.blockSpacing;
    if (spacing == null) return scaler.scale(fontSize * 1.15);
    return fontSize == 0 ? 0 : scaler.scale(fontSize) * spacing / fontSize;
  }

  @override
  Widget build(BuildContext context) {
    _prepareDocument(context);
    final gap = _blockGap(context);

    if (_stamps.hasActiveFade) {
      _startTicking();
    } else {
      _stopTicking();
    }

    final children = <Widget>[
      for (var i = 0; i < _segments.length; i++)
        if (_rendered[i].isNotEmpty)
          ValueListenableBuilder<int>(
            valueListenable: _segmentFrames[i],
            builder: (context, _, _) => _buildSegment(context, i),
          ),
    ];

    final column = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );

    final animating = _stamps.hasActiveFade;
    final content = Semantics(
      container: animating,
      label: animating && MediaQuery.accessibleNavigationOf(context)
          ? _semanticsLabel()
          : null,
      child: ExcludeSemantics(excluding: animating, child: column),
    );
    if (Material.maybeOf(context) != null) return content;
    return Material(
      type: MaterialType.transparency,
      textStyle: DefaultTextStyle.of(context).style,
      child: content,
    );
  }

  String _semanticsLabel() {
    final buffer = StringBuffer();
    for (var i = 0; i < _segments.length; i++) {
      final text = _plainText[(i, _segments[i])] ??= TextSpan(
        children: _rendered[i],
      ).toPlainText(includeSemanticsLabels: false, includePlaceholders: false);
      if (text.trim().isEmpty) continue;
      if (buffer.isNotEmpty) buffer.write('\n');
      buffer.write(text);
    }
    return buffer.toString();
  }
}

/// 维护每个字符的柔和渐显时间表，突发长块自动在 180ms 窗口内匀速摊开。
class _RevealStamps {
  _RevealStamps({required this.fadeSeconds});

  static const double _maxLagSeconds = 0.18;
  static const double _burstCharsPerSecond = 180.0;

  double fadeSeconds;
  double _clock = 0;
  double _lastScheduledStamp = 0;
  int _settledBelow = 0;
  int _knownTotal = 0;
  Float64List _ring = Float64List(256);

  int get settledBelow => _settledBelow;
  bool get hasActiveFade => _settledBelow < _knownTotal;

  void reset() {
    _settledBelow = 0;
    _knownTotal = 0;
    _lastScheduledStamp = _clock;
  }

  void snapToEnd(int length) {
    _settledBelow = length;
    _knownTotal = length;
    _lastScheduledStamp = _clock;
  }

  void updateTotal(int nextTotal) {
    if (nextTotal <= _knownTotal) {
      _knownTotal = nextTotal;
      if (_settledBelow > nextTotal) _settledBelow = nextTotal;
      return;
    }
    final added = nextTotal - _knownTotal;
    final base = math.min(
      math.max(_clock, _lastScheduledStamp),
      _clock + _maxLagSeconds,
    );
    final maxSpread = math.max(0.0, (_clock + _maxLagSeconds) - base);
    final spread = added <= 1
        ? 0.0
        : math.min(added / _burstCharsPerSecond, maxSpread);

    _ensureCapacity(nextTotal - _settledBelow + 16);
    final mask = _ring.length - 1;
    for (var k = 0; k < added; k++) {
      final stamp = added <= 1 ? base : base + spread * (k / (added - 1));
      _ring[(_knownTotal + k) & mask] = stamp;
    }
    _lastScheduledStamp = base + spread;
    _knownTotal = nextTotal;
  }

  bool tick(double dt) {
    _clock += dt;
    if (fadeSeconds <= 0) {
      _settledBelow = _knownTotal;
      return false;
    }
    final mask = _ring.length - 1;
    while (_settledBelow < _knownTotal) {
      final elapsed = _clock - _ring[_settledBelow & mask];
      if (elapsed < fadeSeconds) break;
      _settledBelow++;
    }
    return _settledBelow < _knownTotal;
  }

  double progressFor(int index) {
    if (index < _settledBelow || index >= _knownTotal) return 1.0;
    if (fadeSeconds <= 0) return 1.0;
    final elapsed = _clock - _ring[index & (_ring.length - 1)];
    if (elapsed <= 0) return 0.0;
    if (elapsed >= fadeSeconds) return 1.0;
    return elapsed / fadeSeconds;
  }

  void _ensureCapacity(int needed) {
    if (needed <= _ring.length) return;
    var size = _ring.length;
    while (size < needed) {
      size <<= 1;
    }
    final next = Float64List(size);
    final oldMask = _ring.length - 1;
    final newMask = size - 1;
    for (var i = _settledBelow; i < _knownTotal; i++) {
      next[i & newMask] = _ring[i & oldMask];
    }
    _ring = next;
  }
}

// ---------------------------------------------------------------------------
// 中文/混排 span 级柔和渐显：英文保留整词排版，中文按字带粘连标点渐显。
// ---------------------------------------------------------------------------

const int _progressLevels = 32;

int _count(InlineSpan span) {
  if (span is RevealableSpan) return countRevealCharacters(span.content);
  if (span is! TextSpan) return 1;
  var total = span.text?.length ?? 0;
  final children = span.children;
  if (children != null) {
    for (final child in children) {
      total += _count(child);
    }
  }
  return total;
}

class _SpanCursor {
  int value = 0;
}

List<InlineSpan> _applyCjkReveal({
  required List<InlineSpan> spans,
  required int settledBelow,
  required double Function(int offset) progressFor,
  required Color defaultColor,
}) {
  final out = <InlineSpan>[];
  _walkSpans(
    spans: spans,
    out: out,
    cursor: _SpanCursor(),
    settledBelow: settledBelow < 0 ? 0 : settledBelow,
    progressFor: progressFor,
    inheritedColor: defaultColor,
  );
  return out;
}

void _walkSpans({
  required List<InlineSpan> spans,
  required List<InlineSpan> out,
  required _SpanCursor cursor,
  required int settledBelow,
  required double Function(int offset) progressFor,
  required Color inheritedColor,
}) {
  for (final span in spans) {
    final size = _count(span);
    if (cursor.value + size <= settledBelow) {
      out.add(span);
      cursor.value += size;
      continue;
    }
    if (span is RevealableSpan) {
      final base = cursor.value;
      out.add(
        span.rebuild((inner) {
          final revealedInner = <InlineSpan>[];
          _walkSpans(
            spans: inner,
            out: revealedInner,
            cursor: _SpanCursor()..value = base,
            settledBelow: settledBelow,
            progressFor: progressFor,
            inheritedColor: inheritedColor,
          );
          return revealedInner;
        }),
      );
      cursor.value = base + size;
      continue;
    }
    if (span is! TextSpan) {
      out.add(span);
      cursor.value += 1;
      continue;
    }

    final spanStart = cursor.value;
    final color = span.style?.color ?? inheritedColor;
    final pieces = <InlineSpan>[];
    final text = span.text;
    if (text != null && text.isNotEmpty) {
      _emitTextPieces(
        text: text,
        out: pieces,
        cursor: cursor,
        settledBelow: settledBelow,
        progressFor: progressFor,
        color: color,
        recognizer: span.recognizer,
      );
    }
    final children = span.children;
    if (children != null) {
      _walkSpans(
        spans: children,
        out: pieces,
        cursor: cursor,
        settledBelow: settledBelow,
        progressFor: progressFor,
        inheritedColor: color,
      );
    }
    if (pieces.isEmpty) continue;

    out.add(switch (span) {
      CodeTextSpan() => CodeTextSpan.revealing(
        children: pieces,
        codeStyle: _fadeInlineCodeStyle(span.codeStyle, progressFor(spanStart)),
        style: span.style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        semanticsLabel: span.semanticsLabel,
      ),
      LinkTextSpan() => LinkTextSpan.wrapping(
        children: pieces,
        url: span.url,
        linkStyle: span.linkStyle,
        onTap: span.onTap,
        hoverStyle: span.hoverStyle,
        style: span.style,
        mouseCursor: span.mouseCursor,
      ),
      TappableTextSpan() => TappableTextSpan.wrapping(
        children: pieces,
        onTap: span.onTap,
        hoverStyle: span.hoverStyle,
        style: span.style,
        mouseCursor: span.mouseCursor,
      ),
      _ => TextSpan(
        children: pieces,
        style: span.style,
        recognizer: span.recognizer,
        mouseCursor: span.mouseCursor,
        onEnter: span.onEnter,
        onExit: span.onExit,
        semanticsLabel: span.semanticsLabel,
        locale: span.locale,
        spellOut: span.spellOut,
      ),
    });
  }
}

InlineCodeStyle _fadeInlineCodeStyle(InlineCodeStyle style, double progress) {
  if (progress >= 1.0) return style;
  final eased = Curves.easeOut.transform(progress.clamp(0.0, 1.0));
  return InlineCodeStyle(
    fontFamily: style.fontFamily,
    fontFamilyPackage: style.fontFamilyPackage,
    fontFamilyFallback: style.fontFamilyFallback,
    fontSizeFactor: style.fontSizeFactor,
    fontWeight: style.fontWeight,
    color: style.color,
    backgroundColor: style.backgroundColor?.withValues(
      alpha: style.backgroundColor!.a * eased,
    ),
    borderColor: style.borderColor?.withValues(
      alpha: style.borderColor!.a * eased,
    ),
    borderWidth: style.borderWidth,
    borderRadius: style.borderRadius,
    padding: style.padding,
    boxHeightStyle: style.boxHeightStyle,
  );
}

void _emitTextPieces({
  required String text,
  required List<InlineSpan> out,
  required _SpanCursor cursor,
  required int settledBelow,
  required double Function(int offset) progressFor,
  required Color color,
  GestureRecognizer? recognizer,
}) {
  final start = cursor.value;
  final end = start + text.length;
  cursor.value = end;

  if (end <= settledBelow) {
    out.add(TextSpan(text: text, recognizer: recognizer));
    return;
  }

  final settledEnd = _pairStart(
    text,
    start,
    settledBelow < start ? start : settledBelow,
  );
  var i = settledEnd;
  var plainFrom = settledEnd > start ? start : -1;

  void flushPlain(int until) {
    if (plainFrom < 0) return;
    out.add(
      TextSpan(
        text: text.substring(plainFrom - start, until - start),
        recognizer: recognizer,
      ),
    );
    plainFrom = -1;
  }

  var pieceFrom = -1;
  var pieceLevel = -1;
  TextStyle? pieceStyle;

  void flushPiece(int until) {
    if (pieceFrom < 0) return;
    out.add(
      TextSpan(
        text: text.substring(pieceFrom - start, until - start),
        style: pieceStyle,
        recognizer: recognizer,
      ),
    );
    pieceFrom = -1;
  }

  while (i < end) {
    final next = _cjkGroupEnd(text, start, i, end);
    final anchor = i == settledEnd ? _cjkGroupStart(text, start, i) : i;
    final level = (progressFor(anchor) * _progressLevels).floor();
    if (level >= _progressLevels) {
      flushPiece(i);
      if (plainFrom < 0) plainFrom = i;
    } else if (pieceFrom >= 0 && level == pieceLevel) {
      // 与前一段落入同一个透明度档位，合并成同一个 TextSpan 降低布局开销。
    } else {
      final eased = Curves.easeOut.transform(
        (level / _progressLevels).clamp(0.0, 1.0),
      );
      final delta = TextStyle(color: color.withValues(alpha: color.a * eased));
      flushPiece(i);
      flushPlain(i);
      pieceFrom = i;
      pieceLevel = level;
      pieceStyle = delta;
    }
    i = next;
  }
  flushPiece(end);
  flushPlain(end);
}

int _cjkGroupEnd(String text, int start, int from, int limit) {
  var j = from;
  while (j < limit && _isSpace(text.codeUnitAt(j - start))) {
    j++;
  }
  if (j >= limit) return limit;

  // 若前面有开引号/左括号，粘连到随后的第一个字或词。
  while (j < limit && _isOpeningPunct(text.codeUnitAt(j - start))) {
    j++;
  }
  if (j >= limit) return limit;

  final unit = text.codeUnitAt(j - start);
  if (_isCjkCodeUnit(unit) || _isHighSurrogate(unit)) {
    j += _isHighSurrogate(unit) && j + 1 < limit ? 2 : 1;
    // 跟随中文字符的句读标点并入同一组，避免避头尾规则被 Span 边界打断。
    while (j < limit && _isTrailingPunct(text.codeUnitAt(j - start))) {
      j++;
    }
    return j;
  }

  if (_isTrailingPunct(unit)) {
    while (j < limit && _isTrailingPunct(text.codeUnitAt(j - start))) {
      j++;
    }
    return j;
  }

  // 西文词或数字连续成整词，保留连字与字距。
  while (j < limit) {
    final c = text.codeUnitAt(j - start);
    if (_isSpace(c) ||
        _isCjkCodeUnit(c) ||
        _isOpeningPunct(c) ||
        _isHighSurrogate(c)) {
      break;
    }
    j++;
  }
  return j > from ? j : from + 1;
}

int _cjkGroupStart(String text, int start, int at) {
  if (at <= start) return start;
  var j = at;
  final current = text.codeUnitAt(j - start);
  // 若恰好落在跟随标点上，先退回它依附的字或词首，保证标点与前字同组。
  if (_isTrailingPunct(current)) {
    while (j > start && _isTrailingPunct(text.codeUnitAt(j - 1 - start))) {
      j--;
    }
    if (j > start) {
      final prev = text.codeUnitAt(j - 1 - start);
      if (_isCjkCodeUnit(prev) || _isLowSurrogate(prev)) {
        if (j - 2 >= start &&
            _isLowSurrogate(prev) &&
            _isHighSurrogate(text.codeUnitAt(j - 2 - start))) {
          j -= 2;
        } else {
          j -= 1;
        }
        while (j > start && _isOpeningPunct(text.codeUnitAt(j - 1 - start))) {
          j--;
        }
        return j;
      }
      if (!_isSpace(prev) && !_isOpeningPunct(prev)) {
        while (j > start) {
          final c = text.codeUnitAt(j - 1 - start);
          if (_isSpace(c) ||
              _isCjkCodeUnit(c) ||
              _isOpeningPunct(c) ||
              _isTrailingPunct(c) ||
              _isLowSurrogate(c)) {
            break;
          }
          j--;
        }
        while (j > start && _isOpeningPunct(text.codeUnitAt(j - 1 - start))) {
          j--;
        }
        return j;
      }
    }
  }

  final prev = text.codeUnitAt(j - 1 - start);
  if (_isOpeningPunct(prev)) {
    while (j > start && _isOpeningPunct(text.codeUnitAt(j - 1 - start))) {
      j--;
    }
    return j;
  }

  // 前一个字符若是空白、中文或跟随标点，说明当前已在独立分组起点，不再跨字回退。
  if (_isSpace(prev) ||
      _isCjkCodeUnit(prev) ||
      _isTrailingPunct(prev) ||
      _isLowSurrogate(prev)) {
    return j;
  }

  // 西文词内部：回退到整个西文词起点，保持连字与字距不分裂。
  while (j > start) {
    final c = text.codeUnitAt(j - 1 - start);
    if (_isSpace(c) ||
        _isCjkCodeUnit(c) ||
        _isOpeningPunct(c) ||
        _isTrailingPunct(c) ||
        _isLowSurrogate(c)) {
      break;
    }
    j--;
  }
  return j;
}

bool _isSpace(int c) => c == 0x20 || c == 0x0A || c == 0x09 || c == 0x0D;

bool _isCjkCodeUnit(int c) =>
    !_isOpeningPunct(c) &&
    !_isTrailingPunct(c) &&
    ((c >= 0x4E00 && c <= 0x9FFF) ||
        (c >= 0x3400 && c <= 0x4DBF) ||
        (c >= 0x3000 && c <= 0x303F) ||
        (c >= 0x3040 && c <= 0x30FF) ||
        (c >= 0xAC00 && c <= 0xD7AF) ||
        (c >= 0xFF00 && c <= 0xFFEF));

bool _isOpeningPunct(int c) =>
    c == 0x201C ||
    c == 0x2018 ||
    c == 0xFF08 ||
    c == 0x3010 ||
    c == 0x300A ||
    c == 0x300C ||
    c == 0x300E;

bool _isTrailingPunct(int c) =>
    c == 0xFF0C ||
    c == 0x3002 ||
    c == 0xFF01 ||
    c == 0xFF1F ||
    c == 0xFF1B ||
    c == 0xFF1A ||
    c == 0x3001 ||
    c == 0x201D ||
    c == 0x2019 ||
    c == 0xFF09 ||
    c == 0x3011 ||
    c == 0x300B ||
    c == 0x300D ||
    c == 0x300F ||
    c == 0x2026 ||
    c == 0x2014 ||
    c == 0x00B7 ||
    c == 0x002C ||
    c == 0x002E ||
    c == 0x0021 ||
    c == 0x003F ||
    c == 0x003B ||
    c == 0x003A ||
    c == 0x0029 ||
    c == 0x005D ||
    c == 0x007D;

bool _isHighSurrogate(int c) => (c & 0xFC00) == 0xD800;

bool _isLowSurrogate(int c) => (c & 0xFC00) == 0xDC00;

int _pairStart(String text, int start, int index) {
  final local = index - start;
  if (local <= 0 || local >= text.length) return index;
  return _isHighSurrogate(text.codeUnitAt(local - 1)) ? index - 1 : index;
}

// ---------------------------------------------------------------------------
// 源码预处理：合法 UTF-16 兜底、跨行 $$ 块转换、围栏/表格边界暂存与开放公式补全。
// ---------------------------------------------------------------------------

String _wellFormed(String text) {
  final n = text.length;
  StringBuffer? out;
  var copied = 0;
  for (var i = 0; i < n; i++) {
    final c = text.codeUnitAt(i);
    if (c < 0xD800 || c > 0xDFFF) continue;
    final high = c <= 0xDBFF;
    if (high && i + 1 < n) {
      final next = text.codeUnitAt(i + 1);
      if (next >= 0xDC00 && next <= 0xDFFF) {
        i++;
        continue;
      }
    }
    out ??= StringBuffer();
    out.write(text.substring(copied, i));
    if (!(high && i == n - 1)) out.write('\uFFFD');
    copied = i + 1;
  }
  if (out == null) return text;
  out.write(text.substring(copied));
  return out.toString();
}

({String marker, int count})? _fenceAt(String line) {
  final trimmed = line.trimLeft();
  if (trimmed.length < 3) return null;
  final ch = trimmed[0];
  if (ch != '`' && ch != '~') return null;
  var count = 0;
  while (count < trimmed.length && trimmed[count] == ch) {
    count++;
  }
  if (count < 3) return null;
  if (ch == '`' && trimmed.substring(count).contains('`')) return null;
  return (marker: ch, count: count);
}

bool _closesFence(String line, ({String marker, int count}) open) {
  final trimmed = line.trim();
  if (trimmed.length < open.count) return false;
  for (var i = 0; i < trimmed.length; i++) {
    if (trimmed[i] != open.marker) return false;
  }
  return true;
}

String _unquoteLine(String line) {
  var i = 0;
  while (i < line.length) {
    while (i < line.length && (line[i] == ' ' || line[i] == '\t')) {
      i++;
    }
    if (i < line.length && line[i] == '>') {
      i++;
      if (i < line.length && line[i] == ' ') i++;
      continue;
    }
    break;
  }
  return line.substring(i);
}

int _codeSpanEnd(String source, int openIndex) {
  var run = 0;
  while (openIndex + run < source.length &&
      source.codeUnitAt(openIndex + run) == 0x60) {
    run++;
  }
  var i = openIndex + run;
  while (i < source.length) {
    if (source.codeUnitAt(i) == 0x0A &&
        i + 1 < source.length &&
        source.codeUnitAt(i + 1) == 0x0A) {
      return -1;
    }
    if (source.codeUnitAt(i) == 0x60) {
      var closeRun = 0;
      while (i + closeRun < source.length &&
          source.codeUnitAt(i + closeRun) == 0x60) {
        closeRun++;
      }
      if (closeRun == run) return i + closeRun;
      i += closeRun;
      continue;
    }
    i++;
  }
  return -1;
}

bool _crossesFence(String body) {
  if (!body.contains('\n')) return false;
  for (final line in body.split('\n').skip(1)) {
    if (_fenceAt(_unquoteLine(line)) != null) return true;
  }
  return false;
}

String _rewriteClosedBlockDollarMath(String source) {
  if (!source.contains(r'$$')) return source;
  final out = StringBuffer();
  final n = source.length;
  var i = 0;
  var lineStart = true;
  ({String marker, int count})? fence;
  while (i < n) {
    if (lineStart) {
      final lineEnd = source.indexOf('\n', i);
      final end = lineEnd == -1 ? n : lineEnd;
      final line = source.substring(i, end);
      final unquoted = _unquoteLine(line);
      final opens = fence == null ? _fenceAt(unquoted) : null;
      if (fence != null || opens != null) {
        if (fence != null && _closesFence(unquoted, fence)) {
          fence = null;
        } else if (opens != null) {
          fence = opens;
        }
        out.write(line);
        if (lineEnd != -1) out.write('\n');
        i = lineEnd == -1 ? n : lineEnd + 1;
        continue;
      }
      lineStart = false;
    }
    final c = source.codeUnitAt(i);
    if (c == 0x0A) {
      out.writeCharCode(c);
      i++;
      lineStart = true;
      continue;
    }
    if (c == 0x60) {
      final end = _codeSpanEnd(source, i);
      final next = end != -1 ? end : i + 1;
      out.write(source.substring(i, next));
      i = next;
      continue;
    }
    if (c == 0x5C && i + 1 < n) {
      out.write(source.substring(i, i + 2));
      lineStart = source.codeUnitAt(i + 1) == 0x0A;
      i += 2;
      continue;
    }
    if (c == 0x24 && i + 1 < n && source.codeUnitAt(i + 1) == 0x24) {
      var end = source.indexOf(r'$$', i + 2);
      while (end > 0 && source.codeUnitAt(end - 1) == 0x5C) {
        end = source.indexOf(r'$$', end + 1);
      }
      if (end != -1 && !_crossesFence(source.substring(i + 2, end))) {
        out
          ..write(r'\[')
          ..write(source.substring(i + 2, end))
          ..write(r'\]');
        i = end + 2;
        continue;
      }
      out.write(r'$$');
      i += 2;
      continue;
    }
    out.writeCharCode(c);
    i++;
  }
  return out.toString();
}

int? _partialFenceOpener(String segment) {
  final lineStart = segment.lastIndexOf('\n') + 1;
  final line = segment.substring(lineStart);
  if (_fenceAt(_unquoteLine(line)) == null) return null;
  final before = lineStart == 0 ? '' : segment.substring(0, lineStart - 1);
  if (before.isNotEmpty && _scanFences(before).hasOpen) return null;
  return lineStart;
}

({bool hasOpen, int afterLastClose}) _scanFences(String segment) {
  ({String marker, int count})? open;
  var after = 0;
  var offset = 0;
  for (final line in segment.split('\n')) {
    final lineEnd = offset + line.length;
    final unquoted = _unquoteLine(line);
    if (open != null) {
      if (_closesFence(unquoted, open)) {
        open = null;
        after = lineEnd < segment.length ? lineEnd + 1 : segment.length;
      }
    } else {
      open = _fenceAt(unquoted);
    }
    offset = lineEnd + 1;
  }
  return (hasOpen: open != null, afterLastClose: after);
}

int? _partialTableHeaderStart(String segment) {
  final lines = segment.split('\n');
  final n = lines.length;
  if (n >= 1 && lines.last.trimLeft().startsWith('|')) {
    if (n == 1) return 0;
    final prev = lines[n - 2];
    if (!prev.trimLeft().startsWith('|')) {
      var offset = 0;
      for (var i = 0; i < n - 1; i++) {
        offset += lines[i].length + 1;
      }
      return offset;
    }
    if (n == 2 && _partialTableSeparator.hasMatch(lines[1].trim())) {
      return 0;
    }
  }
  if (n >= 2 &&
      lines.last.isEmpty &&
      lines[n - 2].trimLeft().startsWith('|') &&
      (n == 2 || !lines[n - 3].trimLeft().startsWith('|'))) {
    var offset = 0;
    for (var i = 0; i < n - 2; i++) {
      offset += lines[i].length + 1;
    }
    return offset;
  }
  return null;
}

final RegExp _fenceRun = RegExp(r'^\s*(`+|~+)$');
final RegExp _partialTableSeparator = RegExp(r'^\|[\s|:\-]*$');
final RegExp _partialEnvironment = RegExp(r'\\(?:begin|end)\{[^}]*$');
final RegExp _partialCommand = RegExp(r'\\[a-zA-Z]*$');
final RegExp _partialDollarCloser = RegExp(r'(?<!\\)\$$');

({int start, String completed})? _completeOpenMath(
  String source, {
  required bool dollarsAreMath,
}) {
  final n = source.length;
  var i = 0;
  while (i < n) {
    final c = source.codeUnitAt(i);
    if (c == 0x60) {
      final end = _codeSpanEnd(source, i);
      if (end == -1) return null;
      i = end;
      continue;
    }
    if (c == 0x5C && i + 1 < n) {
      final next = source.codeUnitAt(i + 1);
      if (next == 0x28 || next == 0x5B) {
        final closer = next == 0x28 ? r'\)' : r'\]';
        final end = source.indexOf(closer, i + 2);
        if (end == -1) {
          return _buildOpenMath(
            source,
            i,
            i + 2,
            source.substring(i, i + 2),
            closer,
          );
        }
        i = end + 2;
        continue;
      }
      i += 2;
      continue;
    }
    if (dollarsAreMath && c == 0x24) {
      if (i + 1 < n && source.codeUnitAt(i + 1) == 0x24) {
        final end = source.indexOf(r'$$', i + 2);
        if (end == -1) {
          return _buildOpenMath(
            source,
            i,
            i + 2,
            r'\[',
            r'\]',
            dollarBlock: true,
          );
        }
        i = end + 2;
        continue;
      }
      final lineEnd = source.indexOf('\n', i + 1);
      final searchEnd = lineEnd == -1 ? n : lineEnd;
      var close = -1;
      for (var k = i + 1; k < searchEnd; k++) {
        if (source.codeUnitAt(k) == 0x5C) {
          k++;
          continue;
        }
        if (source.codeUnitAt(k) == 0x24) {
          close = k;
          break;
        }
      }
      if (close != -1) {
        i = close + 1;
        continue;
      }
      final next = i + 1 < n ? source.codeUnitAt(i + 1) : -1;
      final isDigitPrice =
          (next >= 0x30 && next <= 0x39) ||
          (i > 0 &&
              source.codeUnitAt(i - 1) >= 0x30 &&
              source.codeUnitAt(i - 1) <= 0x39);
      if (lineEnd == -1 && next != -1 && next != 0x20 && !isDigitPrice) {
        return _buildOpenMath(source, i, i + 1, r'\(', r'\)');
      }
      i++;
      continue;
    }
    i++;
  }
  return null;
}

({int start, String completed})? _buildOpenMath(
  String source,
  int start,
  int bodyStart,
  String opener,
  String closer, {
  bool dollarBlock = false,
}) {
  var body = source
      .substring(bodyStart)
      .replaceFirst(_partialEnvironment, '')
      .replaceFirst(_partialCommand, '');
  if (dollarBlock && _partialDollarCloser.hasMatch(body)) {
    body = body.substring(0, body.length - 1);
  }
  if (body.trim().isEmpty) return null;
  return (start: start, completed: '$opener$body $closer');
}
