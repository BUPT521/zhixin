import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/services.dart';
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/llm_client.dart';
import '../../app_scope.dart';
import '../../application/continue_service.dart';
import '../../domain/models/question.dart' show LearningRoundKind;
import 'capture_entry.dart';
import 'focus_timer_sheet.dart';
import 'navigation.dart';
import 'now_greeting.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 通知只传一次性随机串、阶段和耗时。原讨论和路由留在发起请求的空间内。
class StudySurface {
  StudySurface(this.context, this.scope, this.home);

  final BuildContext context;
  final AppScopeState scope;
  final VoidCallback home;
  static const channel = MethodChannel('com.zhixin.app/study');
  static StudySurface? _active;
  static bool get supported => defaultTargetPlatform == TargetPlatform.android;
  bool get _current => context.mounted && identical(this, _active);
  int get _epoch => scope.study.continueLast.dataEpoch;
  int _sequence = 0;
  _Tracking? _tracking;

  void attach() {
    if (!supported) return;
    _active = this;
    scope.dataVersion.addListener(_invalidate);
    channel.setMethodCallHandler((call) async {
      if (call.method == 'ready') unawaited(_take());
    });
    unawaited(_take());
    unawaited(_publishWidget());
  }

  void dispose() {
    scope.dataVersion.removeListener(_invalidate);
    if (_active != this) return;
    _invalidate();
    _active = null;
    channel.setMethodCallHandler(null);
  }

  void _invalidate() {
    _sequence++;
    unawaited(_publishWidget());
    if (_tracking != null) {
      _tracking = null;
      unawaited(_invoke<void>('clear'));
    }
  }

  /// 把当前空间的到期总数交给桌面小组件；小组件只显示数量，不缓存题目。
  Future<void> _publishWidget() async {
    if (!_current) return;
    try {
      final due = await scope.chat.learning.dueQuestionCount();
      if (!_current) return;
      await _invoke<void>('widget', {'due': due});
    } catch (_) {
      // 小组件不可用时不影响应用内流程。
    }
  }

  static Future<T?> _invoke<T>(String method, [Object? argument]) async {
    try {
      return await channel.invokeMethod<T>(method, argument);
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  static Future<void> track(
    BuildContext context,
    String id,
    LlmCancelToken request,
  ) async {
    final surface = _active;
    if (surface == null || surface.scope != AppScope.of(context)) return;
    void showTrackingNotice() {
      showActionToast(
        context,
        '已开启本次回答的进度通知',
        label: '关闭提示',
        onPressed: () => finish(request),
      );
    }

    if (surface._tracking?.request == request) return showTrackingNotice();
    final random = Random.secure();
    final token =
        'live-${List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join()}';
    final tracking = _Tracking(
      token,
      id,
      request,
      surface._epoch,
      WeakReference(ModalRoute.of(context)!),
    );
    surface._tracking = tracking;
    final progress = request.progress;
    if (progress != null) progress.onChanged = _updatePhase;
    final posted = await _invoke<bool>('track', {
      'token': token,
      'phase': (progress?.phase ?? AnswerPhase.preparing).name,
      'elapsedMs': progress?.elapsed.inMilliseconds ?? 0,
    });
    if (surface._tracking != tracking) return;
    if (posted != true) {
      surface._tracking = null;
      if (!context.mounted) return;
      showActionToast(
        context,
        '未开启通知，仍可从今天页返回讨论',
        label: '通知设置',
        onPressed: () async {
          final opened = await _invoke<bool>('settings');
          if (opened != true && context.mounted) {
            showToast(context, '请在系统设置中查看知新的通知权限');
          }
        },
      );
    } else if (context.mounted) {
      // 通知已经发出；系统没允许实时更新时说明去哪里打开，别让用户以为通知不生效。
      final canPromote = await _invoke<bool>('canPromote');
      if (!context.mounted || surface._tracking != tracking) return;
      if (canPromote == true) {
        showTrackingNotice();
      } else {
        showActionToast(
          context,
          '已开启进度通知；系统还没允许实时更新，状态栏与流体云不会出现',
          label: '去开启',
          onPressed: () async {
            final opened = await _invoke<bool>('promotionSettings');
            if (opened != true && context.mounted) {
              showToast(context, '请在系统设置的通知页里打开“流体云显示实时活动”');
            }
          },
        );
      }
    }
  }

  static void _updatePhase(AnswerProgress progress) {
    final target = _active?._tracking;
    if (target == null ||
        target.request.progress != progress ||
        target.request.isCancelled) {
      return;
    }
    unawaited(
      _invoke<void>('phase', {
        'token': target.token,
        'phase': progress.phase.name,
      }),
    );
  }

  static void finish(LlmCancelToken request, {bool? complete}) {
    final surface = _active;
    if (surface == null || surface._tracking?.request != request) return;
    final target = surface._tracking!;
    request.progress?.onChanged = null;
    final reading =
        target.route.target?.isCurrent == true &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    if (reading || complete == null || target.epoch != surface._epoch) {
      surface._tracking = null;
      unawaited(_invoke<void>('clear'));
    } else {
      unawaited(surface._finishInBackground(target, complete));
    }
  }

  Future<void> _finishInBackground(_Tracking target, bool complete) async {
    final posted = await _invoke<bool>('finish', complete);
    if (_tracking == target && posted != true) _tracking = null;
  }

  Future<void> _take() async {
    final key = await _invoke<String>('take');
    if (!_current || key == null) return;
    final sequence = ++_sequence;
    final epoch = _epoch;
    bool valid() => _current && _sequence == sequence && _epoch == epoch;
    void unavailable(String message) {
      if (!_current || sequence != _sequence) return;
      if (ModalRoute.of(context)?.isCurrent == true) home();
      showToast(context, message);
    }

    const expired = '学习记录已变化，请从今天页重新选择';
    try {
      final service = scope.study.continueLast;
      if (key.startsWith('live-')) {
        final target = _tracking;
        if (target == null || target.token != key || target.epoch != epoch) {
          unavailable('本次进度提示已失效，请在记录中核对回答');
          return;
        }
        // 先消费匹配的提示，避免查询期间生成结束或记录已删除时留下旧通知。
        finish(target.request);
        final record = await service.conversation(target.id);
        if (!context.mounted || !valid() || record == null) {
          return unavailable(expired);
        }
        if (target.route.target?.isCurrent != true) {
          unawaited(openDiscussion(context, target.id));
        }
        return;
      }
      // 与首页共用受数据库读写门保护的查询，恢复完成后再核对代次。
      final data = await service.loadHome();
      if (!context.mounted || !valid()) return unavailable(expired);
      switch (key) {
        case 'review':
          final due = await scope.chat.learning.dueQuestions();
          if (!context.mounted || !valid()) return unavailable(expired);
          if (due.isEmpty) return unavailable('当前没有到期题目');
          home();
          unawaited(
            openReviewRound(context, [
              for (final q in due.take(10)) q.id,
            ], kind: LearningRoundKind.daily),
          );
        case 'focus':
          final timer = scope.study.focus;
          await timer.load();
          if (!context.mounted || !valid()) return unavailable(expired);
          home();
          if (timer.isActive) {
            await showFocusTimerSheet(context);
            return;
          }
          final seconds = await scope.study.studyLogs.focusCountdownSeconds();
          if (!context.mounted || !valid()) return;
          await timer.start(countdownSeconds: seconds);
          if (!context.mounted || !valid()) return;
          await showFocusTimerSheet(context);
        case 'new':
          unawaited(openNewDiscussion(context, autoSend: false));
        case 'camera':
          final photo = await pickQuestionImage(context, ImageSource.camera);
          if (photo == null) return;
          if (!context.mounted || !valid()) {
            await deleteTemporaryCapture(photo.path);
            return unavailable(expired);
          }
          unawaited(
            openNewDiscussion(context, initialImages: [photo], autoSend: false),
          );
        case 'next':
          final item = data.activity.pending;
          if (item == null) return unavailable('当前没有待办事项');
          unawaited(openPlanDetail(context, item.id));
        case 'recent':
        case 'resume':
          final entries = data.continueEntries;
          if (entries.isEmpty) return unavailable('还没有可以继续的学习记录');
          var target = entries.first;
          if (key == 'recent') {
            final choice = await showZhixinSheet<ContinueEntry>(
              context: context,
              title: '接着来',
              builder: (sheet) => GroupCard(
                children: [
                  for (final entry in entries)
                    GroupRow(
                      icon: switch (entry) {
                        DraftContinueEntry() => FLucideIcons.notebookPen,
                        MaterialContinueEntry() => FLucideIcons.bookOpen,
                        ConversationContinueEntry() =>
                          FLucideIcons.messageCircle,
                      },
                      title: nowEntryTitle(entry),
                      onPress: () => Navigator.of(sheet).pop(entry),
                    ),
                ],
              ),
            );
            if (choice == null || !valid()) return;
            final fresh = await service.load();
            final match = fresh.where((e) => e.key == choice.key).firstOrNull;
            if (!context.mounted || match == null || !valid()) {
              return unavailable(expired);
            }
            target = match;
          }
          switch (target) {
            case DraftContinueEntry(:final questionId):
              unawaited(openLearning(context, questionId, reviewMode: true));
            case MaterialContinueEntry(:final materialId, :final pageNo):
              unawaited(openMaterial(context, materialId, pageNo: pageNo));
            case ConversationContinueEntry(:final record):
              unawaited(openDiscussion(context, record.id));
          }
      }
    } catch (error) {
      unavailable(key == 'camera' ? captureErrorText(error) : '暂时无法打开，请从今天页重试');
    }
  }
}

class _Tracking {
  _Tracking(this.token, this.id, this.request, this.epoch, this.route);
  final String token;
  final String id;
  final LlmCancelToken request;
  final int epoch;
  final WeakReference<ModalRoute<dynamic>> route;
}
