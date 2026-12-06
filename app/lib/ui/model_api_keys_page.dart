import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';

import '../app_scope.dart';
import '../application/account_service.dart';
import '../domain/models/model_api_key.dart';
import 'format.dart';
import 'theme.dart';
import 'workspace_widgets.dart';
import 'zhixin_dialog.dart';
import 'zhixin_header.dart';
import 'zhixin_icon_button.dart';
import 'zhixin_list_actions.dart';
import 'zhixin_toast.dart';

class ModelApiKeysPage extends StatefulWidget {
  const ModelApiKeysPage({super.key});

  @override
  State<ModelApiKeysPage> createState() => _ModelApiKeysPageState();
}

class _ModelApiKeysPageState extends State<ModelApiKeysPage> {
  List<ModelApiKey>? _keys;
  String? _error;

  /// 当前实例的服务地址；页面据此写出密钥要调的接口地址。
  String _serverBaseUrl = '';
  bool _busy = false;
  bool _issuing = false;
  bool _started = false;

  /// 页面内容的滚动控制器：交给标题栏接入状态栏点击回顶；首读骨架与读完的
  /// 内容共用它，原位换内容时停在同一处。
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
    _loadServerAddress();
    _refresh();
  }

  /// 读当前实例地址；读不到时调用地址这一块先不显示，密钥列表照常。
  Future<void> _loadServerAddress() async {
    final account = AppScope.of(context).accountServices.account;
    try {
      final base = await account.serverBaseUrl();
      if (mounted) setState(() => _serverBaseUrl = base);
    } catch (_) {
      // 地址只是说明，读取失败不影响申请与撤销密钥。
    }
  }

  Future<void> _refresh() => _run(() async {});

  Future<void> _run(
    Future<void> Function() action, {
    bool issuing = false,
  }) async {
    if (_busy) return;
    final account = AppScope.of(context).accountServices.account;
    setState(() {
      _busy = true;
      _issuing = issuing;
      _error = null;
    });
    var actionCompleted = false;
    try {
      await action();
      actionCompleted = true;
      if (!mounted) return;
      final keys = await account.apiKeys();
      if (mounted) setState(() => _keys = keys);
    } catch (error) {
      if (!mounted) return;
      setState(
        () => _error = account.apiKeyErrorMessage(
          error,
          issuing: issuing && !actionCompleted,
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _issuing = false;
        });
      }
    }
  }

  Future<void> _issue() async {
    final account = AppScope.of(context).accountServices.account;
    final input = await showZhixinDialog<({String name, String password})>(
      context: context,
      builder: (_) => const _IssueKeyDialog(),
    );
    if (input == null || !mounted) return;
    await _run(() async {
      final key = await account.createApiKey(
        name: input.name,
        password: input.password,
      );
      if (mounted) await _showIssuedKey(key);
    }, issuing: true);
  }

  Future<void> _showIssuedKey(String key) async {
    await showZhixinDialog<void>(
      context: context,
      builder: (context) => ZhixinDialogLayout(
        title: const Text('API Key 已签发'),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('完整密钥只显示这一次，请复制后妥善保管。'),
            SizedBox(height: context.zhixin.space.gap),
            SelectableText(key),
          ],
        ),
        actions: [
          cancelZhixinButton(context, label: '完成'),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            onPress: () async {
              try {
                await Clipboard.setData(ClipboardData(text: key));
                if (context.mounted) showToast(context, '已复制 API Key');
              } catch (_) {
                if (context.mounted) showToast(context, '复制失败，可以选择密钥文本后复制');
              }
            },
            child: const Text('复制 API Key'),
          ),
        ],
      ),
    );
  }

  Future<void> _revoke([ModelApiKey? key]) async {
    final account = AppScope.of(context).accountServices.account;
    final confirmed = await confirmZhixin(
      context: context,
      title: key == null ? '撤销全部 API Key' : '撤销 API Key',
      content: Text(
        key == null
            ? '所有有效密钥都会立即失效，使用这些密钥的工具将无法继续调用模型。'
            : '“${key.name}”会立即失效，使用这把密钥的工具将无法继续调用模型。',
      ),
      confirmLabel: '撤销',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(
      key == null
          ? account.revokeAllApiKeys
          : () => account.revokeApiKey(key.id),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final keys = _keys;
    // 首读还没有结果也没有报错时，用与列表项同高的骨架占位；标题栏照常显示。
    final firstLoad = keys == null && _error == null;
    return PopScope(
      canPop: !_issuing,
      child: DetailScaffold(
        primaryScrollController: _scroll,
        header: const ZhixinHeader(title: Text('知新 API Key'), showBack: true),
        child: Builder(
          builder: (context) => ListView(
            controller: _scroll,
            padding: theme.space.scrollInsets(context),
            children: [
              const SectionHeading(
                title: '模型代理密钥',
                subtitle: '供脚本和第三方工具调用知新模型，与当前账号共用额度。密钥一直有效，直到撤销。',
                first: true,
              ),
              if (firstLoad)
                const ListSkeleton(rows: 3)
              else ...[
                Wrap(
                  spacing: theme.space.sm,
                  runSpacing: theme.space.sm,
                  children: [
                    forui.FButton(
                      mainAxisSize: MainAxisSize.min,
                      onPress: _busy ? null : _issue,
                      child: const Text('申请 API Key'),
                    ),
                    forui.FButton(
                      mainAxisSize: MainAxisSize.min,
                      variant: forui.FButtonVariant.outline,
                      onPress: _busy ? null : _refresh,
                      child: const Text('刷新列表'),
                    ),
                    if (keys?.any((key) => !key.revoked) ?? false)
                      forui.FButton(
                        mainAxisSize: MainAxisSize.min,
                        variant: forui.FButtonVariant.destructive,
                        onPress: _busy ? null : () => _revoke(),
                        child: const Text('撤销全部'),
                      ),
                  ],
                ),
                SizedBox(height: theme.space.gap),
                // 读完之后的刷新与撤销在行动作按钮旁边给一个小进度，不占整屏。
                if (_busy)
                  const Align(
                    alignment: Alignment.centerLeft,
                    child: forui.FCircularProgress(size: .sm),
                  ),
                if (_error case final error?)
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.sm),
                    child: InlineNotice(
                      message: error,
                      onRetry: _busy ? null : _refresh,
                    ),
                  ),
                if (keys != null && keys.isEmpty)
                  const EmptyCard(
                    icon: FLucideIcons.keyRound,
                    title: '还没有 API Key',
                    description: '申请之后完整密钥只显示一次，可以复制给脚本或第三方工具；撤销之后立即失效。',
                  )
                else if (keys != null)
                  GroupCard(children: [for (final key in keys) _keyRow(key)]),
                if (_serverBaseUrl.isNotEmpty) ...[
                  const SectionHeading(
                    title: '调用地址',
                    subtitle: '把密钥写进请求头 Authorization: Bearer <API Key>；地址随“知新服务地址”变化。',
                  ),
                  _endpointCard(theme),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 一把 API Key：点按、左滑与长按都走撤销，先弹确认；已撤销的条目只留说明。
  Widget _keyRow(ModelApiKey key) {
    final theme = context.zhixin;
    final status = key.revoked ? '已撤销' : '有效';
    final lastUsed = switch (key.lastUsedAt) {
      final time? => '最近使用 ${shortTime(time.toLocal())}',
      null => '尚未使用',
    };
    final subtitle =
        '${key.prefix}… · $status · 创建于 ${shortTime(key.createdAt.toLocal())} · '
        '$lastUsed';
    return ZhixinInteractiveRow(
      rowKey: ValueKey('api-key-row-${key.id}'),
      previewTitle: key.name,
      previewSubtitle: subtitle,
      trailingSwipe: key.revoked
          ? null
          : ZhixinSwipeAction(
              label: '撤销',
              icon: FLucideIcons.ban,
              destructive: true,
              onTriggered: () => _revoke(key),
            ),
      contextActions: key.revoked
          ? const []
          : [
              ZhixinContextAction(
                label: '撤销',
                icon: FLucideIcons.ban,
                destructive: true,
                onSelected: () => _revoke(key),
              ),
            ],
      child: GroupRow(
        icon: FLucideIcons.keyRound,
        iconColor: key.revoked ? null : theme.colors.primary,
        title: key.name,
        subtitle: subtitle,
        onPress: key.revoked || _busy ? null : () => _revoke(key),
        suffix: key.revoked
            ? const StatusTag('已撤销', tone: TagTone.muted)
            : ZhixinIconButton(
                tooltip: '撤销',
                icon: FLucideIcons.ban,
                onPressed: _busy ? null : () => _revoke(key),
              ),
      ),
    );
  }

  /// 脚本要填的两个接口地址，与当前实例的“知新服务地址”一致。
  Widget _endpointCard(ZhixinTheme theme) {
    final chatUrl = AccountService.responsesEndpoint(_serverBaseUrl);
    final embeddingUrl =
        '${AccountService.embeddingsEndpoint(_serverBaseUrl)}/embeddings';
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('对话接口', style: theme.text.titleSmall),
            SizedBox(height: theme.space.xs),
            SelectableText(chatUrl, style: muted),
            SizedBox(height: theme.space.md),
            Text('嵌入接口', style: theme.text.titleSmall),
            SizedBox(height: theme.space.xs),
            SelectableText(embeddingUrl, style: muted),
            SizedBox(height: theme.space.gap),
            Align(
              alignment: Alignment.centerLeft,
              child: forui.FButton(
                mainAxisSize: MainAxisSize.min,
                variant: forui.FButtonVariant.outline,
                onPress: () => _copyAddress(chatUrl),
                child: const Text('复制对话地址'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _copyAddress(String value) async {
    try {
      await Clipboard.setData(ClipboardData(text: value));
      if (mounted) showToast(context, '已复制对话地址');
    } catch (_) {
      if (mounted) showToast(context, '复制失败，可以长按地址手动复制');
    }
  }
}

class _IssueKeyDialog extends StatefulWidget {
  const _IssueKeyDialog();

  @override
  State<_IssueKeyDialog> createState() => _IssueKeyDialogState();
}

class _IssueKeyDialogState extends State<_IssueKeyDialog> {
  final _name = TextEditingController();
  final _password = TextEditingController();
  String? _nameError;
  String? _passwordError;

  @override
  void dispose() {
    _name.dispose();
    _password.dispose();
    super.dispose();
  }

  /// 保存按钮保持可点，点按之后统一校验；问题写在对应字段下方，对话框不关闭。
  void _submit() {
    final name = _name.text.trim();
    final password = _password.text;
    setState(() {
      _nameError = switch (name) {
        '' => '先写一个密钥名称再申请。',
        _ when name.runes.length > 64 => '密钥名称最多 64 个字符。',
        _ => null,
      };
      _passwordError = password.isEmpty ? '请输入当前密码。' : null;
    });
    if (_nameError != null || _passwordError != null) return;
    Navigator.of(context).pop((name: name, password: password));
  }

  @override
  Widget build(BuildContext context) => ZhixinDialogLayout(
    title: const Text('申请 API Key'),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        forui.FTextField(
          control: .managed(
            controller: _name,
            onChange: (_) => setState(() => _nameError = null),
          ),
          label: const Text('密钥名称'),
          hint: '例如：本机脚本',
          error: _nameError == null ? null : Text(_nameError!),
        ),
        SizedBox(height: context.zhixin.space.gap),
        forui.FTextField(
          control: .managed(
            controller: _password,
            onChange: (_) => setState(() => _passwordError = null),
          ),
          label: const Text('当前密码'),
          obscureText: true,
          onSubmit: (_) => _submit(),
          error: _passwordError == null ? null : Text(_passwordError!),
        ),
      ],
    ),
    actions: [
      cancelZhixinButton(context),
      forui.FButton(
        mainAxisSize: MainAxisSize.min,
        onPress: _submit,
        child: const Text('确认申请'),
      ),
    ],
  );
}
