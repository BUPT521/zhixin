import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/prefetch_service.dart';
import '../plugins/persona/builtin_personas.dart';
import '../plugins/persona/persona.dart';
import 'after_transition_build.dart';
import 'copy.dart';
import 'data_version_watcher.dart';
import 'failure_feedback.dart';
import 'navigation.dart';
import 'persona_dialog.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_header.dart';
import 'zhixin_menu.dart';
import 'zhixin_toast.dart';

/// 设置与“我的”页里的“人格”：列出自定义与内置人格，支持单选启停、导入纯文本、
/// 编辑、删除与复制分享纯文本。
///
/// 同一时间只启用一个人格；配置写在 `app_meta`，不形成数据提交。
class PersonaPage extends StatefulWidget {
  const PersonaPage({super.key});

  @override
  State<PersonaPage> createState() => _PersonaPageState();
}

class _PersonaPageState extends State<PersonaPage>
    with DataVersionWatcher<PersonaPage> {
  bool _loading = true;
  bool _busy = false;
  String? _notice;
  bool _started = false;
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    final scope = AppScope.of(context);
    watchDataVersion(scope.dataVersion);
    // 进入“我的”时已经加载过同一份 app_meta，打开直接用。
    if (scope.prefetch.peek<bool>(PrefetchKey.pluginSettings) == true) {
      _loading = false;
      return;
    }
    _load();
  }

  @override
  void onDataVersionChanged() {
    _load();
  }

  Future<void> _load() async {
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
        next: '可以在页面顶部重试',
      );
    }
    setState(() {
      _loading = false;
      _notice = notice;
    });
  }

  /// 单选：传入人格启用它，传空表示不使用人格。
  Future<void> _select(Persona? persona) async {
    if (_busy) return;
    await _runAction(
      action: '保存人格选择',
      kind: 'persona_select',
      kept: '原来的选择没有改动',
      body: () =>
          AppScope.of(context).services.plugins.runtime
              .setActivePersona(persona?.id),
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
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (_loading) {
      return DetailScaffold(
        primaryScrollController: _scroll,
        header: const ZhixinHeader(
          title: Text(personaPageTitle),
          showBack: true,
        ),
        child: Builder(
          builder: (context) => ListView(
            controller: _scroll,
            padding: theme.space.scrollInsets(context),
            children: const [ListSkeleton(rows: 3, rowHeight: 96)],
          ),
        ),
      );
    }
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
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: ZhixinHeader(
        title: const Text(personaPageTitle),
        showBack: true,
        actions: [
          ZhixinHeaderButton(
            label: '导入人格',
            onPressed: _busy ? null : () => _importPersona(),
          ),
        ],
      ),
      // 正文等推入过渡落定之后再建，过渡期间先摆与首读一致的骨架。
      child: AfterTransitionBuild(
        placeholder: (context) => ListView(
          controller: _scroll,
          padding: theme.space.scrollInsets(context),
          children: const [ListSkeleton(rows: 3, rowHeight: 96)],
        ),
        builder: (context) => FadeIn(
          rise: false,
          child: ListView(
            controller: _scroll,
            padding: theme.space.scrollInsets(context),
            children: [
              if (_notice != null)
                InlineNotice(message: _notice!, onRetry: _load),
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
                  subtitle: '导入或新建的人格保存在本机，可编辑、分享纯文本或删除。',
                  first: true,
                  action: active != null && !isBuiltinPersonaId(active.id)
                      ? const StatusTag('已启用', tone: TagTone.accent)
                      : null,
                ),
                for (var i = 0; i < custom.length; i++) ...[
                  if (i > 0) SizedBox(height: theme.space.sm),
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
                action: StatusTag(
                  active == null ? '未启用' : '已启用',
                  tone: active == null ? TagTone.muted : TagTone.accent,
                ),
              ),
              _NoPersonaCard(
                active: active == null,
                enabled: !disabled,
                onSelected: () => _select(null),
              ),
              // 间隔放在每张卡之前：没有可选项时不多留一档，末张之后也不再留一段。
              for (final persona in builtin) ...[
                SizedBox(height: theme.space.sm),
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
          ),
        ),
      ),
    );
  }
}

/// “不使用人格”：单选的一项，搭子按默认语气回答。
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
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: forui.FRadio(
          value: active,
          enabled: enabled,
          semanticsLabel: '不使用人格',
          label: Text('不使用人格', style: theme.text.titleMedium),
          description: Text(
            active ? personaDefaultTone : '停用当前人格之后，搭子使用默认语气。',
            style: theme.text.bodySmall.copyWith(
              color: theme.colors.onSurfaceVariant,
            ),
          ),
          onChange: (value) {
            if (value) onSelected();
          },
        ),
      ),
    );
  }
}

/// 一个人格：名称、单选、操作菜单、作者、说明与完整设定文本。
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
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(persona.name, style: theme.text.titleMedium),
                ),
                forui.FRadio(
                  value: active,
                  enabled: enabled,
                  semanticsLabel: '启用${persona.name}人格',
                  onChange: (value) {
                    if (value) onSelected();
                  },
                ),
                moreMenu(label: '${persona.name}操作', items: menuItems),
              ],
            ),
            if (active) ...[
              SizedBox(height: theme.space.xs),
              const StatusTag('当前启用', tone: TagTone.accent),
            ],
            SizedBox(height: theme.space.xs),
            Text(
              '作者：${persona.author}',
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
            SizedBox(height: theme.space.xs),
            Text(persona.description, style: theme.text.bodyMedium),
            SizedBox(height: theme.space.sm),
            Text(
              persona.text,
              style: theme.text.bodySmall.copyWith(
                color: theme.colors.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
