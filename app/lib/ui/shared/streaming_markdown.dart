import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'package:flutter/gestures.dart' show GestureRecognizer;
import 'package:flutter/scheduler.dart' show SchedulerBinding, Ticker;
import 'package:flutter/widgets.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:material_ui/material_ui.dart'
    show Material, MaterialType, Theme, ThemeData;

import '../../domain/rules/markdown_fence.dart';
import 'streaming_reply.dart';

/// 流式正文的可观测计数，供界面用例断言重算范围时读取。
///
/// 解析、渲染与字符计数按实际发生的调用累加；逐段准备与复用按段累加；逐帧
/// 通知按段帧通知器的自增次数累加。用例在操作前 [reset]，之后读增量。
@visibleForTesting
final StreamingMarkdownDiagnostics streamingMarkdownDiagnostics =
    StreamingMarkdownDiagnostics();

/// [streamingMarkdownDiagnostics] 的计数集合，口径见各字段注释。
@visibleForTesting
class StreamingMarkdownDiagnostics {
  /// `Plusparse.parse` 的实际调用次数；复用的解析文档不计。
  int parses = 0;

  /// `PlusparseRenderer.renderDocument` 的实际调用次数；复用的 span 不计。
  int renders = 0;

  /// `countRevealCharacters` 的实际调用次数；命中字符计数缓存不计。
  int countsComputed = 0;

  /// 逐段对账循环中检查的段数，从第一个变化或失效的段到末尾。
  int segmentsPrepared = 0;

  /// 直接沿用的稳定前缀段数，未进入逐段对账循环。
  int segmentsReused = 0;

  /// 逐帧通知中自增段帧通知器的总次数。
  int frameNotifications = 0;

  /// 逐帧通知中每个段下标被通知的次数。
  final Map<int, int> notificationsBySegment = <int, int>{};

  /// 命中跨组件共享解析缓存、没有重新解析的段数。
  int sharedDocumentHits = 0;

  /// 清零全部计数并清空共享解析缓存，开始一次新的观测；否则前一个用例留下的
  /// 解析结果会让本次的解析次数偏少。
  void reset() {
    parses = 0;
    renders = 0;
    countsComputed = 0;
    segmentsPrepared = 0;
    segmentsReused = 0;
    frameNotifications = 0;
    sharedDocumentHits = 0;
    notificationsBySegment.clear();
    _SharedMarkdownCache.clear();
  }
}

/// 跨组件共享的分段与解析结果。
///
/// 讨论列表里的消息滑出缓存区就会销毁状态，滑回来要重新分段、重新解析；同一条
/// 回答在流式结束交给正式消息时也是同一份正文。解析文档只取决于段原文、美元
/// 公式开关、HTML 策略与块级扩展规则，没有查过链接或脚注定义的段与定义无关，
/// 可以按原文共享。渲染出的 span 里可能带控制器与全局键，不共享。
class _SharedMarkdownCache {
  static const int _documentLimit = 512;
  static const int _splitLimit = 48;

  static final Map<
    (String, bool, MarkdownHtml, MarkdownBlockRegistry?),
    MdDocument
  >
  _documents = {};
  static final Map<(String, MarkdownHtml, MarkdownBlockRegistry?), List<String>>
  _splits = {};

  static MdDocument? document(
    String segment,
    bool dollars,
    MarkdownHtml html,
    MarkdownBlockRegistry? blockRegistry,
  ) {
    final key = (segment, dollars, html, blockRegistry);
    final hit = _documents.remove(key);
    if (hit != null) _documents[key] = hit;
    return hit;
  }

  static void storeDocument(
    String segment,
    bool dollars,
    MarkdownHtml html,
    MarkdownBlockRegistry? blockRegistry,
    MdDocument document,
  ) {
    final key = (segment, dollars, html, blockRegistry);
    _documents.remove(key);
    _documents[key] = document;
    if (_documents.length > _documentLimit) {
      _documents.remove(_documents.keys.first);
    }
  }

  static List<String> segments(
    String source,
    MarkdownHtml html,
    MarkdownBlockRegistry? blockRegistry,
    List<String> Function() split,
  ) {
    final key = (source, html, blockRegistry);
    final hit = _splits.remove(key);
    if (hit != null) {
      _splits[key] = hit;
      return hit;
    }
    final result = List<String>.unmodifiable(split());
    _splits[key] = result;
    if (_splits.length > _splitLimit) _splits.remove(_splits.keys.first);
    return result;
  }

  static void clear() {
    _documents.clear();
    _splits.clear();
  }
}

/// 渲染依赖的环境样式。
///
/// 主题、默认文字样式、Markdown 主题、文本缩放、粗体与排版方向任一变化时，
/// 已经生成的 span、落定组件与当前渲染结果才作废；解析文档与字符计数不受
/// 这些值影响，可以继续复用。继承依赖里与之无关的变化不会让本状态丢缓存。
class _StyleDependencies {
  const _StyleDependencies({
    required this.theme,
    required this.defaultTextStyle,
    required this.markdownTheme,
    required this.textScaler,
    required this.boldText,
    required this.size,
    required this.directionality,
  });

  final ThemeData theme;
  final TextStyle defaultTextStyle;
  final GptMarkdownThemeData markdownTheme;
  final TextScaler textScaler;
  final bool boldText;
  final Size size;
  final TextDirection? directionality;

  bool sameAs(_StyleDependencies other) =>
      theme == other.theme &&
      defaultTextStyle == other.defaultTextStyle &&
      markdownTheme.isSame(other.markdownTheme) &&
      textScaler == other.textScaler &&
      boldText == other.boldText &&
      size == other.size &&
      directionality == other.directionality;
}

/// 流式 Markdown 正文渲染：按段缓存已落定内容，对中文及中英混排正文做逐字/词组
/// 柔和渐显，并对代码块、表格、公式块与分隔线做平滑展开入场。
///
/// 完成态的回答也用这个组件（[streaming] 为假）：流式收尾时页面在同一位置把
/// [streaming] 改为假，这个状态连同已经排好版的段落原地落定，不再整条重新解析
/// 与排版；两种状态共用同一套 [Plusparse] 解析器与 [GptMarkdownConfig] 配置，
/// 字号、间距与排版完全一致。[animate] 为假（系统开启“减少动态效果”）时直接
/// 走静态展示，不启动任何帧调度。
class StreamingMarkdownBody extends StatefulWidget {
  const StreamingMarkdownBody({
    super.key,
    required this.text,
    required this.config,
    this.useDollarSignsForLatex = true,
    this.fadeDuration = const Duration(milliseconds: 220),
    this.fadeBudget,
    this.streaming = true,
    this.animate = true,
    this.progressive = false,
    this.onFootnoteTap,
  });

  final String text;
  final GptMarkdownConfig config;
  final bool useDollarSignsForLatex;
  final Duration fadeDuration;
  final FadeBudget? fadeBudget;

  /// 点击脚注引用 `[^1]` 时回调脚注编号与正文纯文本；为空时脚注引用只作展示。
  final void Function(int number, String body)? onFootnoteTap;

  /// 正文是否还在生成。为假时按完整正文展示：不暂存未闭合的标记，不补全
  /// 公式，不逐字渐显，也不分批淡入。
  final bool streaming;

  /// 是否播放逐字渐显、整段淡入与块级入场；为假时每次更新直接落定。
  final bool animate;

  /// 完成态的长回答第一次挂载时，先排最后几段，再逐帧向上补齐前面的段。
  ///
  /// 只适合挂载在倒序列表远离读者一侧的消息：这类条目以底边为锚，向上长高
  /// 不会推动屏幕里已有的内容，读者从下往上读，最先看到的正是最后几段。挂载
  /// 之后再改这个值没有作用。
  final bool progressive;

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
  final List<Widget?> _settledViews = [];

  MarkdownDefinitions _definitions = MarkdownDefinitions.empty;
  final Map<int, String> _footnoteBodies = {};
  List<String> _segments = const [];
  final List<List<InlineSpan>> _rendered = [];
  final List<int> _starts = [];
  final List<int> _counts = [];
  final List<bool> _atomic = [];
  final List<bool> _fadeTogether = [];
  final Map<int, _FadeOpacityAnimation> _fadeAnimations = {};
  final Set<int> _wrappedInFade = {};
  final _RevealStyleCache _revealStyles = _RevealStyleCache();
  Duration? _burstStart;
  int? _batchCallback;
  int _total = 0;
  bool _prepared = false;

  /// 上一次规范化后的原文与 UTF-16 检查结果，追加时据此只检查新增文本。
  String _trimmedSource = '';
  bool _wellFormedReusable = true;

  /// 上次渲染读取的环境样式；只有它变化才需要丢弃样式相关的缓存。
  _StyleDependencies? _styleDependencies;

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

  /// 逐帧向上补齐时，已经放进列里的第一段；其余模式恒为 0。
  int _firstBuilt = 0;
  int? _fillCallback;

  /// 逐帧补齐时每帧最多新排的原文长度；单段超过时仍整段排，不截断表格与公式。
  static const int _fillUnitsPerFrame = 900;

  /// 是否逐字渐显：只有生成中且允许动态效果时才需要时间表与帧调度。
  bool get _reveals => widget.streaming && widget.animate;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = _readStyleDependencies(context);
    final previous = _styleDependencies;
    _styleDependencies = next;
    // 继承依赖里只有主题、默认文字样式、字号与文本缩放、粗体与排版方向会改变
    // 渲染结果；键盘高度、无障碍导航等无关变化只重建组件，缓存保持不动。
    if (previous != null && !previous.sameAs(next)) {
      _invalidateRendering();
    }
  }

  @override
  void didUpdateWidget(covariant StreamingMarkdownBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    final dollarMathChanged =
        widget.useDollarSignsForLatex != oldWidget.useDollarSignsForLatex;
    final modeChanged =
        widget.streaming != oldWidget.streaming ||
        widget.animate != oldWidget.animate;
    if (widget.text != oldWidget.text || dollarMathChanged || modeChanged) {
      _prepared = false;
      _holdRelease?.cancel();
      _holdRelease = null;
      _holdExpired = false;
      // 正文变了就不再逐帧补齐，下一次准备直接排出全部段落。
      _firstBuilt = 0;
    }
    if (modeChanged && !_reveals) {
      // 收尾交给正式消息或系统关闭动态效果：剩余的渐显直接落定。
      _burstStart = null;
      _stamps.snapToEnd(_stamps.knownTotal);
    }
    if (dollarMathChanged) {
      _invalidateParsing();
    }
    final parseConfigChanged =
        oldWidget.config.html != widget.config.html ||
        !mapEquals(oldWidget.config.htmlTags, widget.config.htmlTags) ||
        !listEquals(
          oldWidget.config.inlinePatterns,
          widget.config.inlinePatterns,
        ) ||
        !listEquals(
          oldWidget.config.inlineDirectives,
          widget.config.inlineDirectives,
        ) ||
        !listEquals(
          oldWidget.config.blockComponents,
          widget.config.blockComponents,
        );
    if (parseConfigChanged) {
      _invalidateParsing();
    } else if (!oldWidget.config.isSame(widget.config)) {
      _invalidateRendering();
    }
    if (widget.fadeDuration != oldWidget.fadeDuration) {
      _stamps.fadeSeconds = widget.fadeDuration.inMicroseconds / 1e6;
    }
    // 只有换了完全不同的一条回复时才复位，常规追加与末尾公式闭合延续原进度。
    if (!_looksLikeContinuation(oldWidget.text, widget.text)) {
      _stamps.reset();
      _mountOffset = 0;
      _holdHighWater = 0;
      _burstStart = null;
      _settledViews.clear();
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

  _StyleDependencies _readStyleDependencies(BuildContext context) {
    return _StyleDependencies(
      theme: Theme.of(context),
      defaultTextStyle: DefaultTextStyle.of(context).style,
      markdownTheme: GptMarkdownTheme.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      boldText: MediaQuery.boldTextOf(context),
      size: MediaQuery.sizeOf(context),
      directionality: Directionality.maybeOf(context),
    );
  }

  /// 样式依赖变化：只丢弃 span、落定组件与当前渲染结果，解析文档、定义查找、
  /// 字符计数与语义纯文本这些不随样式变化的内容继续复用。
  void _invalidateRendering() {
    _spans.clear();
    _settled.clear();
    _settledViews.clear();
    _rendered.clear();
    _starts.clear();
    _counts.clear();
    _atomic.clear();
    _fadeTogether.clear();
    _clearFadeAnimations();
    _revealStyles.clear();
    _prepared = false;
  }

  /// 公式与美元符号解析开关变化：解析文档与字符计数也都作废，重新收集定义。
  void _invalidateParsing() {
    _documents.clear();
    _lookups.clear();
    _definitions = MarkdownDefinitions.empty;
    _footnoteBodies.clear();
    _characterCounts.clear();
    _plainText.clear();
    _invalidateRendering();
  }

  @override
  void dispose() {
    if (_batchCallback case final id?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    }
    if (_fillCallback case final id?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
    }
    _holdRelease?.cancel();
    _ticker?.dispose();
    _clearFadeAnimations();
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
    final fadingEnd = _stamps.fadingEnd;
    if (!keepGoing) {
      _stopTicking();
      // 还原正文的语义树。段监听器只更新段内内容，不会重建外层的
      // ExcludeSemantics；若后面没有新分片，读屏会一直跳过这些段。
      setState(() {});
    }

    // 一帧只重建与 [上一帧渐显头, 本帧已开始渐显的位置) 相交的段：该范围之后
    // 的段透明度仍为 0，等渐显头推进到它们再重建，不提前逐帧重排；范围之前
    // 的段已经落定，缓存的稳态组件直接复用。刚在本帧完全落定的段仍落在范围
    // 内，再刷一次让它切回无拆分稳态。
    if (fadingEnd <= fadingStartBefore) return;
    final first = math.max(0, _segmentIndexOf(fadingStartBefore));
    for (var i = first; i < _rendered.length; i++) {
      if (_starts[i] >= fadingEnd) break;
      if (_rendered[i].isEmpty || _atomic[i]) continue;
      if (_fadeTogether[i] && _fadeAnimations[i] != null) {
        final next = Curves.easeOut.transform(_stamps.progressFor(_starts[i]));
        _fadeAnimations[i]!.setValue(next);
        if (next < 1.0) continue;
      }
      _segmentFrames[i].value++;
      streamingMarkdownDiagnostics.frameNotifications += 1;
      streamingMarkdownDiagnostics.notificationsBySegment[i] =
          (streamingMarkdownDiagnostics.notificationsBySegment[i] ?? 0) + 1;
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

  // 缓存的 span 会跨越多次重建，流式收尾后完成态也继续沿用；链接点按转给
  // 当前这一版配置，不让 span 留住早先那一版组件的上下文。
  GptMarkdownConfig get _renderConfig => widget.config.copyWith(
    blocksRenderDirectly: true,
    onLinkTap: widget.config.onLinkTap == null ? null : _onLinkTap,
    inlineLinkBuilder: widget.onFootnoteTap == null ? null : _inlineLink,
  );

  void _onLinkTap(String url, String title) =>
      widget.config.onLinkTap?.call(url, title);

  InlineSpan _inlineLink(LinkBuildDetails details) {
    if (details.url.startsWith(_footnoteSchemePrefix)) {
      final number = int.tryParse(
        details.url.substring(_footnoteSchemePrefix.length),
      );
      if (number != null) {
        final style = details.style;
        final fontSize = (style.fontSize ?? 14) * 0.75;
        return WidgetSpan(
          alignment: PlaceholderAlignment.top,
          child: Semantics(
            label: '脚注 $number',
            button: true,
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => widget.onFootnoteTap?.call(
                number,
                _footnoteBodies[number] ?? '',
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 1.5),
                child: Text(
                  '$number',
                  style: style.copyWith(
                    fontSize: fontSize,
                    color: Theme.of(details.context).colorScheme.primary,
                    decoration: TextDecoration.none,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        );
      }
    }
    return widget.config.inlineLinkBuilder?.call(details) ??
        details.defaultSpan();
  }

  void _prepareDocument(BuildContext context) {
    if (_prepared) {
      if (_rendered.length < _segments.length) _prepareBatch(context);
      return;
    }
    final previousLength = _trimmedSource.length;
    final html = widget.config.markdownHtml;
    final blockRegistry = widget.config.blockRegistry;
    final normalized = _normalizedSource();
    final collectedDefinitions = MarkdownDefinitions.collect(
      normalized,
      blockRegistry: blockRegistry,
      html: html,
    );
    final hasFootnotes =
        normalized.contains('[^') && _hasFootnoteDefinitions(normalized);
    final footnoteNumbers = hasFootnotes
        ? _assignFootnoteNumbers(
            normalized,
            collectedDefinitions,
            useDollarSignsForLatex: widget.useDollarSignsForLatex,
          )
        : const <String, int>{};
    if (footnoteNumbers.isNotEmpty) {
      _collectRawFootnotes(normalized, footnoteNumbers);
    } else if (_footnoteBodies.isNotEmpty) {
      _footnoteBodies.clear();
    }
    final withFootnotes =
        widget.onFootnoteTap != null && footnoteNumbers.isNotEmpty
        ? _rewriteFootnoteRefs(
            normalized,
            footnoteNumbers,
            useDollarSignsForLatex: widget.useDollarSignsForLatex,
          )
        : normalized;
    final source = _maskExtensions(withFootnotes, blockRegistry);
    final previous = _segments;
    // 完成态第一次挂载时按原文取共享的分段结果：同一条消息滑出列表再滑回来，
    // 不用把整篇重新切一遍。
    final rawSegments = !widget.streaming && previous.isEmpty
        ? _SharedMarkdownCache.segments(
            source,
            html,
            blockRegistry,
            () => _segmentCache.update(
              source,
              blockRegistry: blockRegistry,
              html: html,
            ),
          )
        : _segmentCache.update(
            source,
            blockRegistry: blockRegistry,
            html: html,
          );
    final next = widget.streaming
        ? _visibleSegments(source, rawSegments, html)
        : rawSegments;
    final prefix = _commonSegmentPrefix(previous, next);
    final stale = _applyDefinitions(collectedDefinitions);
    _trimCaches(previous, next, prefix);

    // 稳定前缀的段不进入对账：它们的 span、渲染结果、偏移与字符计数已经在位。
    // 定义变化可能让前缀里引用过该定义的段失效，此时从最早失效的段开始重做。
    var reuse = math.min(
      prefix,
      math.min(_rendered.length, math.min(_starts.length, _counts.length)),
    );
    if (stale.isNotEmpty) {
      for (var i = 0; i < reuse; i++) {
        if (stale.contains(next[i])) {
          reuse = i;
          break;
        }
      }
    }
    _segments = next;
    _settledViews.length = reuse;
    _settledViews.length = next.length;
    _rendered.length = reuse;
    _starts.length = reuse;
    _counts.length = reuse;
    _atomic.length = reuse;
    _fadeTogether.length = reuse;
    _fadeAnimations.removeWhere((index, animation) {
      if (index < reuse) return false;
      animation.dispose();
      return true;
    });
    _wrappedInFade.removeWhere((index) => index >= reuse);
    _total = reuse == 0 ? 0 : _starts[reuse - 1] + _counts[reuse - 1];
    streamingMarkdownDiagnostics.segmentsReused += reuse;
    if (_reveals &&
        source.length - previousLength >= 1536 &&
        next.length > reuse + 1) {
      _burstStart ??= SchedulerBinding.instance.currentFrameTimeStamp;
    }
    _prepared = true;
    _prepareBatch(context);
    // 只在第一次挂载时逐帧补齐；流式收尾或正文更新时前面的段已经在屏幕上，
    // 再从末段排起会让它们消失一两帧。
    if (!widget.streaming && widget.progressive && previous.isEmpty) {
      _firstBuilt = _fillStart(next.length);
      _scheduleFill();
    }
  }

  /// 从 [end] 往前数，一帧排得下的第一段；至少包含一段。
  int _fillStart(int end) {
    var units = 0;
    var index = end;
    while (index > 0) {
      final length = _segments[index - 1].length;
      if (index < end && units + length > _fillUnitsPerFrame) break;
      units += length;
      index--;
    }
    return index;
  }

  void _scheduleFill() {
    if (_firstBuilt <= 0 || _fillCallback != null) return;
    _fillCallback = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _fillCallback = null;
      if (!mounted || _firstBuilt <= 0) return;
      setState(() => _firstBuilt = _fillStart(_firstBuilt));
      _scheduleFill();
    });
  }

  // 一次到达的长回答只分段、收集定义一次，后续帧沿用同一份结果。
  // 表格、围栏和公式不从内部截断。连续追加不会推迟截止时间，收尾时
  // 立即排完剩余正文，让末字沿用原有的 220ms 渐显预算。
  void _prepareBatch(BuildContext context) {
    final binding = SchedulerBinding.instance;
    final burst = _burstStart;
    final split =
        burst != null &&
        widget.fadeBudget == null &&
        binding.currentFrameTimeStamp - burst <
            const Duration(milliseconds: 120);
    final first = _rendered.length;
    var units = 0;
    var offset = _total;
    for (var i = first; i < _segments.length; i++) {
      final segment = _segments[i];
      if (split &&
          i > first &&
          (i - first >= 3 || units + segment.length > 512)) {
        break;
      }
      units += segment.length;
      final spans = _spans[(i, segment)] ??= _renderSegment(
        context,
        segment,
        // 生成中的尾段每个分片都不一样，不放进共享缓存，免得挤掉有用的结果。
        share: !widget.streaming || i < _segments.length - 1,
      );
      var count = _characterCounts[(i, segment)];
      if (count == null) {
        count = countRevealCharacters(spans);
        streamingMarkdownDiagnostics.countsComputed += 1;
        _characterCounts[(i, segment)] = count;
      }
      _rendered.add(spans);
      _starts.add(offset);
      _counts.add(count);
      _atomic.add(_isAtomic(spans));
      // 只有整段新到达时才按段淡入，已显示过的尾段继续逐字追加。
      _fadeTogether.add(burst != null && offset >= _stamps.knownTotal);
      offset += count;
      streamingMarkdownDiagnostics.segmentsPrepared += 1;
    }
    _total = offset;
    while (_segmentFrames.length < _rendered.length) {
      _segmentFrames.add(ValueNotifier<int>(0));
    }
    while (_segmentFrames.length > _rendered.length) {
      _segmentFrames.removeLast().dispose();
    }
    final pending = _rendered.length < _segments.length;
    if (_snapPending) {
      _snapPending = pending;
      _mountOffset = _total;
      _stamps.snapToEnd(_total);
    } else if (!_reveals) {
      _stamps.snapToEnd(_total);
    } else {
      _stamps.updateTotal(_total);
    }
    if (pending) {
      _batchCallback ??= binding.scheduleFrameCallback((_) {
        _batchCallback = null;
        if (mounted && _rendered.length < _segments.length) setState(() {});
      });
    } else {
      _burstStart = null;
    }
  }

  /// 规范化原文：换行与首尾空白之后只对合法 UTF-16 检查做增量复用。
  ///
  /// 追加时若旧文本本身合法且没有留在末尾的半个代理项，新文本就是旧文本加
  /// 后缀，只需检查新增部分；文本被替换或旧文本含孤立代理项时退回整篇检查。
  String _normalizedSource() {
    final trimmed =
        (widget.text.contains('\r')
                ? widget.text.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
                : widget.text)
            .trim();
    // 合法文本直接返回原串，避免每个分片都复制一遍已有的长回答。
    final from = _wellFormedReusable && trimmed.startsWith(_trimmedSource)
        ? _trimmedSource.length
        : 0;
    final wellFormed = _wellFormed(trimmed, from);
    _trimmedSource = trimmed;
    _wellFormedReusable =
        wellFormed == trimmed && !_endsWithHighSurrogate(trimmed);
    // 没有 `$$` 时转换直接返回；定义收集同理在无 `]:` 时只做一次快速扫描，
    // 真正的全量行扫描只在可能含定义时发生，失效范围由 [_applyDefinitions] 限制。
    return widget.useDollarSignsForLatex
        ? _rewriteClosedBlockDollarMath(wellFormed)
        : wellFormed;
  }

  /// 在分段与解析前按顺序屏蔽行内指令与行内扩展模式，同时保护 `$...$` 行内公式
  /// 不被正则误改写。
  String _maskExtensions(String source, MarkdownBlockRegistry? blockRegistry) {
    final directives = widget.config.inlineDirectives;
    final patterns = widget.config.inlinePatterns;
    final hasDirectives = directives != null && directives.isNotEmpty;
    final hasPatterns = patterns != null && patterns.isNotEmpty;
    if (!hasDirectives && !hasPatterns) return source;
    final shieldDollar = widget.useDollarSignsForLatex && source.contains('\$');
    final shielded = shieldDollar ? _shieldInlineDollarMath(source) : null;
    var result = shielded?.text ?? source;
    if (hasDirectives) {
      result = maskInlineDirectives(
        result,
        directives,
        blockRegistry: blockRegistry,
      );
    }
    if (hasPatterns) {
      result = maskInlinePatterns(
        result,
        patterns,
        blockRegistry: blockRegistry,
      );
    }
    if (shielded != null && shielded.entries.isNotEmpty) {
      result = _restoreInlineDollarMath(result, shielded.entries);
    }
    return result;
  }

  static int _commonSegmentPrefix(List<String> previous, List<String> next) {
    final limit = math.min(previous.length, next.length);
    var i = 0;
    while (i < limit && previous[i] == next[i]) {
      i += 1;
    }
    return i;
  }

  /// 文本变化后清掉不再对应的段缓存。追加或只改写旧尾段时只检查尾部几个键；
  /// 整篇被替换、回退或重排导致前缀分叉时再按新段集合全量核对。
  void _trimCaches(List<String> previous, List<String> next, int prefix) {
    if (previous.isEmpty) return;
    if (prefix >= previous.length - 1) {
      for (var i = prefix; i < previous.length; i++) {
        final oldSegment = previous[i];
        if (i < next.length && next[i] == oldSegment) continue;
        _spans.remove((i, oldSegment));
        _characterCounts.remove((i, oldSegment));
        _settled.remove((i, oldSegment));
        _plainText.remove((i, oldSegment));
        if (!next.contains(oldSegment)) {
          _documents.remove(oldSegment);
          _lookups.remove(oldSegment);
        }
      }
      return;
    }
    final live = next.toSet();
    _documents.removeWhere((key, _) => !live.contains(key));
    _lookups.removeWhere((key, _) => !live.contains(key));
    bool removed((int, String) key) =>
        key.$1 >= next.length || next[key.$1] != key.$2;
    _spans.removeWhere((key, _) => removed(key));
    _characterCounts.removeWhere((key, _) => removed(key));
    _settled.removeWhere((key, _) => removed(key));
    _plainText.removeWhere((key, _) => removed(key));
  }

  MdDocument _parseSegment(String segment, {required bool share}) {
    final dollars = widget.useDollarSignsForLatex;
    final html = widget.config.markdownHtml;
    final blockRegistry = widget.config.blockRegistry;
    final shared = _SharedMarkdownCache.document(
      segment,
      dollars,
      html,
      blockRegistry,
    );
    if (shared != null) {
      // 只有没查过任何定义的段才会进共享缓存，查找记录照样是空的。
      _lookups[segment] = <String>{};
      streamingMarkdownDiagnostics.sharedDocumentHits += 1;
      return shared;
    }
    streamingMarkdownDiagnostics.parses += 1;
    final lookups = _lookups[segment] = <String>{};
    final document = Plusparse.parse(
      segment,
      useDollarSignsForLatex: dollars,
      blockRegistry: blockRegistry,
      html: html,
      definitions: _definitions.recording(lookups),
    );
    if (share && lookups.isEmpty) {
      _SharedMarkdownCache.storeDocument(
        segment,
        dollars,
        html,
        blockRegistry,
        document,
      );
    }
    return document;
  }

  /// 直接从规范化源码中提取每个已定义脚注的原始 Markdown 正文，保留加粗、
  /// 链接目标、公式、表格与容器语法，避免 AST 压成纯文本时丢失信息。
  void _collectRawFootnotes(String source, Map<String, int> footnoteNumbers) {
    _footnoteBodies.clear();
    final lines = source.split('\n');
    MarkdownFence? fence;
    var i = 0;
    while (i < lines.length) {
      final line = lines[i];
      final unquoted = _unquoteLine(line);
      final opens = fence == null ? openingFence(unquoted) : null;
      if (fence != null || opens != null) {
        if (fence != null && closesFence(unquoted, fence)) {
          fence = null;
        } else if (opens != null) {
          fence = opens;
        }
        i += 1;
        continue;
      }
      final match = _footnoteDefStart.firstMatch(line);
      if (match == null) {
        i += 1;
        continue;
      }
      final label = match.group(1)!;
      final number = footnoteNumbers[label.toLowerCase()];
      final bodyLines = <String>[match.group(2)!];
      var j = i + 1;
      while (j < lines.length) {
        final next = lines[j];
        if (next.trim().isEmpty) {
          var peek = j + 1;
          while (peek < lines.length && lines[peek].trim().isEmpty) {
            peek += 1;
          }
          if (peek < lines.length && _footnoteIndent.hasMatch(lines[peek])) {
            while (j < peek) {
              bodyLines.add('');
              j += 1;
            }
            continue;
          }
          break;
        }
        final cont = _footnoteIndent.firstMatch(next);
        if (cont == null) break;
        bodyLines.add(next.substring(cont.end));
        j += 1;
      }
      while (bodyLines.isNotEmpty && bodyLines.last.trim().isEmpty) {
        bodyLines.removeLast();
      }
      if (number != null) {
        final body = bodyLines.join('\n').trim();
        if (body.isNotEmpty) _footnoteBodies[number] = body;
      }
      i = j;
    }
  }

  List<InlineSpan> _renderSegment(
    BuildContext context,
    String segment, {
    required bool share,
  }) {
    final document = _documents[segment] ??= _parseSegment(
      segment,
      share: share,
    );
    streamingMarkdownDiagnostics.renders += 1;
    return PlusparseRenderer.renderDocument(context, document, _renderConfig);
  }

  /// 采纳新收集的链接与脚注定义，只让查找过已变化标签的段失效，返回需要重新
  /// 解析与渲染的段来源；没有定义变化时返回空集合。
  Set<String> _applyDefinitions(MarkdownDefinitions definitions) {
    if (definitions == _definitions) return const <String>{};
    final changed = definitions.changedKeys(_definitions);
    _definitions = definitions;
    final stale = <String>{
      for (final entry in _lookups.entries)
        if (entry.value.any(changed.contains)) entry.key,
    };
    if (stale.isEmpty) return stale;
    _documents.removeWhere((key, _) => stale.contains(key));
    _lookups.removeWhere((key, _) => stale.contains(key));
    bool hit((int, String) key) => stale.contains(key.$2);
    _spans.removeWhere((key, _) => hit(key));
    _characterCounts.removeWhere((key, _) => hit(key));
    _settled.removeWhere((key, _) => hit(key));
    _plainText.removeWhere((key, _) => hit(key));
    return stale;
  }

  List<String> _visibleSegments(
    String source,
    List<String> segments,
    MarkdownHtml html,
  ) {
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
          html: html,
        );
    if (!_holdExpired && widget.config.inlinePatterns != null) {
      final highlightHold = _partialHighlightStart(
        last.substring(scanFrom, mathStart),
      );
      if (highlightHold != null && scanFrom + highlightHold < safe) {
        safe = scanFrom + highlightHold;
      }
    }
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

  Widget _segmentView(int index) {
    final settled =
        _atomic[index] ||
        _starts[index] + _counts[index] <= _stamps.settledBelow;
    // 保留整个监听组件，让 Flutter 跳过稳定前缀的 build。渐显中的段仍需
    // 响应收尾预算变化，即使这一帧没有收到新的文字。
    if (settled && _settledViews[index] != null) return _settledViews[index]!;
    final width = _minimumBlockWidth(_documents[_segments[index]]!.children);
    final body = ValueListenableBuilder<int>(
      // 逐帧补齐时新段插在列的前面，按段号配对才不会把后面的段整列重建。
      key: width == 0 ? ValueKey<int>(index) : null,
      valueListenable: _segmentFrames[index],
      builder: (context, _, _) => _buildSegment(context, index),
    );
    final view = width == 0
        ? body
        : LayoutBuilder(
            key: ValueKey<int>(index),
            builder: (context, constraints) {
              if (constraints.maxWidth >= width) return body;
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(width: width, child: body),
              );
            },
          );
    if (settled) _settledViews[index] = view;
    return view;
  }

  // 引用和列表逐层消耗宽度，代码正文的滚动容器无法保护外面的工具栏。
  // 按解析树中最宽的一条缩进路径预留空间，普通段落仍按可用宽度换行。
  double _minimumBlockWidth(List<MdNode> nodes) {
    if (!nodes.any(
      (n) =>
          n is MdBlockQuote ||
          n is MdOrderedList ||
          n is MdUnorderedList ||
          n is MdCheckbox ||
          n is MdRadio ||
          n is MdCodeBlock,
    )) {
      return 0;
    }
    final em = widget.config.style?.fontSize ?? 14;
    final scaler = widget.config.textScaler ?? MediaQuery.textScalerOf(context);
    final scale = em > 0 ? math.max(1.0, scaler.scale(em) / em) : 1.0;
    final theme = GptMarkdownTheme.of(context).styleSheet;
    final sheet = widget.config.styleSheet?.merge(theme) ?? theme;
    final quote = sheet.blockQuote;
    final list = sheet.list;
    final checkbox = sheet.checkbox;
    final code = sheet.codeBlock;
    // 标记两侧都有间距，复选框按 Material 默认触摸区域预留宽度。
    final marker = (checkbox?.size ?? 48) + 2 * (checkbox?.gapAfterBox ?? 5);
    // 代码头的语言标签内边距与图标占 36，复制按钮及间距占 40。
    final header =
        (code?.headerPadding?.horizontal ?? 18) +
        2 * (code?.borderWidth ?? 1) +
        36 +
        40 +
        em;
    // 最内层至少留两个汉字。嵌套块作为 WidgetSpan 随所在段落整体缩放。
    double measure(List<MdNode> blocks, {bool root = false}) {
      var width = 2 * em;
      for (final block in blocks) {
        switch (block) {
          case MdBlockQuote(:final children):
            final inset = block.alert == null
                ? (quote?.padding?.horizontal ?? 0) +
                      (quote?.margin?.horizontal ?? 0)
                : (sheet.alert?.padding?.horizontal ?? 24) +
                      (sheet.alert?.margin?.horizontal ?? 0);
            width = math.max(width, inset + measure(children));
          case MdOrderedList(:final items, :final start):
            for (final item in items) {
              final digits = (item.number ?? start).toString().length;
              width = math.max(
                width,
                (list?.indent ?? 6) +
                    (list?.gapAfterMarker ?? 6) +
                    (digits + 1) * em +
                    measure(item.children),
              );
            }
          case MdUnorderedList(:final items):
            for (final item in items) {
              width = math.max(
                width,
                (list?.indent ?? 7) +
                    (list?.gapAfterMarker ?? 10) +
                    (list?.bulletSize ?? 0.3 * em) +
                    measure(item.children),
              );
            }
          case MdCheckbox() || MdRadio():
            width = math.max(width, marker + 2 * em);
          case MdCodeBlock():
            // 顶层代码头的图标和按钮不随正文字号放大。
            width = math.max(width, root ? header / scale : header);
          default:
            break;
        }
      }
      return width;
    }

    return measure(nodes, root: true) * scale;
  }

  Widget _buildSegment(BuildContext context, int index) {
    final segment = _segments[index];
    final spans = _rendered[index];
    final start = _starts[index];
    final end = start + _counts[index];
    final settledBelow = _stamps.settledBelow;

    final Widget paragraph;
    if (_atomic[index] || _fadeTogether[index] || end <= settledBelow) {
      paragraph = _settled[(index, segment)] ??= RepaintBoundary(
        child: _paragraph(spans),
      );
    } else {
      final textColor =
          widget.config.style?.color ??
          _styleDependencies?.defaultTextStyle.color;
      final fallbackColor = textColor ?? const Color(0xFF111111);
      final revealedSpans = _applyCjkReveal(
        spans: spans,
        settledBelow: settledBelow - start,
        baseOffset: start,
        stamps: _stamps,
        defaultColor: fallbackColor,
        styles: _revealStyles,
      );
      // 渐显结束时保持相同的组件层级，避免公式、代码块和表格被卸载再挂载。
      paragraph = RepaintBoundary(child: _paragraph(revealedSpans));
    }

    if (_fadeTogether[index] && !_atomic[index]) {
      final opacity = Curves.easeOut.transform(_stamps.progressFor(start));
      if (opacity < 1.0) {
        _wrappedInFade.add(index);
        final animation = (_fadeAnimations[index] ??= _FadeOpacityAnimation(
          opacity,
        ))..setValue(opacity);
        return FadeTransition(opacity: animation, child: paragraph);
      }
      final finished = _fadeAnimations.remove(index);
      finished?.dispose();
      if (_wrappedInFade.contains(index)) {
        // 保持 FadeTransition 层级不变，避免淡入完成时整段子树卸载重建。
        return FadeTransition(
          opacity: kAlwaysCompleteAnimation,
          child: paragraph,
        );
      }
    }
    if (!widget.animate || start < _mountOffset || !_atomic[index]) {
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

  void _clearFadeAnimations() {
    for (final animation in _fadeAnimations.values) {
      animation.dispose();
    }
    _fadeAnimations.clear();
    _wrappedInFade.clear();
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

    _stamps.fitToWindow(widget.fadeBudget);
    if (_stamps.hasActiveFade) {
      _startTicking();
    } else {
      _stopTicking();
    }

    final children = <Widget>[
      for (
        var i = math.min(_firstBuilt, _rendered.length);
        i < _rendered.length;
        i++
      )
        if (_rendered[i].isNotEmpty) _segmentView(i),
    ];

    final column = Column(
      mainAxisSize: MainAxisSize.min,
      spacing: gap,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );

    final animating = _stamps.hasActiveFade;
    // 始终读取无障碍导航：它只影响语义标签的暴露方式，不参与渲染缓存，但这样
    // 开关变化时组件会重建，且不会被误当成样式依赖。
    final accessibleNavigation = MediaQuery.accessibleNavigationOf(context);
    final content = Semantics(
      container: animating,
      label: animating && accessibleNavigation ? _semanticsLabel() : null,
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
    for (var i = 0; i < _rendered.length; i++) {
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

/// 轻量单值透明度动画：整段淡入时复用同一个 [FadeTransition] 图层，
/// 不逐帧重建 `Opacity` 节点。
class _FadeOpacityAnimation extends Animation<double>
    with
        AnimationEagerListenerMixin,
        AnimationLocalListenersMixin,
        AnimationLocalStatusListenersMixin {
  _FadeOpacityAnimation(this._value);

  double _value;

  @override
  double get value => _value;

  @override
  AnimationStatus get status =>
      _value >= 1.0 ? AnimationStatus.completed : AnimationStatus.forward;

  void setValue(double next) {
    if (_value == next) return;
    final previousStatus = status;
    _value = next;
    notifyListeners();
    if (status != previousStatus) notifyStatusListeners(status);
  }

  @override
  void dispose() {
    clearListeners();
    clearStatusListeners();
    super.dispose();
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
  int get knownTotal => _knownTotal;
  bool get hasActiveFade => _settledBelow < _knownTotal;

  /// 已开始渐显的字符范围右端：`[settledBelow, fadingEnd)` 内的字符进度在
  /// (0, 1) 之间，其后的字符还没有开始渐显（进度为 0）。
  int get fadingEnd {
    if (fadeSeconds <= 0) return _knownTotal;
    final mask = _ring.length - 1;
    // 追加时按时间递增排定，突发长段无需在每一帧从头扫描。
    var low = _settledBelow;
    var high = _knownTotal;
    while (low < high) {
      final mid = (low + high) >> 1;
      if (_ring[mid & mask] < _clock) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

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

  double _speed = 1;

  void fitToWindow(FadeBudget? budget) {
    _speed = 1;
    if (budget == null || !hasActiveFade) return;
    // 只加快剩余动画的时钟，保留每个字符已显示的进度和相对顺序。
    final last = _ring[(_knownTotal - 1) & (_ring.length - 1)];
    final remaining = Duration(
      microseconds: ((last + fadeSeconds - _clock) * 1e6).ceil(),
    );
    final allowed = budget(remaining);
    if (allowed <= Duration.zero) {
      snapToEnd(_knownTotal);
    } else if (allowed < remaining) {
      _speed = remaining.inMicroseconds / allowed.inMicroseconds;
    }
  }

  bool tick(double dt) {
    _clock += dt * _speed;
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
final _easedLevels = List<double>.generate(
  _progressLevels,
  (level) => Curves.easeOut.transform(level / _progressLevels),
  growable: false,
);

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

class _RevealStyleCache {
  final Map<Color, List<TextStyle?>> _textStyles = {};
  final Map<(InlineCodeStyle, int), InlineCodeStyle> _codeStyles = {};

  TextStyle textStyleFor(Color color, int level) {
    final table = _textStyles.putIfAbsent(
      color,
      () => List<TextStyle?>.filled(_progressLevels, null),
    );
    return table[level] ??= TextStyle(
      color: color.withValues(alpha: color.a * _easedLevels[level]),
    );
  }

  InlineCodeStyle codeStyleFor(InlineCodeStyle style, double progress) {
    if (progress >= 1.0) return style;
    final level = (progress.clamp(0.0, 1.0) * _progressLevels).floor();
    if (level >= _progressLevels) return style;
    return _codeStyles[(style, level)] ??= _buildFadedCodeStyle(style, level);
  }

  InlineCodeStyle _buildFadedCodeStyle(InlineCodeStyle style, int level) {
    final eased = _easedLevels[level];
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

  void clear() {
    _textStyles.clear();
    _codeStyles.clear();
  }
}

List<InlineSpan> _applyCjkReveal({
  required List<InlineSpan> spans,
  required int settledBelow,
  required int baseOffset,
  required _RevealStamps stamps,
  required Color defaultColor,
  required _RevealStyleCache styles,
}) {
  final out = <InlineSpan>[];
  _walkSpans(
    spans: spans,
    out: out,
    cursor: _SpanCursor(),
    settledBelow: settledBelow < 0 ? 0 : settledBelow,
    baseOffset: baseOffset,
    stamps: stamps,
    inheritedColor: defaultColor,
    styles: styles,
  );
  return out;
}

void _walkSpans({
  required List<InlineSpan> spans,
  required List<InlineSpan> out,
  required _SpanCursor cursor,
  required int settledBelow,
  required int baseOffset,
  required _RevealStamps stamps,
  required Color inheritedColor,
  required _RevealStyleCache styles,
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
            baseOffset: baseOffset,
            stamps: stamps,
            inheritedColor: inheritedColor,
            styles: styles,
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
        baseOffset: baseOffset,
        stamps: stamps,
        color: color,
        styles: styles,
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
        baseOffset: baseOffset,
        stamps: stamps,
        inheritedColor: color,
        styles: styles,
      );
    }
    if (pieces.isEmpty) continue;

    out.add(switch (span) {
      CodeTextSpan() => CodeTextSpan.revealing(
        children: pieces,
        codeStyle: styles.codeStyleFor(
          span.codeStyle,
          stamps.progressFor(baseOffset + spanStart),
        ),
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

void _emitTextPieces({
  required String text,
  required List<InlineSpan> out,
  required _SpanCursor cursor,
  required int settledBelow,
  required int baseOffset,
  required _RevealStamps stamps,
  required Color color,
  required _RevealStyleCache styles,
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
    final level = (stamps.progressFor(baseOffset + anchor) * _progressLevels)
        .floor();
    if (level >= _progressLevels) {
      flushPiece(i);
      if (plainFrom < 0) plainFrom = i;
    } else if (pieceFrom >= 0 && level == pieceLevel) {
      // 与前一段落入同一个透明度档位，合并成同一个 TextSpan 降低布局开销。
    } else {
      final delta = styles.textStyleFor(color, level);
      flushPiece(i);
      flushPlain(i);
      pieceFrom = i;
      pieceLevel = level;
      pieceStyle = delta;
    }
    // 后面的字只会更晚开始渐显，同一段剩余的透明文字可一次合并。
    if (level == 0) break;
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

  if (j <= start) {
    return start;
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

bool _endsWithHighSurrogate(String text) =>
    text.isNotEmpty && _isHighSurrogate(text.codeUnitAt(text.length - 1));

String _wellFormed(String text, int from) {
  final n = text.length;
  StringBuffer? out;
  var copied = 0;
  for (var i = from; i < n; i++) {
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
    if (openingFence(_unquoteLine(line)) != null) return true;
  }
  return false;
}

String _rewriteClosedBlockDollarMath(String source) {
  if (!source.contains(r'$$')) return source;
  final out = StringBuffer();
  final n = source.length;
  var i = 0;
  var lineStart = true;
  MarkdownFence? fence;
  while (i < n) {
    if (lineStart) {
      final lineEnd = source.indexOf('\n', i);
      final end = lineEnd == -1 ? n : lineEnd;
      final line = source.substring(i, end);
      final unquoted = _unquoteLine(line);
      final opens = fence == null ? openingFence(unquoted) : null;
      if (fence != null || opens != null) {
        if (fence != null && closesFence(unquoted, fence)) {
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
  if (openingFence(_unquoteLine(line)) == null) return null;
  final before = lineStart == 0 ? '' : segment.substring(0, lineStart - 1);
  if (before.isNotEmpty && _scanFences(before).hasOpen) return null;
  return lineStart;
}

({bool hasOpen, int afterLastClose}) _scanFences(String segment) {
  MarkdownFence? open;
  var after = 0;
  var offset = 0;
  for (final line in segment.split('\n')) {
    final lineEnd = offset + line.length;
    final unquoted = _unquoteLine(line);
    if (open != null) {
      if (closesFence(unquoted, open)) {
        open = null;
        after = lineEnd < segment.length ? lineEnd + 1 : segment.length;
      }
    } else {
      open = openingFence(unquoted);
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

const String _footnoteSchemePrefix = 'zhixin-footnote://';
final RegExp _footnoteRefPattern = RegExp(r'\[\^([^\s\[\]]+)\]');
final RegExp _footnoteDefStart = RegExp(
  r'^\s{0,3}\[\^([^\s\[\]]+)\]:[ \t]?(.*)$',
);
final RegExp _footnoteIndent = RegExp(r'^(?: {2,4}|\t)');

/// 识别段内末尾尚未闭合的 `==` 高亮标记，跳过代码段与 `===` 等号串，
/// 避免流式期间先闪出裸 `==` 再跳成高亮块。
int? _partialHighlightStart(String text) {
  if (!text.contains('==')) return null;
  final n = text.length;
  int? open;
  var i = 0;
  while (i < n) {
    final c = text.codeUnitAt(i);
    if (c == 0x5C /* \ */ && i + 1 < n) {
      i += 2;
      continue;
    }
    if (c == 0x60 /* ` */ ) {
      final close = _codeSpanEnd(text, i);
      if (close != -1) {
        i = close;
        continue;
      }
    }
    if (c == 0x24 /* $ */ &&
        i + 1 < n &&
        text.codeUnitAt(i + 1) != 0x24 &&
        !_isSpace(text.codeUnitAt(i + 1))) {
      var j = i + 1;
      var matched = -1;
      while (j < n && text.codeUnitAt(j) != 0x0A) {
        if (text.codeUnitAt(j) == 0x5C && j + 1 < n) {
          j += 2;
          continue;
        }
        if (text.codeUnitAt(j) == 0x24) {
          if (!_isSpace(text.codeUnitAt(j - 1)) &&
              (j + 1 >= n || text.codeUnitAt(j + 1) != 0x24)) {
            matched = j;
          }
          break;
        }
        j += 1;
      }
      if (matched != -1) {
        i = matched + 1;
        continue;
      }
    }
    if (c == 0x3D /* = */ ) {
      var run = 1;
      while (i + run < n && text.codeUnitAt(i + run) == 0x3D) {
        run += 1;
      }
      if (run == 2) {
        if (open == null) {
          if (i + 2 >= n || !_isSpace(text.codeUnitAt(i + 2))) {
            open = i;
          }
        } else {
          if (i > open + 2 && !_isSpace(text.codeUnitAt(i - 1))) {
            open = null;
          }
        }
      }
      i += run;
      continue;
    }
    if (c == 0x0A /* \n */ ) {
      open = null;
    }
    i += 1;
  }
  return open;
}

bool _hasFootnoteDefinitions(String source) => source.contains(']:');

/// 为文档中全部已定义的 `[^label]`（包括位于自定义 `:::` 容器内的引用）
/// 分配统一编号，优先复用 `MarkdownDefinitions.footnote` 的结果。
Map<String, int> _assignFootnoteNumbers(
  String source,
  MarkdownDefinitions definitions, {
  required bool useDollarSignsForLatex,
}) {
  final numbers = <String, int>{};
  var next = 1;
  final shielded = useDollarSignsForLatex && source.contains('\$')
      ? _shieldInlineDollarMath(source)
      : null;
  final input = shielded?.text ?? source;
  final n = input.length;
  MarkdownFence? fence;
  var atLineStart = true;
  var i = 0;
  while (i < n) {
    if (atLineStart) {
      final lineEnd = input.indexOf('\n', i);
      final end = lineEnd == -1 ? n : lineEnd;
      final line = input.substring(i, end);
      final unquoted = _unquoteLine(line);
      final opens = fence == null ? openingFence(unquoted) : null;
      if (fence != null || opens != null) {
        if (fence != null && closesFence(unquoted, fence)) {
          fence = null;
        } else if (opens != null) {
          fence = opens;
        }
        i = lineEnd == -1 ? n : lineEnd + 1;
        continue;
      }
      atLineStart = false;
    }
    final c = input.codeUnitAt(i);
    if (c == 0x0A /* \n */ ) {
      atLineStart = true;
      i += 1;
      continue;
    }
    if (c == 0x5C /* \ */ && i + 1 < n) {
      i += 2;
      continue;
    }
    if (c == 0x60 /* ` */ ) {
      final close = _codeSpanEnd(input, i);
      if (close != -1) {
        i = close;
        continue;
      }
    }
    if (c == 0x5B /* [ */ && i + 1 < n && input.codeUnitAt(i + 1) == 0x5E) {
      final match = _footnoteRefPattern.matchAsPrefix(input, i);
      if (match != null) {
        final after = match.end;
        final isDefinition = after < n && input.codeUnitAt(after) == 0x3A;
        if (!isDefinition) {
          final label = match.group(1)!;
          final key = label.toLowerCase();
          if (!numbers.containsKey(key) && definitions.definesFootnote(label)) {
            final existing = definitions.footnote(label);
            if (existing != null) {
              numbers[key] = existing;
              if (existing >= next) next = existing + 1;
            } else {
              while (numbers.values.contains(next)) {
                next += 1;
              }
              numbers[key] = next++;
            }
          }
        }
        i = after;
        continue;
      }
    }
    i += 1;
  }
  return numbers;
}

/// 将已定义的 `[^label]` 脚注引用改写为内部链接，交给 `inlineLinkBuilder`
/// 渲染为可点击的上标数字；跳过代码围栏、行内代码、行内公式与脚注定义行本身。
String _rewriteFootnoteRefs(
  String source,
  Map<String, int> footnoteNumbers, {
  required bool useDollarSignsForLatex,
}) {
  final shielded = useDollarSignsForLatex && source.contains('\$')
      ? _shieldInlineDollarMath(source)
      : null;
  final input = shielded?.text ?? source;
  final buffer = StringBuffer();
  final n = input.length;
  MarkdownFence? fence;
  var atLineStart = true;
  var i = 0;

  while (i < n) {
    if (atLineStart) {
      final lineEnd = input.indexOf('\n', i);
      final end = lineEnd == -1 ? n : lineEnd;
      final line = input.substring(i, end);
      final unquoted = _unquoteLine(line);
      final opens = fence == null ? openingFence(unquoted) : null;
      if (fence != null || opens != null) {
        if (fence != null && closesFence(unquoted, fence)) {
          fence = null;
        } else if (opens != null) {
          fence = opens;
        }
        buffer.write(line);
        if (lineEnd != -1) buffer.write('\n');
        i = lineEnd == -1 ? n : lineEnd + 1;
        continue;
      }
      atLineStart = false;
    }
    final c = input.codeUnitAt(i);
    if (c == 0x0A /* \n */ ) {
      buffer.writeCharCode(c);
      atLineStart = true;
      i++;
      continue;
    }
    if (c == 0x5C /* \ */ && i + 1 < n) {
      buffer.write(input.substring(i, i + 2));
      i += 2;
      continue;
    }
    if (c == 0x60 /* ` */ ) {
      final close = _codeSpanEnd(input, i);
      if (close != -1) {
        buffer.write(input.substring(i, close));
        i = close;
        continue;
      }
    }
    if (c == 0x5B /* [ */ && i + 1 < n && input.codeUnitAt(i + 1) == 0x5E) {
      final match = _footnoteRefPattern.matchAsPrefix(input, i);
      if (match != null) {
        final after = match.end;
        final isDefinition = after < n && input.codeUnitAt(after) == 0x3A;
        final label = match.group(1)!;
        final number = isDefinition
            ? null
            : footnoteNumbers[label.toLowerCase()];
        if (number != null) {
          buffer.write('[$number]($_footnoteSchemePrefix$number)');
          i = after;
          continue;
        }
      }
    }
    buffer.writeCharCode(c);
    i++;
  }
  final out = buffer.toString();
  return shielded != null && shielded.entries.isNotEmpty
      ? _restoreInlineDollarMath(out, shielded.entries)
      : out;
}

const String _dollarShieldOpen = '\u{E020}';
const String _dollarShieldClose = '\u{E021}';
final RegExp _dollarShieldPattern = RegExp(
  '$_dollarShieldOpen(\\d+)$_dollarShieldClose',
);

/// 在调用 `maskInlinePatterns` 之前临时替身化闭合的 `$...$` 行内公式，避免
/// `==`、`^`、`~` 等行内扩展正则误改写公式内容。跳过代码围栏与反引号代码段。
({String text, List<String> entries}) _shieldInlineDollarMath(String source) {
  final entries = <String>[];
  final buffer = StringBuffer();
  final n = source.length;
  MarkdownFence? fence;
  var atLineStart = true;
  var i = 0;

  while (i < n) {
    if (atLineStart) {
      final lineEnd = source.indexOf('\n', i);
      final end = lineEnd == -1 ? n : lineEnd;
      final line = source.substring(i, end);
      final unquoted = _unquoteLine(line);
      final opens = fence == null ? openingFence(unquoted) : null;
      if (fence != null || opens != null) {
        if (fence != null && closesFence(unquoted, fence)) {
          fence = null;
        } else if (opens != null) {
          fence = opens;
        }
        buffer.write(line);
        if (lineEnd != -1) buffer.write('\n');
        i = lineEnd == -1 ? n : lineEnd + 1;
        continue;
      }
      atLineStart = false;
    }

    final c = source.codeUnitAt(i);
    if (c == 0x0A /* \n */ ) {
      buffer.writeCharCode(c);
      atLineStart = true;
      i++;
      continue;
    }
    if (c == 0x5C /* \ */ && i + 1 < n) {
      buffer.write(source.substring(i, i + 2));
      i += 2;
      continue;
    }
    if (c == 0x60 /* ` */ ) {
      final close = _codeSpanEnd(source, i);
      if (close != -1) {
        buffer.write(source.substring(i, close));
        i = close;
        continue;
      }
    }
    if (c == 0x24 /* $ */ &&
        (i + 1 >= n || source.codeUnitAt(i + 1) != 0x24) &&
        i + 1 < n &&
        !_isSpace(source.codeUnitAt(i + 1))) {
      var j = i + 1;
      var found = -1;
      while (j < n) {
        final ch = source.codeUnitAt(j);
        if (ch == 0x0A /* \n */ ) break;
        if (ch == 0x5C /* \ */ && j + 1 < n) {
          j += 2;
          continue;
        }
        if (ch == 0x24 /* $ */ ) {
          if (!_isSpace(source.codeUnitAt(j - 1)) &&
              (j + 1 >= n || source.codeUnitAt(j + 1) != 0x24)) {
            found = j;
          }
          break;
        }
        j++;
      }
      if (found != -1) {
        final index = entries.length;
        entries.add(source.substring(i, found + 1));
        buffer
          ..write(_dollarShieldOpen)
          ..write(index)
          ..write(_dollarShieldClose);
        i = found + 1;
        continue;
      }
    }
    buffer.writeCharCode(c);
    i++;
  }
  return (text: buffer.toString(), entries: entries);
}

String _restoreInlineDollarMath(String source, List<String> entries) {
  return source.replaceAllMapped(_dollarShieldPattern, (match) {
    final index = int.tryParse(match.group(1) ?? '');
    if (index == null || index < 0 || index >= entries.length) {
      return match.group(0)!;
    }
    return entries[index];
  });
}
