import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/memory_view.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'theme.dart';
import 'zhixin_dialog.dart';
import 'zhixin_toast.dart';

/// 模型未配置或调用失败时，回答下方的恢复入口。
///
/// 讨论与作答原先各写一遍这一组按钮，文案与图标已经对不上；现在两处共用，
/// 只由调用方给主按钮的文字。模型只有知新服务一种来源（ADR-0050），恢复入口
/// 因此不再是“配置模型”：没有登录时给登录入口，登录之后给重新回答。
class ModelRecoveryButtons extends StatelessWidget {
  const ModelRecoveryButtons({
    super.key,
    required this.signedIn,
    required this.primaryLabel,
    required this.onPrimary,
    required this.onSignIn,
    this.loginRequired = false,
    this.onOpenSettings,
    this.onPurchasePoints,
    this.enabled = true,
  });

  /// 是否已经登录；未登录时主按钮换成“登录后使用模型”。
  final bool signedIn;

  /// 这次失败是因为还没有登录知新服务：主按钮换成“登录后使用模型”，
  /// 也不再给模型设置入口。模型只有知新服务一种来源（ADR-0050），
  /// 没登录时改设置页里的模型名或上限解决不了问题。
  final bool loginRequired;

  /// 已登录时主按钮的文字，例如“重试这次回答”。
  final String primaryLabel;

  final VoidCallback onPrimary;
  final VoidCallback onSignIn;

  /// 已经配置但凭据或地址有问题时，额外给出模型设置的入口。
  final VoidCallback? onOpenSettings;

  /// 额度用完且购买积分可以继续时，额外给出购买入口；实例预算用完不给。
  final VoidCallback? onPurchasePoints;

  /// 生成中禁用按钮。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final showSignIn = !signedIn || loginRequired;
    return Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (showSignIn)
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onSignIn : null,
            prefix: const Icon(FLucideIcons.logIn),
            child: const Text('登录后使用模型'),
          )
        else
          forui.FButton(
            variant: forui.FButtonVariant.secondary,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onPrimary : null,
            prefix: const Icon(FLucideIcons.refreshCw),
            child: Text(primaryLabel),
          ),
        if (!showSignIn && onPurchasePoints != null)
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onPurchasePoints : null,
            prefix: const Icon(FLucideIcons.coins),
            child: const Text('购买积分'),
          ),
        if (!showSignIn && onOpenSettings != null)
          forui.FButton(
            variant: forui.FButtonVariant.ghost,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onOpenSettings : null,
            prefix: const Icon(FLucideIcons.settings),
            child: const Text('模型设置'),
          ),
      ],
    );
  }
}

/// 一段失败或没有完成的说明：写清保存了什么、下一步怎么继续。
///
/// 讨论页的提示条与学习页的错误说明原先各画一遍底色、图标与操作按钮；
/// 现在共用这一块，按钮由调用方给，排列与留白保持一致。
class FailureNotice extends StatelessWidget {
  const FailureNotice({
    super.key,
    required this.message,
    this.actions = const [],
  });

  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    // 与 InlineNotice 同一套外观：卡片底、错误色描边、circleAlert 图标，
    // 两处失败说明在同一个应用里不再有两种长相；动作排在说明下方。
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.card,
        borderRadius: theme.radius.card,
        border: Border.all(color: theme.colors.error.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: EdgeInsets.all(theme.space.md),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Icon(
                FLucideIcons.circleAlert,
                size: 16,
                color: theme.colors.error,
              ),
            ),
            SizedBox(width: theme.space.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(message, style: theme.text.bodySmall),
                  if (actions.isNotEmpty)
                    Padding(
                      padding: EdgeInsets.only(top: theme.space.xs),
                      child: Wrap(
                        spacing: theme.space.sm,
                        runSpacing: theme.space.xs,
                        children: actions,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 打开设置页并重新判断模型能否使用。
///
/// 两页原先各写一段“推设置页 → 读配置 → 失败时给说明”；现在只在这里读，
/// 读取失败用 [describeFailure] 生成说明交给调用方显示。返回的
/// `configured` 为空表示页面已经关闭或读取失败，调用方不必再改状态。
Future<({bool? configured, String? notice})> openModelSettingsPage(
  BuildContext context, {
  required String kind,
  required String kept,
}) async {
  await openSettings(context);
  if (!context.mounted) return (configured: null, notice: null);
  try {
    final read = await AppScope.of(context).settings.edit.config();
    if (!context.mounted) return (configured: null, notice: null);
    if (read.failureOrNull case final failure?) {
      return (
        configured: null,
        notice: describeFailureReason(
          context,
          failure,
          kind: kind,
          kept: kept,
          next: '可以回到设置页重新保存一次',
        ),
      );
    }
    return (configured: await AppScope.of(context).modelReady(), notice: null);
  } catch (error, stack) {
    if (!context.mounted) return (configured: null, notice: null);
    return (
      configured: null,
      notice: describeFailure(
        context,
        error,
        stack,
        action: '读取模型配置',
        kind: kind,
        kept: kept,
        next: '可以回到设置页重新保存一次',
      ),
    );
  }
}

/// 模型还不能用时的引导：说明现在能做什么，并把登录入口接回调用方。
///
/// 讨论页用一条带操作的提示，学习页用说明对话框；文案由页面给，打开设置页
/// 与读完状态之后的提示都走 [openModelSettingsPage]，两处不再各写一套。
Future<void> showModelSetupGuide(
  BuildContext context, {
  required String title,
  required String content,
  required VoidCallback onConfigure,
  bool dialog = false,
}) async {
  if (!dialog) {
    showActionToast(context, content, label: '登录后使用模型', onPressed: onConfigure);
    return;
  }
  final go = await showZhixinAlert<bool>(
    context: context,
    title: title,
    content: Text(content),
    actions: [
      forui.FButton(
        variant: forui.FButtonVariant.ghost,
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(false),
        child: const Text('继续本地使用'),
      ),
      forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: () => Navigator.of(context).pop(true),
        child: const Text('前往设置'),
      ),
    ],
  );
  if (go == true && context.mounted) onConfigure();
}

/// 用户点“记下”：写入后重读页面并提示，失败只更新页面提示。
Future<void> acceptMemoryCard({
  required BuildContext context,
  required Future<AcceptedMemory> Function() accept,
  Future<void> Function()? reload,
  required String scope,
  required void Function(String notice) showNotice,
}) async {
  await _runMemoryAction(
    context: context,
    action: accept,
    reload: reload,
    actionText: '保存这条记忆',
    kind: '${scope}_memory_accept',
    kept: '这条记忆仍在待确认',
    next: '可以再点一次「记下」',
    showNotice: showNotice,
    toast: (result) => showToast(context, result.notice ?? '已记下这条记忆'),
  );
}

/// 用户点“不记”：只收起卡片，没有写入也不需要撤销。
Future<void> dismissMemoryCard({
  required BuildContext context,
  required Future<void> Function() dismiss,
  Future<void> Function()? reload,
  required String scope,
  required void Function(String notice) showNotice,
}) async {
  await _runMemoryAction(
    context: context,
    action: dismiss,
    reload: reload,
    actionText: '收起这条记忆',
    kind: '${scope}_memory_dismiss',
    kept: '记忆卡片还在页面上',
    next: '可以再试一次',
    showNotice: showNotice,
    toast: null,
  );
}

/// 用户点“撤销”：按提交撤回写入，再重读页面；两页的记忆卡片共用这一条。
Future<void> undoMemoryCard({
  required BuildContext context,
  required int commitId,
  Future<void> Function()? reload,
  required String scope,
  required void Function(String notice) showNotice,
}) async {
  try {
    final result = await AppScope.of(context).data.undo.undoCommit(commitId);
    if (!context.mounted) return;
    if (reload != null) await reload();
    if (!context.mounted) return;
    showToast(context, result.message);
  } catch (error, stack) {
    if (!context.mounted) return;
    showNotice(
      describeFailure(
        context,
        error,
        stack,
        action: '撤销这条记忆',
        kind: '${scope}_memory_undo',
        kept: '这条记忆仍在页面上',
        next: '可以再试一次',
      ),
    );
  }
}

Future<void> _runMemoryAction<T>({
  required BuildContext context,
  required Future<T> Function() action,
  Future<void> Function()? reload,
  required String actionText,
  required String kind,
  required String kept,
  required String next,
  required void Function(String notice) showNotice,
  required void Function(T result)? toast,
}) async {
  try {
    final result = await action();
    if (!context.mounted) return;
    if (reload != null) await reload();
    if (!context.mounted) return;
    toast?.call(result);
  } catch (error, stack) {
    if (!context.mounted) return;
    showNotice(
      describeFailure(
        context,
        error,
        stack,
        action: actionText,
        kind: kind,
        kept: kept,
        next: next,
      ),
    );
  }
}
