import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import 'discussion_draft.dart';
import 'navigation.dart';

/// 右侧始终保留相同的元素和控制器。窗口变窄时只移除左边的阅读器。
class SourcePanes extends StatefulWidget {
  const SourcePanes({
    super.key,
    required this.materialId,
    required this.page,
    required this.child,
    this.onPage,
  });
  final String? materialId;
  final int? page;
  final Widget child;
  final void Function(String, int)? onPage;
  @override
  State<SourcePanes> createState() => SourcePanesState();
}

class SourcePanesState extends State<SourcePanes> {
  // 切换引用时各材料保留自己的提问，关闭当前分栏时一并释放。
  final _drafts = <String, QuestionEntryDraft>{};

  @override
  void dispose() {
    for (final draft in _drafts.values) {
      draft.dispose();
    }
    super.dispose();
  }

  String? _id;
  int? _page;
  String? _quote;
  bool? _verified;
  int _jump = 0;
  bool _wide = false;

  @override
  void didUpdateWidget(SourcePanes oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.materialId != widget.materialId ||
        oldWidget.page != widget.page && widget.page != _page) {
      _id = null;
      _page = null;
      _quote = null;
      _verified = null;
      // 阅读页按 key 保留自己的当前页；父级改选的页码不是左侧自己翻页，
      // 只改 pageFrom 不会让已经挂载的阅读页离开旧页，必须换一个新的阅读页。
      _jump++;
    }
  }

  bool locate(String id, int page, {String? quote, bool? verified}) {
    if (!_wide) return false;
    setState(() {
      _id = id;
      _page = page;
      _quote = quote;
      _verified = verified;
      _jump++;
    });
    return true;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final id = _id ?? widget.materialId;
      _wide = box.maxWidth >= 900;
      final split = _wide && id != null;
      return Row(
        children: [
          if (split) ...[
            Expanded(
              child: HeroMode(
                enabled: false,
                child: sourceReader(
                  id,
                  page: _page ?? widget.page,
                  quote: _quote,
                  verified: _verified,
                  jump: _jump,
                  draft: _drafts.putIfAbsent(id, QuestionEntryDraft.new),
                  onPage: (n) {
                    if (!mounted) return;
                    setState(() {
                      _page = n;
                      _quote = null;
                      _verified = null;
                    });
                    widget.onPage?.call(id, n);
                  },
                ),
              ),
            ),
            Container(width: 1, color: context.zhixin.colors.outlineVariant),
          ],
          Expanded(key: const ValueKey('source-work'), child: widget.child),
        ],
      );
    },
  );
}
