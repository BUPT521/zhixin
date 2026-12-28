import 'package:material_ui/material_ui.dart';

import '../../domain/models/material.dart' show MaterialSourceKind;
import '../design/zhixin_select.dart';

/// 列表按实际保存的类型调整筛选，再打开详情。
typedef ImportedMaterial = ({String id, MaterialSourceKind kind});

/// 图片、语音和粘贴共用保存选项，文件导入则沿用文件本身的格式。
class MaterialSaveAs extends StatelessWidget {
  const MaterialSaveAs({
    super.key,
    required this.value,
    required this.onChanged,
    this.source = MaterialSourceKind.text,
    this.allowMarkdown = false,
  });

  final MaterialSourceKind value;
  final MaterialSourceKind source;
  final bool allowMarkdown;
  final ValueChanged<MaterialSourceKind>? onChanged;

  @override
  Widget build(BuildContext context) {
    final change = onChanged;
    return ZhixinSelect<MaterialSourceKind>(
      label: '保存为',
      value: value,
      options: {
        source: allowMarkdown ? '纯文本' : '材料',
        if (allowMarkdown) MaterialSourceKind.markdown: 'Markdown',
        MaterialSourceKind.manual: '笔记',
      },
      onChange: change == null ? null : (kind) => change(kind ?? value),
    );
  }
}
