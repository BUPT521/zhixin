import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/user_failure.dart';
import '../../application/memory_view.dart';
import 'failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_toast.dart';

/// 讨论与作答共用的登录入口。返回时由所在页面刷新可用操作。
class BuddySignInButton extends StatelessWidget {
  const BuddySignInButton({super.key, required this.onPress});

  final VoidCallback? onPress;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minHeight: ZhixinSpace.controlHeight),
    child: forui.FButton(
      variant: forui.FButtonVariant.secondary,
      style: .delta(
        decoration: .delta([.all(.shapeDelta(shape: const StadiumBorder()))]),
      ),
      mainAxisSize: MainAxisSize.min,
      onPress: onPress,
      suffix: const Icon(FLucideIcons.chevronRight, size: 16),
      child: const Text('登录后继续使用'),
    ),
  );
}

/// 模型未配置或调用失败时，回答下方的恢复入口。
///
/// 讨论与作答原先各写一遍这一组按钮，文案与图标已经对不上；现在两处共用，
/// 只由调用方给主按钮的文字。模型只有知新服务一种来源（ADR-0050），恢复入口
/// 因此不再是“配置模型”。缺少登录时只给登录入口，登录后由用户决定是否重试。
class ModelRecoveryButtons extends StatelessWidget {
  const ModelRecoveryButtons({
    super.key,
    required this.signedIn,
    required this.primaryLabel,
    required this.onPrimary,
    required this.onSignIn,
    this.loginRequired = false,
    this.onPurchasePoints,
    this.enabled = true,
  });

  /// 是否已经登录；未登录时主按钮换成“登录后继续使用”。
  final bool signedIn;

  /// 保存时是否因未登录而没有得到回答。只有当前仍未登录时才隐藏重试。
  final bool loginRequired;

  /// 已登录时主按钮的文字，例如“重试这次回答”。
  final String primaryLabel;

  final VoidCallback onPrimary;
  final VoidCallback onSignIn;

  /// 额度用完且购买积分可以继续时，额外给出购买入口；超出消费授权时不给。
  final VoidCallback? onPurchasePoints;

  /// 生成中禁用按钮。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final showSignIn = !signedIn;
    final space = context.zhixin.space;
    return Wrap(
      spacing: space.sm,
      runSpacing: space.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (showSignIn) BuddySignInButton(onPress: enabled ? onSignIn : null),
        // 缺少登录时，重试和登录会打开同一页。已经恢复登录的旧记录仍可重试。
        if (signedIn || !loginRequired)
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
      ],
    );
  }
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
    next: '请再点一次「记下」',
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
    next: retryNext,
    showNotice: showNotice,
    toast: null,
  );
}

/// 用户点“撤销”：按提交撤回写入，再重读页面；两页的记忆卡片共用这一条。
Future<void> undoMemoryCard({
  required BuildContext context,
  required String receiptId,
  Future<void> Function()? reload,
  required String scope,
  required void Function(String notice) showNotice,
}) async {
  try {
    final result = await AppScope.of(context).data.undo.undoReceipt(receiptId);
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
        next: error is UserFailure ? '请查看当前内容后再编辑' : retryNext,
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
  String? kept,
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
