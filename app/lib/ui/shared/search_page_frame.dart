import 'package:flutter/widgets.dart';

import 'failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_segmented.dart';
import 'workspace_widgets.dart';
import '../design/zhixin_header.dart';

enum SearchRange {
  all('全部'),
  records('记录'),
  plan('安排'),
  memory('记忆');

  const SearchRange(this.label);
  final String label;
}

/// 同一路由内切换范围时保留输入、光标和键盘状态。
class SearchInput {
  SearchInput({String? text, this.select})
    : controller = TextEditingController(text: text);
  final ValueChanged<SearchRange>? select;
  final TextEditingController controller;
  final focus = FocusNode();
  final fieldKey = GlobalKey();

  void dispose() {
    controller.dispose();
    focus.dispose();
  }
}

typedef SearchPreview = ({String query, SearchRange range, VoidCallback open});
const searchPreviewSize = 3;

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
    this.actions = const [],
    this.controls,
    this.busy = false,
    this.banner,
  });

  final SearchRange range;

  /// 标题栏右侧的动作，例如安排查找的筛选入口。
  final List<Widget> actions;

  /// 搜索框的标识；用例按它定位输入框，三页各自保留原来的键。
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

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: scroll,
      header: ZhixinHeader(
        title: const Text('搜索'),
        showBack: true,
        actions: actions,
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          // 附加控件、进度线与整条说明都按页面宽度排，逐行左对齐；搜索框与结果区
          // 本来就占满一行，横向拉伸不会改变它们的位置。
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: theme.space.pageInsets(
                top: theme.space.sm,
                bottom: theme.space.xs,
              ),
              child: KeyedSubtree(
                key: searchFieldKey,
                child: ZhixinSearchField(
                  key: input.fieldKey,
                  controller: input.controller,
                  focusNode: input.focus,
                  hint: hint,
                  onChanged: onChanged,
                  onSubmitted: onSubmitted,
                  onCleared: onCleared,
                ),
              ),
            ),
            if (input.select case final select?)
              Padding(
                padding: theme.space.pageInsets(bottom: theme.space.xs),
                child: ZhixinSegmented<SearchRange>(
                  segments: [
                    for (final range in SearchRange.values)
                      ZhixinSegment(value: range, label: range.label),
                  ],
                  selected: range,
                  onChanged: select,
                ),
              ),
            // 条件行与“按意思找”的状态行随筛选出现，按高度展开，结果区不整块下沉。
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
            if (busy) const BusyLine(),
            ?banner,
            Expanded(child: results),
          ],
        ),
      ),
    );
  }
}

/// 一次查找失败时的说明：首查与翻页两种说法、诊断类型与保留范围只在这里拼。
///
/// 三页原先各写一份同样的判断，只有入口名称、诊断前缀与保留对象不同：[action]
/// 是首查没有完成的那一步，[kind] 是首查写进诊断记录的类型，翻页时换成
/// `[kind]_page`；[kept] 说明屏幕上已经有的内容没有改动。[next] 只用于首查，
/// 翻页固定为再点一次“加载更多结果”。
String describeSearchFailure(
  BuildContext context,
  Object error,
  StackTrace stack, {
  required String action,
  required String kind,
  required String kept,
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
