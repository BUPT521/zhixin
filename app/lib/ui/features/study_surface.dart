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
import '../../application/settings_service.dart';
import '../../application/sync_service.dart';
import 'sync_progress.dart';
import '../../domain/models/conversation.dart';
import 'capture_entry.dart';
import 'navigation.dart';
import 'now_greeting.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// Android 通知与实时更新的系统权限状态。
class NotificationStatus {
  const NotificationStatus({
    required this.enabled,
    required this.channelBlocked,
    required this.asked,
    required this.supportsPromotion,
    required this.canPromote,
  });

  final bool enabled;
  final bool channelBlocked;
  final bool asked;
  final bool supportsPromotion;
  final bool canPromote;

  /// 已索取过权限（或系统无需运行时权限）但通知总开关或进度渠道被关闭。
  bool get needsSystemSettings => asked && (!enabled || channelBlocked);

  /// 通知已开启且系统支持实时更新，但尚未允许本应用发送实时更新。
  bool get needsPromotionSettings =>
      enabled && !channelBlocked && supportsPromotion && !canPromote;
}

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
  int _nextSequence = 0;
  int _sequence = 0;
  StreamSubscription<DeskCounts>? _desk;
  StreamSubscription<SettingsView>? _settings;
  StreamSubscription<SyncProgress?>? _sync;
  Timer? _syncTimer;
  bool _syncVisible = false;
  bool _progressEnabled = true;
  bool _progressKnown = false;
  _Tracking? _tracking;

  void attach() {
    if (!supported) return;
    _active = this;
    scope.dataVersion.addListener(_invalidate);
    channel.setMethodCallHandler((call) async {
      if (call.method == 'ready') unawaited(_take());
    });
    unawaited(_take());
    final sync = scope.accountServices.sync;
    _sync = sync.progressEvents.listen(_syncChanged);
    _syncChanged(sync.progress);
    _settings = scope.settings.edit.watchSettings().listen((view) {
      if (_current) setEnabled(view.progressNotification);
    }, onError: (Object _) {});
    // 桌面小组件只收到数量与到期时刻；读取失败时保留上一次的数字。
    _desk = scope.study.continueLast.watchDesk().listen(
      (counts) => unawaited(
        _invoke<void>('desk', {
          'todo': counts.todo,
          'due': [for (final at in counts.dueAt) at.millisecondsSinceEpoch],
          'linkedDue': [
            for (final at in counts.linkedDueAt) at.millisecondsSinceEpoch,
          ],
        }),
      ),
      onError: (Object _) {},
    );
  }

  void dispose() {
    unawaited(_sync?.cancel());
    _syncTimer?.cancel();
    unawaited(_desk?.cancel());
    unawaited(_settings?.cancel());
    scope.dataVersion.removeListener(_invalidate);
    if (_active != this) return;
    _invalidate();
    _active = null;
    channel.setMethodCallHandler(null);
  }

  void _invalidate() {
    _syncChanged(null);
    _sequence = ++_nextSequence;
    _progressKnown = false;
    _clearTracking();
  }

  void _clearTracking() {
    final target = _tracking;
    if (target != null) {
      _tracking = null;
      target.request.progress?.onChanged = null;
      if (!target.pending) unawaited(_invoke<void>('clear'));
    }
  }

  // 短同步不发通知。长任务只更新一条静默通知，先等两秒，之后每秒至多一次。
  void _syncChanged(SyncProgress? progress) {
    if (progress == null) {
      _syncTimer?.cancel();
      _syncTimer = null;
      if (_syncVisible) unawaited(_invoke<void>('clearSync'));
      _syncVisible = false;
      return;
    }
    _syncTimer ??= Timer(Duration(seconds: _syncVisible ? 1 : 2), () {
      _syncTimer = null;
      if (!_current) return;
      final latest = scope.accountServices.sync.progress;
      if (latest == null) return;
      _syncVisible = true;
      unawaited(
        _invoke<void>('syncProgress', {
          'label': latest.label,
          'percent': latest.percent,
        }),
      );
    });
  }

  /// 用户在设置里切换回答进度通知时同步内存状态；关闭时立即撤掉在途进度提示。
  static void setEnabled(bool enabled) {
    final surface = _active;
    if (surface == null) return;
    surface._progressEnabled = enabled;
    surface._progressKnown = true;
    if (!enabled) surface._clearTracking();
  }

  static Future<NotificationStatus?> notificationStatus() async {
    if (!supported) return null;
    final raw = await _invoke<Map<Object?, Object?>>('notificationStatus');
    if (raw == null) return null;
    return NotificationStatus(
      enabled: raw['enabled'] == true,
      channelBlocked: raw['channelBlocked'] == true,
      asked: raw['asked'] == true,
      supportsPromotion: raw['supportsPromotion'] == true,
      canPromote: raw['canPromote'] == true,
    );
  }

  static Future<void> openNotificationSettings(BuildContext context) async {
    final opened = await _invoke<bool>('settings');
    if (opened != true && context.mounted) {
      showToast(context, '请在系统设置中查看知新的通知权限');
    }
  }

  static Future<void> openPromotionSettings(BuildContext context) async {
    final opened = await _invoke<bool>('promotionSettings');
    if (opened != true && context.mounted) {
      showToast(context, '请在系统设置的通知页中开启实时更新');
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
    if (surface._tracking?.request == request) return;
    if (surface._progressKnown && !surface._progressEnabled) return;
    final route = ModalRoute.of(context);
    if (route == null || request.isCancelled) return;
    final previous = surface._tracking;
    if (previous != null) previous.request.progress?.onChanged = null;
    final random = Random.secure();
    final token =
        'live-${List.generate(32, (_) => random.nextInt(16).toRadixString(16)).join()}';
    final epoch = surface._epoch;
    final tracking = _Tracking(
      token,
      id,
      request,
      epoch,
      WeakReference(route),
      pending: !surface._progressKnown,
    );
    surface._tracking = tracking;
    if (tracking.pending) {
      bool enabled;
      try {
        enabled = await surface.scope.settings.edit.progressNotification();
      } catch (_) {
        if (identical(surface._tracking, tracking)) surface._tracking = null;
        return;
      }
      if (!identical(surface._tracking, tracking)) return;
      // 等待首次读取时，设置流和用户操作都可能已经给出更新的偏好。
      if (!surface._progressKnown) setEnabled(enabled);
      if (!surface._progressEnabled ||
          request.isCancelled ||
          !context.mounted ||
          surface._epoch != epoch) {
        if (identical(surface._tracking, tracking)) surface._tracking = null;
        return;
      }
      tracking.pending = false;
    }
    final progress = request.progress;
    if (progress != null) progress.onChanged = _updatePhase;
    final posted = await _invoke<bool>('track', {
      'token': token,
      'phase': (progress?.phase ?? AnswerPhase.preparing).name,
      'elapsedMs': progress?.elapsed.inMilliseconds ?? 0,
    });
    if (!identical(surface._tracking, tracking)) return;
    if (posted != true) {
      progress?.onChanged = null;
      surface._tracking = null;
    }
  }

  static void _updatePhase(AnswerProgress progress) {
    final target = _active?._tracking;
    if (target == null ||
        target.pending ||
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
    if (target.pending) {
      surface._tracking = null;
      return;
    }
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
    if (!_current) return;
    // 取指令期间可能换库或收到更新的操作。空响应不应使在途操作失效。
    final sequence = ++_nextSequence;
    final epoch = _epoch;
    final key = await _invoke<String>('take');
    if (!_current || key == null || sequence < _sequence || _epoch != epoch) {
      return;
    }
    _sequence = sequence;
    bool valid() => _current && _sequence == sequence && _epoch == epoch;
    void unavailable(String message) {
      if (!_current || sequence != _sequence) return;
      if (ModalRoute.of(context)?.isCurrent == true) home();
      showToast(context, message);
    }

    const expired = '学习记录已变化，请从对话页重新选择';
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
      // 与对话首屏共用受数据库读写门保护的查询，恢复完成后再核对代次。
      final data = await service.loadHome();
      if (!context.mounted || !valid()) return unavailable(expired);
      switch (key) {
        case 'new':
          Navigator.of(context).popUntil((route) => route.isFirst);
          home();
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
        case 'review' when data.activity.dueQuestions.isNotEmpty:
          final question = data.activity.dueQuestions.first;
          final item = data.activity.todoItems
              .where((item) => item.questionId == question.id)
              .firstOrNull;
          unawaited(openLearning(context, question.id, planItemId: item?.id));
        // 按下时题目可能已经在别处复习完，改按“接下来”处理。
        case 'next' || 'review':
          final row = data.activity.todoRows.firstOrNull;
          if (row == null) return unavailable('当前没有待办');
          final questionId = row.questionId;
          if (questionId != null) {
            unawaited(
              openLearning(context, questionId, planItemId: row.item?.id),
            );
          } else if (row.item case final item?) {
            unawaited(openPlanDetail(context, item.id));
          }
        case 'recent':
        case 'resume':
          final records = data.recentDiscussions;
          if (records.isEmpty) return unavailable('还没有最近讨论');
          var target = records.first;
          if (key == 'recent') {
            final choice = await showZhixinSheet<ConversationRecord>(
              context: context,
              title: '最近讨论',
              builder: (sheet) => ZhixinSheetList(
                children: [
                  GroupCard(
                    children: [
                      for (final record in records)
                        GroupRow(
                          icon: FLucideIcons.messageCircle,
                          title: nowDiscussionTitle(record),
                          onPress: () => Navigator.of(sheet).pop(record),
                        ),
                    ],
                  ),
                ],
              ),
            );
            if (choice == null || !valid()) return;
            final fresh = await service.load();
            final match = fresh
                .where((record) => record.id == choice.id)
                .firstOrNull;
            if (!context.mounted || match == null || !valid()) {
              return unavailable(expired);
            }
            target = match;
          }
          unawaited(openDiscussion(context, target.id));
      }
    } catch (error) {
      unavailable(key == 'camera' ? captureErrorText(error) : '暂时无法打开，请从对话页重试');
    }
  }
}

class _Tracking {
  _Tracking(
    this.token,
    this.id,
    this.request,
    this.epoch,
    this.route, {
    required this.pending,
  });
  final String token;
  final String id;
  final LlmCancelToken request;
  final int epoch;
  final WeakReference<ModalRoute<dynamic>> route;
  bool pending;
}
