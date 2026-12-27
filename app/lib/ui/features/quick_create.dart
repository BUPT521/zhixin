import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../shared/workspace_widgets.dart';

/// 底栏和侧栏的加号共用一个菜单。
enum QuickCreateKind { material, discussion, question, todo }

/// 各类内容沿用已有表单与写入流程。
///
/// 取消时返回 null；选中之后由调用方打开对应流程，这里不直接写任何记录。
Future<QuickCreateKind?> showQuickCreateSheet(BuildContext context) {
  return showZhixinSheet<QuickCreateKind>(
    context: context,
    title: '新建',
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('quick-create-material'),
              icon: FLucideIcons.filePlus,
              title: '新建材料',
              onPress: () => Navigator.of(sheet).pop(QuickCreateKind.material),
            ),
            ZhixinSheetOption(
              key: const ValueKey('quick-create-discussion'),
              icon: FLucideIcons.messageSquarePlus,
              title: '新建讨论',
              onPress: () =>
                  Navigator.of(sheet).pop(QuickCreateKind.discussion),
            ),
            ZhixinSheetOption(
              key: const ValueKey('quick-create-question'),
              icon: FLucideIcons.squarePen,
              title: '新建题目',
              onPress: () => Navigator.of(sheet).pop(QuickCreateKind.question),
            ),
            ZhixinSheetOption(
              key: const ValueKey('quick-create-todo'),
              icon: FLucideIcons.listPlus,
              title: '新建待办',
              onPress: () => Navigator.of(sheet).pop(QuickCreateKind.todo),
            ),
          ],
        ),
      ],
    ),
  );
}
