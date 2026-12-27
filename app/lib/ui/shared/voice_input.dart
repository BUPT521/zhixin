import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../platform/voice_session.dart';
import '../design/theme.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_icon_button.dart';
import '../design/zhixin_toast.dart';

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
  });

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
    final factory = widget.createSession;
    if (factory == null && (scope == null || !scope.networkAllowed)) {
      showToast(context, '开启联网并登录后可使用语音输入');
      return;
    }
    final controller = widget.controller;
    final draft = controller.value;
    final selection = draft.selection;
    final range = selection.isValid && selection.end <= draft.text.length
        ? selection
        : TextSelection.collapsed(offset: draft.text.length);
    final session = _session =
        factory?.call() ??
        VoiceSession.forAccount(scope!.accountServices.account);
    try {
      final text = await showZhixinDialog<String>(
        context: context,
        builder: (_) =>
            _VoiceDialog(session: session, replace: !range.isCollapsed),
      );
      if (!mounted || text == null || text.isEmpty) return;
      if (!widget.enabled ||
          controller != widget.controller ||
          controller.text != draft.text) {
        showToast(context, '原文已变动，未插入语音文字');
        return;
      }
      controller.value = TextEditingValue(
        text: draft.text.replaceRange(range.start, range.end, text),
        selection: TextSelection.collapsed(offset: range.start + text.length),
      );
    } finally {
      _session = null;
      session.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (defaultTargetPlatform != TargetPlatform.android &&
        widget.createSession == null) {
      return const SizedBox.shrink();
    }
    return ZhixinIconButton(
      tooltip: '语音输入',
      icon: FLucideIcons.mic,
      iconSize: 19,
      onPressed: widget.enabled ? _open : null,
    );
  }
}

class _VoiceDialog extends StatefulWidget {
  const _VoiceDialog({required this.session, required this.replace});
  final VoiceSession session;
  final bool replace;

  @override
  State<_VoiceDialog> createState() => _VoiceDialogState();
}

class _VoiceDialogState extends State<_VoiceDialog>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      widget.session.interrupt();
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final phase = session.phase;
        final theme = context.zhixin;
        final title = switch (phase) {
          VoicePhase.idle => '语音输入',
          VoicePhase.connecting => '正在准备麦克风…',
          VoicePhase.listening => '正在听 · ${session.seconds} 秒',
          VoicePhase.finishing => '正在确认文字…',
          VoicePhase.failed => '语音输入中断',
          VoicePhase.done => '核对文字',
        };
        return ZhixinDialogLayout(
          title: Text(title),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (phase == VoicePhase.idle)
                const Text('开始后，知新会将这段录音实时发送给火山引擎豆包转成文字。最长 60 秒，不扣积分。知新不保存录音。')
              else if (phase == VoicePhase.connecting)
                const Text('看到“正在听”后再说话。')
              else if (session.text.isNotEmpty)
                Text(session.text, style: theme.text.bodyLarge)
              else if (session.active)
                const Text('识别到的文字会显示在这里。'),
              if (session.error case final message?) ...[
                if (session.text.isNotEmpty) SizedBox(height: theme.space.sm),
                Text(message),
              ],
              if (phase == VoicePhase.idle || session.text.isNotEmpty) ...[
                SizedBox(height: theme.space.sm),
                Text(
                  phase == VoicePhase.failed
                      ? '以上是中断前的部分文字，可能有误。'
                      : widget.replace
                      ? '确认后替换选中的文字，仍可编辑。'
                      : '确认后插入输入框，仍可编辑。',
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
            if (!session.active && session.text.isNotEmpty)
              confirmZhixinButton(
                context,
                label: widget.replace ? '替换选中内容' : '插入文字',
                onPress: () => Navigator.of(context).pop(session.text),
              ),
          ],
        );
      },
    );
  }
}
