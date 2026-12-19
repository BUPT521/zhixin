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
/// 同一条记录可以有多个入口时用各自的入口表达：学习页分首次进入与独立重做，
/// 讨论分已有记录与新讨论，材料详情带不带页码范围由参数决定。
library;

import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../application/plan_search.dart';
import 'about_page.dart';
import 'account_page.dart';
import 'camera_capture_page.dart';
import 'cloud_backup_page.dart';
import 'developer_page.dart';
import 'discussion_page.dart';
import 'embedding_settings_page.dart';
import 'feedback_page.dart';
import 'goal_page.dart';
import 'learning_page.dart';
import 'legal_document.dart';
import 'materials_page.dart';
import 'memory_page.dart';
import '../shared/search_page_frame.dart';
import 'model_api_keys_page.dart';
import 'all_items_page.dart';
import 'plan_page.dart';
import 'search_page.dart';
import 'question_crop_page.dart';
import 'settings_page.dart';
import '../shared/space_switch_guard.dart';
import 'study_stats_page.dart';
import '../design/theme.dart';
import 'trash_page.dart';
import '../../domain/models/question.dart' show LearningRoundKind;

export 'plan_entry.dart' show openPlanItem;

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

/// 打开一条讨论：整页不淡入，只有标题栏与内容各自就位。
///
/// 首页与讨论页铺同一层点阵纸、同一种页面底色，两者落在同一处：整页做不透明度
/// 动画时，两页的点阵在过渡途中叠在一起，读者看到的是两层内容互相透出来，纸和
/// 底色却没有变化。所以路由一开始就把讨论页整页摆上去，纸与底色第一帧就在原处，
/// 标题栏与正文由 [DiscussionChat] 按这条路由的动画各自归位；返回时反过来先让
/// 内容退出，再撤掉整页，露出的仍是同一张纸。系统开减少动态效果时两个时长都取零。
Future<T?> _pushConversation<T>(BuildContext context, WidgetBuilder builder) {
  final reduceMotion = context.reduceMotion;
  return Navigator.of(context).push<T>(
    PageRouteBuilder<T>(
      transitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 300),
      reverseTransitionDuration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 220),
      pageBuilder: (context, animation, secondaryAnimation) =>
          SpaceSwitchGuard(child: builder(context)),
      transitionsBuilder: (context, animation, secondaryAnimation, child) =>
          child,
    ),
  );
}

/// 打开学习页：原题、历次尝试与这一次的提示。
Future<void> openLearning(
  BuildContext context,
  String questionId, {
  String? planItemId,
  bool reviewMode = false,
  bool startRedo = false,
  LearningRoundKind? reviewKind,
  List<String>? reviewQueue,
  int reviewIndex = 0,
  bool fromDiscussion = false,
}) => _push<void>(
  context,
  (_) => LearningPage(
    questionId: questionId,
    planItemId: planItemId,
    reviewMode: reviewMode,
    startRedo: startRedo,
    reviewKind: reviewKind,
    reviewQueue: reviewQueue,
    reviewIndex: reviewIndex,
    fromDiscussion: fromDiscussion,
  ),
);

/// 打开学习页并直接进入独立重做（先不看上次答案）。
Future<void> openLearningRedo(BuildContext context, String questionId) =>
    _push<void>(
      context,
      (_) => LearningPage(
        questionId: questionId,
        reviewMode: true,
        startRedo: true,
      ),
    );

/// 开始一轮主动复习：本轮题号在进入第一题前固定，逐题替换当前页。
Future<void> openReviewRound(
  BuildContext context,
  List<String> questionIds, {
  LearningRoundKind kind = LearningRoundKind.active,
  int startIndex = 0,
}) {
  if (questionIds.isEmpty) return Future.value();
  final index = startIndex.clamp(0, questionIds.length - 1).toInt();
  return _push<void>(
    context,
    (_) => LearningPage(
      questionId: questionIds[index],
      reviewMode: true,
      reviewQueue: questionIds,
      reviewKind: kind,
      reviewIndex: index,
    ),
  );
}

/// 主动复习换到下一题：保留同一组题号，替换当前页，退出直接回到入口。
Future<void> replaceReviewQuestion(
  BuildContext context,
  List<String> questionIds, {
  LearningRoundKind kind = LearningRoundKind.active,
  int index = 0,
}) => Navigator.of(context).pushReplacement<void, void>(
  MaterialPageRoute<void>(
    builder: (routeContext) => SpaceSwitchGuard(
      child: LearningPage(
        questionId: questionIds[index],
        reviewMode: true,
        reviewQueue: questionIds,
        reviewKind: kind,
        reviewIndex: index,
      ),
    ),
  ),
);

/// 打开一个学习目标：掌握度分布、本目标事项、材料与讨论都在这一页。
Future<void> openGoalPage(BuildContext context, String goalId) =>
    _push<void>(context, (_) => GoalPage(goalId: goalId));

/// 打开全部学习事项：从今天的“快到期的事项”进入，按截止日期分组。
Future<void> openAllItemsPage(BuildContext context) =>
    _push<void>(context, (_) => const AllItemsPage());

/// 打开一条已有讨论。
Future<void> openDiscussion(
  BuildContext context,
  String conversationId, {
  String? planItemId,
}) => _pushConversation(
  context,
  (_) => DiscussionPage(conversationId: conversationId, planItemId: planItemId),
);

/// 从首页或外部入口带着文字与图片开一条新讨论；首条消息写进记录后回调调用方清草稿。
Future<void> openNewDiscussion(
  BuildContext context, {
  String initialText = '',
  List<XFile> initialImages = const [],
  bool autoSend = true,
  String? materialId,
  int? pageNo,
  String? planItemId,
  VoidCallback? onSubmitted,
}) => _pushConversation(
  context,
  (_) => DiscussionPage(
    startNew: true,
    planItemId: planItemId,
    initialText: initialText,
    initialImages: initialImages,
    autoSend: autoSend,
    initialMaterialId: materialId,
    initialPageNo: pageNo,
    onSubmitted: onSubmitted,
  ),
);

/// 打开一份材料的详情；可按页码或片段范围定位。
Future<void> openMaterial(
  BuildContext context,
  String materialId, {
  int? pageNo,
  int? pageFrom,
  int? pageTo,
  String? stepTitle,
  String? planItemId,
  String? citationQuote,
  bool? citationVerified,
}) => _push<void>(
  context,
  (_) => MaterialDetailPage(
    materialId: materialId,
    pageFrom: pageFrom ?? pageNo,
    pageTo: pageTo ?? pageNo,
    stepTitle: stepTitle,
    planItemId: planItemId,
    citationQuote: citationQuote,
    citationVerified: citationVerified,
  ),
);

/// 宽屏学习库右栏里的题目页：与 [openLearning] 和 [openLearningRedo] 打开的是
/// 同一个页面，只是放进右栏自己的导航里（界面重设计方案第 6 节）。
Widget questionDetailPane(String questionId, {bool redo = false}) =>
    SpaceSwitchGuard(
      child: redo
          ? LearningPage(
              questionId: questionId,
              reviewMode: true,
              startRedo: true,
            )
          : LearningPage(questionId: questionId),
    );

Widget sourceReader(
  String id, {
  int? page,
  String? quote,
  bool? verified,
  required int jump,
  required TextEditingController draft,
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

/// 打开一条学习事项的详情；安排页本身仍是底栏页，详情走这个入口。
Future<void> openPlanDetail(BuildContext context, String itemId) =>
    _push<void>(context, (_) => PlanPage.detail(itemId: itemId));

/// 打开设置页。
Future<void> openSettings(BuildContext context) =>
    _push<void>(context, (_) => const SettingsPage());

/// 打开开发者模式；入口在“关于”页连点版本号七次解锁之后才出现在设置页。
Future<void> openDeveloperSettings(BuildContext context) =>
    _push<void>(context, (_) => const DeveloperPage());

Future<void> openModelApiKeys(BuildContext context) =>
    _push<void>(context, (_) => const ModelApiKeysPage());

/// 打开记忆页。
Future<void> openMemory(BuildContext context) =>
    _push<void>(context, (_) => const MemoryPage());

/// 打开回收站页：保留期内可还原，过期或提前清理后本机不可恢复。
/// 打开学习统计页：今日、本周与各模式时长，掌握度分布和手动补录。
Future<void> openStudyStats(BuildContext context) =>
    _push<void>(context, (_) => const StudyStatsPage());

Future<void> openTrash(BuildContext context) =>
    _push<void>(context, (_) => const TrashPage());

/// 打开关于与许可页。
Future<void> openAbout(BuildContext context) =>
    _push<void>(context, (_) => const AboutPage());

/// 打开用户须知：首次启动的同意对话框、设置页“诊断与隐私”与本机模式下的账号页。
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
  String identifier = '',
}) => _push<void>(
  context,
  (_) => AccountPage(initialReset: reset, initialIdentifier: identifier),
);

/// 打开云端备份页：上传、列出、下载恢复与删除服务端保存的整库备份。
Future<void> openCloudBackup(BuildContext context) =>
    _push<void>(context, (_) => const CloudBackupPage());

/// 打开语义索引设置页。
Future<void> openEmbeddingSettings(BuildContext context) =>
    _push<void>(context, (_) => const EmbeddingSettingsPage());

/// 打开反馈页：正文必填，可附联系邮箱与本机诊断摘要，不要求登录。
Future<void> openFeedback(BuildContext context) =>
    _push<void>(context, (_) => const FeedbackPage());

/// 各入口只指定初始范围和已有的页面操作。
Future<void> openSearchPage(
  BuildContext context, {
  SearchRange range = SearchRange.all,
  ValueNotifier<PlanFilter>? planFilter,
  Future<void> Function(String)? onOpenLearning,
  Future<void> Function(String)? onOpenDiscussion,
  Future<void> Function(String)? onOpenLearningRedo,
}) => _push<void>(
  context,
  (route) => SearchPage(
    initialRange: range,
    planFilter: planFilter,
    onOpenLearning: onOpenLearning ?? (id) => openLearning(route, id),
    onOpenDiscussion: onOpenDiscussion ?? (id) => openDiscussion(route, id),
    onOpenLearningRedo:
        onOpenLearningRedo ?? (id) => openLearningRedo(route, id),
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
}) => _push<QuestionCropResult>(
  context,
  (_) => QuestionCropPage(
    sourcePath: sourcePath,
    outputDir: outputDir,
    allowRetake: allowRetake,
  ),
  fullscreenDialog: true,
);
