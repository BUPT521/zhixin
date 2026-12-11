import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:flutter/widgets.dart';

import 'failure_feedback.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';

/// 三个整页查找共用的页框：标题栏、搜索框、条件行、读取状态与结果区。
///
/// 记录、安排与记忆查找原先各写一遍同一份骨架：带返回按钮的标题栏、同一份
/// 上下留白的搜索框、紧挨搜索框的条件行（查找范围、当前筛选或几枚筛选按钮）、
/// 已经有一页结果时换条件才出现的进度线，以及占满剩余高度的结果区。这份次序
/// 收在这里，三页只给标题、搜索框读法与条件行；结果由 `SearchResultsView` 与
/// 各页自己的行负责，因此行内容、入口提示、空态与翻页说明仍留在页面上。
///
/// 搜索框读法与查找条件由页面持有，`SearchState` 保存请求序号、分页与结果；
/// 这里只排版面，不读服务，也不改变任何一页的查找规则。
class SearchPageFrame extends StatelessWidget {
  const SearchPageFrame({
    super.key,
    required this.title,
    required this.searchFieldKey,
    required this.controller,
    required this.focusNode,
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

  /// 标题栏文字，例如“查找记录”。
  final String title;

  /// 标题栏右侧的动作，例如安排查找的筛选入口。
  final List<Widget> actions;

  /// 搜索框的标识；用例按它定位输入框，三页各自保留原来的键。
  final Key searchFieldKey;

  final TextEditingController controller;
  final FocusNode focusNode;

  /// 输入框里的提示：各页说明自己找得到什么。
  final String hint;

  final ValueChanged<String> onChanged;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onCleared;

  /// 结果列表的滚动控制器，交给 [DetailScaffold] 接 iOS 状态栏回顶。
  final ScrollController scroll;

  /// 搜索框下面那一行条件，由页面按自己的筛选写出；为空时不留这一行。
  final Widget? controls;

  /// 已经有一页结果、正在按新条件重读时画一条进度线；首查由结果区的骨架占位。
  final bool busy;

  /// 条件行与结果区之间的整条说明，例如记录页“已加入几条来源”；边距由页面排。
  final Widget? banner;

  /// 结果区：通常是 `SearchResultsView`，也可以是整屏空态。
  final Widget results;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: scroll,
      header: ZhixinHeader(
        title: Text(title),
        showBack: true,
        actions: actions,
      ),
      child: SafeArea(
        bottom: false,
        child: Column(
          // 条件行、进度线与整条说明都按页面宽度排，逐行左对齐；搜索框与结果区
          // 本来就占满一行，横向拉伸不会改变它们的位置。
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: theme.space.pageInsets(
                top: theme.space.sm,
                bottom: theme.space.xs,
              ),
              child: ZhixinSearchField(
                key: searchFieldKey,
                controller: controller,
                focusNode: focusNode,
                hint: hint,
                onChanged: onChanged,
                onSubmitted: onSubmitted,
                onCleared: onCleared,
              ),
            ),
            if (controls != null)
              Padding(
                padding: EdgeInsets.fromLTRB(
                  theme.space.page,
                  theme.space.xs,
                  theme.space.page,
                  0,
                ),
                child: controls,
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

/// 三页共用的当前条件行：筛选生效时说明现在筛的是什么，并给一个清除入口。
///
/// 筛选入口收在标题栏右侧，选项在筛选面板里选；这一行只在有条件生效时出现，
/// 说明文字由各页拼好，例如“当前筛选：目标：概率论期末”。它不提供选项，也不
/// 占没有筛选时的位置。
class SearchConditionLine extends StatelessWidget {
  const SearchConditionLine({
    super.key,
    required this.text,
    required this.onClear,
  });

  final String text;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      children: [
        Icon(FLucideIcons.listFilter, size: 16, color: theme.colors.primary),
        SizedBox(width: theme.space.xs),
        Expanded(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.text.bodySmall,
          ),
        ),
        forui.FButton(
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          onPress: onClear,
          child: const Text('清除'),
        ),
      ],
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
