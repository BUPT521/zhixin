import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../domain/models/model_usage.dart';
import '../design/theme.dart';
import '../design/zhixin_form.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_select.dart';
import '../design/zhixin_switch.dart';
import '../design/zhixin_toast.dart';
import '../shared/format.dart';
import '../shared/quota_text.dart';
import '../shared/workspace_widgets.dart';

/// 消费授权是账号级配置。页面离开时放弃尚未保存的修改。
class ModelUsagePage extends StatefulWidget {
  const ModelUsagePage({super.key});

  @override
  State<ModelUsagePage> createState() => _ModelUsagePageState();
}

class _ModelUsagePageState extends State<ModelUsagePage> {
  final _scroll = ScrollController();
  ModelUsage? _usage;
  String? _error;
  bool _started = false;
  bool _loading = false;
  String _filter = 'all';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      _load();
    }
  }

  Future<void> _load() async {
    if (_loading) return;
    final account = AppScope.of(context).accountServices.account;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final usage = await account.modelUsage();
      if (mounted) setState(() => _usage = usage);
    } catch (_) {
      if (mounted) setState(() => _error = '未能读取积分明细，请检查网络后重试。');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final usage = _usage;
    final theme = context.zhixin;
    final tasks =
        usage?.tasks
            .where(
              (task) => switch (_filter) {
                'all' => true,
                'open' => task.isKey,
                _ => !task.isKey && task.purpose == _filter,
              },
            )
            .toList() ??
        const <TaskReceipt>[];
    return DetailScaffold(
      primaryScrollController: _scroll,
      header: const ZhixinHeader(title: Text('积分明细与消费设置'), showBack: true),
      child: ListView(
        controller: _scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.scrollInsets(context),
        children: [
          if (_loading && usage == null) const DelayedListSkeleton(rows: 4),
          if (_error case final message?)
            InlineNotice(message: message, onRetry: _load),
          if (usage != null) ...[
            const SectionHeading(
              title: '今日用量',
              subtitle: '每天 0 点按北京时间重置免费额度。购买用量按日累计后向上取整核销。',
              first: true,
            ),
            forui.FCard(
              child: Padding(
                padding: EdgeInsets.all(theme.space.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      usage.freeUnlimited
                          ? '免费额度不限'
                          : '免费剩余 ${pointAmount(usage.freeRemaining)} 分',
                      style: theme.text.titleSmall,
                    ),
                    SizedBox(height: theme.space.xs),
                    Text(
                      '已使用购买积分 ${pointAmount(usage.paidUsed)} 分 · 预留 ${pointAmount(usage.reserved)} 分',
                    ),
                    SizedBox(height: theme.space.sm),
                    forui.FButton(
                      variant: forui.FButtonVariant.secondary,
                      onPress: _loading ? null : _load,
                      child: const Text('刷新用量'),
                    ),
                  ],
                ),
              ),
            ),
            const SectionHeading(
              title: '消费授权',
              subtitle: '账号设置在所有设备生效，个人 API 只使用购买积分。',
            ),
            _SpendingForm(key: ObjectKey(usage), policy: usage.policy),
            const SectionHeading(
              title: '积分价目',
              subtitle: '同一功能按有效用量计费，切换来源与系统重试不额外收费。',
            ),
            _PriceList(prices: usage.prices),
            const SectionHeading(
              title: '最近任务',
              subtitle: '每次操作显示一条记录，预留金额尚未扣除。',
            ),
            ZhixinSelect<String>(
              value: _filter,
              options: {
                'all': '全部用途',
                for (final code in [
                  'chat',
                  'hint',
                  'explain',
                  'grade',
                  'query',
                  'document',
                  'pdf',
                  'open',
                ])
                  code: usagePurposeLabel(code),
              },
              onChange: (value) {
                if (value != null) setState(() => _filter = value);
              },
            ),
            SizedBox(height: theme.space.sm),
            if (tasks.isEmpty) const Text('暂无对应的任务记录'),
            for (final task in tasks)
              Padding(
                padding: EdgeInsets.symmetric(vertical: theme.space.sm),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${task.isKey ? "个人 API · " : ""}${usagePurposeLabel(task.purpose)} · ${task.statusLabel} · ${pointAmount(task.points)} 分',
                      style: theme.text.titleSmall,
                    ),
                    Text(
                      [
                        shortTime(task.createdAt.toLocal()),
                        if (task.durationMs case final ms?)
                          '${(ms / 1000).toStringAsFixed(1)} 秒',
                        '免费 ${pointAmount(task.freePoints)} 分',
                        '购买 ${pointAmount(task.paidPoints)} 分',
                      ].join(' · '),
                      style: theme.text.bodySmall,
                    ),
                    SelectableText(
                      '任务号 ${task.id}',
                      style: theme.text.bodySmall.copyWith(
                        color: theme.colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _PriceList extends StatelessWidget {
  const _PriceList({required this.prices});
  final ModelPrices prices;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('每百万 Token', style: theme.text.titleSmall),
            SizedBox(height: theme.space.xs),
            Text(
              '输入 ${pointAmount(prices.input)} 分 · 输出 ${pointAmount(prices.output)} 分 · 嵌入 ${pointAmount(prices.embedding)} 分',
            ),
            Text('图片每张计 ${groupDigits(prices.imageTokens)} 个输入 Token'),
            SizedBox(height: theme.space.sm),
            Text('PDF 每个新识别成功的页面 ${pointAmount(prices.page)} 分'),
            Text(
              '价目版本 ${prices.version}',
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

class _SpendingForm extends StatefulWidget {
  const _SpendingForm({super.key, required this.policy});
  final SpendingPolicy policy;
  @override
  State<_SpendingForm> createState() => _SpendingFormState();
}

class _SpendingFormState extends State<_SpendingForm>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;
  late PaidMode _mode = widget.policy.mode;
  late bool _background = widget.policy.backgroundPaid;
  late final _daily = TextEditingController(
    text: '${widget.policy.dailyPaidLimit}',
  );
  late final _reserve = TextEditingController(
    text: '${widget.policy.foregroundReserve}',
  );
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _daily.dispose();
    _reserve.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final daily = parsePointLimit(_daily.text);
    final reserve = parsePointLimit(_reserve.text);
    if (daily == null || reserve == null) {
      setState(() => _error = pointLimitError);
      return;
    }
    final account = AppScope.of(context).accountServices.account;
    final epoch = account.identityEpoch;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      // 保存前重新读取密钥限额，避免覆盖在另一设备上刚调整的权限。
      final current = (await account.modelUsage()).policy;
      if (!mounted || account.identityEpoch != epoch) return;
      await account.saveSpendingPolicy(
        SpendingPolicy(
          mode: _mode,
          dailyPaidLimit: daily,
          foregroundReserve: reserve,
          backgroundPaid: _mode != PaidMode.never && _background,
          keyLimits: current.keyLimits,
        ),
      );
      if (mounted) showToast(context, '消费设置已保存');
    } catch (_) {
      if (mounted) setState(() => _error = '消费设置保存失败，请稍后重试。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = context.zhixin;
    final space = SizedBox(height: theme.space.md);
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ZhixinSelect<PaidMode>(
              label: '免费额度不足时',
              value: _mode,
              options: {for (final mode in PaidMode.values) mode: mode.label},
              onChange: _saving
                  ? null
                  : (value) {
                      if (value != null) {
                        setState(() {
                          _mode = value;
                          if (value == PaidMode.never) _background = false;
                        });
                      }
                    },
            ),
            space,
            forui.FTextField(
              control: .managed(controller: _daily),
              keyboardType: TextInputType.number,
              enabled: !_saving,
              label: const ZhixinFieldLabel('每日购买积分上限（0 表示不限）'),
            ),
            space,
            forui.FTextField(
              control: .managed(controller: _reserve),
              keyboardType: TextInputType.number,
              enabled: !_saving,
              label: const ZhixinFieldLabel('为前台保留的免费积分'),
            ),
            space,
            ZhixinSwitch(
              label: const Text('后台索引可用购买积分'),
              description: const Text('开启后，后台可在限额内自动扣减购买积分。'),
              value: _mode != PaidMode.never && _background,
              onChange: _mode == PaidMode.never || _saving
                  ? null
                  : (v) => setState(() => _background = v),
            ),
            if (_error case final error?) FormMessage(error: error),
            space,
            forui.FButton(
              onPress: _saving ? null : _save,
              child: Text(_saving ? '保存中…' : '保存消费设置'),
            ),
          ],
        ),
      ),
    );
  }
}
