/// 导航入口：页面之间只经由这里互相打开。
///
/// 页面文件名与打开它的函数一一对应，签名只带目标页面需要的参数；页面不再
/// 直接 import 另一个页面，也不再各自构造 `MaterialPageRoute`。路由只在
/// [_push] 里构造一次，以后统一换过渡动画只改这一处。
///
/// 这里只做路由：需要先读数据、推进状态或判断去向的入口放到页面侧自己的文件，
/// 由本文件转出同一个名字（见 `plan_entry.dart` 的 [openPlanItem]）。导航层因此
/// 不依赖应用服务，也不在打开页面之前改业务状态。
///
/// 同一条记录可以有多个入口时用各自的入口表达：讨论分已有记录与新讨论，材料
/// 详情带不带页码范围由参数决定。
library;

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../domain/models/study.dart' show Tag;
import '../../domain/rules/discussion_search.dart' show DiscussionMatch;
import '../design/zhixin_header.dart';
import '../shared/workspace_widgets.dart' show DetailScaffold;
import 'about_page.dart';
import 'account_page.dart';
import 'camera_capture_page.dart';
import 'cloud_backup_page.dart';
import 'transfer_page.dart';
import 'developer_page.dart';
import 'discussion_page.dart';
import 'discussion_draft.dart';
import 'embedding_settings_page.dart';
import 'feedback_page.dart';
import 'learning_page.dart';
import 'legal_document.dart';
import 'material_pdf_view.dart';
import 'materials_page.dart';
import 'memory_page.dart';
import '../shared/search_page_frame.dart';
import 'model_api_keys_page.dart';
import 'model_usage_page.dart';
import 'search_page.dart';
import 'question_crop_page.dart';
import 'settings_page.dart';
import '../shared/space_switch_guard.dart';
import '../design/theme.dart';
import 'trash_page.dart';

export 'plan_entry.dart' show openPlanDetail, openPlanItem;

/// 打开一页：路由类型与全屏设置只在这里出现。
Future<T?> _push<T>(
  BuildContext context,
  WidgetBuilder builder, {
  bool fullscreenDialog = false,
}) => Navigator.of(context).push<T>(
  MaterialPageRoute<T>(
    builder: (routeContext) => SpaceSwitchGuard(child: builder(routeContext)),
    fullscreenDialog: fullscreenDialog,
  ),
);

/// 搜索、多选和长内容共用详情页的返回导航、阅读宽度与键盘避让。
Future<T?> showTaskPage<T>({
  required BuildContext context,
  required String title,
  String? subtitle,
  Widget? trailing,
  required WidgetBuilder builder,
}) => _push<T>(
  context,
  (_) => DetailScaffold(
    header: ZhixinHeader(
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      showBack: true,
      actions: [?trailing],
    ),
    child: Builder(
      builder: (context) {
        final theme = context.zhixin;
        return Padding(
          padding: theme.space.scrollInsets(context, bottom: 0),
          child: MediaQuery.removePadding(
            context: context,
            removeTop: true,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 横屏或键盘弹出时保留输入框和操作区，外层可滚动。保持组件树稳定，避免输入失焦。
                final minimum = MediaQuery.textScalerOf(context).scale(240);
                final body = builder(context);
                final content = Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (subtitle != null)
                      Padding(
                        padding: EdgeInsets.only(bottom: theme.space.md),
                        child: Text(
                          subtitle,
                          style: theme.text.bodySmall.copyWith(
                            color: theme.colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    Expanded(child: body),
                  ],
                );
                return SingleChildScrollView(
                  primary: false,
                  child: SizedBox(
                    height: constraints.maxHeight < minimum
                        ? minimum
                        : constraints.maxHeight,
                    child: content,
                  ),
                );
              },
            ),
          ),
        );
      },
    ),
  ),
);

/// 打开全屏可缩放的 PDF 原件阅读视图，返回退出时停留的页码。
Future<int?> showMaterialPdfViewer(
  BuildContext context, {
  required String filePath,
  required String title,
  required int initialPage,
}) => _push<int>(
  context,
  (_) => MaterialPdfFullscreenPage(
    filePath: filePath,
    title: title,
    initialPage: initialPage,
  ),
);

/// 打开一条讨论：整页不淡入，只有标题栏与内容各自就位。
///
/// 首页与讨论页铺同一层点阵纸、同一种页面底色，两者落在同一处：整页做不透明度
/// 动画时，两页的点阵在过渡途中叠在一起，读者看到的是两层内容互相透出来，纸和
/// 底色却没有变化。所以路由一开始就把讨论页整页摆上去，纸与底色第一帧就在原处，
/// 标题栏与正文由 [DiscussionChat] 按这条路由的动画各自归位；返回时反过来先让
/// 内容退出，再撤掉整页，露出的仍是同一张纸。系统开减少动态效果时两个时长都取零。
Future<T?> _pushConversation<T>(BuildContext context, WidgetBuilder builder) {
  final motion = context.zhixin.motion;
  return Navigator.of(context).push<T>(
    PageRouteBuilder<T>(
      transitionDuration: context.motionOf(motion.page),
      reverseTransitionDuration: context.motionOf(motion.emphasized),
      pageBuilder: (context, animation, secondaryAnimation) =>
          SpaceSwitchGuard(child: builder(context)),
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          child,
    ),
  );
}

/// 打开学习页：原题、历次作答、简要提示、完整讲解与批改判定。
Future<void> openLearning(
  BuildContext context,
  String questionId, {
  String? sourcePageId,
  String? planItemId,
  String? fromConversationId,
}) => _push<void>(
  context,
  (_) => LearningPage(
    questionId: questionId,
    sourcePageId: sourcePageId,
    planItemId: planItemId,
    fromConversationId: fromConversationId,
  ),
);

/// 打开学习页并直接开始一次新作答：清掉旧草稿，从空白写起。
Future<void> openFreshAttempt(
  BuildContext context,
  String questionId, {
  String? planItemId,
}) => _push<void>(
  context,
  (_) => LearningPage(
    questionId: questionId,
    planItemId: planItemId,
    startFreshAttempt: true,
  ),
);

/// 打开一条已有讨论。
Future<void> openDiscussion(
  BuildContext context,
  String conversationId, {
  String? planItemId,
  String? initialMessageId,
  DiscussionMatch? initialMatch,
}) => _pushConversation(
  context,
  (_) => DiscussionPage(
    conversationId: conversationId,
    planItemId: planItemId,
    initialMessageId: initialMessageId,
    initialMatch: initialMatch,
  ),
);

/// 从已有输入框进入时，只有第一条消息写进记录后才清空原处的提问。
Future<void> openNewDiscussion(
  BuildContext context, {
  String initialText = '',
  String? initialDocumentId,
  List<XFile> initialImages = const [],
  bool autoSend = true,
  String? materialId,
  int? pageNo,
  String? planItemId,
  VoidCallback? onSubmitted,
  QuestionEntryDraft? draft,
}) {
  final resume = draft?.selected != null;
  final handoff = draft?.handOff(
    materialId: materialId,
    pageNo: pageNo,
    onSubmitted: onSubmitted,
  );
  return _pushConversation(
    context,
    (_) => DiscussionPage(
      startNew: true,
      planItemId: planItemId,
      initialText: initialText,
      initialDocumentId: initialDocumentId,
      initialImages: initialImages,
      autoSend: autoSend && !resume,
      initialMaterialId: resume ? null : materialId,
      initialPageNo: resume ? null : pageNo,
      onSubmitted: handoff?.onSubmitted ?? onSubmitted,
      draftHandoff: handoff,
    ),
  );
}

/// 打开一份材料的详情；可按页码或片段范围定位。
Future<void> openMaterial(
  BuildContext context,
  String materialId, {
  String? fromMessageId,
  int? pageNo,
  int? pageFrom,
  int? pageTo,
  String? stepTitle,
  String? searchText,
  String? planItemId,
  String? citationQuote,
  bool? citationVerified,
}) => _push<void>(
  context,
  (_) => MaterialDetailPage(
    materialId: materialId,
    fromMessageId: fromMessageId,
    pageFrom: pageFrom ?? pageNo,
    pageTo: pageTo ?? pageNo,
    stepTitle: stepTitle,
    searchText: searchText,
    planItemId: planItemId,
    citationQuote: citationQuote,
    citationVerified: citationVerified,
  ),
);

/// 宽屏学习库右栏里的题目页：与 [openLearning] 和 [openFreshAttempt] 打开的是
/// 同一个页面，只是放进右栏自己的导航里（界面重设计方案第 6 节）。
Widget questionDetailPane(String questionId, {bool freshAttempt = false}) =>
    SpaceSwitchGuard(
      child: LearningPage(
        questionId: questionId,
        startFreshAttempt: freshAttempt,
      ),
    );

Widget sourceReader(
  String id, {
  int? page,
  String? quote,
  bool? verified,
  required int jump,
  required QuestionEntryDraft draft,
  required ValueChanged<int> onPage,
}) => MaterialDetailPage(
  key: ValueKey((id, jump)),
  draft: draft,
  materialId: id,
  pageFrom: page,
  citationQuote: quote,
  citationVerified: verified,
  onPage: onPage,
);

/// 宽屏学习库右栏里的材料页，与 [openMaterial] 不带页码时相同。
Widget materialDetailPane(String materialId) =>
    SpaceSwitchGuard(child: MaterialDetailPage(materialId: materialId));

/// 宽屏学习库右栏里的讨论页，与 [openDiscussion] 相同。
Widget discussionDetailPane(String conversationId) =>
    SpaceSwitchGuard(child: DiscussionPage(conversationId: conversationId));

/// 打开设置页。
Future<void> openSettings(BuildContext context) =>
    _push<void>(context, (_) => const SettingsPage());

/// 打开开发者模式；入口在“关于”页连点版本号七次解锁之后才出现在设置页。
Future<void> openDeveloperSettings(BuildContext context) =>
    _push<void>(context, (_) => const DeveloperPage());

Future<void> openModelUsage(BuildContext context) =>
    _push<void>(context, (_) => const ModelUsagePage());

Future<void> openModelApiKeys(BuildContext context) =>
    _push<void>(context, (_) => const ModelApiKeysPage());

/// 打开记忆页。
Future<void> openMemory(BuildContext context) =>
    _push<void>(context, (_) => const MemoryPage());

/// 打开回收站页：保留期内可还原，过期或提前清理后本机不可恢复。
Future<void> openTrash(BuildContext context) =>
    _push<void>(context, (_) => const TrashPage());

/// 打开关于与许可页。
Future<void> openAbout(BuildContext context) =>
    _push<void>(context, (_) => const AboutPage());

/// 打开用户须知：首次启动的同意对话框、设置页“隐私与更新”与本机模式下的账号页。
///
/// 同意对话框自己带勾选框，打开文档时传 [allowAgree] 为假，避免在文档页里直接
/// 同意；设置页与账号页的同意入口把它留作真。
Future<void> openUserTerms(BuildContext context, {bool allowAgree = true}) =>
    _push<void>(
      context,
      (_) => LegalDocumentPage.terms(allowAgree: allowAgree),
    );

/// 打开隐私政策。
Future<void> openPrivacyPolicy(BuildContext context) =>
    _push<void>(context, (_) => LegalDocumentPage.privacy());

/// 打开账号与云同步页：登录注册、同步状态与云端数据操作。
///
/// [reset] 为真时直接落在找回密码的表单上，首次启动引导的“忘记密码”走这一条；
/// [identifier] 是带过去预填的邮箱。
Future<void> openAccount(
  BuildContext context, {
  bool reset = false,
  bool addAccount = false,
  String identifier = '',
}) => _push<void>(
  context,
  (_) => AccountPage(
    initialReset: reset,
    initialIdentifier: identifier,
    addAccount: addAccount,
  ),
);

Future<void> openTransfers(
  BuildContext context, {
  String? hash,
  String? name,
}) => _push<void>(context, (_) => TransferPage(hash: hash, name: name));

/// 打开云端备份页：上传、列出、下载恢复与删除服务端保存的整库备份。
Future<void> openCloudBackup(BuildContext context) =>
    _push<void>(context, (_) => const CloudBackupPage());

/// 打开语义索引设置页。
Future<void> openEmbeddingSettings(BuildContext context) =>
    _push<void>(context, (_) => const EmbeddingSettingsPage());

/// 打开反馈页：正文必填，可附联系邮箱与本机诊断摘要，不要求登录。
Future<void> openFeedback(BuildContext context) =>
    _push<void>(context, (_) => const FeedbackPage());

/// 学习库可带入当前常用标签，其他入口默认查找本机全部记录。
Future<void> openSearchPage(
  BuildContext context, {
  SearchRange range = SearchRange.all,
  VoidCallback? onStartQuestion,
  Tag? initialGoal,
  Future<void> Function(String)? onOpenLearning,
  Future<void> Function(String)? onOpenDiscussion,
  Future<void> Function(String)? onOpenFreshAttempt,
}) => _push<void>(
  context,
  (route) => SearchPage(
    initialRange: range,
    onStartQuestion: onStartQuestion == null
        ? null
        : () {
            if (ModalRoute.isCurrentOf(route) != true) return;
            Navigator.of(route).pop();
            if (context.mounted) onStartQuestion();
          },
    initialGoal: initialGoal,
    onOpenLearning: onOpenLearning ?? (id) => openLearning(route, id),
    onOpenDiscussion: onOpenDiscussion ?? (id) => openDiscussion(route, id),
    onOpenMessage: (id, messageId, match) => openDiscussion(
      route,
      id,
      initialMessageId: messageId,
      initialMatch: match,
    ),
    onOpenFreshAttempt:
        onOpenFreshAttempt ?? (id) => openFreshAttempt(route, id),
  ),
);

/// 打开应用内相机；取消或没有拍到时返回 null。
Future<XFile?> openCameraCapture(BuildContext context) => _push<XFile>(
  context,
  (_) => const CameraCapturePage(),
  fullscreenDialog: true,
);

/// 打开框选页；用户取消时返回 null，确认时返回裁剪结果。
Future<QuestionCropResult?> openQuestionCrop(
  BuildContext context, {
  required String sourcePath,
  required String outputDir,
  bool allowRetake = false,
  CropSubject subject = CropSubject.question,
}) => _push<QuestionCropResult>(
  context,
  (_) => QuestionCropPage(
    sourcePath: sourcePath,
    outputDir: outputDir,
    allowRetake: allowRetake,
    subject: subject,
  ),
  fullscreenDialog: true,
);
