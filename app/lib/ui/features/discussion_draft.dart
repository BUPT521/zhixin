import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart' show Tag;
import 'discussion_attachments.dart';

/// 只交还给发起这次提问的输入框，不建讨论，也不带到别的入口。
class NewQuestionDraft {
  const NewQuestionDraft({
    required this.input,
    required this.images,
    required this.documents,
    required this.tags,
    required this.materialId,
    required this.pageNo,
  });

  final TextEditingValue input;
  final List<XFile> images;
  final Set<String> documents;
  final List<Tag> tags;
  final String? materialId;
  final int? pageNo;

  bool get hasExtras =>
      images.isNotEmpty || documents.isNotEmpty || tags.isNotEmpty;
  bool get hasSelections => hasExtras || materialId != null;

  String get selectionLabel => [
    if (images.isNotEmpty) '${images.length} 张图片',
    if (documents.isNotEmpty) '${documents.length} 份文件',
    if (tags.isNotEmpty) '${tags.length} 个标签',
    if (materialId != null) '已选材料',
    if (!hasSelections) '未选材料',
  ].join('、');
}

typedef DraftHandoff = ({
  NewQuestionDraft initial,
  ValueChanged<NewQuestionDraft> onReturn,
  VoidCallback onSubmitted,
});

/// 首页和每份材料各有自己的提问草稿。输入变化或再次进入讨论后，
/// 上一次迟到的写入不能清空这一次的问题，即使重新输入的是同一句话。
class QuestionEntryDraft extends ChangeNotifier {
  QuestionEntryDraft() {
    input.addListener(() {
      if (input.text == _text) return;
      _text = input.text;
      _revision++;
    });
  }

  final input = TextEditingController();
  String _text = '';
  int _revision = 0;
  NewQuestionDraft? _selected;
  NewQuestionDraft? get selected => _selected;
  ValueNotifier<int>? _space;
  int? get spaceVersion => _space?.value;

  // 宽屏收窄时，左栏暂时不显示，草稿仍须随原来的资料库一起清空。
  void bindSpace(ValueNotifier<int> space) {
    if (_space == space) return;
    _space?.removeListener(clear);
    if (_space != null) clear();
    _space = space..addListener(clear);
  }

  DraftHandoff handOff({
    String? materialId,
    int? pageNo,
    VoidCallback? onSubmitted,
  }) {
    var revision = ++_revision;
    return (
      initial: NewQuestionDraft(
        input: input.value.copyWith(composing: TextRange.empty),
        images: _selected?.images ?? const [],
        documents: _selected?.documents ?? const {},
        tags: _selected?.tags ?? const [],
        materialId: _selected?.materialId,
        pageNo: _selected?.pageNo,
      ),
      onReturn: (draft) {
        if (_revision != revision) return;
        // 只问原页时继续跟随翻页。另选或移除了材料时保留选择，发送前再次核对。
        _selected =
            draft.hasExtras ||
                draft.materialId != materialId ||
                draft.pageNo != pageNo
            ? draft
            : null;
        input.value = draft.input;
        revision = _revision;
        notifyListeners();
      },
      onSubmitted: () {
        if (_revision != revision) return;
        clear();
        onSubmitted?.call();
      },
    );
  }

  void clearSelections() {
    _revision++;
    _selected = null;
    notifyListeners();
  }

  void clear() {
    input.clear();
    clearSelections();
  }

  @override
  void dispose() {
    _revision++;
    _space?.removeListener(clear);
    input.dispose();
    super.dispose();
  }
}

/// 一条讨论在当前空间内共用一份输入。页面退出时写入可能尚未完成，
/// 因此重新进入时沿用这份输入和发送状态，由原来的写入回调确认结果。
class DiscussionDraft extends ChangeNotifier {
  DiscussionDraft._(this._version, this._drafts, this._id) {
    _version.addListener(_reset);
    input.addListener(_trackText);
  }

  static final _byScope = Expando<Map<String, DiscussionDraft>>();

  static DiscussionDraft open(AppScopeState scope, String? id) {
    final drafts = _byScope[scope] ??= {};
    // 新讨论在首条消息写入之前没有编号，各个入口的输入彼此独立。
    if (id == null) return DiscussionDraft._(scope.dataVersion, drafts, null);
    return drafts[id] ??= DiscussionDraft._(scope.dataVersion, drafts, id);
  }

  final ValueNotifier<int> _version;
  final Map<String, DiscussionDraft> _drafts;
  String? _id;
  final input = TextEditingController();
  late final attachments = DiscussionAttachments(onChanged: notifyListeners);
  bool get hasContent =>
      input.text.isNotEmpty ||
      attachments.picked.isNotEmpty ||
      attachments.documents.isNotEmpty;
  bool _sending = false;
  bool get sending => _sending;
  int _revision = 0;
  String _text = '';

  void _trackText() {
    if (_text == input.text) return;
    _text = input.text;
    _revision++;
  }

  int beginSend() {
    _sending = true;
    notifyListeners();
    return _revision;
  }

  void submitted(String id, int submittedRevision) {
    if (_id == null) {
      _id = id;
      _drafts[id] = this;
    }
    // 写入期间继续输入、甚至删掉重写了相同的话，都属于下一问。
    if (_revision == submittedRevision) input.clear();
    attachments.clear();
    attachments.documents.clear();
    notifyListeners();
  }

  void _reset() {
    input.clear();
    attachments.clear();
    attachments.documents.clear();
    notifyListeners();
    _releaseIfUnused();
  }

  void finishSend() {
    _sending = false;
    notifyListeners();
    _releaseIfUnused();
  }

  void detach(VoidCallback listener) {
    removeListener(listener);
    _releaseIfUnused();
  }

  void _releaseIfUnused() {
    if (hasListeners || sending) return;
    final id = _id;
    if (id != null) {
      if (hasContent) return;
      _drafts.remove(id);
    }
    _version.removeListener(_reset);
    input.dispose();
    dispose();
  }
}
