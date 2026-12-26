import 'package:flutter/widgets.dart';
import 'package:image_picker/image_picker.dart';

import '../../app_scope.dart';
import '../../domain/models/study.dart' show Tag;
import 'discussion_attachments.dart';

/// 只在首页与它发起的新讨论之间交接。没有发送时不建讨论，也不向其他入口带入。
class HomeQuestionDraft {
  const HomeQuestionDraft({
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

  bool get hasSelections =>
      images.isNotEmpty ||
      documents.isNotEmpty ||
      tags.isNotEmpty ||
      materialId != null;
}

typedef HomeDraftHandoff = ({
  HomeQuestionDraft? initial,
  ValueChanged<HomeQuestionDraft> onReturn,
});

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
