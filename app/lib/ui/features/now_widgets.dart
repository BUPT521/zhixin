import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../shared/voice_input.dart';
import '../design/zhixin_composer.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_icon_button.dart';
import 'discussion_draft.dart';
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

/// 对话首屏顶栏：左边页标题“对话”，右边圆形液态玻璃查找按钮，与学习库、记忆页保持一致。
///
/// 常规字号下总高与其它主栏页眉同为 56，右侧动作高 44。
class DialogueHeader extends StatelessWidget {
  const DialogueHeader({super.key, required this.onSearch});

  final VoidCallback onSearch;

  @override
  Widget build(BuildContext context) {
    return ZhixinHeader(
      nested: false,
      title: Semantics(
        header: true,
        child: Text(
          tabDialogue,
          key: const ValueKey('dialogue-title'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      actions: [
        ZhixinHeaderAction(
          key: const ValueKey('now-search'),
          icon: FLucideIcons.search,
          tooltip: '查找讨论、材料、题目与记忆',
          onPressed: onSearch,
        ),
      ],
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

/// 文字入口聚焦现有草稿，拍题打开相机，材料入口打开学习库。
class NowDialogueGuide extends StatelessWidget {
  const NowDialogueGuide({
    super.key,
    required this.onAsk,
    required this.onCamera,
    required this.onImport,
    this.busy = false,
  });

  final VoidCallback onAsk;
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
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Wrap(
          alignment: WrapAlignment.spaceEvenly,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _GuideAction(
              key: const ValueKey('now-guide-ask'),
              icon: FLucideIcons.messageCirclePlus,
              label: '提问',
              onPressed: busy ? null : onAsk,
            ),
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
              onPressed: busy ? null : onImport,
            ),
          ],
        ),
      ),
    );
  }
}

/// 每个入口至少高 44，大字号下按可用宽度换行。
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
                Flexible(
                  child: Text(
                    label,
                    style: theme.text.caption.copyWith(
                      height: 1.43,
                      fontWeight: FontWeight.w500,
                      color: enabled
                          ? theme.colors.primary
                          : theme.colors.onSurfaceVariant,
                    ),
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

/// 待办区块的一行：只给用户的待办提供完成勾，日期跟随标题换行。
///
/// 人工待办（[onComplete] 非空）可以就地勾选完成；到期复习题临时成行时没有
/// 完成勾，整行点按进入题目页，建议日期更新后随列表刷新。
class NowTodoRow extends StatelessWidget {
  const NowTodoRow({
    super.key,
    required this.title,
    required this.meta,
    required this.suggestion,
    this.completeKey,
    this.completeLabel,
    this.onComplete,
    this.onLongPress,
    required this.onPressed,
  });

  final String title;
  final List<String> meta;

  final bool suggestion;

  /// 完成勾的定位键；到期复习题临时行没有完成勾。
  final Key? completeKey;

  /// 完成勾的读屏说明，例如“完成「整理例题」”。
  final String? completeLabel;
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
              suggestion ? FLucideIcons.clock : FLucideIcons.list,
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
    final content = Padding(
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
              fontWeight: FontWeight.w400,
              color: colors.onSurface,
            ),
          ),
          if (meta.isNotEmpty) ...[
            const SizedBox(height: 2),
            Wrap(
              spacing: 10,
              runSpacing: 2,
              children: [for (final item in meta) Text(item, style: metaStyle)],
            ),
          ],
        ],
      ),
    );
    final open = Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onPressed,
        onLongPress: onLongPress,
        splashFactory: NoSplash.splashFactory,
        highlightColor: Colors.transparent,
        child: PressFeedback.dim(
          child: onComplete == null
              ? Row(
                  children: [
                    leading,
                    Expanded(child: content),
                  ],
                )
              : content,
        ),
      ),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 56),
      child: onComplete == null
          ? open
          : Row(
              children: [
                leading,
                Expanded(child: open),
              ],
            ),
    );
  }
}

/// 最近讨论优先为标题和用户原话留出宽度。
class NowDiscussionRow extends StatelessWidget {
  const NowDiscussionRow({
    super.key,
    required this.title,
    required this.meta,
    this.excerpt,
    required this.onPressed,
  });

  final String title;
  final String? excerpt;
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
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.text.rowTitle.copyWith(
                              height: 1.4,
                              color: colors.onSurface,
                            ),
                          ),
                          if (excerpt != null) ...[
                            const SizedBox(height: 4),
                            Text(
                              '你：$excerpt',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.text.bodyMedium.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ],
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
    this.maxLines = 5,
    super.key,
    required this.controller,
    required this.focusNode,
    required this.onSend,
    required this.onAdd,
    required this.onCamera,
    this.selected,
    this.onClearSelections,
    this.sourceReview,
    this.busy = false,
  });

  final int maxLines;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSend;
  final VoidCallback onAdd;
  final VoidCallback onCamera;
  final HomeQuestionDraft? selected;
  final VoidCallback? onClearSelections;
  final Widget? sourceReview;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final pending = selected;
    final input = ComposerBar(
      voiceInput: VoiceInputButton(controller: controller, enabled: !busy),
      controller: controller,
      focusNode: focusNode,
      enabled: !busy,
      maxLines: maxLines,
      textInputAction: TextInputAction.send,
      onSubmit: busy ? null : (_) => onSend(),
      hint: '问点什么，或拍一道题',
      leadingKey: const ValueKey('now-composer-add'),
      fieldKey: const ValueKey('now-composer-input'),
      sendKey: const ValueKey('now-composer-send'),
      emptyActionKey: pending == null
          ? const ValueKey('now-composer-camera')
          : const ValueKey('now-composer-resume'),
      onPickImage: onAdd,
      onSend: onSend,
      sendTooltip: pending == null && sourceReview == null ? '发送' : '查看并继续编辑',
      emptyIcon: pending == null ? null : FLucideIcons.arrowRight,
      emptyTooltip: pending == null ? null : '查看并继续编辑',
      onEmptyAction: pending == null ? onCamera : onSend,
    );
    // 保持输入行的位置和焦点。清理草稿时只移除相应的附带内容。
    return ComposerFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (sourceReview != null || pending != null)
            ComposerContextBand(
              child: Row(
                children: [
                  if (pending != null)
                    Expanded(flex: 5, child: _selectionRow(context, pending)),
                  if (sourceReview case final review?)
                    Flexible(flex: 4, child: review),
                ],
              ),
            )
          else
            const SizedBox.shrink(),
          input,
        ],
      ),
    );
  }

  Widget _selectionRow(BuildContext context, HomeQuestionDraft draft) {
    final label = [
      if (draft.images.isNotEmpty) '${draft.images.length} 张图片',
      if (draft.documents.isNotEmpty) '${draft.documents.length} 份文件',
      if (draft.tags.isNotEmpty) '${draft.tags.length} 个标签',
      if (draft.materialId != null) '已选材料',
    ].join('、');
    final theme = context.zhixin;
    return Row(
      children: [
        Expanded(
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              key: const ValueKey('now-draft-open'),
              onTap: busy ? null : onSend,
              borderRadius: BorderRadius.circular(22),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(end: 4),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 44),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      sourceReview == null ? '继续编辑 · $label' : label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.primary,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
        ZhixinIconButton(
          key: const ValueKey('now-draft-remove'),
          tooltip: sourceReview == null ? '移除已选内容，保留文字' : '移除草稿的已选内容，保留文字和查找来源',
          onPressed: busy ? null : onClearSelections,
          icon: FLucideIcons.x,
        ),
      ],
    );
  }
}

/// 窄屏将复习建议放在最近讨论之后。宽屏左侧是待办和建议，右侧是最近讨论。
class NowColumns extends StatelessWidget {
  const NowColumns({
    super.key,
    required this.todo,
    required this.hasTasks,
    this.recent,
    this.reviews,
    this.shortLandscape = false,
  });

  final Widget todo;
  final bool hasTasks;
  final Widget? recent;
  final Widget? reviews;

  /// 手机横屏只有三百来点高、六百多点宽：按住方向分两栏。
  final bool shortLandscape;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide =
            constraints.maxWidth >= nowWideBreakpoint - 2 * nowPageInset;
        final split =
            wide ||
            (shortLandscape && constraints.maxWidth >= nowLandscapeSplitWidth);
        if (!split || recent == null || (!hasTasks && reviews == null)) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (hasTasks) todo,
              if (recent != null) ...[
                if (hasTasks) const _BlockRule(),
                recent!,
              ],
              if (!hasTasks) todo,
              if (reviews != null) ...[
                if (hasTasks || recent != null) const SizedBox(height: 20),
                reviews!,
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Column(
                key: const ValueKey('now-column-left'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  todo,
                  if (reviews != null) ...[
                    const SizedBox(height: 20),
                    reviews!,
                  ],
                ],
              ),
            ),
            const SizedBox(width: 36),
            Expanded(
              child: Column(
                key: const ValueKey('now-column-right'),
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [recent!],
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
