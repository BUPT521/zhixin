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

/// 讨论页“查看原文”的来源弹窗：读出关联材料的第一页原文。
///
/// 读取与弹窗都由视图负责；空页仍留在弹窗里，只给“打开完整材料”的出口，
/// 读取失败把说明写进短提示，讨论记录本身不改动。控制器只保存讨论状态，
/// 不再替页面决定弹窗内容。
Future<void> showDiscussionSourceSheet(
  BuildContext context,
  ConversationRecord current,
) async {
  final materialId = current.materialId;
  if (materialId == null) return;
  try {
    final page = await AppScope.of(context).library.material
        .page(materialId, 1);
    if (!context.mounted) return;
    await showZhixinSheet<void>(
      context: context,
      title: current.materialLabel,
      builder: (sheetContext) {
        final theme = sheetContext.zhixin;
        final content = page?.content ?? '';
        void openFull() {
          Navigator.of(sheetContext).pop();
          openMaterial(context, materialId);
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
                      variant: forui.FButtonVariant.outline,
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
                      variant: forui.FButtonVariant.outline,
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
