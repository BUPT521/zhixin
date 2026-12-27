import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_chip.dart';
import 'workspace_widgets.dart';

enum SearchRange {
  all('全部'),
  discussions('讨论'),
  materials('材料'),
  questions('题目'),
  memory('记忆');

  const SearchRange(this.label);
  final String label;
}

/// 同一路由内切换范围时保留输入、光标和键盘状态。
class SearchInput {
  SearchInput({String? text, this.select, this.onStartQuestion})
    : controller = TextEditingController(text: text);
  final ValueChanged<SearchRange>? select;
  final VoidCallback? onStartQuestion;
  final TextEditingController controller;
  final focus = FocusNode();
  final fieldKey = GlobalKey();

  /// 只在首次进入查找页时聚焦。若过渡期间已打开筛选，键盘不应盖住面板。
  void focusOnEntry(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final route = ModalRoute.of(context);
      focusSearchAfterTransition(
        context,
        focus,
        skip: () => route?.isCurrent == false,
      );
    });
  }

  void dispose() {
    controller.dispose();
    focus.dispose();
  }
}

/// “全部”页监听的一组预览状态；各组查询落定之后更新，用来决定总空态与“查看全部”。
///
/// 状态可能在组件树构建过程中由查询同步更新，通知统一放到微任务里发，避免在
/// 构建阶段触发父级重建。
class SearchPreviewStatus extends ChangeNotifier {
  bool _settled = false;
  bool _failed = false;
  int _count = 0;
  bool _hasMore = false;
  bool _disposed = false;
  bool _notifyScheduled = false;

  bool get settled => _settled;
  bool get failed => _failed;
  int get count => _count;
  bool get hasMore => _hasMore;

  void update({
    required bool settled,
    required bool failed,
    required int count,
    required bool hasMore,
  }) {
    if (_settled == settled &&
        _failed == failed &&
        _count == count &&
        _hasMore == hasMore) {
      return;
    }
    _settled = settled;
    _failed = failed;
    _count = count;
    _hasMore = hasMore;
    _scheduleNotify();
  }

  void reset() {
    if (!_settled && !_failed && _count == 0 && !_hasMore) return;
    _settled = false;
    _failed = false;
    _count = 0;
    _hasMore = false;
    _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_disposed || _notifyScheduled) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// 一个范围在“全部”里的预览：查询词、去向与该组的落定状态。
class SearchPreview {
  const SearchPreview({
    required this.query,
    required this.range,
    required this.open,
    required this.status,
  });

  final String query;
  final SearchRange range;
  final VoidCallback open;
  final SearchPreviewStatus status;
}

/// 每组最多先显示三条；全部页按这个条数切预览。
const int searchPreviewSize = 3;

class SearchPageFrame extends StatelessWidget {
  const SearchPageFrame({
    super.key,
    required this.range,
    required this.searchFieldKey,
    required this.input,
    required this.hint,
    required this.onChanged,
    required this.onSubmitted,
    required this.onCleared,
    required this.scroll,
    required this.results,
    this.filters = const [],
    this.controls,
    this.busy = false,
    this.banner,
    this.onCancel,
  });

  final SearchRange range;

  /// 当前范围特有的筛选胶囊，排在范围胶囊下面一行；为空时不留这一行。
  final List<Widget> filters;

  /// 搜索框的标识；用例按它定位输入框，各范围各自保留自己的键。
  final Key searchFieldKey;

  final SearchInput input;

  /// 输入框里的提示：各页说明自己找得到什么。
  final String hint;

  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;

  /// 结果列表的滚动控制器，交给 [DetailScaffold] 接 iOS 状态栏回顶。
  final ScrollController scroll;

  /// 搜索框下面的附加控件，例如开发者模式里的“按意思找”；为空时不留这一行。
  final Widget? controls;

  /// 已经有一页结果、正在按新条件重读时画一条进度线；首查由结果区的骨架占位。
  final bool busy;

  /// 附加控件与结果区之间的整条说明，例如记录页“已加入几条来源”；边距由页面排。
  final Widget? banner;

  /// 结果区：通常是 `SearchResultsView`，也可以是整屏空态。
  final Widget results;

  /// “取消”：默认退回上一页，和顶栏的退场动作一致。
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: scroll,
      header: _SearchTopBar(
        searchFieldKey: searchFieldKey,
        input: input,
        hint: hint,
        onChanged: onChanged,
        onSubmitted: onSubmitted,
        onCleared: onCleared,
        onCancel: onCancel ?? () => Navigator.maybePop(context),
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (input.select case final select?)
              _RangeBar(range: range, onSelect: select),
            if (filters.isNotEmpty) ZhixinChipBar(children: filters),
            // “按意思找”与它的状态行随查询出现，按高度展开，结果区不整块下沉。
            ExpandReveal(
              visible: controls != null,
              animateOnInit: true,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.page,
                  theme.space.xs,
                  theme.space.page,
                  0,
                ),
                child: controls ?? const SizedBox.shrink(),
              ),
            ),
            BusyLine(visible: busy),
            ?banner,
            Expanded(child: results),
          ],
        ),
      ),
    );
  }
}

/// 搜索页顶栏：搜索框加“取消”，不再摆页标题与返回箭头。
///
/// 顶栏至少高 56。放大系统字号时，输入框和取消按钮按实际行高撑开顶栏。
class _SearchTopBar extends StatelessWidget {
  const _SearchTopBar({
    required this.searchFieldKey,
    required this.input,
    required this.hint,
    required this.onChanged,
    required this.onSubmitted,
    required this.onCleared,
    required this.onCancel,
  });

  final Key searchFieldKey;
  final SearchInput input;
  final String hint;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 输入法的选区与光标变化也会通知输入框。文字没变时保留已读位置与当前结果。
    var lastText = input.controller.text;
    return SafeArea(
      bottom: false,
      child: PageWidth(
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 56),
          child: Padding(
            padding: EdgeInsets.only(
              left: theme.space.page,
              right: theme.space.page - 8,
            ),
            child: Row(
              children: [
                Expanded(
                  child: KeyedSubtree(
                    key: searchFieldKey,
                    child: ZhixinSearchField(
                      key: input.fieldKey,
                      controller: input.controller,
                      focusNode: input.focus,
                      hint: hint,
                      onChanged: (text) {
                        if (text == lastText) return;
                        lastText = text;
                        onChanged(text);
                      },
                      onSubmitted: onSubmitted,
                      onCleared: onCleared,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                forui.FButton(
                  key: const ValueKey('search-cancel'),
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onCancel,
                  style: forui.FButtonStyleDelta.delta(
                    decoration: .delta([
                      .all(const forui.DecorationDelta.value(BoxDecoration())),
                    ]),
                    contentStyle: .delta(
                      padding: const .value(
                        EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                      ),
                      textStyle: .delta([
                        .all(
                          forui.TextStyleDelta.value(
                            theme.text.control.copyWith(
                              fontWeight: FontWeight.w500,
                              color: theme.colors.primary,
                            ),
                          ),
                        ),
                      ]),
                    ),
                  ),
                  child: const Text('取消'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 范围胶囊条：全部、讨论、材料、题目、记忆，横向可滑。
class _RangeBar extends StatelessWidget {
  const _RangeBar({required this.range, required this.onSelect});

  final SearchRange range;
  final ValueChanged<SearchRange> onSelect;

  @override
  Widget build(BuildContext context) => ZhixinChipBar(
    children: [
      for (final item in SearchRange.values)
        ZhixinChip(
          key: ValueKey('search-range-${item.name}'),
          label: item.label,
          selected: item == range,
          exclusive: true,
          onPressed: () {
            if (item != range) onSelect(item);
          },
        ),
    ],
  );
}

const searchFailureText = '查找失败，请重试。';
const searchPageFailureText = '加载下一页失败，已保留当前结果。';

/// 一次查找失败时的说明：首查与翻页两种说法、诊断类型与保留范围只在这里拼。
///
/// 三页原先各写一份同样的判断，只有入口名称、诊断前缀与保留对象不同：[action]
/// 是首查没有完成的那一步，[kind] 是首查写进诊断记录的类型，翻页时换成
/// `[kind]_page`；[kept] 说明屏幕上已经有的内容没有改动。[next] 只用于首查，
/// 翻页失败时在列表末尾重试同一页。
String describeSearchFailure(
  BuildContext context,
  Object error,
  StackTrace stack, {
  required String action,
  required String kind,
  String? kept,
  String? next = retryNext,
  bool loadingMore = false,
}) => describeFailure(
  context,
  error,
  stack,
  action: loadingMore ? '继续读取查找结果' : action,
  kind: loadingMore ? '${kind}_page' : kind,
  kept: kept,
  next: loadingMore ? retryLoadMore : next,
);
