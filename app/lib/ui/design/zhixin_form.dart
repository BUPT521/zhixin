import 'package:flutter/services.dart'
    show FilteringTextInputFormatter, LengthLimitingTextInputFormatter;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'date_time_dialogs.dart';
import '../shared/format.dart';
import 'theme.dart';

/// 表单字段的标题与错误行，样式与 [forui.FTextField] 的 label、error 保持一致。
///
/// 文本字段直接用 `FTextField` 的 `label` 与 `error`；日期、选择这类没有内建
/// 标题与错误行的控件用这一层包起来，各表单的字段标题与错误文字因此同一字号、
/// 同一颜色、同一间距，字段的校验问题都写在字段下方，不另起一条说明。
class ZhixinFormField extends StatelessWidget {
  const ZhixinFormField({
    super.key,
    this.label,
    required this.child,
    this.error,
  });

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
          Text(label, style: theme.text.labelLarge),
          SizedBox(height: theme.space.xs),
        ],
        child,
        if (error case final error?) ...[
          SizedBox(height: theme.space.xs),
          Text(
            error,
            style: theme.text.bodySmall.copyWith(color: theme.colors.error),
          ),
        ],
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

  /// 校验问题写在字段下方，字段本身不显示错误色以外的额外说明。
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
      label: Text(label),
      hint: hint,
      description: description == null ? null : Text(description!),
      error: error == null ? null : Text(error!),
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
      onSubmit: onSubmitted,
    );
  }
}

/// 六位验证码输入框：数字键盘、最多六位，并支持从邮件里带出一次性验证码。
///
/// 找回密码、验证码登录与确认登录方式原先各写一份，只收数字、限六位与一次性
/// 验证码自动填充这几条完全一样却各写一遍；现在只留这一处，字段标题、错误行与
/// 左侧邮件图标也同一套，系统从邮件里带出的六位数字直接就能用。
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

  /// 校验问题写在字段下方，与其他表单字段同一位置。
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
      label: Text(label),
      hint: hint,
      description: description == null ? null : Text(description!),
      error: errorText == null ? null : Text(errorText!),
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

/// 表单里选日期的一行：上方是字段标题，下面是带日历图标的 outline 小按钮，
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
  final String? error;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return ZhixinFormField(
      label: label,
      error: error,
      child: Wrap(
        spacing: theme.space.xs,
        runSpacing: theme.space.xs,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          forui.FButton(
            variant: forui.FButtonVariant.outline,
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
