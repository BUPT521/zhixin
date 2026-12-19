import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/zhixin_sheet.dart';
import '../design/zhixin_sheet_options.dart';
import '../shared/workspace_widgets.dart';

/// 底栏右侧加号里可以新建的三类内容。
enum QuickCreateKind { material, discussion, question }

/// 新建菜单：材料、讨论与题目都从这里开始，具体表单与写入沿用各自的入口。
///
/// 取消时返回 null；选中之后由调用方打开对应流程，这里不直接写任何记录。
Future<QuickCreateKind?> showQuickCreateSheet(BuildContext context) {
  return showZhixinSheet<QuickCreateKind>(
    context: context,
    title: '新建',
    subtitle: '新建一份材料、一条讨论或一道题目。',
    builder: (sheet) => ZhixinSheetList(
      children: [
        GroupCard(
          children: [
            ZhixinSheetOption(
              key: const ValueKey('quick-create-material'),
              icon: FLucideIcons.filePlus,
              title: '新建材料',
              subtitle: '导入 PDF、Word、PPT，或粘贴原文',
              onPress: () => Navigator.of(sheet).pop(QuickCreateKind.material),
            ),
            ZhixinSheetOption(
              key: const ValueKey('quick-create-discussion'),
              icon: FLucideIcons.messageSquarePlus,
              title: '新建讨论',
              subtitle: '从一个问题开始，可以附带图片与文件',
              onPress: () =>
                  Navigator.of(sheet).pop(QuickCreateKind.discussion),
            ),
            ZhixinSheetOption(
              key: const ValueKey('quick-create-question'),
              icon: FLucideIcons.squarePen,
              title: '新建题目',
              subtitle: '写下题干或添加题图，保存后进入学习',
              onPress: () => Navigator.of(sheet).pop(QuickCreateKind.question),
            ),
          ],
        ),
      ],
    ),
  );
}
