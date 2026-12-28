import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../../domain/rules/discussion_search.dart' show DiscussionMatch;
import 'discussion_chat.dart';
import 'discussion_draft.dart';

/// 从“记录”打开的讨论：同一条记录，可以继续发消息。
///
/// 标题栏、状态行与输入区都由 [DiscussionChat] 自己排出：更多操作与题目卡要读
/// 当前消息与记录，放在页面外面够不着这些状态。
class DiscussionPage extends StatelessWidget {
  const DiscussionPage({
    super.key,
    this.conversationId,
    this.initialMessageId,
    this.initialMatch,
    this.planItemId,
    this.startNew = false,
    this.initialText = '',
    this.initialDocumentId,
    this.initialImages = const [],
    this.autoSend = true,
    this.initialMaterialId,
    this.initialPageNo,
    this.onSubmitted,
    this.draftHandoff,
  }) : assert(conversationId != null || startNew, '打开讨论要给出记录编号，或者明确说这是新讨论');

  final String? conversationId;
  final String? initialMessageId;
  final DiscussionMatch? initialMatch;
  final String? planItemId;
  final bool startNew;

  /// 首页、材料页或外部入口带进来的文字与图片：进页面时先摆进输入区。
  final String initialText;
  final String? initialDocumentId;
  final List<XFile> initialImages;
  final bool autoSend;

  /// 从材料页“就这一页提问”进入时带上的材料与页码：首条消息与后续提问都按
  /// 这一页取上下文，输入条上方写“关于《材料名》第 N 页”。
  final String? initialMaterialId;
  final int? initialPageNo;

  /// 首条消息写进记录之后回调，原入口用它清空已经转进讨论的草稿。
  final VoidCallback? onSubmitted;
  final DraftHandoff? draftHandoff;

  @override
  Widget build(BuildContext context) {
    return DiscussionChat(
      conversationId: conversationId,
      initialMessageId: initialMessageId,
      initialMatch: initialMatch,
      planItemId: planItemId,
      startNew: startNew,
      initialText: initialText,
      initialDocumentId: initialDocumentId,
      initialImages: initialImages,
      autoSend: autoSend,
      initialMaterialId: initialMaterialId,
      initialPageNo: initialPageNo,
      onSubmitted: onSubmitted,
      draftHandoff: draftHandoff,
    );
  }
}
