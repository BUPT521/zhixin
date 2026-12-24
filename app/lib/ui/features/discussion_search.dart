import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_icon_button.dart';

/// 讨论页顶部的查找条：输入关键词，下面一行看命中数与提示，跳到上一处或下一处。
///
/// 输入框、命中计数与跳转按钮都换成了与材料内查找同一套写法：输入框占一行，
/// 计数或提示文字在左，上一处、下一处与关闭在右。原来计数挤在输入框右侧，
/// 窄屏上输入框只剩一小截；增减一处命中时输入框宽度还会跟着跳。
class DiscussionSearchBar extends StatelessWidget {
  const DiscussionSearchBar({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.query,
    required this.matchCount,
    required this.matchIndex,
    required this.loading,
    required this.failure,
    required this.onSubmitted,
    required this.onPrevious,
    required this.onNext,
    required this.onRetry,
    required this.onClose,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String query;
  final int matchCount;
  final int matchIndex;
  final bool loading;
  final String? failure;
  final ValueChanged<String> onSubmitted;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onRetry;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final trimmed = query.trim();
    final hasMatches = matchCount > 0;

    return Container(
      key: const ValueKey('discussion-search-bar'),
      padding: theme.space.pageInsets(
        top: theme.space.xs,
        bottom: theme.space.xs,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          bottom: BorderSide(color: colors.outlineVariant, width: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ZhixinSearchField(
            key: const ValueKey('discussion-search-field'),
            controller: controller,
            focusNode: focusNode,
            hint: '在这条讨论里查找',
            onSubmitted: onSubmitted,
            onCleared: () => onSubmitted(''),
            clearTooltip: '清除查找',
          ),
          SizedBox(height: theme.space.xs),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(
                    minHeight: ZhixinSpace.buttonHeight,
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: DefaultTextStyle.merge(
                      maxLines: failure == null ? 1 : null,
                      overflow: failure == null
                          ? TextOverflow.ellipsis
                          : TextOverflow.clip,
                      child: _status(context, theme, trimmed, hasMatches),
                    ),
                  ),
                ),
              ),
              if (failure != null)
                forui.FButton(
                  variant: forui.FButtonVariant.ghost,
                  size: foruiSize,
                  mainAxisSize: MainAxisSize.min,
                  onPress: onRetry,
                  child: const Text('重试'),
                )
              else if (hasMatches) ...[
                ZhixinIconButton(
                  key: const ValueKey('discussion-search-previous'),
                  tooltip: '上一处',
                  onPressed: onPrevious,
                  icon: FLucideIcons.chevronUp,
                  size: foruiSize,
                ),
                ZhixinIconButton(
                  key: const ValueKey('discussion-search-next'),
                  tooltip: '下一处',
                  onPressed: onNext,
                  icon: FLucideIcons.chevronDown,
                  size: foruiSize,
                ),
              ],
              ZhixinIconButton(
                key: const ValueKey('discussion-search-close'),
                tooltip: '关闭查找',
                onPressed: onClose,
                icon: FLucideIcons.x,
                size: foruiSize,
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 计数或提示与 [ZhixinSearchField] 的按钮取同一个尺寸。
  static const foruiSize = forui.FButtonSizeVariant.sm;

  /// 输入框下面那一句提示或计数；失败时就地给说明与重试。
  Widget _status(
    BuildContext context,
    ZhixinTheme theme,
    String trimmed,
    bool hasMatches,
  ) {
    final failure = this.failure;
    if (failure != null) {
      return Semantics(
        liveRegion: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.2,
          ),
          child: SingleChildScrollView(
            primary: false,
            child: Text(
              failure,
              style: theme.text.bodySmall.copyWith(color: theme.colors.error),
            ),
          ),
        ),
      );
    }
    if (loading) {
      return Text('正在查找…', style: theme.text.bodySmall);
    }
    if (trimmed.isEmpty) {
      return Text('输入关键词，只在本条讨论的消息里查找。', style: theme.text.bodySmall);
    }
    if (!hasMatches) {
      return Text(
        '没有找到匹配的消息',
        key: const ValueKey('discussion-search-empty'),
        style: theme.text.bodySmall,
      );
    }
    return Text(
      '第 ${matchIndex + 1} 处 / 共 $matchCount 处',
      key: const ValueKey('discussion-search-count'),
      style: theme.text.labelLarge.copyWith(color: theme.colors.primary),
    );
  }
}
