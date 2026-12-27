import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/gestures.dart'
    show EagerGestureRecognizer, kPrimaryButton;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../platform/voice_session.dart';
import '../design/haptics.dart';
import '../design/theme.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_sheet.dart';
import '../design/zhixin_toast.dart';
import 'voice_input.dart';

/// 语音提问与表单口述分开。只允许从空输入框开始，沿用所在页面的发送与消费确认。
class VoiceQuestionButton extends StatefulWidget {
  const VoiceQuestionButton({
    required this.controller,
    required this.onSend,
    this.enabled = true,
    this.review = false,
    this.contextLabel,
    this.createSession,
    super.key,
  });

  final TextEditingController controller;
  final VoidCallback onSend;
  final bool enabled;
  final bool review;
  final String? contextLabel;
  final VoiceSession Function()? createSession;

  @override
  State<VoiceQuestionButton> createState() => _VoiceQuestionButtonState();
}

class _VoiceQuestionButtonState extends State<VoiceQuestionButton> {
  VoiceSession? _session;

  @override
  void dispose() {
    _session?.interrupt();
    super.dispose();
  }

  Future<void> _open() async {
    final controller = widget.controller;
    if (_session != null || !widget.enabled || controller.text.isNotEmpty) {
      return;
    }
    final scope = AppScope.maybeOf(context);
    final factory = widget.createSession;
    if (factory == null && (scope == null || !scope.networkAllowed)) {
      showToast(context, '请在“我的”中开启联网并登录');
      return;
    }
    final version = scope?.dataVersion.value;
    final review = widget.review;
    final label = widget.contextLabel;
    VoiceSession create() {
      _session?.dispose();
      return _session =
          factory?.call() ??
          VoiceSession.forAccount(scope!.accountServices.account);
    }

    final initial = create();
    FocusScope.of(context).unfocus();
    try {
      final text = await showZhixinSheet<String>(
        context: context,
        builder: (_) => _HoldToAsk(
          session: initial,
          review: review,
          contextLabel: label,
          retry: create,
        ),
      );
      if (!mounted ||
          text == null ||
          text.isEmpty ||
          !(_session?.current ?? false)) {
        return;
      }
      if (!widget.enabled ||
          widget.controller != controller ||
          controller.text.isNotEmpty ||
          widget.review != review ||
          label != widget.contextLabel ||
          version != scope?.dataVersion.value ||
          ModalRoute.of(context)?.isCurrent == false) {
        showToast(context, '提问内容已变化，语音未发送');
        return;
      }
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      if (!review) widget.onSend();
    } finally {
      _session?.dispose();
      _session = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android &&
        widget.createSession == null) {
      return const SizedBox.shrink();
    }
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      builder: (_, value, _) => value.text.isNotEmpty
          ? const SizedBox.shrink()
          : ZhixinIconButton(
              tooltip: '语音提问',
              icon: FLucideIcons.mic,
              iconSize: 20,
              onPressed: widget.enabled ? _open : null,
            ),
    );
  }
}

class _HoldToAsk extends StatefulWidget {
  const _HoldToAsk({
    required this.session,
    required this.retry,
    required this.review,
    required this.contextLabel,
  });
  final VoiceSession session;
  final VoiceSession Function() retry;
  final bool review;
  final String? contextLabel;

  @override
  State<_HoldToAsk> createState() => _HoldToAskState();
}

class _HoldToAskState extends State<_HoldToAsk> with WidgetsBindingObserver {
  late VoiceSession _voice = widget.session;
  int? _pointer;
  double _startY = 0;
  bool _cancel = false;
  bool _released = false;
  bool _closed = false;
  String? _hint;
  String get _action => widget.review ? '核对' : '发送';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _prepare();
  }

  void _prepare() {
    _voice.addListener(_changed);
    unawaited(_voice.prepare());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _voice.removeListener(_changed);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _pointer = null;
      _released = false;
      _cancel = false;
      // 满一分钟后定稿可能已经到达，但手指还没松开。回到前台不能补发。
      if (_voice.phase == VoicePhase.done &&
          !_closed &&
          ModalRoute.of(context)?.isCurrent == true) {
        _closed = true;
        Navigator.of(context).pop();
        return;
      }
      _voice.interrupt();
    }
  }

  void _changed() {
    if (!mounted || _closed) return;
    if (_released &&
        _voice.phase == VoicePhase.done &&
        _voice.current &&
        ModalRoute.of(context)?.isCurrent == true) {
      _closed = true;
      Navigator.of(context).pop(_voice.text);
      return;
    }
    setState(() {});
  }

  void _retry([String? hint]) {
    _voice.removeListener(_changed);
    setState(() {
      _voice = widget.retry();
      _hint = hint;
      _released = _cancel = false;
      _pointer = null;
    });
    _prepare();
  }

  void _down(int pointer, double y) {
    if (_pointer != null || _voice.phase != VoicePhase.idle || _closed) return;
    _hint = null;
    _pointer = pointer;
    _startY = y;
    ZhixinHaptics.light();
    unawaited(_voice.start(hold: true));
  }

  void _move(int pointer, double y) {
    if (_pointer != pointer) return;
    final cancel = _startY - y >= (_cancel ? 36 : 52);
    if (cancel == _cancel) return;
    ZhixinHaptics.selection();
    setState(() => _cancel = cancel);
  }

  void _up(int pointer, {bool cancelled = false}) {
    if (_pointer != pointer) return;
    _pointer = null;
    if (cancelled || _cancel) return _retry('已取消，未发送');
    if (_voice.phase == VoicePhase.failed) return _changed();
    if (_voice.tooShort) return _retry('说话时间太短，请按住再说一次');
    _released = true;
    _voice.finish();
    _changed();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = Theme.of(context).colorScheme;
    final phase = _voice.phase;
    final down = _pointer != null;
    final status = switch (phase) {
      VoicePhase.preparing => '正在检查语音服务…',
      VoicePhase.permission => '允许使用麦克风后，按住下方按钮说话。',
      VoicePhase.failed => _voice.error!,
      VoicePhase.idle => _hint ?? '松开$_action，上滑取消',
      _ when _cancel => '松开取消，滑回继续',
      _ when _released => '正在确认问题…',
      _ when _voice.seconds >= 60 => '已满 60 秒，松开$_action，上滑取消',
      _ when _voice.seconds >= 50 => '还剩 ${60 - _voice.seconds} 秒 · 上滑取消',
      _ => '松开$_action，上滑取消 · ${_voice.seconds} 秒',
    };
    final showPad =
        down ||
        phase == VoicePhase.idle ||
        (_released && phase != VoicePhase.failed);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        theme.space.page,
        0,
        theme.space.page,
        theme.space.page,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              reverse: down || _released,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text('语音提问', style: theme.text.titleMedium),
                      ),
                      ZhixinIconButton(
                        tooltip: '关闭语音提问',
                        icon: FLucideIcons.x,
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                  if (!down && !_released)
                    Text(
                      '火山引擎豆包实时转写，每次最长 60 秒。知新不保存录音。转写免费，提问按对话规则计费。',
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  if (widget.contextLabel case final label?)
                    Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
                  SizedBox(height: theme.space.md),
                  if (_voice.text.isNotEmpty && phase != VoicePhase.failed)
                    Text(_voice.text, style: theme.text.bodyLarge),
                  Padding(
                    padding: EdgeInsets.symmetric(vertical: theme.space.sm),
                    child: Text(
                      status,
                      textAlign: TextAlign.center,
                      style: theme.text.labelLarge.copyWith(
                        color: _cancel || phase == VoicePhase.failed
                            ? colors.error
                            : colors.primary,
                      ),
                    ),
                  ),
                  if (phase == VoicePhase.permission)
                    forui.FButton(
                      onPress: () => unawaited(_voice.prepare(request: true)),
                      child: const Text('允许使用麦克风'),
                    )
                  else if (phase == VoicePhase.failed && !down) ...[
                    if (_voice.permissionDenied) ...[
                      forui.FButton(
                        onPress: () => openVoiceSettings(context),
                        child: const Text('去设置'),
                      ),
                      SizedBox(height: theme.space.sm),
                    ],
                    if (_voice.canRetry)
                      forui.FButton(
                        variant: _voice.permissionDenied
                            ? forui.FButtonVariant.secondary
                            : forui.FButtonVariant.primary,
                        onPress: _retry,
                        child: const Text('重试'),
                      ),
                  ],
                ],
              ),
            ),
          ),
          if (showPad)
            Semantics(
              button: true,
              excludeSemantics: true,
              label: _released
                  ? '识别中'
                  : down
                  ? '停止并$_action'
                  : '开始说话',
              onTap: _released ? null : () => down ? _up(-1) : _down(-1, 0),
              child: RawGestureDetector(
                gestures: {
                  EagerGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        EagerGestureRecognizer
                      >(EagerGestureRecognizer.new, (_) {}),
                },
                child: Listener(
                  key: const ValueKey('voice-hold'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) {
                    if (event.buttons == kPrimaryButton) {
                      _down(event.pointer, event.position.dy);
                    }
                  },
                  onPointerMove: (event) =>
                      _move(event.pointer, event.position.dy),
                  onPointerUp: (event) {
                    _move(event.pointer, event.position.dy);
                    _up(event.pointer);
                  },
                  onPointerCancel: (event) =>
                      _up(event.pointer, cancelled: true),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: _cancel
                          ? colors.error
                          : _released
                          ? colors.secondaryContainer
                          : colors.primary,
                      borderRadius: BorderRadius.circular(28),
                    ),
                    child: Padding(
                      padding: EdgeInsets.symmetric(
                        vertical: theme.space.lg,
                        horizontal: theme.space.md,
                      ),
                      child: Text(
                        _cancel
                            ? '松开取消'
                            : _released
                            ? '识别中…'
                            : down
                            ? '松开$_action'
                            : '按住说话',
                        textAlign: TextAlign.center,
                        style: theme.text.labelLarge.copyWith(
                          color: _cancel
                              ? colors.onError
                              : _released
                              ? colors.onSecondaryContainer
                              : colors.onPrimary,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
