import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/zhixin_composer.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_glass.dart';
import '../shared/copy.dart';

/// 对话首屏的左右页边；比其它页面收一档，方案第 5 节写 20。
const double nowPageInset = 20;

/// 区块之间用留白与细线分开，间距取 28。
const double nowBlockGap = 28;

/// 达到这个宽度时对话首屏分两栏：左待办，右最近讨论。
const double nowWideBreakpoint = 740;

/// 对话首屏与“我的”这类分栏总览页在大屏上的最大内容宽度：平板横屏两栏各有
/// 五百来点，不在阅读宽度里挤两栏。
const double dashboardMaxWidth = 1040;

/// 手机横屏（矮窗口）时内容区达到这个宽度就分两栏，每栏约 270 宽。
const double nowLandscapeSplitWidth = 560;

/// 对话首屏顶栏：左边页标题“对话”，右边查找；不放人格头像，也不放新建圆钮。
///
/// 常规字号下总高与其它页眉同为 56，内容净高 44，放大字号时随文字顺延；查找
/// 胶囊与顶栏动作同高。
class DialogueHeader extends StatelessWidget {
  const DialogueHeader({super.key, required this.onSearch});

  final VoidCallback onSearch;

  static const double verticalPadding = 6;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final scrollProgress = ZhixinHeaderScrollScope.maybeOf(context);
    final bar = SafeArea(
      bottom: false,
      child: PageWidth(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(
            nowPageInset,
            verticalPadding,
            nowPageInset,
            verticalPadding,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: kHeaderActionHeight),
            child: Row(
              children: [
                Flexible(
                  child: Semantics(
                    header: true,
                    child: Text(
                      tabDialogue,
                      key: const ValueKey('dialogue-title'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.pageTitle.copyWith(
                        color: theme.colors.onSurface,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerEnd,
                    child: NowSearchPill(
                      key: const ValueKey('now-search'),
                      onPressed: onSearch,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (scrollProgress == null) return bar;
    return Stack(
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: HeaderScrollFeather(
              progress: scrollProgress,
              surface: theme.colors.surface,
              light: context.isLight,
              reduceTransparency: context.reduceTransparency,
            ),
          ),
        ),
        bar,
      ],
    );
  }
}

/// 对话首屏顶栏右侧的查找入口：一枚写着“查找”的玻璃胶囊，而不是一颗孤零零的
/// 放大镜。
///
/// 首屏是最常从这里开始找东西的地方，入口长得像搜索框，一眼看得出能搜什么；
/// 胶囊按顶栏剩余宽度伸缩，最宽 [maxWidth]，窄到放不下说明时只留“查找”两字。
class NowSearchPill extends StatelessWidget {
  const NowSearchPill({super.key, required this.onPressed});

  final VoidCallback onPressed;

  static const double height = kHeaderActionHeight;
  static const double maxWidth = 300;

  /// 窄屏上留给查找入口的最小宽度：左右各 14、20 的图标与 8 的间隔之外，
  /// 还放得下 1.3 倍字号的两个字“查找”。
  static const double minWidth = 96;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final style = theme.text.control.copyWith(color: colors.onSurfaceVariant);
    return Semantics(
      container: true,
      button: true,
      label: '查找讨论、材料、题目与记忆',
      onTap: onPressed,
      excludeSemantics: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: PressFeedback.glass(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onPressed,
            child: ZhixinLiquidGlass(
              subtleShadow: true,
              interactive: true,
              borderRadius: BorderRadius.circular(height / 2),
              child: SizedBox(
                height: height,
                width: double.infinity,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      // 图标 20 加间隔 8 之外还放得下整句说明时写全，
                      // 否则只写“查找”；按当前文字缩放比例换算所需宽度，避免大字号截字。
                      final textScale =
                          MediaQuery.textScalerOf(context).scale(14) / 14;
                      final roomy = constraints.maxWidth >= 216 * textScale;
                      return Row(
                        children: [
                          Icon(
                            FLucideIcons.search,
                            size: 20,
                            color: colors.onSurface,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            child: Text(
                              roomy ? '查找讨论、材料、题目与记忆' : '查找',
                              maxLines: 1,
                              softWrap: false,
                              overflow: TextOverflow.ellipsis,
                              style: style,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 区块的小标题：左边标题，右边写一句数量说明或一个文字入口。
class NowSectionHeader extends StatelessWidget {
  const NowSectionHeader({
    super.key,
    required this.title,
    this.meta,
    this.action,
  });

  final String title;
  final String? meta;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: Text(title, style: theme.text.sectionTitle)),
        if (action != null)
          action!
        else if (meta != null)
          Text(
            meta!,
            style: theme.text.caption.copyWith(
              height: 1.33,
              color: theme.colors.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// 区块标题右侧的文字入口，例如“添加”；可点区域高 44。
class NowTextLink extends StatelessWidget {
  const NowTextLink({
    super.key,
    required this.label,
    required this.semanticsLabel,
    required this.onPressed,
  });

  final String label;
  final String semanticsLabel;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      container: true,
      button: true,
      enabled: onPressed != null,
      label: semanticsLabel,
      onTap: onPressed,
      excludeSemantics: true,
      child: forui.FTappable.static(
        onPress: onPressed,
        behavior: HitTestBehavior.opaque,
        child: PressFeedback.dim(
          enabled: onPressed != null,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 44, minWidth: 44),
            child: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Align(
                alignment: AlignmentDirectional.centerEnd,
                widthFactor: 1,
                heightFactor: 1,
                child: Text(
                  label,
                  style: theme.text.caption.copyWith(
                    height: 1.43,
                    fontWeight: FontWeight.w500,
                    color: onPressed == null
                        ? theme.colors.onSurfaceVariant
                        : theme.colors.primary,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 新对话引导：一张浅底卡片，说明提问、拍题与导入材料都会进入新讨论。
///
/// 首屏只保留一个主动作（输入条发送），卡片里的两个入口是相机与材料，点按之后
/// 与输入条上的同名操作走同一条路径；空库时这张卡片换成三条起步动作。
class NowDialogueGuide extends StatelessWidget {
  const NowDialogueGuide({
    super.key,
    required this.onCamera,
    required this.onImport,
    this.busy = false,
  });

  final VoidCallback onCamera;
  final VoidCallback onImport;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Material(
      key: const ValueKey('now-dialogue-guide'),
      color: colors.surfaceContainerHigh,
      shape: RoundedSuperellipseBorder(borderRadius: theme.radius.card),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  FLucideIcons.messageCirclePlus,
                  size: 20,
                  color: colors.primary,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    '提问、拍一道题或导入一份材料',
                    style: theme.text.rowTitle.copyWith(
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Padding(
              padding: const EdgeInsets.only(left: 30),
              child: Text(
                '都在这里开始一次新讨论',
                style: theme.text.caption.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Row(
              children: [
                _GuideAction(
                  key: const ValueKey('now-guide-photo'),
                  icon: FLucideIcons.camera,
                  label: '拍一道题',
                  onPressed: busy ? null : onCamera,
                ),
                _GuideAction(
                  key: const ValueKey('now-guide-import'),
                  icon: FLucideIcons.fileText,
                  label: '导入材料',
                  onPressed: onImport,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 引导卡里的一行文字动作：图标加文字，可点区域高 44。
class _GuideAction extends StatelessWidget {
  const _GuideAction({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final enabled = onPressed != null;
    return forui.FTappable.static(
      onPress: onPressed,
      behavior: HitTestBehavior.opaque,
      semanticsLabel: label,
      child: PressFeedback.dim(
        enabled: enabled,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: enabled
                      ? theme.colors.primary
                      : theme.colors.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: theme.text.caption.copyWith(
                    height: 1.43,
                    fontWeight: FontWeight.w500,
                    color: enabled
                        ? theme.colors.primary
                        : theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 待办区块的一行：行首完成勾，正文进入待办操作面板，右侧写开始或到期说法。
///
/// 人工待办（[onComplete] 非空）可以就地勾选完成；到期复习题临时成行时没有
/// 完成勾，点按直接进入题目页，作答确认之后这一行自然消失。
class NowTodoRow extends StatelessWidget {
  const NowTodoRow({
    super.key,
    required this.title,
    required this.meta,
    required this.trailing,
    this.completeKey,
    this.completeLabel,
    this.trailingStrong = false,
    this.onComplete,
    this.onLongPress,
    required this.onPressed,
  });

  final String title;
  final List<String> meta;
  final String trailing;

  /// 完成勾的定位键；到期复习题临时行没有完成勾。
  final Key? completeKey;

  /// 完成勾的读屏说明，例如“完成「整理例题」”。
  final String? completeLabel;
  final bool trailingStrong;
  final VoidCallback? onComplete;
  final VoidCallback? onLongPress;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final metaStyle = theme.text.caption.copyWith(
      color: colors.onSurfaceVariant,
    );
    final leading = onComplete == null
        ? Padding(
            padding: const EdgeInsets.all(13),
            child: Icon(
              FLucideIcons.clock,
              size: 20,
              color: colors.onSurfaceVariant,
            ),
          )
        : Semantics(
            button: true,
            label: completeLabel ?? '完成「$title」',
            child: forui.FTappable.static(
              key: completeKey,
              onPress: onComplete,
              behavior: HitTestBehavior.opaque,
              child: Padding(
                padding: const EdgeInsets.all(13),
                child: Container(
                  width: 22,
                  height: 22,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: colors.outline, width: 1.8),
                  ),
                ),
              ),
            ),
          );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          leading,
          Expanded(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onPressed,
                onLongPress: onLongPress,
                splashFactory: NoSplash.splashFactory,
                highlightColor: Colors.transparent,
                child: PressFeedback.dim(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.rowTitle.copyWith(
                            height: 1.4,
                            fontWeight: trailingStrong
                                ? FontWeight.w600
                                : FontWeight.w400,
                            color: colors.onSurface,
                          ),
                        ),
                        if (meta.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Wrap(
                            spacing: 10,
                            runSpacing: 2,
                            children: [
                              for (final item in meta)
                                Text(item, style: metaStyle),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (trailing.isNotEmpty) ...[
            const SizedBox(width: 8),
            Padding(
              padding: const EdgeInsets.only(right: 2),
              child: Text(
                trailing,
                maxLines: 1,
                style: theme.text.caption.copyWith(
                  fontWeight: trailingStrong
                      ? FontWeight.w600
                      : FontWeight.w400,
                  color: trailingStrong
                      ? colors.onSurface
                      : colors.onSurfaceVariant,
                  fontFeatures: theme.text.figures.fontFeatures,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// 最近讨论的一行：左边一道竖条，中间标题与次行，右侧写“讨论”。
class NowDiscussionRow extends StatelessWidget {
  const NowDiscussionRow({
    super.key,
    required this.title,
    required this.meta,
    required this.onPressed,
  });

  final String title;
  final List<String> meta;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final metaStyle = theme.text.caption.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onPressed,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: PressFeedback.dim(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(width: 1),
                  Container(
                    width: 3,
                    decoration: BoxDecoration(
                      color: colors.primarySoft,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.text.rowTitle.copyWith(
                              height: 1.4,
                              color: colors.onSurface,
                            ),
                          ),
                          if (meta.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Wrap(
                              spacing: 10,
                              runSpacing: 2,
                              children: [
                                for (final item in meta)
                                  Text(item, style: metaStyle),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Text(
                        tabDialogue,
                        maxLines: 1,
                        style: theme.text.caption.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 空库首屏的一行起步动作：浅灰底、左边类型图标、右边标题与一句说明。
class NowStarterTile extends StatelessWidget {
  const NowStarterTile({
    super.key,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onPressed,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Material(
      color: colors.surfaceContainerHigh,
      shape: RoundedSuperellipseBorder(borderRadius: theme.radius.card),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onPressed,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: PressFeedback.tint(
          enabled: onPressed != null,
          color: colors.pressed,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: ShapeDecoration(
                    color: colors.surface,
                    shape: const CircleBorder(),
                  ),
                  child: Center(
                    child: Icon(icon, size: 20, color: colors.primary),
                  ),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: theme.text.rowTitle.copyWith(
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: theme.text.caption.copyWith(
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 首读骨架：待办与最近讨论的几根灰条，不套卡片，避免读之前先闪一整屏空框。
/// 首次读取超过 180 毫秒才显示骨架，结果到达或离开页面立即取消（02 第 4.1 节）。
class NowSkeleton extends StatefulWidget {
  const NowSkeleton({super.key});

  @override
  State<NowSkeleton> createState() => _NowSkeletonState();
}

class _NowSkeletonState extends State<NowSkeleton> {
  late final Timer _delay;
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    _delay = Timer(const Duration(milliseconds: 180), () {
      if (mounted) setState(() => _visible = true);
    });
  }

  @override
  void dispose() {
    _delay.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final theme = context.zhixin;
    final color = theme.colors.skeleton;
    Widget bar(double width, double height) => Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(5),
      ),
    );
    Widget row() => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          bar(22, 22),
          const SizedBox(width: 12),
          Expanded(child: bar(double.infinity, 14)),
          const SizedBox(width: 12),
          bar(42, 12),
        ],
      ),
    );
    return Semantics(
      label: '正在读取对话首屏',
      child: ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            bar(52, 12),
            const SizedBox(height: 12),
            row(),
            row(),
            const SizedBox(height: 18),
            bar(52, 12),
            const SizedBox(height: 12),
            row(),
          ],
        ),
      ),
    );
  }
}

/// 常驻输入条：沿用 [ComposerFrame]，左边加号打开附件抽屉，右边是相机或发送。
///
/// 输入框为空时右侧显示相机，点按直接拍题；写了字之后换成发送箭头，也可以按
/// 键盘上的发送键提交。占位文字与首屏引导呼应。
class NowComposerBar extends StatelessWidget {
  const NowComposerBar({
    this.compact = false,
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    required this.onAdd,
    required this.onCamera,
    this.busy = false,
  });

  final bool compact;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback onAdd;
  final VoidCallback onCamera;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return ComposerFrame(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          _ComposerIconButton(
            key: const ValueKey('now-composer-add'),
            tooltip: '添加内容',
            icon: FLucideIcons.plus,
            onPressed: busy ? null : onAdd,
            filled: false,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: forui.FTextField(
              key: const ValueKey('now-composer-input'),
              control: .managed(controller: controller),
              focusNode: focusNode,
              enabled: !busy,
              minLines: 1,
              maxLines: compact ? 1 : 5,
              textAlignVertical: TextAlignVertical.center,
              textInputAction: TextInputAction.send,
              onSubmit: busy ? null : (_) => onSend(),
              hint: '问点什么，或拍一道题',
              style: .delta(
                constraints: const BoxConstraints(minHeight: 44),
                border: .delta([.all(InputBorder.none)]),
                color: .delta([.all(Colors.transparent)]),
                contentPadding: const .value(
                  EdgeInsets.symmetric(horizontal: 4, vertical: 10),
                ),
              ),
            ),
          ),
          const SizedBox(width: 4),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: controller,
            builder: (context, value, _) {
              final hasText = value.text.trim().isNotEmpty;
              // 44 的圆钮加外框 4 的内边距，圆心正好落在外框右端半圆的圆心上，
              // 右边不再另外留白，与左侧加号对称。
              return hasText
                  ? _ComposerIconButton(
                      key: const ValueKey('now-composer-send'),
                      tooltip: '发送',
                      icon: FLucideIcons.arrowUp,
                      onPressed: busy ? null : onSend,
                      filled: true,
                    )
                  : _ComposerIconButton(
                      key: const ValueKey('now-composer-camera'),
                      tooltip: '拍题',
                      icon: FLucideIcons.camera,
                      onPressed: busy ? null : onCamera,
                      filled: true,
                    );
            },
          ),
        ],
      ),
    );
  }
}

/// 输入条里的一枚圆形图标按钮：固定 44 见方，窄屏上不会被按钮自身的内边距挤宽。
class _ComposerIconButton extends StatelessWidget {
  const _ComposerIconButton({
    super.key,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    required this.filled,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    return Semantics(
      container: true,
      button: true,
      enabled: onPressed != null,
      label: tooltip,
      onTap: onPressed,
      excludeSemantics: true,
      child: PressFeedback.scale(
        enabled: onPressed != null,
        child: Material(
          color: filled ? colors.primary : Colors.transparent,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            customBorder: const CircleBorder(),
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            child: SizedBox(
              width: 44,
              height: 44,
              child: Center(
                child: Icon(
                  icon,
                  size: 20,
                  color: filled ? colors.onPrimary : colors.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 首屏两栏的排法：窄屏单栏，宽屏左待办、右最近讨论。
class NowColumns extends StatelessWidget {
  const NowColumns({
    super.key,
    required this.left,
    required this.right,
    this.rightEmpty = false,
    this.shortLandscape = false,
  });

  final Widget left;
  final Widget right;

  /// 右栏没有内容时整栏收成左栏，避免出现一条空的窄栏。
  final bool rightEmpty;

  /// 手机横屏只有三百来点高、六百多点宽：按住方向分两栏。
  final bool shortLandscape;

  @override
  Widget build(BuildContext context) {
    if (rightEmpty) return left;
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= nowWideBreakpoint - 2 * nowPageInset;
        final split =
            wide ||
            (shortLandscape && constraints.maxWidth >= nowLandscapeSplitWidth);
        if (!split) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [left, const _BlockRule(), right],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                key: const ValueKey('now-column-left'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [left],
              ),
            ),
            const SizedBox(width: 36),
            Expanded(
              child: Column(
                key: const ValueKey('now-column-right'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [right],
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 区块之间的细线：上下各留 28，不画卡片外框。
class _BlockRule extends StatelessWidget {
  const _BlockRule();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: nowBlockGap),
      child: SizedBox(
        height: 1,
        child: ColoredBox(color: context.zhixin.colors.outlineVariant),
      ),
    );
  }
}
