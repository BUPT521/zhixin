import 'package:flutter/widgets.dart';

import '../../domain/models/chat_message.dart';
import '../../domain/rules/discussion_search.dart';

/// 讨论页的会话内查找：查询、命中、当前一处与读取整条讨论的状态。
///
/// 首次输入时请求完整讨论，后续输入复用相同的订阅。消息与命中共用同一份
/// 当前正文，关闭或清空查询时由讨论页恢复原来的读取范围。
class DiscussionSearch {
  DiscussionSearch({
    required this.input,
    required this.focus,
    required this.onChanged,
    required this.onReveal,
    required this.isMounted,
  }) {
    input.addListener(_onTextChanged);
  }

  final TextEditingController input;
  final FocusNode focus;

  /// 状态变了让页面重建。
  final VoidCallback onChanged;

  /// 跳到当前命中；滚动与定位由页面做。
  final VoidCallback onReveal;

  final bool Function() isMounted;

  String _lastText = '';
  bool _requireBoundary = false;

  bool open = false;
  bool loading = false;
  bool ready = false;
  String? failure;
  bool get needsHistory => open && (loading || ready);

  /// 整条讨论的消息快照；查找覆盖已经翻到与没有翻到的全部消息。
  List<ChatMessage> allMessages = const [];
  List<ChatMessage> hits = const [];

  /// 当前是第几处，从 0 起；没有命中时为 -1。
  int index = -1;

  /// 关闭手动查找时恢复打开前的滚动位置。
  double savedOffset = 0;

  /// 查找命中的当前一条；查找关闭或没有命中时为空。
  String? get highlightedId =>
      !open || index < 0 || index >= hits.length ? null : hits[index].id;

  MessageHighlight? get highlightedPhrase => highlightedId == null
      ? null
      : (text: input.text.trim(), requireBoundary: _requireBoundary);

  /// 从学习库点开原话时，沿用查找词和被点中的消息，保留键盘收起的状态。
  /// 读取期间可能发生同步或删除，若只剩一处原话，直接定位即可。
  void openAt(List<ChatMessage> messages, String query, String messageId) {
    if (open) return;
    final matches = searchDiscussionMessages(
      messages,
      query,
      requireBoundary: true,
    );
    final selected = matches.indexWhere((message) => message.id == messageId);
    if (selected < 0 || matches.length < 2) return;
    _clearHits();
    input.text = query;
    _lastText = query;
    _requireBoundary = true;
    allMessages = messages;
    hits = matches;
    index = selected;
    ready = true;
    open = true;
    onChanged();
  }

  /// 用户没有切换位置时，新到的消息不应改变他正在读的那一句。
  void refresh(List<ChatMessage> messages) {
    if (!needsHistory) return;
    final selected = highlightedId;
    ready = true;
    loading = false;
    failure = null;
    allMessages = messages;
    hits = searchDiscussionMessages(
      messages,
      input.text,
      requireBoundary: _requireBoundary,
    );
    index = hits.indexWhere((message) => message.id == selected);
    if (index < 0 && hits.isNotEmpty) index = 0;
    onChanged();
    if (highlightedId != null && selected != highlightedId) onReveal();
  }

  /// 打开查找条时只记录位置，输入后才读取整条讨论。
  void openBar({required double offset}) {
    if (open) return;
    savedOffset = offset;
    input.clear();
    open = true;
    _clearHits();
    onChanged();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (isMounted() && open) focus.requestFocus();
    });
  }

  /// 关闭查找并返回打开前的滚动位置。
  double close() {
    if (!open) return savedOffset;
    focus.unfocus();
    open = false;
    _clearHits();
    onChanged();
    input.clear();
    return savedOffset;
  }

  void _clearHits() {
    _lastText = '';
    _requireBoundary = false;
    loading = false;
    ready = false;
    failure = null;
    allMessages = const [];
    hits = const [];
    index = -1;
  }

  void _onTextChanged() {
    // 编辑器移动光标、调整选区也会通知，保留用户当前选中的命中。
    if (!open || input.text == _lastText) return;
    run(input.text);
  }

  void retry() {
    if (!isMounted() || !open) return;
    run(input.text);
  }

  void fail(String message) {
    if (!needsHistory) return;
    _clearHits();
    _lastText = input.text;
    failure = message;
    onChanged();
  }

  /// 订阅返回之前只更新输入，返回之后再按最后的查询定位。
  void run(String text) {
    if (!open) return;
    final query = text.trim();
    final previous = _lastText.trim();
    _lastText = text;
    if (query.isEmpty) {
      _clearHits();
      onChanged();
      return;
    }
    if (ready && query == previous) {
      // 键盘提交时输入框已经查过一次，回到正在看的原话。
      if (hits.isNotEmpty) onReveal();
      return;
    }
    // 手动查找加字时，新结果一定在旧结果里。从学习库带入的原词要求
    // 词边界，第一次改词后要重新查全部消息，不能漏掉原来不符的长词。
    final narrow =
        ready &&
        !_requireBoundary &&
        previous.isNotEmpty &&
        query.toLowerCase().contains(previous.toLowerCase());
    _requireBoundary = false;
    if (!ready) {
      loading = true;
      failure = null;
      onChanged();
      return;
    }
    final selected = narrow ? highlightedId : null;
    final result = searchDiscussionMessages(narrow ? hits : allMessages, query);
    if (!isMounted()) return;
    hits = result;
    index = selected == null ? -1 : result.indexWhere((m) => m.id == selected);
    if (index < 0 && result.isNotEmpty) index = 0;
    loading = false;
    failure = null;
    onChanged();
    if (result.isNotEmpty) onReveal();
  }

  /// 上一处与下一处循环跳转；每次只让当前这一条带高亮。
  void step(int delta) {
    if (hits.isEmpty) return;
    index = (index + delta) % hits.length;
    onChanged();
    onReveal();
  }

  void dispose() {
    input.removeListener(_onTextChanged);
    input.dispose();
    focus.dispose();
  }
}
