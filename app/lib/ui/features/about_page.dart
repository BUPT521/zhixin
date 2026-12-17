import 'dart:async';

import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';

import 'package:url_launcher/url_launcher.dart';

import '../../app_scope.dart';
import '../../platform/app_info.dart';
import '../design/haptics.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

/// “我的”的关于入口：应用名、版本、项目主页与开源许可。
///
/// 开发者模式的入口默认隐藏：在这一页连点版本号七次才把它写到这台设备，之后
/// 设置页底部才出现一行。第四次起提示还差几次，方便项目组自己打开。
class AboutPage extends StatefulWidget {
  const AboutPage({super.key});

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  /// 连点版本号几次开启开发者模式；从第四次起提示还差几次。
  static const int _unlockTaps = 7;

  static final Uri _homepage = Uri.parse('https://github.com/BUPT521/zhixin');

  final ScrollController _scroll = ScrollController();

  int _versionTaps = 0;
  bool _developerMode = false;
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_readDeveloperMode());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// 已经解锁时连点版本号不再计数，也不必每次点按都读一次设备文件。
  Future<void> _readDeveloperMode() async {
    try {
      final mode = await AppScope.of(context).accountServices.account
          .developerMode();
      if (mounted) _developerMode = mode;
    } catch (_) {
      // 读不到时按没有解锁处理；点按之后写失败会在下面提示。
    }
  }

  /// 连点版本号：数到七次把开发者模式写到这台设备，失败不提示技术细节。
  void _tapVersion() {
    if (_developerMode) return;
    _versionTaps++;
    if (_versionTaps >= _unlockTaps) {
      _versionTaps = 0;
      unawaited(_unlock());
      return;
    }
    if (_versionTaps >= 4) {
      showToast(context, '再点 ${_unlockTaps - _versionTaps} 次开启开发者模式');
    }
  }

  Future<void> _unlock() async {
    try {
      await AppScope.of(context).accountServices.account.setDeveloperMode(true);
      if (!mounted) return;
      _developerMode = true;
      ZhixinHaptics.medium();
      showToast(context, '已开启开发者模式，可以在设置页底部进入');
    } catch (_) {
      if (mounted) showToast(context, '开启开发者模式失败，可以再试一次');
    }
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
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _tapVersion,
              child: Text(
                '版本 $appVersionLabel',
                textAlign: TextAlign.center,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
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
