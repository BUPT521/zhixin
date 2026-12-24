import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import 'failure_feedback.dart';
import '../design/theme.dart';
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
    this.actions = const [],
    this.controls,
    this.busy = false,
    this.banner,
    this.onCancel,
  });

  final SearchRange range;

  /// 范围条右侧的动作，例如各范围的筛选入口。
  final List<Widget> actions;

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
        actions: actions,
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
            _RangeBar(range: range, input: input, actions: actions),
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
/// 顶栏固定 56 高（另加系统状态栏安全区）；[DetailScaffold] 按同一个高度给内容区
/// 留出顶部空间，输入框与结果列表因此不会钻到顶栏下面。
class _SearchTopBar extends StatelessWidget {
  const _SearchTopBar({
    required this.searchFieldKey,
    required this.input,
    required this.hint,
    required this.actions,
    required this.onChanged,
    required this.onSubmitted,
    required this.onCleared,
    required this.onCancel,
  });

  final Key searchFieldKey;
  final SearchInput input;
  final String hint;
  final List<Widget> actions;
  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;
  final VoidCallback onCancel;

  static const double height = 56;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return SafeArea(
      bottom: false,
      child: PageWidth(
        child: SizedBox(
          height: height,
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
                      onChanged: onChanged,
                      onSubmitted: onSubmitted,
                      onCleared: onCleared,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                for (final action in actions)
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: action,
                  ),
                const SizedBox(width: 4),
                forui.FButton(
                  key: const ValueKey('search-cancel'),
                  variant: forui.FButtonVariant.ghost,
                  size: forui.FButtonSizeVariant.sm,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onCancel,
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

/// 范围胶囊条：全部、题目、材料、讨论、记忆，横向可滑。
///
/// 筛选入口放在顶栏搜索框与“取消”之间；单独挂载面板（没有范围胶囊）时仍把
/// 入口排在这一行，供不带查找页的用例使用。
class _RangeBar extends StatelessWidget {
  const _RangeBar({
    required this.range,
    required this.input,
    required this.actions,
  });

  final SearchRange range;
  final SearchInput input;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final select = input.select;
    if (select == null) {
      // 单独挂载面板时没有范围胶囊，筛选入口仍要留在这一行。
      if (actions.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(top: theme.space.xs, bottom: theme.space.xs),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            for (final action in actions)
              Padding(padding: const EdgeInsets.only(left: 4), child: action),
            SizedBox(width: theme.space.page - 8),
          ],
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: theme.space.xs, bottom: theme.space.xs),
      child: Row(
        children: [
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: EdgeInsets.only(
                left: theme.space.page,
                right: theme.space.page - 8,
              ),
              child: Row(
                children: [
                  for (final item in SearchRange.values) ...[
                    if (item != SearchRange.values.first)
                      const SizedBox(width: 8),
                    _RangeChip(
                      range: item,
                      selected: item == range,
                      onPressed: () {
                        if (item != range) select(item);
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 查找范围条右侧的筛选入口：圆形按钮，筛过之后亮主色底与前景色图标。
///
/// 它不在 [ZhixinHeader] 的胶囊里，所以不复用需要 FHeader 祖先的顶栏动作；
/// 尺寸、读屏标签与激活态和顶栏动作一致。
class SearchFilterButton extends StatelessWidget {
  const SearchFilterButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final background = active
        ? theme.colors.primary
        : theme.colors.surfaceContainerHigh;
    final foreground = active
        ? theme.colors.onPrimary
        : theme.colors.onSurfaceVariant;
    return forui.FTappable.static(
      onPress: onPressed,
      behavior: HitTestBehavior.opaque,
      semanticsLabel: tooltip,
      child: AnimatedContainer(
        duration: context.motionOf(theme.motion.fast),
        width: 44,
        height: 44,
        decoration: ShapeDecoration(
          color: background,
          shape: const CircleBorder(),
        ),
        child: Icon(icon, size: 20, color: foreground),
      ),
    );
  }
}

class _RangeChip extends StatelessWidget {
  const _RangeChip({
    required this.range,
    required this.selected,
    required this.onPressed,
  });

  final SearchRange range;
  final bool selected;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    // 选中项与讨论顶栏、专注计时和题目选项同一套选中态：主色浅底配主色文字；
    // 未选中取高一档的中性表面与次要文字。深浅两套外观都从当前主题色派生。
    final background = selected
        ? colors.primarySoft
        : colors.surfaceContainerHigh;
    final foreground = selected ? colors.primary : colors.onSurfaceVariant;
    return forui.FTappable.static(
      key: ValueKey('search-range-${range.name}'),
      selected: selected,
      semanticsInMutuallyExclusiveGroup: true,
      behavior: HitTestBehavior.opaque,
      onPress: onPressed,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: AnimatedContainer(
          duration: context.motionOf(theme.motion.fast),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          alignment: Alignment.center,
          decoration: ShapeDecoration(
            color: background,
            shape: RoundedSuperellipseBorder(borderRadius: theme.radius.pill),
          ),
          child: Text(
            range.label,
            maxLines: 1,
            style: theme.text.caption.copyWith(
              height: 1.43,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: foreground,
            ),
          ),
        ),
      ),
    );
  }
}

const searchFailureText = '查找没有完成，可以再试一次。';
const searchPageFailureText = '继续读取查找结果没有完成，已显示的结果仍然保留。';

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
