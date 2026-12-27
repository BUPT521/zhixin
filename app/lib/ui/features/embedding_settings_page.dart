import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart' hide Material;

import '../design/theme.dart';
import 'navigation.dart';
import '../design/zhixin_checkbox.dart';
import '../design/zhixin_switch.dart';

import '../../app_scope.dart';
import '../../application/search_index_service.dart';
import '../../domain/models/server_models.dart';
import '../../domain/models/embedding_config.dart';
import '../../domain/models/evidence.dart';
import '../../domain/models/material.dart';
import '../shared/failure_feedback.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_dialog.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_select.dart';

/// 语义索引设置：索引状态、嵌入来源与可发送范围三段。
///
/// 没有配置或关闭时，语义检索不可用，原文与关键词检索照常工作；知新服务只有
/// 在用户选定范围之后才会发送原文。业务库与向量库都保存在本机。
///
/// 嵌入来源只有知新服务（登录账号）与本机哈希：选择知新服务时模型从服务端的
/// 嵌入模型里选，后台配置了维度就直接带上，地址与令牌都不让用户填。
class EmbeddingSettingsPage extends StatefulWidget {
  const EmbeddingSettingsPage({super.key});

  @override
  State<EmbeddingSettingsPage> createState() => _EmbeddingSettingsPageState();
}

class _EmbeddingSettingsPageState extends State<EmbeddingSettingsPage> {
  final _dim = TextEditingController(text: '1024');
  final ScrollController _scroll = ScrollController();

  bool _enabled = false;
  String _provider = EmbeddingProvider.server.value;

  /// 是否已经登录；知新服务要登录之后才能用。
  bool _signedIn = false;

  /// 服务端的嵌入模型；没有登录或读取失败时为空。
  List<ServerModel> _serverModels = const [];

  /// 知新服务选中的嵌入模型。
  String _serverModel = '';

  /// 服务端模型还在读取。
  bool _serverModelsLoading = false;
  bool _serverModelsFailed = false;
  EmbeddingShareScope _shareScope = EmbeddingShareScope.off;
  final Set<String> _selectedMaterials = {};
  List<Material> _materials = const [];
  IndexStats? _stats;
  bool _statsFailed = false;
  bool _busy = false;
  String? _status;
  bool _canPurchasePoints = false;
  String? _statusDetail;
  String? _notice;

  /// 首读完成之前只显示骨架，不先摆出默认值再跳成已保存的配置。
  bool _loading = true;

  /// 首读失败：失败说明放到页面顶部，就地给重试。
  bool _loadFailed = false;

  bool _loaded = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 页面要读应用根上的仓库与设置，等依赖就绪后再读一次。
    if (_loaded) return;
    _loaded = true;
    _load();
  }

  @override
  void dispose() {
    _dim.dispose();
    _scroll.dispose();
    super.dispose();
  }

  /// 读取设置、材料与索引状态。
  ///
  /// 索引状态与设置分开读：向量库打不开时仍显示已经保存的设置，并把失败原因
  /// 写在页面上；不能因为没有状态就把页面一直停在“还没有读取索引状态”。
  Future<void> _load() async {
    final scope = AppScope.of(context);
    EmbeddingConfig? config;
    var materials = const <Material>[];
    Object? loadFailure;
    StackTrace? loadStack;
    try {
      config = await scope.settings.embedding.read();
      materials = await scope.library.material.list();
    } catch (error, stack) {
      loadFailure = error;
      loadStack = stack;
    }
    var signedIn = false;
    try {
      signedIn = (await scope.accountServices.account.snapshot()).signedIn;
    } catch (_) {
      // 登录状态只影响知新服务的说明；读不到时按未登录处理。
    }
    IndexStats? stats;
    Object? statsFailure;
    StackTrace? statsStack;
    try {
      stats = await scope.library.searchIndex.stats();
    } catch (error, stack) {
      statsFailure = error;
      statsStack = stack;
    }
    if (!mounted) return;
    String? notice;
    if (loadFailure != null) {
      notice = describeFailure(
        context,
        loadFailure,
        loadStack!,
        action: '读取语义索引设置',
        kind: 'embedding_config',
        next: '可以重新打开这一页',
      );
    } else if (statsFailure != null) {
      notice = describeFailure(
        context,
        statsFailure,
        statsStack!,
        action: '读取索引状态',
        kind: 'semantic_index',
        next: '可以点“更新索引”再试',
      );
    }
    // 结果回来时若还在推入动画里，等动画结束再填入。
    await context.afterTransition();
    if (!mounted) return;
    setState(() {
      _loading = false;
      _loadFailed = loadFailure != null;
      _materials = materials;
      _stats = stats;
      _statsFailed = statsFailure != null;
      _notice = notice;
      _signedIn = signedIn;
      if (config != null) _applyConfig(config);
    });
    if (signedIn && !_loadFailed) unawaited(_loadServerModels(scope));
  }

  /// 把一份已经保存的嵌入配置填回表单；预读与本次读取共用这一处。
  void _applyConfig(EmbeddingConfig config) {
    _enabled = config.enabled;
    _provider = config.provider;
    _dim.text = '${config.dim}';
    _serverModel = config.model;
    _shareScope = config.shareScope;
    _selectedMaterials
      ..clear()
      ..addAll(config.materialIds);
  }

  /// 读服务端的嵌入模型，要走网络，不挡住本页首读；回来之后补上选项，并按
  /// 服务端给出的维度校正已保存的知新服务配置。
  Future<void> _loadServerModels(AppScopeState scope) async {
    if (_serverModelsLoading) return;
    setState(() => _serverModelsLoading = true);
    final List<ServerModel> models;
    try {
      models = [
        for (final model in await scope.accountServices.account.models())
          if (model.isEmbedding) model,
      ];
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _serverModelsLoading = false;
        _serverModelsFailed = true;
      });
      return;
    }
    if (!mounted) return;
    setState(() {
      _serverModelsLoading = false;
      _serverModelsFailed = false;
      _serverModels = models;
      if (_provider == EmbeddingProvider.server.value) {
        final current = _serverModel;
        final available = models.any((model) => model.id == current);
        final selected = available || models.isEmpty
            ? current
            : models.first.id;
        _applyServerModel(selected);
      }
    });
  }

  /// 首读失败时的重试：回到骨架，再读一次设置、材料与索引状态。
  Future<void> _retry() async {
    setState(() {
      _loading = true;
      _loadFailed = false;
      _notice = null;
    });
    await _load();
  }

  static String _failureLabel(IndexFailure failure) => switch (failure) {
    IndexFailure.none => '正常',
    IndexFailure.notConfigured => '没有启用语义索引',
    IndexFailure.timeout => '请求超时',
    IndexFailure.cancelled => '已经取消',
    IndexFailure.error => '请求失败',
  };

  /// 知新服务里当前选中的模型；不在列表里时为空。
  ServerModel? get _selectedServerModel {
    for (final model in _serverModels) {
      if (model.id == _serverModel) return model;
    }
    return null;
  }

  /// 选中知新服务的模型：后台配置了维度时直接带上。
  void _pickServerModel(String? id) => setState(() => _applyServerModel(id));

  void _applyServerModel(String? id) {
    _serverModel = id ?? '';
    final dimensions = _selectedServerModel?.dimensions;
    if (dimensions != null) _dim.text = '$dimensions';
  }

  Future<void> _save() async {
    final scope = AppScope.of(context);
    final source = EmbeddingProvider.fromValue(_provider);
    final dim = int.tryParse(_dim.text.trim()) ?? 0;
    if (dim <= 0 || dim > 4096) {
      setState(() => _notice = '向量维度需要是 1 到 4096 之间的整数。');
      return;
    }
    if (_enabled && source == EmbeddingProvider.server) {
      if (!_signedIn) {
        setState(() => _notice = '知新服务要先登录；可以在“我的”里登录之后再回来保存。');
        return;
      }
      if (_selectedServerModel == null) {
        setState(() => _notice = '请先选择一个服务端提供的嵌入模型。');
        return;
      }
    }
    if (_enabled &&
        source != EmbeddingProvider.local &&
        _shareScope == EmbeddingShareScope.off) {
      setState(() => _notice = '知新服务需要明确选择可发送的原文范围，否则不会发送任何内容。');
      return;
    }
    final server = source == EmbeddingProvider.server;
    final config = EmbeddingConfig(
      enabled: _enabled,
      provider: _provider,
      // 知新服务只保存模型名；地址与令牌运行时由账号服务取，不写进配置。
      model: server ? _serverModel : '',
      dim: dim,
      shareScope: _shareScope,
      materialIds: _selectedMaterials.toList(growable: false),
    );
    setState(() {
      _busy = true;
      _notice = null;
      _canPurchasePoints = false;
      _status = null;
      _statusDetail = null;
    });
    try {
      await scope.settings.embedding.save(config);
      _report('设置已经保存，正在按当前数据更新索引…');
      await _refresh(scope, true);
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '保存语义索引设置',
          kind: 'embedding_config',
          next: retryLater,
        );
      });
    }
  }

  /// 更新结果同时留在本页的索引状态里，并把毫秒数折叠进“耗时详情”。
  void _report(String summary, {String? detail}) {
    if (!mounted) return;
    setState(() {
      _canPurchasePoints = false;
      _status = summary;
      _statusDetail = detail;
    });
  }

  Future<void> _refresh([AppScopeState? scope, bool keepBusy = false]) async {
    final app = scope ?? AppScope.of(context);
    if (!keepBusy) setState(() => _busy = true);
    try {
      final result = await app.library.searchIndex.refresh();
      final stats = await app.library.searchIndex.stats();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _stats = stats;
        _statsFailed = false;
        _notice = null;
        _canPurchasePoints = result.canPurchasePoints;
        _status = _describeRefresh(result);
        _statusDetail = _describeRefreshDetail(result);
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '更新语义索引',
          kind: 'semantic_index',
          next: '可以稍后再试；检索会继续使用原文与关键词',
        );
      });
    }
  }

  /// 一次更新的摘要：只说处理了多少来源、写入了多少条，规则写清楚。
  String _describeRefresh(IndexRefreshResult result) {
    if (result.failure == IndexFailure.notConfigured) {
      return '没有启用语义索引，本次没有读写向量库。';
    }
    if (result.failure == IndexFailure.cancelled) {
      return '本次索引更新已经取消。';
    }
    final failed = result.failed > 0 ? '，失败 ${result.failed} 条' : '';
    // 换模型只重建向量：正文没有变化的来源也会写进文本集合，但不重新嵌入。
    final text = result.textWritten > 0 && result.textWritten != result.embedded
        ? '，另更新正文 ${result.textWritten} 条来源'
        : '';
    final problem = result.sourceProblem;
    if (problem != null) {
      return '本次更新在中途停下：$problem。已经写入 ${result.embedded} 条，'
          '其余 ${result.failed} 条等下一次更新再补。';
    }
    if (result.total == 0) {
      return '没有需要更新的来源；下一次记录或材料变化后会自动补上。';
    }
    return '本次检查 ${result.total} 条来源：写入 ${result.embedded} 条$text，'
        '跳过 ${result.skipped} 条$failed，清理 ${result.removed} 条旧向量。';
  }

  /// 耗时只放在折叠起来的详情里，不占摘要。
  String _describeRefreshDetail(IndexRefreshResult result) {
    final optimize = result.optimized ? '${result.optimizeMs} 毫秒' : '本轮未整理';
    return '嵌入耗时 ${result.embedMs} 毫秒，写索引 ${result.writeMs} 毫秒；'
        '收尾 ${result.cleanupMs} 毫秒（刷盘 ${result.flushMs} 毫秒，整理索引 $optimize）。';
  }

  /// 用一条固定查询走完整检索：嵌入、查索引与核对来源。
  Future<void> _probeQuery() async {
    final app = AppScope.of(context);
    setState(() => _busy = true);
    try {
      final result = await app.library.searchIndex.search(
        '熵与能量有什么关系',
        scope: const EvidenceScope.userAll(),
        limit: 3,
        timeout: const Duration(seconds: 6),
      );
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = null;
        final problem = result.embeddingProblem;
        _canPurchasePoints = problem?.canPurchasePoints ?? false;
        if (problem != null) {
          final outcome = result.usable ? '本次测试只按关键词检索' : '测试查询没有完成';
          _status = '$outcome，${problem.message}。';
          _statusDetail = null;
        } else if (result.failure != IndexFailure.none) {
          _status = '测试查询没有完成：${_failureLabel(result.failure)}。';
          _statusDetail = null;
        } else if (result.semanticOnly) {
          _status =
              '测试查询只取了语义一路：全文这一路没有完成'
              '（${_failureLabel(result.textFailure)}），'
              '索引里现在有 ${result.hits.length} 条相关记录。';
          _statusDetail = null;
        } else if (result.keywordOnly) {
          // 查询向量没算出来与向量集合这一路失败是两回事，分开说明，排查方向
          // 不同（前者看网络与凭据，后者看索引这一份本身）。
          final reason = result.embedFailure != IndexFailure.none
              ? '查询向量没有取到（${_failureLabel(result.embedFailure)}）'
              : '向量集合这一路没有完成（${_failureLabel(result.vectorFailure)}）';
          _status =
              '测试查询只取了关键词一路：$reason，'
              '索引里现在有 ${result.entries} 条片段。';
          _statusDetail = null;
        } else {
          _status =
              '测试查询成功，找到 ${result.hits.length} 条相关记录；'
              '索引里现在有 ${result.entries} 条片段。';
          _statusDetail =
              '嵌入耗时 ${result.timings.embedMs} 毫秒，'
              '查索引 ${result.timings.indexMs} 毫秒，'
              '完整检索 ${result.timings.totalMs} 毫秒。';
        }
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '测试一次语义查询',
          kind: 'semantic_index',
          next: '可以检查网络与登录状态后再试',
        );
      });
    }
  }

  /// 清空索引会删掉本机全部正文与向量索引；先做危险确认，入口放在页底。
  Future<void> _clearIndex() async {
    final confirmed = await confirmZhixin(
      context: context,
      title: '清空语义索引',
      content: const Text('将删除本机正文与向量索引，不影响原文与记录；之后可重新生成。'),
      confirmLabel: '清空',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    final scope = AppScope.of(context);
    setState(() => _busy = true);
    try {
      await scope.library.searchIndex.clear();
      final stats = await scope.library.searchIndex.stats();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _stats = stats;
        _statsFailed = false;
        _notice = null;
        _canPurchasePoints = false;
        _status = '语义索引已经清空，可以按当前数据重新更新。';
        _statusDetail = null;
      });
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _notice = describeFailure(
          context,
          error,
          stack,
          action: '清空语义索引',
          kind: 'semantic_index',
          next: retryLater,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    if (_loading) {
      return DetailScaffold(
        primaryScrollController: _scroll,
        header: const ZhixinHeader(title: Text('语义索引'), showBack: true),
        child: Builder(
          builder: (context) => ListView(
            controller: _scroll,
            padding: theme.space.scrollInsets(context),
            children: const [DelayedListSkeleton(rows: 3, rowHeight: 96)],
          ),
        ),
      );
    }
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('语义索引'), showBack: true),
      // 首读的骨架换成正文时淡入，不在同一帧里整块换掉。
      child: FadeIn(
        rise: false,
        child: Builder(builder: (context) => _content(context)),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final theme = context.zhixin;
    final stats = _stats;
    final configured = stats?.configured ?? false;
    final source = EmbeddingProvider.fromValue(_provider);
    final server = source == EmbeddingProvider.server;
    final sendsText = source != EmbeddingProvider.local;
    final serverDimensions = _selectedServerModel?.dimensions;
    final canRunIndexAction = configured && !_busy && !_loadFailed;
    // 页面上的选项尚未保存时，手动更新和测试查询仍会用上次的发送范围。
    final active = AppScope.of(context).settings.embedding.current;
    final pendingChange =
        active != null &&
        active.usable &&
        active.sendsText &&
        (!_enabled ||
            _provider != active.provider ||
            _serverModel != active.model ||
            _shareScope != active.shareScope ||
            (_shareScope == EmbeddingShareScope.selectedMaterials &&
                !setEquals(_selectedMaterials, active.materialIds.toSet())));
    final canQueryOrRefresh = canRunIndexAction && !pendingChange;
    final needsModels =
        _enabled && server && (_serverModelsLoading || _serverModelsFailed);
    return ListView(
      controller: _scroll,
      padding: theme.space.scrollInsets(context),
      children: [
        if (_loadFailed && _notice != null)
          InlineNotice(message: _notice!, onRetry: _retry),
        SectionHeading(
          title: '索引状态',
          subtitle: '用于按语义检索材料页、题干与参考解法；未启用时仍可用原文与关键词检索。',
          first: true,
          action: StatusTag(
            configured ? '已启用' : '未启用',
            tone: configured ? TagTone.accent : TagTone.muted,
          ),
        ),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ZhixinSwitch(
                  label: const Text('启用语义索引'),
                  description: const Text('关闭时不读取向量库，也不发送任何原文；改动在保存后生效。'),
                  value: _enabled,
                  onChange: (value) => setState(() => _enabled = value),
                ),
                SizedBox(height: theme.space.md),
                if (stats == null)
                  Text(
                    _statsFailed ? '索引状态暂时无法读取；可以点“更新索引”再试。' : '还没有读取索引状态。',
                    style: theme.text.bodyMedium,
                  )
                else if (!stats.configured)
                  Text('语义索引没有启用；回答只使用原文与关键词检索。', style: theme.text.bodyMedium)
                else ...[
                  TagRow(
                    children: [
                      StatusTag('${stats.sources} 条来源'),
                      StatusTag('${stats.entries} 条片段'),
                      if (stats.vectorEntries != null)
                        StatusTag('${stats.vectorEntries} 条向量片段'),
                    ],
                  ),
                  SizedBox(height: theme.space.xs),
                  Text(
                    '模型 ${stats.modelKey}'
                    '${stats.builtAt == null ? '' : '，最近更新 ${stats.builtAt}'}',
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                  // 向量这一份打不开时正文索引仍然可用，但界面必须说清语义一路
                  // 没有参与，不能与“语义检索正常”看起来一样。
                  if (stats.vectorProblem != null) ...[
                    SizedBox(height: theme.space.xs),
                    Text(
                      '向量索引这一份现在读不出来，检索只按关键词：'
                      '${stats.vectorProblem}',
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
                if (_status != null) ...[
                  SizedBox(height: theme.space.sm),
                  Text(_status!, style: theme.text.bodyMedium),
                  if (_canPurchasePoints)
                    forui.FButton(
                      onPress: () => openAccount(context),
                      child: const Text('购买积分'),
                    ),
                  if (_statusDetail != null)
                    forui.FAccordion(
                      style: const .delta(
                        titlePadding: .value(EdgeInsets.symmetric(vertical: 4)),
                        childPadding: .value(EdgeInsets.only(bottom: 4)),
                        dividerStyle: .delta(color: Colors.transparent),
                      ),
                      children: [
                        forui.FAccordionItem(
                          title: Text('耗时详情', style: theme.text.bodySmall),
                          child: Text(
                            _statusDetail!,
                            style: theme.text.bodySmall.copyWith(
                              color: theme.colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                ],
                if (!_loadFailed && _notice != null) ...[
                  SizedBox(height: theme.space.sm),
                  InlineNotice(message: _notice!),
                ],
                if (pendingChange)
                  Text(
                    '新设置尚未保存，后台仍按原设置更新。请先保存，再手动更新或测试查询。',
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                BusyLine(visible: _busy, height: theme.space.md),
                Wrap(
                  spacing: theme.space.sm,
                  runSpacing: theme.space.sm,
                  children: [
                    forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: canQueryOrRefresh ? _refresh : null,
                      child: const Text('更新索引'),
                    ),
                    forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      mainAxisSize: MainAxisSize.min,
                      onPress: canQueryOrRefresh ? _probeQuery : null,
                      child: const Text('测试查询'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SectionHeading(
          title: '嵌入来源',
          subtitle: '知新服务按账号计额度；本机哈希不联网，效果有限。',
        ),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ZhixinSelect<String>(
                  value: _provider,
                  label: '嵌入来源',
                  options: {
                    EmbeddingProvider.server.value: '知新服务（登录账号）',
                    EmbeddingProvider.local.value: '本机哈希（不联网，效果有限）',
                  },
                  onChange: (value) => setState(() {
                    _provider = value ?? EmbeddingProvider.server.value;
                    if (_provider == EmbeddingProvider.server.value) {
                      _applyServerModel(
                        _serverModel.isEmpty && _serverModels.isNotEmpty
                            ? _serverModels.first.id
                            : _serverModel,
                      );
                    }
                  }),
                ),
                if (server) ...[
                  SizedBox(height: theme.space.gap),
                  // 模型列表要等一次请求：从“正在读取”换成下拉框时淡入，不在一帧里
                  // 换成另一段内容。这里用透明度而不是高度展开：下拉框随后就要点。
                  FadeIn(
                    trigger: _serverModelsLoading,
                    playOnInit: false,
                    rise: false,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (!_signedIn)
                          Text(
                            '还没有登录。知新服务用登录账号的访问令牌，按账号计每天的嵌入额度；'
                            '先登录，登录之后回到这一页选择模型。',
                            style: theme.text.bodyMedium,
                          )
                        else if (_loadFailed)
                          Text('请先重试读取语义索引设置。', style: theme.text.bodyMedium)
                        else if (_serverModelsLoading)
                          Text('正在读取服务端的嵌入模型…', style: theme.text.bodyMedium)
                        else if (_serverModelsFailed)
                          InlineNotice(
                            message: '暂时无法读取服务端的嵌入模型，请检查网络与登录状态后重试。',
                            onRetry: () =>
                                _loadServerModels(AppScope.of(context)),
                          )
                        else if (_serverModels.isEmpty)
                          Text('服务端暂时没有可用的嵌入模型。', style: theme.text.bodyMedium)
                        else ...[
                          ZhixinSelect<String>(
                            value: _serverModel,
                            label: '嵌入模型',
                            description: '原文经知新服务转发，与聊天、PDF 精细解析共用额度。',
                            options: {
                              for (final model in _serverModels)
                                model.id: model.dimensions == null
                                    ? model.id
                                    : '${model.id}（${model.dimensions} 维）',
                            },
                            onChange: _pickServerModel,
                          ),
                          SizedBox(height: theme.space.gap),
                          if (serverDimensions != null)
                            Text(
                              '向量维度 $serverDimensions，由服务端给出。',
                              style: theme.text.bodySmall.copyWith(
                                color: theme.colors.onSurfaceVariant,
                              ),
                            )
                          else
                            forui.FTextField(
                              control: .managed(controller: _dim),
                              keyboardType: TextInputType.number,
                              label: const Text('向量维度'),
                              description: const Text('服务端没有给出维度，按模型说明填写'),
                            ),
                        ],
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        SectionHeading(
          title: '可发送范围',
          subtitle: sendsText
              ? '启用后，保存和后台更新索引时会发送所选范围内的材料页、题干和参考解法片段，可能消耗积分。讨论与作答只在本机检索。'
              : '本机索引使用材料页、题干和参考解法。',
        ),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!sendsText)
                  Text('本机哈希不联网，不需要选择发送范围。', style: theme.text.bodyMedium)
                else ...[
                  for (final scope in EmbeddingShareScope.values)
                    forui.FRadio(
                      value: _shareScope == scope,
                      label: Text(scope.label),
                      semanticsLabel: '可发送范围：${scope.label}',
                      onChange: (_) => setState(() => _shareScope = scope),
                    ),
                  if (_shareScope == EmbeddingShareScope.selectedMaterials) ...[
                    SizedBox(height: theme.space.sm),
                    if (_materials.isEmpty)
                      Text(
                        '还没有材料；可以先在记录里导入材料。',
                        style: theme.text.bodySmall.copyWith(
                          color: theme.colors.onSurfaceVariant,
                        ),
                      )
                    else
                      for (final material in _materials)
                        ZhixinCheckbox(
                          value: _selectedMaterials.contains(material.id),
                          label: Text(material.title),
                          onChange: (value) => setState(() {
                            if (value) {
                              _selectedMaterials.add(material.id);
                            } else {
                              _selectedMaterials.remove(material.id);
                            }
                          }),
                        ),
                  ],
                ],
                SizedBox(height: theme.space.md),
                forui.FButton(
                  onPress: _busy || _loadFailed || needsModels ? null : _save,
                  child: const Text('保存并更新索引'),
                ),
              ],
            ),
          ),
        ),
        const SectionHeading(title: '危险操作', subtitle: '仅删除本机索引，不影响原文与记录。'),
        GroupCard(
          children: [
            GroupRow(
              leading: const LeadingIcon(
                FLucideIcons.trash2,
                tone: TagTone.muted,
              ),
              title: '清空索引',
              subtitle: '清空后可按当前数据重新生成。',
              destructive: true,
              onPress: canRunIndexAction ? _clearIndex : null,
            ),
          ],
        ),
      ],
    );
  }
}
