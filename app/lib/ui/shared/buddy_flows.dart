import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/user_failure.dart';
import '../../application/memory_view.dart';
import 'failure_feedback.dart';
import '../design/theme.dart';
import '../design/zhixin_toast.dart';

/// 模型未配置或调用失败时，回答下方的恢复入口。
///
/// 讨论与作答原先各写一遍这一组按钮，文案与图标已经对不上；现在两处共用，
/// 只由调用方给主按钮的文字。模型只有知新服务一种来源（ADR-0050），恢复入口
/// 因此不再是“配置模型”：没有登录时先给登录入口，重试与登录并排，登录之后
/// 直接点重试；失败时不再写出本地规则回答，这一步只补一条回答。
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

  /// 额度用完且购买积分可以继续时，额外给出购买入口；实例预算用完不给。
  final VoidCallback? onPurchasePoints;

  /// 生成中禁用按钮。
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final showSignIn = !signedIn || loginRequired;
    final space = context.zhixin.space;
    return Wrap(
      spacing: space.sm,
      runSpacing: space.xs,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (showSignIn)
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            mainAxisSize: MainAxisSize.min,
            onPress: enabled ? onSignIn : null,
            prefix: const Icon(FLucideIcons.logIn),
            child: const Text('登录后使用模型'),
          ),
        // 未登录时登录是前置动作，重试仍留在同一行：登录完成回来直接点它，
        // 不必重新找入口；两次动作都失败时说明还是同一条。
        forui.FButton(
          variant: showSignIn
              ? forui.FButtonVariant.outline
              : forui.FButtonVariant.secondary,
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
        kept: '这条记忆仍在页面上',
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
