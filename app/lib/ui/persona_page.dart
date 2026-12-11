import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../plugins/persona/builtin_personas.dart';
import '../plugins/persona/persona.dart';
import 'copy.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'persona_dialog.dart';
import 'plugin_settings_state.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_header.dart';
import 'zhixin_menu.dart';
import 'zhixin_toast.dart';

/// 设置与“我的”页里的“人格”：列出自定义与内置人格，整卡点选切换启用项，右上角
/// 加号导入纯文本，另可编辑、删除与复制分享纯文本。
///
/// 同一时间只启用一个人格；配置写在 `app_meta`，不形成数据提交。
class PersonaPage extends StatefulWidget {
  const PersonaPage({super.key});

  @override
  State<PersonaPage> createState() => _PersonaPageState();
}

class _PersonaPageState extends PluginSettingsState<PersonaPage> {
  bool _busy = false;
  String? _notice;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Future<void> load() async {
    String? notice;
    Object? failure;
    StackTrace? failureStack;
    try {
      await AppScope.of(context).services.plugins.runtime.load();
    } catch (error, stack) {
      failure = error;
      failureStack = stack;
    }
    if (!mounted) return;
    if (failure != null) {
      notice = describeFailure(
        context,
        failure,
        failureStack!,
        action: '读取人格设置',
        kind: 'persona_read',
        kept: '已经保存的人格与启用项没有改动',
        next: retryAtTop,
      );
    }
    setState(() {
      loading = false;
      _notice = notice;
    });
  }

  /// 点整张卡启用这一项：传入人格启用它，传空表示不使用人格。
  ///
  /// 点到的就是当前启用项时不再写库，同一份配置不重复写一遍。
  Future<void> _select(Persona? persona) async {
    if (_busy) return;
    final services = AppScope.of(context).services;
    if (services.plugins.personas.active?.id == persona?.id) return;
    await _runAction(
      action: '保存人格选择',
      kind: 'persona_select',
      kept: '原来的选择没有改动',
      body: () => services.plugins.runtime.setActivePersona(persona?.id),
    );
  }

  Future<void> _importPersona({PersonaPlainTextDraft? seed}) async {
    if (_busy) return;
    final plugins = AppScope.of(context).services.plugins;
    final created = await showPersonaDialog(
      context,
      seed: seed,
      existing: plugins.personas.items,
    );
    if (!mounted || created == null) return;
    final ok = await _runAction(
      action: '导入人格',
      kind: 'persona_save',
      kept: '原有的人格清单没有改动',
      body: () => plugins.runtime.savePersona(created),
    );
    if (mounted && ok) {
      showToast(context, '已保存「${created.name}」');
    }
  }

  Future<void> _editPersona(Persona persona) async {
    if (_busy) return;
    final plugins = AppScope.of(context).services.plugins;
    final updated = await showPersonaDialog(
      context,
      editing: persona,
      existing: plugins.personas.items,
    );
    if (!mounted || updated == null) return;
    final ok = await _runAction(
      action: '修改人格',
      kind: 'persona_save',
      kept: '原来的人格设定没有改动',
      body: () => plugins.runtime.savePersona(updated),
    );
    if (mounted && ok) {
      showToast(context, '已更新「${updated.name}」');
    }
  }

  Future<void> _deletePersona(Persona persona) async {
    if (_busy) return;
    final confirmed = await confirmZhixin(
      context: context,
      title: '删除「${persona.name}」',
      content: const Text('删除之后不可恢复；如果当前正在启用它，搭子会回到默认语气。'),
      confirmLabel: '删除',
      destructive: true,
    );
    if (!mounted || !confirmed) return;
    final plugins = AppScope.of(context).services.plugins;
    final ok = await _runAction(
      action: '删除人格',
      kind: 'persona_delete',
      kept: '人格清单没有改动',
      body: () => plugins.runtime.deletePersona(persona.id),
    );
    if (mounted && ok) {
      showToast(context, '已删除「${persona.name}」');
    }
  }

  Future<void> _sharePersona(Persona persona) async {
    await Clipboard.setData(
      ClipboardData(text: encodePersonaPlainText(persona)),
    );
    if (!mounted) return;
    showToast(context, '已复制「${persona.name}」的纯文本配置');
  }

  Future<void> _resetBuiltins() async {
    if (_busy) return;
    final plugins = AppScope.of(context).services.plugins;
    final ok = await _runAction(
      action: '恢复内置人格',
      kind: 'persona_reset',
      kept: '原有的原始配置字符串仍留在设置里',
      body: plugins.runtime.resetPersonas,
    );
    if (mounted && ok) {
      showToast(context, '已恢复为内置人格');
    }
  }

  Future<bool> _runAction({
    required String action,
    required String kind,
    required String kept,
    required Future<void> Function() body,
  }) async {
    setState(() {
      _busy = true;
      _notice = null;
    });
    try {
      await body();
      if (!mounted) return false;
      setState(() {});
      return true;
    } catch (error, stack) {
      if (!mounted) return false;
      setState(() {
        _notice = describeFailure(
          context,
          error,
          stack,
          action: action,
          kind: kind,
          kept: kept,
          next: retryNext,
        );
      });
      return false;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 人格插件停用之后，人格设定不会进入提示词；去插件页启用之后回来重读。
  Future<void> _openPluginsPage() async {
    await openPlugins(context);
    if (!mounted) return;
    await load();
  }

  @override
  Widget build(BuildContext context) {
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: const Text(personaPageTitle),
        showBack: true,
        actions: [
          if (!loading)
            ZhixinHeaderAction(
              key: const ValueKey('persona-import-entry'),
              icon: FLucideIcons.plus,
              tooltip: '导入人格',
              onPressed: _busy ? null : () => _importPersona(),
            ),
        ],
      ),
      // 首读与推入过渡期间摆同一份骨架，过渡落定之后再建正文。
      child: DetailLoadingView(
        loading: loading,
        waitForTransition: true,
        controller: _scroll,
        skeleton: const ListSkeleton(rows: 3, rowHeight: 120),
        builder: (context) {
          final theme = context.zhixin;
          final plugins = AppScope.of(context).services.plugins;
          final personas = plugins.personas.items;
          final custom = [
            for (final persona in personas)
              if (!isBuiltinPersonaId(persona.id)) persona,
          ];
          final builtin = [
            for (final persona in personas)
              if (isBuiltinPersonaId(persona.id)) persona,
          ];
          final active = plugins.personas.active;
          final problem = plugins.personas.problem;
          final pluginEnabled = plugins.runtime.personaPluginEnabled;
          final disabled = _busy || !pluginEnabled;
          return ListView(
            controller: _scroll,
            padding: theme.space.scrollInsets(context),
            children: [
              if (_notice != null)
                InlineNotice(message: _notice!, onRetry: load),
              if (problem != null)
                InlineNotice(
                  message: problem,
                  retryLabel: '恢复内置人格',
                  onRetry: _resetBuiltins,
                ),
              if (!pluginEnabled)
                InlineNotice(
                  message: personaPluginDisabled,
                  retryLabel: '去启用',
                  onRetry: _openPluginsPage,
                ),
              if (custom.isNotEmpty) ...[
                SectionHeading(
                  title: '自定义人格',
                  subtitle: '导入或新建的人格保存在本机，点卡片启用；右侧菜单可编辑、分享或删除。',
                  first: true,
                ),
                for (var i = 0; i < custom.length; i++) ...[
                  if (i > 0) SizedBox(height: theme.space.md),
                  _PersonaCard(
                    persona: custom[i],
                    active: active?.id == custom[i].id,
                    enabled: !disabled,
                    onSelected: () => _select(custom[i]),
                    menuItems: [
                      ZhixinMenuItem(
                        label: '编辑',
                        onSelected: () => _editPersona(custom[i]),
                      ),
                      ZhixinMenuItem(
                        label: '分享纯文本',
                        onSelected: () => _sharePersona(custom[i]),
                      ),
                      ZhixinMenuItem(
                        label: '删除',
                        onSelected: () => _deletePersona(custom[i]),
                      ),
                    ],
                  ),
                ],
              ],
              SectionHeading(
                title: '内置人格',
                subtitle: personaBoundaryNotice,
                first: custom.isEmpty,
              ),
              _NoPersonaCard(
                active: active == null,
                enabled: !disabled,
                onSelected: () => _select(null),
              ),
              // 间隔放在每张卡之前：没有可选项时不多留一档，末张之后也不再留一段。
              for (final persona in builtin) ...[
                SizedBox(height: theme.space.md),
                _PersonaCard(
                  persona: persona,
                  active: active?.id == persona.id,
                  enabled: !disabled,
                  onSelected: () => _select(persona),
                  menuItems: [
                    ZhixinMenuItem(
                      label: '分享纯文本',
                      onSelected: () => _sharePersona(persona),
                    ),
                    ZhixinMenuItem(
                      label: '以此新建',
                      onSelected: () => _importPersona(
                        seed: PersonaPlainTextDraft(
                          name: '${persona.name}（副本）',
                          description: persona.description,
                          author: '我',
                          text: persona.text,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// “不使用人格”：与人格卡同一种长相，点一下停用当前人格，搭子按默认语气回答。
class _NoPersonaCard extends StatelessWidget {
  const _NoPersonaCard({
    required this.active,
    required this.enabled,
    required this.onSelected,
  });

  final bool active;
  final bool enabled;
  final VoidCallback onSelected;

  @override
  Widget build(BuildContext context) => _OptionCard(
    active: active,
    enabled: enabled,
    activeKey: const ValueKey('persona-active-none'),
    onSelected: onSelected,
    title: '不使用人格',
    description: active ? personaDefaultTone : '停用当前人格之后，搭子使用默认语气。',
  );
}

/// 一个人格：名称、说明、作者与右侧操作菜单；整张卡点一下启用。
///
/// 设定文本不摆在卡面上：每个人格的原文都是一长段写给模型的说明，读的人少，
/// 需要在导入或编辑的对话框里核对就够了。
class _PersonaCard extends StatelessWidget {
  const _PersonaCard({
    required this.persona,
    required this.active,
    required this.enabled,
    required this.onSelected,
    required this.menuItems,
  });

  final Persona persona;
  final bool active;
  final bool enabled;
  final VoidCallback onSelected;
  final List<ZhixinMenuItem> menuItems;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return _OptionCard(
      active: active,
      enabled: enabled,
      activeKey: ValueKey('persona-active-${persona.id}'),
      onSelected: onSelected,
      title: persona.name,
      description: persona.description,
      trailing: moreMenu(label: '${persona.name}操作', items: menuItems),
      meta: Text(
        '作者：${persona.author}',
        style: theme.text.bodySmall.copyWith(
          color: theme.colors.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// 一张可点选的卡：整卡点一下启用，启用时铺一层很淡的主色并在标题右侧打勾。
///
/// 每张卡原来各有一枚单选圈，卡里另有一个“当前启用”标签，节标题上还有一枚
/// “已启用”，三处说的是同一件事；现在只留一层淡底与一枚对勾，点按范围也从
/// 一枚小圈扩到整张卡。
class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.active,
    required this.enabled,
    required this.onSelected,
    required this.title,
    required this.description,
    this.activeKey,
    this.trailing,
    this.meta,
  });

  final bool active;
  final bool enabled;
  final VoidCallback onSelected;
  final String title;
  final String description;

  /// 对勾的键；用例据此核对哪一项处于启用状态。
  final Key? activeKey;

  /// 标题右侧的独立控件，例如操作菜单。
  final Widget? trailing;

  /// 标题与说明之后的一行小字，例如作者。
  final Widget? meta;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final colors = theme.colors;
    final light = context.isLight;
    return forui.FCard(
      // 按下底色裁进卡片圆角，四角不会露出方角。
      clipBehavior: Clip.antiAlias,
      // 选中与面板、菜单里的单选项同一种写法：卡片底色铺一层很淡的主色，行尾
      // 打一枚对勾，不另画描边。
      style: active
          ? forui.FCardStyleDelta.delta(
              decoration: forui.DecorationDelta.shapeDelta(
                color: Color.alphaBlend(
                  colors.primary.withValues(alpha: light ? 0.07 : 0.13),
                  colors.card,
                ),
              ),
            )
          : const forui.FCardStyleDelta.context(),
      child: forui.FTappable.static(
        onPress: enabled ? onSelected : null,
        behavior: HitTestBehavior.opaque,
        // 读屏按单选处理：这一项是否选中、同组里只选中一项。
        selected: active,
        semanticsButton: false,
        semanticsChecked: active,
        semanticsInMutuallyExclusiveGroup: true,
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.text.titleMedium),
                        SizedBox(height: theme.space.xs),
                        Text(description, style: theme.text.bodyMedium),
                      ],
                    ),
                  ),
                  if (active) ...[
                    SizedBox(width: theme.space.sm),
                    // 与右侧菜单同高，对勾与三横点落在同一条中线上。
                    SizedBox(
                      height: ZhixinSpace.controlHeight,
                      child: Center(child: _ActiveMark(key: activeKey)),
                    ),
                  ],
                  if (trailing case final trailing?) ...[
                    SizedBox(width: theme.space.xs),
                    trailing,
                  ],
                ],
              ),
              if (meta case final meta?) ...[
                SizedBox(height: theme.space.sm),
                meta,
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 当前启用的那一项：行尾一枚主色对勾。
class _ActiveMark extends StatelessWidget {
  const _ActiveMark({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = context.zhixin.colors;
    return Icon(FLucideIcons.check, size: 20, color: colors.primary);
  }
}
