import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../platform/voice_session.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_toast.dart';

Future<void> openVoiceSettings(BuildContext context) async {
  try {
    const channel = MethodChannel('com.zhixin.app/study');
    if (await channel.invokeMethod<bool>('appSettings') == true) return;
  } catch (_) {
    // 部分设备不能直接进入应用详情。
  }
  if (context.mounted) showToast(context, '请在系统设置中打开知新的麦克风权限');
}

/// 停止后直接进入可编辑的记录表单。中断时由用户决定是否保留已识别的部分。
Future<String?> recordVoiceParagraph(
  BuildContext context, {
  VoiceSession Function()? createSession,
}) async {
  final scope = AppScope.maybeOf(context);
  if (createSession == null && (scope == null || !scope.networkAllowed)) {
    showToast(context, '请在“我的”中开启联网并登录');
    return null;
  }
  VoiceSession create() =>
      createSession?.call() ??
      VoiceSession.forAccount(scope!.accountServices.account);
  var session = create();
  try {
    final result = await showZhixinDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _VoiceDialog(
        session: session,
        replace: false,
        paragraph: true,
        retry: () => session = create(),
      ),
    );
    return session.current ? result : null;
  } finally {
    session.dispose();
  }
}

/// Use on free-text fields only. Keep the controller's existing listeners and
/// validation, and let the page decide when to save or submit.
Widget Function(
  BuildContext,
  forui.FTextFieldStyle,
  Set<forui.FTextFieldVariant>,
)
voiceSuffix(TextEditingController controller, {bool enabled = true}) =>
    (_, style, _) => VoiceInputButton(controller: controller, enabled: enabled);

class VoiceInputButton extends StatefulWidget {
  const VoiceInputButton({
    super.key,
    required this.controller,
    this.enabled = true,
    this.createSession,
  }) : _draft = false;

  /// 空的提问框直接接收转写结果。这里只编辑草稿，不持有发送回调。
  const VoiceInputButton.draft({
    super.key,
    required this.controller,
    this.enabled = true,
    this.createSession,
  }) : _draft = true;

  final bool _draft;

  final TextEditingController controller;
  final bool enabled;
  final VoiceSession Function()? createSession;

  @override
  State<VoiceInputButton> createState() => _VoiceInputButtonState();
}

class _VoiceInputButtonState extends State<VoiceInputButton> {
  VoiceSession? _session;

  @override
  void dispose() {
    _session?.interrupt();
    super.dispose();
  }

  Future<void> _open() async {
    if (_session != null || !widget.enabled) return;
    final scope = AppScope.maybeOf(context);
    final version = scope?.dataVersion.value;
    final factory = widget.createSession;
    if (factory == null && (scope == null || !scope.networkAllowed)) {
      showToast(context, '开启联网并登录后可使用语音输入');
      return;
    }
    final controller = widget.controller;
    final draft = controller.value;
    if (widget._draft && draft.text.isNotEmpty) return;
    final selection = draft.selection;
    final range = selection.isValid && selection.end <= draft.text.length
        ? selection
        : TextSelection.collapsed(offset: draft.text.length);
    VoiceSession create() => _session =
        factory?.call() ??
        VoiceSession.forAccount(scope!.accountServices.account);
    final session = create();
    FocusScope.of(context).unfocus();
    try {
      final text = await showZhixinDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (_) => _VoiceDialog(
          session: session,
          replace: !range.isCollapsed,
          paragraph: widget._draft,
          retry: create,
        ),
      );
      if (!mounted ||
          _session?.current != true ||
          text == null ||
          text.isEmpty) {
        return;
      }
      if (!widget.enabled ||
          controller != widget.controller ||
          controller.text != draft.text ||
          version != scope?.dataVersion.value ||
          ModalRoute.isCurrentOf(context) == false) {
        showToast(context, '原文已变动，未插入语音文字');
        return;
      }
      controller.value = TextEditingValue(
        text: draft.text.replaceRange(range.start, range.end, text),
        selection: TextSelection.collapsed(offset: range.start + text.length),
      );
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
    final button = ZhixinIconButton(
      tooltip: '语音输入',
      icon: FLucideIcons.mic,
      iconSize: 19,
      onPressed: widget.enabled ? _open : null,
    );
    if (!widget._draft) return button;
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: widget.controller,
      child: button,
      builder: (_, value, child) =>
          value.text.isEmpty ? child! : const SizedBox.shrink(),
    );
  }
}

class _VoiceDialog extends StatefulWidget {
  const _VoiceDialog({
    required this.session,
    required this.replace,
    required this.retry,
    this.paragraph = false,
  });
  final VoiceSession session;
  final VoiceSession Function() retry;
  final bool replace;
  final bool paragraph;

  @override
  State<_VoiceDialog> createState() => _VoiceDialogState();
}

class _VoiceDialogState extends State<_VoiceDialog>
    with WidgetsBindingObserver {
  late VoiceSession _voice = widget.session;

  void _retry() {
    _voice.removeListener(_onParagraph);
    _voice.dispose();
    setState(() => _voice = widget.retry());
    if (widget.paragraph) _voice.addListener(_onParagraph);
    unawaited(_voice.start());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.paragraph) _voice.addListener(_onParagraph);
  }

  void _onParagraph() {
    final session = _voice;
    if (session.phase == VoicePhase.done &&
        session.current &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop(session.text);
    }
  }

  @override
  void dispose() {
    _voice.removeListener(_onParagraph);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _voice.interrupt();
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = _voice;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final phase = session.phase;
        final theme = context.zhixin;
        final title = switch (phase) {
          VoicePhase.idle ||
          VoicePhase.failed => widget.paragraph ? '语音转录' : '语音输入',
          VoicePhase.preparing || VoicePhase.permission => '正在检查语音服务…',
          VoicePhase.connecting => '正在准备麦克风…',
          VoicePhase.listening when session.seconds >= 50 =>
            '还剩 ${60 - session.seconds} 秒',
          VoicePhase.listening => '正在听 · ${session.seconds} 秒',
          VoicePhase.finishing => '正在确认文字…',
          VoicePhase.done => '核对文字',
        };
        return ZhixinDialogLayout(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (session.error == null || session.text.isNotEmpty)
                ConstrainedBox(
                  constraints: BoxConstraints(
                    minHeight:
                        MediaQuery.textScalerOf(context)
                            .scale(theme.text.bodySmall.fontSize!) *
                        4.5,
                  ),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (phase == VoicePhase.idle)
                          Text(
                            '麦克风录音由火山引擎豆包实时转写，每段最多 60 秒。知新不保存录音。',
                            style: theme.text.bodySmall.copyWith(
                              color: theme.colors.onSurfaceVariant,
                            ),
                          )
                        else if (session.active &&
                            (widget.paragraph || session.text.isEmpty))
                          Icon(
                            FLucideIcons.mic,
                            size: 28,
                            color: theme.colors.primary,
                          )
                        else if (session.text.isNotEmpty)
                          Text(
                            session.active &&
                                    session.text.characters.length > 80
                                ? '…${session.text.characters.takeLast(80)}'
                                : session.text,
                            style: theme.text.bodyLarge,
                            maxLines: session.active ? 2 : null,
                            overflow: session.active
                                ? TextOverflow.ellipsis
                                : null,
                          ),
                      ],
                    ),
                  ),
                ),
              if (session.error case final message?) ...[
                if (session.text.isNotEmpty) SizedBox(height: theme.space.sm),
                Text(message),
              ],
              if (phase == VoicePhase.failed && session.text.isNotEmpty) ...[
                SizedBox(height: theme.space.sm),
                Text(
                  '以上是中断前的部分文字，可能有误。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            cancelZhixinButton(
              context,
              label: phase == VoicePhase.failed && session.text.isEmpty
                  ? '关闭'
                  : '取消',
            ),
            if (phase == VoicePhase.idle)
              confirmZhixinButton(
                context,
                label: '开始录音',
                onPress: () => unawaited(session.start()),
              ),
            if (phase == VoicePhase.listening)
              confirmZhixinButton(
                context,
                label: '停止录音',
                onPress: session.finish,
              ),
            if (session.permissionDenied)
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                child: const Text('去设置'),
                onPress: () => openVoiceSettings(context),
              ),
            if (phase == VoicePhase.failed &&
                session.text.isEmpty &&
                session.canRetry)
              confirmZhixinButton(context, label: '重新录音', onPress: _retry),
            if (!session.active &&
                session.text.isNotEmpty &&
                (!widget.paragraph || phase == VoicePhase.failed))
              confirmZhixinButton(
                context,
                label: widget.paragraph
                    ? '保留这段文字'
                    : widget.replace
                    ? '替换选中内容'
                    : '插入文字',
                onPress: () => Navigator.of(context).pop(session.text),
              ),
          ],
        );
      },
    );
  }
}
