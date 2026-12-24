import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/conversation.dart';
import '../shared/failure_feedback.dart';
import 'navigation.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 讨论页“查看原文”的来源弹窗：读出讨论当前所在的那一页原文。
///
/// 讨论限定到某一页（从材料页提问、或点过引用跟到某页）时读那一页，否则读
/// 第一页；原先一律读第一页，从第 41 页提问的讨论点“查看原文”看到的是封面。
/// 读取与弹窗都由视图负责；空页仍留在弹窗里，只给“打开完整材料”的出口，
/// 读取失败把说明写进短提示，讨论记录本身不改动。
Future<void> showDiscussionSourceSheet(
  BuildContext context,
  ConversationRecord current, {
  int? pageNo,
}) async {
  final materialId = current.materialId;
  if (materialId == null) return;
  final page0 = pageNo != null && pageNo > 0 ? pageNo : 1;
  try {
    final library = AppScope.of(context).library.material;
    // 来源材料后来被删除时退化说明，不再打开一个空白的原文弹窗。
    final material = await library.byId(materialId);
    if (material == null) {
      if (!context.mounted) return;
      showToast(context, '来源材料已删除，讨论记录不受影响');
      return;
    }
    final page = await library.page(materialId, page0);
    if (!context.mounted) return;
    await showZhixinSheet<void>(
      context: context,
      title: pageNo == null
          ? current.materialLabel
          : '${current.materialLabel} · 第 $page0 页',
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
        final content = page?.content ?? '';
        void openFull() {
          Navigator.of(sheetContext).pop();
          openMaterial(context, materialId, pageNo: pageNo);
        }

        return SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * 0.6,
          child: SingleChildScrollView(
            padding: EdgeInsets.only(
              top: theme.space.sm,
              bottom: theme.space.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (content.trim().isEmpty)
                  EmptyState(
                    icon: FLucideIcons.fileText,
                    title: '当前页还没有原文',
                    description: '补充原文后，可以在这里查看这一页。',
                    action: forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: openFull,
                      child: const Text('打开完整材料'),
                    ),
                  )
                else ...[
                  SelectableText(content, style: theme.text.bodyLarge),
                  SizedBox(height: theme.space.lg),
                  Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: openFull,
                      child: const Text('打开完整材料'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  } catch (error, stack) {
    if (!context.mounted) return;
    showToast(
      context,
      describeFailure(
        context,
        error,
        stack,
        action: '读取材料原文',
        kind: 'discussion_source_read',
        kept: '讨论记录没有改动',
        next: retryReopen,
      ),
    );
  }
}
