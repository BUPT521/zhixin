import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

/// 正文里《用户须知》与《隐私政策》的入口：一句话里夹两个可以点的书名号，
/// 不用一张卡片把两份文件单独列出来。
///
/// 组件只负责外观与点击，打开哪一页由调用方给：登录表单从引导与账号页各接一次，
/// 同意对话框接应用内的文档页，调用方因此不必为了这一行引入导航。
class LegalInlineLinks extends StatelessWidget {
  const LegalInlineLinks({
    super.key,
    required this.prefix,
    required this.onOpenTerms,
    required this.onOpenPrivacy,
    this.suffix = '',
    this.textAlign = TextAlign.center,
  });

  /// 两个书名号前面的说明，例如“登录即表示同意”。
  final String prefix;

  /// 两个书名号后面的收尾，例如句号；为空时不显示。
  final String suffix;

  final VoidCallback onOpenTerms;
  final VoidCallback onOpenPrivacy;

  /// 整段文字的对齐方式；对话框里靠左，表单底部居中。
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    return Wrap(
      alignment: textAlign == TextAlign.start
          ? WrapAlignment.start
          : WrapAlignment.center,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(prefix, style: muted, textAlign: textAlign),
        LegalTextLink(label: '《用户须知》', onPressed: onOpenTerms),
        Text('与', style: muted, textAlign: textAlign),
        LegalTextLink(label: '《隐私政策》', onPressed: onOpenPrivacy),
        if (suffix.isNotEmpty) Text(suffix, style: muted, textAlign: textAlign),
      ],
    );
  }
}

/// 文档标题本身：主色加下划线，读起来是一条可以点的文字链，而不是按钮。
class LegalTextLink extends StatelessWidget {
  const LegalTextLink({
    super.key,
    required this.label,
    required this.onPressed,
  });

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Semantics(
      button: true,
      link: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onPressed,
        // 热区至少与按钮同高，宽度随文字收紧，为同一行的另一份文档留出位置。
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: ZhixinSpace.buttonHeight,
            minHeight: ZhixinSpace.buttonHeight,
          ),
          child: Center(
            widthFactor: 1,
            heightFactor: 1,
            child: PressFeedback.dim(
              child: Text(
                label,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.primary,
                  decoration: TextDecoration.underline,
                  decorationColor: theme.colors.primary,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
