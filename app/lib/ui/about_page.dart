import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import 'theme.dart';

import 'package:url_launcher/url_launcher.dart';

import '../platform/app_info.dart';
import 'workspace_widgets.dart';
import 'zhixin_header.dart';
import 'zhixin_toast.dart';

/// 设置页的关于入口：应用名、版本、项目主页与开源许可。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  static final Uri _homepage = Uri.parse('https://github.com/BUPT521/zhixin');

  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('关于'), showBack: true),
      child: Builder(
        builder: (context) => ListView(
          controller: _scroll,
          padding: theme.space.scrollInsets(context, top: theme.space.xl),
          children: [
            const Center(child: ZhixinMark(size: 64)),
            SizedBox(height: theme.space.md),
            Text(
              appName,
              textAlign: TextAlign.center,
              style: theme.text.pageTitle,
            ),
            SizedBox(height: theme.space.xs),
            Text(
              '版本 $appVersionLabel',
              textAlign: TextAlign.center,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: theme.space.sm),
            Text(
              '一个懂你的学习搭子',
              textAlign: TextAlign.center,
              style: theme.text.bodyMedium.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: theme.space.section),
            GroupCard(
              children: [
                GroupRow(
                  icon: FLucideIcons.fileText,
                  title: '开源许可',
                  onPress: () => showLicensePage(
                    context: context,
                    applicationName: appName,
                    applicationVersion: appVersionLabel,
                    applicationLegalese:
                        'MIT License · Copyright (c) 2026 知新项目组',
                    applicationIcon: const ZhixinMark(size: 40),
                  ),
                ),
                GroupRow(
                  icon: FLucideIcons.externalLink,
                  title: '项目主页',
                  onPress: () => _openHomepage(context),
                ),
              ],
            ),
            SizedBox(height: theme.space.xl),
            Text(
              '学习记录保存在本机；模型调用经登录后的知新服务发出，'
              '应用不保存密钥，费用由项目组承担。',
              textAlign: TextAlign.center,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openHomepage(BuildContext context) async {
    try {
      final opened = await launchUrl(
        _homepage,
        mode: LaunchMode.externalApplication,
      );
      if (!opened && context.mounted) _notice(context);
    } catch (_) {
      if (context.mounted) _notice(context);
    }
  }

  void _notice(BuildContext context) {
    showToast(context, '没有可以打开项目主页的浏览器');
  }
}
