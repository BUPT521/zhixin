import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/focus_timer.dart';
import '../../application/user_failure.dart';
import '../../domain/models/study.dart';
import '../../domain/rules/time_format.dart';
import '../shared/failure_feedback.dart';
import 'focus_surface.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../shared/undo_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';

/// 顶栏上的专注计时胶囊：运行中显示读数，点开是开始、暂停、结束的同一处面板。
///
/// 胶囊只读应用根上唯一的一份 [FocusTimer]，所以讨论页、材料页之间来回切换
/// 时读数接着走；每秒刷新由计时器自己触发，不随页面重新订阅。
class FocusTimerCapsule extends StatefulWidget {
  const FocusTimerCapsule({super.key});

  @override
  State<FocusTimerCapsule> createState() => _FocusTimerCapsuleState();
}

class _FocusTimerCapsuleState extends State<FocusTimerCapsule> {
  FocusTimer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = AppScope.of(context).study.focus;
    if (identical(next, _timer)) return;
    _timer?.removeListener(_onTick);
    _timer = next;
    _timer!.addListener(_onTick);
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final timer = _timer!;
    final active = timer.isActive;
    final pending = timer.needsConfirmation;
    final label = pending
        ? '专注待确认'
        : active
        ? clockDuration(timer.elapsed)
        : '专注';
    final icon = pending
        ? FLucideIcons.triangleAlert
        : timer.isRunning
        ? FLucideIcons.pause
        : FLucideIcons.timer;
    final foreground = active ? colors.primary : colors.onSurfaceVariant;
    final background = active ? colors.primarySoft : colors.card;

    return Semantics(
      button: true,
      label: active ? '专注计时 $label，点开暂停或结束' : '开始专注计时',
      excludeSemantics: true,
      child: PressFeedback.scale(
        scale: 0.96,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: () {
              ZhixinHaptics.selection();
              showFocusTimerSheet(context);
            },
            borderRadius: theme.radius.pill,
            child: AnimatedContainer(
              key: const ValueKey('focus-timer-capsule'),
              duration: context.motionOf(theme.motion.fast),
              curve: theme.motion.move,
              padding: EdgeInsets.symmetric(
                horizontal: theme.space.sm + 3,
                vertical: 6,
              ),
              decoration: ShapeDecoration(
                color: background,
                shape: RoundedSuperellipseBorder(
                  borderRadius: theme.radius.pill,
                  side: BorderSide(
                    color: active
                        ? colors.primary.withValues(alpha: 0.28)
                        : colors.outlineVariant,
                    width: 0.5,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 14, color: foreground),
                  const SizedBox(width: 5),
                  Text(
                    label,
                    maxLines: 1,
                    style: theme.text.labelMedium.copyWith(
                      color: foreground,
                      fontFeatures: theme.text.figures.fontFeatures,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 材料页顶栏的专注入口：空闲时写“专注”，运行中写读数，点开与胶囊同一个面板。
class FocusTimerHeaderButton extends StatefulWidget {
  const FocusTimerHeaderButton({super.key});

  @override
  State<FocusTimerHeaderButton> createState() => _FocusTimerHeaderButtonState();
}

class _FocusTimerHeaderButtonState extends State<FocusTimerHeaderButton> {
  FocusTimer? _timer;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = AppScope.of(context).study.focus;
    if (identical(next, _timer)) return;
    _timer?.removeListener(_onTick);
    _timer = next;
    _timer!.addListener(_onTick);
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.removeListener(_onTick);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final timer = _timer!;
    final active = timer.isActive;
    return ZhixinHeaderButton(
      label: timer.needsConfirmation
          ? '专注待确认'
          : active
          ? clockDuration(timer.elapsed)
          : '专注',
      prefix: Icon(
        timer.needsConfirmation
            ? FLucideIcons.triangleAlert
            : timer.isRunning
            ? FLucideIcons.pause
            : FLucideIcons.timer,
        size: 15,
      ),
      onPressed: () => showFocusTimerSheet(context),
    );
  }
}

/// 打开专注计时面板：空闲时选择正计时或倒计时，运行中暂停、继续或结束。
Future<void> showFocusTimerSheet(BuildContext context) {
  final host = context;
  return showZhixinSheet<void>(
    context: context,
    title: '专注计时',
    builder: (sheetContext) => _FocusTimerSheet(host: host),
  );
}

class _FocusTimerSheet extends StatefulWidget {
  const _FocusTimerSheet({required this.host});

  /// 面板所属页面：面板关掉之后仍用它显示结果提示。
  final BuildContext host;

  @override
  State<_FocusTimerSheet> createState() => _FocusTimerSheetState();
}

class _FocusTimerSheetState extends State<_FocusTimerSheet> {
  FocusTimer? _timer;
  bool _working = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final next = AppScope.of(context).study.focus;
    if (identical(next, _timer)) return;
    _timer?.removeListener(_onTick);
    _timer = next;
    _timer!.addListener(_onTick);
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _timer?.removeListener(_onTick);
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_working) return;
    setState(() => _working = true);
    try {
      await action();
    } on UserFailure catch (error) {
      if (widget.host.mounted) showToast(widget.host, error.message);
    } catch (error, stack) {
      if (widget.host.mounted) {
        showToast(
          widget.host,
          describeFailure(
            widget.host,
            error,
            stack,
            action: '更新专注计时',
            kind: 'focus_timer',
            kept: '计时状态没有改动',
            next: '可以再试一次',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _finish() async {
    final timer = _timer!;
    final minutes = (timer.elapsed.inSeconds / 60).ceil();
    await _run(() async {
      final result = await timer.finish();
      if (!widget.host.mounted) return;
      if (mounted) Navigator.of(context).pop();
      if (result.changed && result.receiptId != null) {
        showActionToast(
          widget.host,
          '已记录专注 $minutes 分钟',
          label: '撤销',
          onPressed: () =>
              undoCommitWithFeedback(widget.host, result.receiptId!),
        );
      } else {
        showToast(widget.host, result.skippedReason ?? '本次专注没有写入学习时长');
      }
    });
  }

  Future<void> _discard() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '放弃这次专注？',
      content: const Text('这一段的时长不会计入学习时长，之后可以重新开始。'),
      confirmLabel: '放弃',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      await _timer!.discard();
      if (mounted) Navigator.of(context).pop();
      if (widget.host.mounted) showToast(widget.host, '已放弃这次专注');
    });
  }

  Future<void> _confirmElapsed() async {
    final timer = _timer!;
    final seconds = timer.state.suggestedSeconds > 0
        ? timer.state.suggestedSeconds
        : timer.elapsed.inSeconds;
    await _run(() async {
      final result = await timer.confirm(seconds);
      if (!widget.host.mounted) return;
      if (mounted) Navigator.of(context).pop();
      if (result.changed) {
        showActionToast(
          widget.host,
          '已按 ${(seconds / 60).ceil()} 分钟记录专注',
          label: '撤销',
          onPressed: () =>
              undoCommitWithFeedback(widget.host, result.receiptId!),
        );
      } else {
        showToast(widget.host, result.skippedReason ?? '没有写入学习时长');
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final timer = _timer!;
    final state = timer.state;
    if (state.awaitingConfirmation) {
      return _confirmation(theme, state);
    }
    if (!state.isActive) return _start(theme);
    return _running(theme, timer);
  }

  Widget _start(ZhixinTheme theme) {
    final options = <(String, int?)>[
      ('正计时', null),
      ('25 分钟', 25 * 60),
      ('45 分钟', 45 * 60),
      ('60 分钟', 60 * 60),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '正计时累计到 120 分钟会自动暂停，倒计时到点自动停止。专注期间自动停记活跃心跳，学习时长不会重复计算。',
          style: theme.text.bodySmall.copyWith(
            color: theme.colors.onSurfaceVariant,
          ),
        ),
        SizedBox(height: theme.space.md),
        GroupCard(
          children: [
            for (final (label, seconds) in options)
              GroupRow(
                icon: FLucideIcons.timer,
                title: label,
                subtitle: seconds == null ? '不限时长，按 120 分钟上限截断' : '到点自动结束并提示',
                trailingText: '开始',
                onPress: _working
                    ? null
                    : () =>
                          _run(() => _timer!.start(countdownSeconds: seconds)),
              ),
          ],
        ),
      ],
    );
  }

  Widget _running(ZhixinTheme theme, FocusTimer timer) {
    final countdown = timer.countdownSeconds;
    final remaining = timer.remainingSeconds;
    final status = timer.isRunning
        ? countdown == null
              ? '正计时'
              : '倒计时 · 还剩 ${clockDuration(Duration(seconds: remaining ?? 0))}'
        : '已暂停';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Center(
          child: Text(
            clockDuration(timer.elapsed),
            key: const ValueKey('focus-timer-elapsed'),
            style: theme.text.figures.copyWith(
              fontSize: 44,
              fontWeight: FontWeight.w600,
              color: theme.colors.onSurface,
            ),
          ),
        ),
        Center(
          child: Text(
            status,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
        ),
        SizedBox(height: theme.space.lg),
        Wrap(
          spacing: theme.space.sm,
          runSpacing: theme.space.xs,
          alignment: WrapAlignment.center,
          children: [
            forui.FButton(
              variant: forui.FButtonVariant.secondary,
              mainAxisSize: MainAxisSize.min,
              onPress: _working
                  ? null
                  : () => _run(timer.isRunning ? timer.pause : timer.resume),
              child: Text(timer.isRunning ? '暂停' : '继续'),
            ),
            forui.FButton(
              variant: forui.FButtonVariant.outline,
              mainAxisSize: MainAxisSize.min,
              onPress: _working ? null : _finish,
              child: const Text('结束并记录'),
            ),
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: _working ? null : _discard,
              child: const Text('放弃'),
            ),
          ],
        ),
        SizedBox(height: theme.space.md),
        ValueListenableBuilder<bool?>(
          valueListenable: FocusSurface.posted,
          builder: (context, posted, _) {
            if (posted != false) {
              return Text(
                '结束之后会记入学习时长，可在今天页与学习统计里查看。',
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '系统通知没有开启，应用内计时照常；切到后台或锁屏再回来，读数仍按壁钟继续。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: forui.FButton(
                    variant: forui.FButtonVariant.ghost,
                    size: forui.FButtonSizeVariant.sm,
                    mainAxisSize: MainAxisSize.min,
                    onPress: () async {
                      final opened = await FocusSurface.openSettings();
                      if (!opened && widget.host.mounted) {
                        showToast(widget.host, '请在系统设置里查看知新的通知权限');
                      }
                    },
                    child: const Text('通知设置'),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _confirmation(ZhixinTheme theme, FocusTimerState state) {
    final seconds = state.suggestedSeconds > 0
        ? state.suggestedSeconds
        : (state.accumulatedMillis / 1000).floor();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InlineNotice(
          message: '这一段的起止时间异常，确认时长之后才会计入学习时长；也可以放弃。',
          tone: NoticeTone.info,
        ),
        SizedBox(height: theme.space.md),
        Text(
          '可以记入的时长：${(seconds / 60).ceil()} 分钟',
          style: theme.text.bodyMedium,
        ),
        SizedBox(height: theme.space.lg),
        Wrap(
          spacing: theme.space.sm,
          runSpacing: theme.space.xs,
          children: [
            forui.FButton(
              variant: forui.FButtonVariant.secondary,
              mainAxisSize: MainAxisSize.min,
              onPress: _working ? null : _confirmElapsed,
              child: const Text('确认并记录'),
            ),
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: _working ? null : _discard,
              child: const Text('放弃这段'),
            ),
          ],
        ),
      ],
    );
  }
}
