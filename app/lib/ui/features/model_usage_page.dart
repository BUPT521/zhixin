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
      if (mounted) {
        setState(
          () => _error = _usage == null
              ? '未能读取积分明细，请检查网络后重试。'
              : '未能刷新，以下是上次读取的积分和价目。',
        );
      }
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
        dragStartBehavior: pageDragStartBehavior,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: theme.space.scrollInsets(context),
        children: [
          if (_loading && usage == null) const DelayedListSkeleton(rows: 4),
          if (_error case final message?)
            InlineNotice(message: message, onRetry: _load),
          if (usage != null) ...[
            const SectionHeading(
              title: '今日用量',
              subtitle: '免费额度每天北京时间 0 点重置。购买积分按当天总用量向上取整扣除。',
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
                    Text('已用购买积分 ${pointAmount(usage.paidUsed)} 分'),
                    if (usage.reserved > 0)
                      Text('已预留 ${pointAmount(usage.reserved)} 分，暂未扣除'),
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
              subtitle: '适用于此账号的所有设备。个人 API 只扣购买积分，与应用共用每日上限。',
            ),
            _SpendingForm(
              key: const ValueKey('spending-policy'),
              policy: usage.policy,
            ),
            const SectionHeading(title: '积分价目', subtitle: '按实际用量计费，系统重试不重复扣费。'),
            _PriceList(prices: usage.prices),
            if (usage.tasks.isNotEmpty) ...[
              const SectionHeading(title: '最近用量'),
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
              if (tasks.isNotEmpty)
                forui.FAccordion(
                  key: ValueKey(_filter),
                  children: [
                    for (final task in tasks)
                      forui.FAccordionItem(
                        key: ValueKey(task.id),
                        title: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${task.isKey ? "个人 API · " : ""}${usagePurposeLabel(task.purpose)} · ${task.statusLabel} · ${pointAmount(task.points)} 分',
                              style: theme.text.titleSmall,
                            ),
                            Text(
                              [
                                shortTime(task.createdAt.toLocal()),
                                '免费 ${pointAmount(task.freePoints)} 分',
                                '购买 ${pointAmount(task.paidPoints)} 分',
                              ].join(' · '),
                              style: theme.text.bodySmall,
                            ),
                          ],
                        ),
                        child: SelectableText(
                          [
                            '任务号 ${task.id}',
                            if (task.durationMs case final ms?)
                              '用时 ${(ms / 1000).toStringAsFixed(1)} 秒',
                          ].join('\n'),
                          style: theme.text.bodySmall,
                        ),
                      ),
                  ],
                ),
            ],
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
    final hasPeak = prices.peakMultiplier > 1;
    final mult = prices.peakMultiplier;
    return forui.FCard(
      child: Padding(
        padding: EdgeInsets.all(theme.space.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('对话（每百万 Token）', style: theme.text.titleSmall),
            SizedBox(height: theme.space.xs),
            Text(
              '${hasPeak ? '空闲：' : ''}未命中输入 ${pointAmount(prices.input)} 分 · 缓存命中 ${pointAmount(prices.cachedInput)} 分 · 输出 ${pointAmount(prices.output)} 分',
            ),
            if (hasPeak)
              Text(
                '高峰（$mult 倍）：未命中输入 ${pointAmount(prices.input * mult)} 分 · 缓存命中 ${pointAmount(prices.cachedInput * mult)} 分 · 输出 ${pointAmount(prices.output * mult)} 分',
              ),
            Text(
              [
                '对话中的图片每张计 ${groupDigits(prices.imageTokens)} 个输入 Token。',
                if (hasPeak)
                  '工作日 09:00–12:00、14:00–18:00（北京时间）按高峰计价，受理后不随跨时段变化。',
              ].join(),
              style: theme.text.bodySmall,
            ),
            SizedBox(height: theme.space.sm),
            Text(
              '语义检索每百万 Token ${pointAmount(prices.embedding)} 分',
              style: theme.text.titleSmall,
            ),
            SizedBox(height: theme.space.sm),
            Text(
              '图片与 PDF 识别每页 ${pointAmount(prices.page)} 分',
              style: theme.text.titleSmall,
            ),
            const Text('一张图片按一页计算。只计新识别成功且有文字的页面，复用结果不扣分。语义检索与识别不分峰谷。'),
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
  void didUpdateWidget(_SpendingForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 刷新用量时保留正在修改的授权，未编辑时同步其他设备保存的设置。
    final before = oldWidget.policy;
    if (_saving ||
        identical(before, widget.policy) ||
        _mode != before.mode ||
        _background != before.backgroundPaid ||
        _daily.text != '${before.dailyPaidLimit}' ||
        _reserve.text != '${before.foregroundReserve}') {
      return;
    }
    _mode = widget.policy.mode;
    _background = widget.policy.backgroundPaid;
    _daily.text = '${widget.policy.dailyPaidLimit}';
    _reserve.text = '${widget.policy.foregroundReserve}';
  }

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
              label: const ZhixinFieldLabel('后台更新索引时保留的免费积分'),
            ),
            space,
            if (_mode != PaidMode.never)
              ZhixinSwitch(
                label: const Text('允许后台更新索引时使用购买积分'),
                description: const Text('开启后，后台可在限额内自动扣减购买积分。'),
                value: _background,
                onChange: _saving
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
