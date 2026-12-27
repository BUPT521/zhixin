import 'package:flutter/services.dart'
    show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'date_time_dialogs.dart';
import '../shared/format.dart';
import 'theme.dart';

/// 字段问题优先使用标题旁的空间。窄屏和放大字体时按实际行数展开。
class ZhixinFieldLabel extends StatelessWidget {
  const ZhixinFieldLabel(this.label, {super.key, this.error, this.hint});

  final String label;
  final String? error;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final duration = context.motionOf(theme.motion.standard);
    final content = Wrap(
      spacing: theme.space.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(label, style: theme.text.labelLarge),
        if (error case final message?)
          FormMessage(error: message)
        else if (hint case final hint?)
          Text(
            hint,
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
      ],
    );
    if (duration == Duration.zero) return content;
    return AnimatedSize(
      duration: duration,
      curve: theme.motion.move,
      alignment: AlignmentDirectional.topStart,
      child: content,
    );
  }
}

/// 错误文字由标题或说明位显示一次，仍让 Forui 绘制错误描边。
Widget? fieldErrorMarker(String? error) =>
    error == null ? null : const SizedBox.shrink();

/// 短错误复用原有说明位。需要预留高度时用实际字号量出一行，长文照常换行。
class FormMessage extends StatelessWidget {
  const FormMessage({
    super.key,
    this.error,
    this.helper,
    this.status,
    this.reserveLine = false,
  });

  final String? error;
  final String? helper;
  final String? status;
  final bool reserveLine;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final message = error ?? status ?? helper;
    final style = theme.text.bodySmall.copyWith(
      color: error != null ? theme.colors.error : theme.colors.onSurfaceVariant,
    );
    final duration = context.motionOf(theme.motion.standard);
    final content = Stack(
      alignment: AlignmentDirectional.topStart,
      children: [
        // 两行说明换成一行提示时仍保留原来的高度。占位不进入读屏内容。
        if (helper != null && (error != null || status != null))
          ExcludeSemantics(
            child: Opacity(opacity: 0, child: Text(helper!, style: style)),
          ),
        if (message != null)
          Text(message, style: style)
        else if (reserveLine)
          ExcludeSemantics(child: Text(' ', style: style))
        else
          const SizedBox.shrink(),
      ],
    );
    return Semantics(
      liveRegion: error != null || status != null,
      child: duration == Duration.zero
          ? content
          : AnimatedSize(
              duration: duration,
              curve: theme.motion.move,
              alignment: AlignmentDirectional.topStart,
              child: content,
            ),
    );
  }
}

/// 日期与选择控件沿用文本字段的标题和校验说明。
class ZhixinFormField extends StatelessWidget {
  const ZhixinFormField({
    super.key,
    this.label,
    required this.child,
    this.error,
    this.hint,
  });

  final String? hint;
  final String? label;
  final Widget child;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label case final label?) ...[
          ZhixinFieldLabel(label, error: error, hint: hint),
          SizedBox(height: theme.space.xs),
        ],
        child,
        if (label == null) FormMessage(error: error),
      ],
    );
  }
}

/// 不套卡片的表单（登录、注册、找回密码）用的输入框样式：填充面取卡片色。
///
/// 输入框默认取比所在卡片暗一档的灰，那是在卡片里的做法；表单直接排在页面
/// 底色上时，灰底压在灰底上看不出边界，改用与搜索框同一块面（卡片色）。形状
/// 与高度仍由主题统一给出，页面不再各写一套圆角。
forui.FTextFieldStyleDelta pageFieldStyle(BuildContext context) {
  final colors = forui.FTheme.of(context).colors;
  InputBorder border(Color side) => OutlineInputBorder(
    borderSide: BorderSide(color: side),
    borderRadius: kFieldRadius,
  );
  return forui.FTextFieldStyleDelta.delta(
    color: forui.FVariantsValueDelta.delta([.all(colors.card)]),
    border: forui.FVariantsValueDelta.delta([
      .all(border(colors.card)),
      .exact({forui.FTextFieldVariant.error}, border(colors.error)),
    ]),
  );
}

/// 密码输入框：统一的字段标题、锁定图标与右侧明文切换按钮。
///
/// 登录、注册、找回密码、删除账号与申请 API Key 原先各写一份：有的用
/// `FTextField.password` 带显隐切换，有的用普通 `FTextField(obscureText: true)`
/// 没有切换按钮，输入体验不一致。现在只留这一处，显隐切换由 Forui 的密码框
/// 内建，页面不再自己判断。
class ZhixinPasswordField extends StatelessWidget {
  const ZhixinPasswordField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.description,
    this.error,
    this.focusNode,
    this.autofillHints,
    this.textInputAction = TextInputAction.done,
    this.enabled = true,
    this.autofocus = false,
    this.onChanged,
    this.onSubmitted,
    this.prefixIcon = FLucideIcons.lock,
    this.style = const .context(),
  });

  final TextEditingController controller;

  /// 字段标题，例如“密码”“当前密码”“新密码”。
  final String label;
  final String? hint;
  final String? description;

  /// 校验问题优先使用已有说明位，没有说明时与标题同行。
  final String? error;
  final FocusNode? focusNode;
  final Iterable<String>? autofillHints;
  final TextInputAction textInputAction;
  final bool enabled;
  final bool autofocus;

  /// 内容变化；用于清掉上一次的校验问题。
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// 左侧图标；确认密码一类可以换成 [FLucideIcons.lockKeyhole]。
  final IconData prefixIcon;

  /// 输入框外观的局部覆盖；表单不摆在卡片里时传 [pageFieldStyle]。
  final forui.FTextFieldStyleDelta style;

  @override
  Widget build(BuildContext context) {
    return forui.FTextField.password(
      control: .managed(
        controller: controller,
        onChange: onChanged == null ? null : (value) => onChanged!(value.text),
      ),
      style: style,
      focusNode: focusNode,
      label: ZhixinFieldLabel(label, error: description == null ? error : null),
      hint: hint,
      description: description == null
          ? null
          : FormMessage(error: error, helper: description),
      error: fieldErrorMarker(error),
      autofillHints: autofillHints ?? const [AutofillHints.password],
      textInputAction: textInputAction,
      enabled: enabled,
      autofocus: autofocus,
      prefixBuilder: (context, style, obscure, variants) =>
          forui.FTextField.prefixIconBuilder(
            context,
            style,
            variants,
            Icon(prefixIcon),
          ),
      // 保留 Forui 的显隐状态和读屏文案，图标中心仍对齐输入框的右侧半圆。
      suffixBuilder: (context, style, obscure, variants) =>
          forui.FTextField.defaultObscureIconBuilder(
            context,
            style.copyWith(
              obscureButtonPadding: const .value(
                EdgeInsetsDirectional.only(
                  end: (ZhixinSpace.fieldHeight - ZhixinSpace.buttonHeight) / 2,
                ),
              ),
              obscureButtonStyle: const .delta(
                iconContentStyle: .delta(
                  constraints: BoxConstraints(
                    minWidth: ZhixinSpace.buttonHeight,
                    minHeight: ZhixinSpace.buttonHeight,
                  ),
                ),
              ),
            ),
            obscure,
            variants,
          ),
      onSubmit: onSubmitted,
    );
  }
}

/// 发码、等待与重发共用两位秒数的宽度，文字放大时随按钮字号一起增长。
class CodeActionLabel extends StatelessWidget {
  const CodeActionLabel(this.text, {super.key, this.sending = false});

  final String text;
  final bool sending;

  @override
  Widget build(BuildContext context) {
    final size = DefaultTextStyle.of(context).style.fontSize ?? 14;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: MediaQuery.textScalerOf(context).scale(size) * 5.6,
      ),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: sending
            ? Semantics(
                label: '正在发送验证码',
                child: const forui.FCircularProgress(size: .sm),
              )
            : Text(
                text,
                style: const TextStyle(
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
      ),
    );
  }
}

/// 六位验证码输入框：数字键盘、最多六位，并支持从邮件里带出一次性验证码。
class ZhixinCodeField extends StatelessWidget {
  const ZhixinCodeField({
    super.key,
    required this.controller,
    required this.label,
    this.hint,
    this.description,
    this.errorText,
    this.focusNode,
    this.enabled = true,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
    this.prefixIcon = FLucideIcons.mailCheck,
    this.suffix,
    this.style = const .context(),
  });

  final TextEditingController controller;

  /// 字段标题，例如“邮件里的六位验证码”。
  final String label;
  final String? hint;

  /// 字段下方的常驻说明，例如收不到邮件时先看垃圾邮件；为空时不占一行。
  final String? description;

  /// 校验问题与其他表单字段共用说明位。
  final String? errorText;
  final FocusNode? focusNode;
  final bool enabled;

  /// 输入框右端的动作，例如“获取验证码”；放在框里省掉框外单独一行，
  /// 发码与填码因此在同一处读完。
  final Widget? suffix;

  /// 键盘上的动作键；不传时按 Forui 的单行输入框默认值（`done`）。
  final TextInputAction? textInputAction;

  /// 内容变化；用于清掉上一次的校验问题。
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// 左侧图标；不需要图标时传空。
  final IconData? prefixIcon;

  /// 输入框外观的局部覆盖；表单不摆在卡片里时传 [pageFieldStyle]。
  final forui.FTextFieldStyleDelta style;

  @override
  Widget build(BuildContext context) {
    return forui.FTextField(
      control: .managed(
        controller: controller,
        onChange: onChanged == null ? null : (value) => onChanged!(value.text),
      ),
      style: style,
      focusNode: focusNode,
      keyboardType: TextInputType.number,
      textInputAction: textInputAction,
      autofillHints: const [AutofillHints.oneTimeCode],
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(6),
      ],
      label: ZhixinFieldLabel(
        label,
        error: description == null ? errorText : null,
      ),
      hint: hint,
      description: description == null
          ? null
          : FormMessage(error: errorText, helper: description),
      error: fieldErrorMarker(errorText),
      enabled: enabled,
      prefixBuilder: prefixIcon == null
          ? null
          : (context, style, variants) => forui.FTextField.prefixIconBuilder(
              context,
              style,
              variants,
              Icon(prefixIcon!),
            ),
      suffixBuilder: suffix == null
          ? null
          : (context, style, variants) => suffix!,
      onSubmit: onSubmitted,
    );
  }
}

/// 表单里的截止日期：字段标题、回显、清除与可选范围由同一处给出。
///
/// 新建标签与新建事项原先各写一份 `ZhixinDateField` 与选择回调，回显文案与
/// 清除动作容易分叉；现在两处都只给当前值与回调。
class ZhixinDueDateField extends StatelessWidget {
  const ZhixinDueDateField({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = '截止日期（可选）',
  });

  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;
  final String label;

  @override
  Widget build(BuildContext context) => ZhixinDateField(
    label: label,
    text: value == null ? '选择日期' : dateText(value),
    onPressed: () async {
      final picked = await showDueDatePicker(context, value);
      if (picked != null) onChanged(picked);
    },
    onCleared: value == null ? null : () => onChanged(null),
    clearLabel: '清除日期',
  );
}

/// 表单里选日期的一行：上方是字段标题，下面是带日历图标的浅色小按钮，
/// 右侧可以再放一个清除动作；校验问题写在按钮下方。
///
/// 新建标签、新建事项与记忆的有效期原先各写一套日期按钮，标题、图标与按钮
/// 样式都不相同；现在只留这一处，字段标题与错误行由 [ZhixinFormField] 给出。
class ZhixinDateField extends StatelessWidget {
  const ZhixinDateField({
    super.key,
    required this.label,
    required this.text,
    required this.onPressed,
    this.onCleared,
    this.clearLabel = '清除',
    this.hint,
    this.error,
    this.icon = FLucideIcons.calendarDays,
  });

  final String label;

  /// 按钮上的文字：还没选日期时是“选择日期”这样的占位写法，选好之后回显日期。
  final String text;
  final VoidCallback? onPressed;

  /// 清除已选日期；为空时不显示清除按钮。
  final VoidCallback? onCleared;
  final String clearLabel;
  final String? hint;
  final String? error;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinFormField(
      label: label,
      hint: hint,
      error: error,
      child: Wrap(
        spacing: theme.space.xs,
        runSpacing: theme.space.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          forui.FButton(
            variant: forui.FButtonVariant.secondary,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: onPressed,
            prefix: Icon(icon, size: 16),
            child: Text(text),
          ),
          if (onCleared case final onCleared?)
            forui.FButton(
              variant: forui.FButtonVariant.ghost,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: onCleared,
              child: Text(clearLabel),
            ),
        ],
      ),
    );
  }
}
