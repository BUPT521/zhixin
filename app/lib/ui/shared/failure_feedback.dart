import 'package:flutter/widgets.dart';

import '../../app_scope.dart';
import '../../application/failure_notice.dart';
import '../../domain/models/result.dart';
import '../design/zhixin_toast.dart';

// 失败之后“可以再试一次”“可以点重试再读一次”这几句只从
// application/failure_notice.dart 取；页面已经通过这里的 [describeFailure]
// 用上它们，再转出一次，调用方不必多导一个 application 层的文件。
export '../../application/failure_notice.dart'
    show
        retryAgain,
        retryAtTop,
        retryInline,
        retryLater,
        retryLoadMore,
        retryNetwork,
        retryNext,
        retryPackage,
        retryReopen,
        retryReselect;

/// 把一次本地失败写进本机诊断记录，并返回界面上的说明。
///
/// 页面只显示返回值；异常类型、消息与调用栈留在诊断记录里，排障时再看。调用
/// 方应先在异步回调里确认 `mounted`，避免在已经离开的页面上读取应用作用域。
String describeFailure(
  BuildContext context,
  Object error,
  StackTrace stack, {
  required String action,
  required String kind,
  String? kept,
  String? next,
}) {
  AppScope.of(context).crashLog.record(error, stack, kind: kind);
  return failureNotice(error, action: action, kept: kept, next: next);
}

/// 页面读取失败时的就地说明与提示位清空。
///
/// 各页原先都重复“判 mounted、写诊断记录、setState 写字段”三步；这里收口一次，
/// [show] 只决定说明落在哪个字段。页面已经离开时什么也不写，并返回空。
mixin FailureReporting<T extends StatefulWidget> on State<T> {
  /// 写诊断记录，再把说明交给页面的提示位。
  String? reportFailure(
    Object error,
    StackTrace stack, {
    required String action,
    required String kind,
    required void Function(String message) show,
    String? kept,
    String? next = retryNext,
  }) {
    if (!mounted) return null;
    final message = describeFailure(
      context,
      error,
      stack,
      action: action,
      kind: kind,
      kept: kept,
      next: next,
    );
    setState(() => show(message));
    return message;
  }

  /// 清掉一个提示位；已经有说明时才重建。
  ///
  /// 记忆页、材料列表与材料页原先各写一份同样的判断，这里只留一处。
  void clearNotice(String? notice, VoidCallback clear) {
    if (notice == null || !mounted) return;
    setState(clear);
  }
}

/// 把一次本地失败写进本机诊断记录，并在提示条上给出说明。
///
/// 页面里“写诊断记录、再弹一句说明”原先各写两行；失败路径多的地方用这一句
/// 收口，文案字段与 [describeFailure] 完全一致。
void showFailureToast(
  BuildContext context,
  Object error,
  StackTrace stack, {
  required String action,
  required String kind,
  String? kept,
  String? next,
}) {
  showToast(
    context,
    describeFailure(
      context,
      error,
      stack,
      action: action,
      kind: kind,
      kept: kept,
      next: next,
    ),
  );
}

/// 结果已经给出失败原因时，补上保留状态与下一步，并写进本机诊断记录。
///
/// [FailureReason.message] 已经是给用户看的说明，不再套“某一步没有完成”；
/// 诊断记录用当前调用位置代替已经丢失的原始调用栈。
String describeFailureReason(
  BuildContext context,
  FailureReason reason, {
  required String kind,
  String? kept,
  String? next,
}) {
  AppScope.of(context).crashLog.record(reason, StackTrace.current, kind: kind);
  final detail = [
    if (kept != null && kept.trim().isNotEmpty) kept.trim(),
    if (next != null && next.trim().isNotEmpty) next.trim(),
  ].join('。');
  final message = reason.message.replaceFirst(RegExp(r'。$'), '');
  return detail.isEmpty ? '$message。' : '$message，$detail。';
}
