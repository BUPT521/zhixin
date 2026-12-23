import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:forui/forui.dart' as forui;
import 'package:forui_lucide/forui_lucide.dart' show FLucideIcons;
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../application/account_service.dart';
import '../../application/quota_purchase_controller.dart';
import '../../domain/models/quota_purchase.dart';
import '../shared/copy.dart' show unverifiedEmailNotice;
import '../shared/format.dart';
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_toast.dart';

/// “模型额度”一节：展示即刻收的积分余额与档位，按托管购买页完成付款。
///
/// 客户端不参与定价，也不凭返回页放行：点购买只取一张购买链接交给支付宝，回到知新
/// 之后重新查余额；扣减发生在服务端核销，见 ADR-0067。每次点击带一个幂等键，同一次
/// 点击失败后的重试沿用原来的键，换一次点击换新键，避免重试时重复创单（ADR-0074）。
/// 付款对账、刷新排队、幂等键与限流冷却在 [QuotaPurchaseController] 里，这里只留
/// 渲染、生命周期与拉起支付宝（A30）。
class QuotaPurchasePanel extends StatefulWidget {
  const QuotaPurchasePanel({
    required this.account,
    required this.enabled,
    required this.onPaid,
    this.freePoints,
    super.key,
  });

  final AccountService account;
  final bool enabled;

  /// 每天的免费积分，用来把档位折算成天数；额度读不到或不限时为 null 或 0。
  final int? freePoints;

  /// 余额变多之后回调，让账号页刷新今日额度。
  final Future<void> Function() onPaid;

  @override
  State<QuotaPurchasePanel> createState() => _QuotaPurchasePanelState();
}

class _QuotaPurchasePanelState extends State<QuotaPurchasePanel>
    with WidgetsBindingObserver {
  late final QuotaPurchaseController _purchase;

  /// 只有先进过后台、再回到前台才算“从支付宝回来”；启动与页面切换的 resumed
  /// 不刷新余额，避免每切一次页就多查一次。
  bool _paused = false;

  /// 冷却到点由控制器判断，这个定时器只负责在到点时通知它清掉。
  Timer? _cooldownTimer;

  /// 这一次进行中是手动刷新余额，不是去支付宝付款：底下那一行说明按它取词。
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    _purchase = QuotaPurchaseController(
      now: DateTime.now,
      onChanged: () {
        if (mounted) setState(() {});
      },
    );
    _purchase.onResumeRefresh = () {
      unawaited(_refreshBalance(quiet: true));
    };
    WidgetsBinding.instance.addObserver(this);
    unawaited(_load());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cooldownTimer?.cancel();
    _purchase.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _paused = true;
      return;
    }
    if (state != AppLifecycleState.resumed) return;
    final cameBack = _paused;
    _paused = false;
    if (!cameBack || !_purchase.awaitingReturn) return;
    _purchase.setAwaitingReturn(false);
    unawaited(_refreshAfterReturn());
  }

  Future<void> _load() async {
    try {
      final purchases = await widget.account.quotaPurchases();
      if (!mounted) return;
      _purchase.loaded(purchases);
    } on QuotaPurchaseFailure catch (error) {
      if (!mounted) return;
      _purchase.loadFailedWith(_loadFailureText(error));
    } catch (_) {
      if (!mounted) return;
      _purchase.loadFailedWith('暂时无法读取购买信息，请稍后重试。');
    }
  }

  /// 概览读取失败的一句说明；429 时把服务端给的等待秒数写出来。
  String _loadFailureText(QuotaPurchaseFailure error) {
    final waited = error.retryAfter?.inSeconds;
    return switch (error.kind) {
      QuotaPurchaseFailureKind.rateLimited when waited != null =>
        '暂时无法读取购买信息，请求过于频繁，请 $waited 秒后重试。',
      QuotaPurchaseFailureKind.rateLimited => '暂时无法读取购买信息，请求过于频繁，请稍后重试。',
      QuotaPurchaseFailureKind.offline => '暂时无法读取购买信息，网络不可用，请检查网络后重试。',
      QuotaPurchaseFailureKind.unavailable => '暂时无法读取购买信息，服务端暂时不可用，请稍后重试。',
      _ => '暂时无法读取购买信息，请稍后重试。',
    };
  }

  /// 回到前台之后先查一次余额；余额没有变化且链接还没过期时，再安排一次补查，
  /// 因为支付宝的到账通知可能比回到前台晚几秒。
  Future<void> _refreshAfterReturn() async {
    final before = _purchase.purchases;
    final link = _purchase.lastLink ?? before?.latestPurchase;
    final refreshed = await _refreshBalance(quiet: true);
    if (!mounted || !refreshed || before == null) return;
    final after = _purchase.purchases;
    if (after == null || after.balanceUnavailable) return;
    final changed = after.balancePoints != before.balancePoints;
    final expired = link != null && !link.expiresAt.isAfter(DateTime.now());
    if (changed || expired) return;
    _purchase.scheduleResumeRefresh();
  }

  /// 查一次余额；[quiet] 为真时是后台补查，不覆盖已有的说明。
  ///
  /// 正在刷新时把这次请求排队，当前一次结束后再补一次，不直接丢掉。
  Future<bool> _refreshBalance({bool quiet = false}) async {
    if (!_purchase.begin()) {
      _purchase.queueRefresh();
      return false;
    }
    // 手动点“刷新余额”时底下的进行中说明写“正在刷新余额”，不写支付宝那一句；
    // 从支付宝回来的补查仍按付款后的说法。
    if (!quiet) {
      _refreshing = true;
      _purchase.setNotice(null);
    }
    final epoch = widget.account.identityEpoch;
    var refreshed = false;
    try {
      final balance = await widget.account.quotaBalance();
      if (!mounted || widget.account.identityEpoch != epoch) return false;
      refreshed = true;
      final outcome = _purchase.applyBalance(balance, quiet: quiet);
      if (outcome.paid) {
        _purchase.markLinkPaid(
          _purchase.lastLink ?? _purchase.purchases?.latestPurchase,
        );
        await widget.onPaid();
      }
    } on AccountSignedOut {
      if (mounted) {
        _purchase.setAwaitingReturn(false);
        _purchase.setNotice('登录状态已经变化，请重新登录之后再查询余额。');
      }
    } on QuotaPurchaseFailure catch (error) {
      if (!mounted) return false;
      final waited = error.retryAfter?.inSeconds;
      _purchase.setNotice(
        error.kind == QuotaPurchaseFailureKind.rateLimited && waited != null
            ? '余额查询过于频繁，请 $waited 秒后再试。'
            : '暂时无法查询余额，请稍后再试。',
      );
    } catch (_) {
      if (mounted) _purchase.setNotice('暂时无法查询余额，请稍后再试。');
    } finally {
      if (!quiet) _refreshing = false;
      // 忙的时候到来的一次刷新在这里补上，不直接丢掉。
      if (_purchase.end()) unawaited(_refreshBalance(quiet: true));
    }
    return refreshed;
  }

  /// 点一个档位：取一张新的购买链接并交给支付宝。
  ///
  /// [requestNo] 只由同一次点击失败后的重试传入；普通点击不传，这里生成新键。
  Future<void> _buy(QuotaPurchaseOption option, {String? requestNo}) async {
    if (_purchase.busy || _purchase.cooling) return;
    final epoch = widget.account.identityEpoch;
    final key = _purchase.requestNo(retryOf: requestNo);
    _purchase.beginPurchase();
    if (!_purchase.begin()) return;
    try {
      final link = await widget.account.quotaPurchaseLink(
        skuId: option.skuId,
        clientRequestNo: key,
      );
      if (!mounted) return;
      if (widget.account.identityEpoch != epoch) {
        _staleIdentity();
        return;
      }
      _purchase.rememberLastLink(link);
      await _openLink(link, epoch: epoch);
    } on AccountSignedOut {
      if (mounted) _staleIdentity();
    } on QuotaPurchaseFailure catch (error) {
      if (!mounted) return;
      if (widget.account.identityEpoch != epoch) {
        _staleIdentity();
        return;
      }
      _handlePurchaseProblem(error, option: option, requestNo: key);
    } catch (_) {
      if (!mounted) return;
      _purchase.setNotice('暂时无法获取购买链接，请稍后重试。');
      _purchase.rememberPendingPurchase(option, key);
    } finally {
      if (_purchase.end()) unawaited(_refreshBalance(quiet: true));
    }
  }

  /// 按失败的类型分别说明；429 记下等待时间并禁用按钮到那时，409、403 与离线
  /// 各有下一步，不压成同一句话。
  void _handlePurchaseProblem(
    QuotaPurchaseFailure error, {
    required QuotaPurchaseOption option,
    required String requestNo,
  }) {
    if (error.kind == QuotaPurchaseFailureKind.rateLimited) {
      final seconds = error.retryAfter?.inSeconds;
      _startCooldown(seconds ?? 30);
      _purchase.setNotice(
        seconds == null ? '请求过于频繁，请稍后再试。' : '请求过于频繁，请 $seconds 秒后再试。',
      );
      return;
    }
    final transient = switch (error.kind) {
      QuotaPurchaseFailureKind.offline => true,
      QuotaPurchaseFailureKind.unavailable => true,
      _ => false,
    };
    final text = switch (error.kind) {
      QuotaPurchaseFailureKind.conflict => '商品已经下架，或者现在出售的不是积分，暂时不能购买。',
      QuotaPurchaseFailureKind.contactUnverified => unverifiedEmailNotice,
      QuotaPurchaseFailureKind.offline => '网络不可用，请检查网络后重试。',
      QuotaPurchaseFailureKind.unavailable => '服务端暂时无法查询即刻收商品，请稍后再试。',
      _ => '暂时无法获取购买链接，请稍后重试。',
    };
    _purchase.setNotice(text);
    if (transient) {
      _purchase.rememberPendingPurchase(option, requestNo);
    } else {
      _purchase.clearPendingPurchase();
    }
  }

  /// 用外部应用打开购买页；没能拉起支付宝时保留链接，供复制与重试打开使用。
  Future<void> _openLink(QuotaPurchaseLink link, {required int epoch}) async {
    final url = link.purchaseUrl.trim();
    if (url.isEmpty) {
      _purchase.setNotice('服务端没有返回可以打开的购买页，请稍后重试。');
      return;
    }
    var opened = false;
    try {
      opened = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {
      opened = false;
    }
    if (!mounted) return;
    // 拉起支付宝的往返里用户可能已经切了账号：这次结果不属于当前身份。
    if (widget.account.identityEpoch != epoch) {
      _staleIdentity();
      return;
    }
    if (opened) {
      _purchase.setAwaitingReturn(true);
      _purchase.setNotice('在支付宝里完成付款后回到知新，这里会重新查一次余额。', failed: false);
      return;
    }
    _purchase.setNotice('没能打开支付宝，确认已安装后重试。');
    _purchase.rememberFailedOpenLink(link);
  }

  /// 打开上次没有过期的购买链接；打开之前先核对有效期，过期就重新读一次概览。
  /// 已经付过款的那一张不再提供，避免重新打开一张支付过的页面。
  Future<void> _openLatest() async {
    if (_purchase.busy) return;
    var latest = _purchase.latestLink();
    if (latest == null) {
      if (_purchase.purchases?.latestPurchase?.outRequestNo ==
          _purchase.paidRequestNo) {
        _purchase.setNotice('上次的购买已经到账，不再重复打开同一张购买页。');
        return;
      }
      await _load();
      if (!mounted) return;
      latest = _purchase.latestLink();
      if (latest == null) {
        _purchase.setNotice('上次的购买链接已经过期，请重新选择档位购买。');
        return;
      }
    }
    final epoch = widget.account.identityEpoch;
    final link = latest;
    if (!_purchase.begin()) return;
    try {
      _purchase.rememberLastLink(link);
      await _openLink(link, epoch: epoch);
    } finally {
      if (_purchase.end()) unawaited(_refreshBalance(quiet: true));
    }
  }

  Future<void> _reopenLink(QuotaPurchaseLink link) async {
    if (_purchase.busy) return;
    final epoch = widget.account.identityEpoch;
    if (!_purchase.begin()) return;
    try {
      await _openLink(link, epoch: epoch);
    } finally {
      if (_purchase.end()) unawaited(_refreshBalance(quiet: true));
    }
  }

  /// 没能打开支付宝时把链接复制出去，用户可以自己粘到浏览器里打开。
  Future<void> _copyLink() async {
    final link = _purchase.failedOpenLink;
    if (link == null) return;
    try {
      await Clipboard.setData(ClipboardData(text: link.purchaseUrl));
      if (!mounted) return;
      _purchase.setNotice(null);
      showToast(context, '购买链接已复制，可以粘贴到浏览器里打开');
    } catch (_) {
      _purchase.setNotice('复制购买链接失败，可以稍后再试。');
    }
  }

  /// 429 之后禁用按钮到服务端给的等待时间；没有给出秒数时按 30 秒处理。
  void _startCooldown(int seconds) {
    _purchase.startCooldown(seconds);
    _cooldownTimer?.cancel();
    _cooldownTimer = Timer(Duration(seconds: seconds <= 0 ? 1 : seconds), () {
      if (!mounted) return;
      _purchase.clearCooldown();
    });
  }

  /// 切了账号或实例：清掉等待返回的标记与待重试项，提示重新登录。
  void _staleIdentity() {
    _purchase.staleIdentity();
    _purchase.setNotice('登录状态已经变化，请重新登录之后再购买。');
  }

  /// 同一次点击重试时复用的动作；没有可重试的失败时为空。
  VoidCallback? get _retryAction {
    final pending = _purchase.pendingPurchase;
    if (pending != null) {
      return () => _buy(pending.option, requestNo: pending.requestNo);
    }
    final link = _purchase.failedOpenLink;
    if (link != null) return () => _reopenLink(link);
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    final purchases = _purchase.purchases;
    if (purchases == null) {
      if (!_purchase.loadFailed) return const SizedBox.shrink();
      return Padding(
        padding: EdgeInsets.only(top: theme.space.sm),
        child: InlineNotice(
          message: _purchase.loadError ?? '暂时无法读取购买信息，请稍后重试。',
          onRetry: _purchase.busy ? null : _load,
        ),
      );
    }
    final product = purchases.product;
    final options = product?.purchasable == true
        ? product!.options
        : const <QuotaPurchaseOption>[];
    final hasPoints =
        !purchases.balanceUnavailable && purchases.balancePoints > 0;
    if (product == null &&
        !hasPoints &&
        !purchases.balanceUnavailable &&
        !_purchase.loadFailed) {
      return const SizedBox.shrink();
    }
    final enabled = !_purchase.busy && widget.enabled && !_purchase.cooling;
    final daily = widget.freePoints;
    final latest = _purchase.latestLink();
    final retry = _retryAction;
    // 客户端只向用户展示积分与天数，接口本身也只说积分（docs/积分规则.md 第 10 条）。
    final legend = daily != null && daily > 0
        ? '每天免费 ${groupDigits(daily)} 积分，用完之后扣购买积分；'
              '聊天、嵌入与 PDF 精细解析共用，不同模型按实际成本折算，积分不过期。'
        : '聊天、嵌入与 PDF 精细解析共用购买积分，不同模型按实际成本折算，积分不过期。';
    // 一张卡片从余额说到档位：余额与刷新在上，档位各占一行、价格与积分只写一次，
    // 购买按钮落在自己那一行；说明与重试留在这张卡片的下方，不再和档位按钮挤在
    // 同一个 Wrap 里。概览要走一次网络，读完卡片淡入并上移几个像素，不在读完的
    // 那一帧硬切出来；高度动画会把按钮裁在展开途中，这里只改透明度与位移，读完
    // 就能点。
    return FadeIn(
      child: Padding(
        padding: EdgeInsets.only(top: theme.space.sm),
        child: forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_purchase.loadFailed)
                  InlineNotice(
                    message: _purchase.loadError ?? '暂时无法读取购买信息，请稍后重试。',
                    onRetry: _purchase.busy ? null : _load,
                  ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('购买积分', style: theme.text.titleSmall),
                          SizedBox(height: theme.space.xs),
                          // 余额在刷新之后会变：换了数字按新文字淡入，不整段闪一下。
                          AnimatedLabel(
                            purchases.balanceUnavailable
                                ? '暂时查不到余额，稍后再试。'
                                : '可用积分 ${groupDigits(purchases.balancePoints)} 分',
                            style: theme.text.titleMedium,
                            alignment: Alignment.centerLeft,
                            maxLines: 2,
                          ),
                        ],
                      ),
                    ),
                    SizedBox(width: theme.space.sm),
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      size: forui.FButtonSizeVariant.sm,
                      mainAxisSize: MainAxisSize.min,
                      onPress: enabled ? () => _refreshBalance() : null,
                      prefix: const Icon(FLucideIcons.refreshCw),
                      child: const Text('刷新余额'),
                    ),
                  ],
                ),
                Padding(
                  padding: EdgeInsets.only(top: theme.space.xs),
                  child: Text(
                    legend,
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(top: theme.space.xs),
                  child: Text(
                    '聊天、嵌入与 PDF 精细解析都可使用。当天免费额度用完后才扣购买积分，余额跨日保留。',
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
                ),
                if (product != null && !product.purchasable)
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.xs),
                    child: Text(_statusText(product.capabilityStatus)),
                  ),
                if (options.isNotEmpty) ...[
                  CardDivider(gap: theme.space.sm),
                  for (final option in options)
                    _optionRow(option, enabled: enabled, daily: daily),
                ],
                // 上次的购买链接恢复之后才出现这一颗，按高度展开，说明与
                // “刷新余额”那一段不整块下移。
                ExpandReveal(
                  visible: latest != null,
                  animateOnInit: true,
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Padding(
                      padding: EdgeInsets.only(top: theme.space.sm),
                      child: forui.FButton(
                        variant: forui.FButtonVariant.outline,
                        size: forui.FButtonSizeVariant.sm,
                        mainAxisSize: MainAxisSize.min,
                        onPress: enabled ? _openLatest : null,
                        child: const Text('继续上次购买'),
                      ),
                    ),
                  ),
                ),
                if (_purchase.notice case final notice?)
                  Padding(
                    padding: EdgeInsets.only(top: theme.space.sm),
                    child: InlineNotice(
                      message: notice,
                      margin: EdgeInsets.zero,
                      tone: _purchase.noticeFailed
                          ? NoticeTone.failure
                          : NoticeTone.info,
                      onRetry: enabled ? retry : null,
                      actions: [
                        if (_purchase.failedOpenLink != null)
                          forui.FButton(
                            variant: forui.FButtonVariant.ghost,
                            size: forui.FButtonSizeVariant.sm,
                            mainAxisSize: MainAxisSize.min,
                            onPress: _purchase.busy ? null : _copyLink,
                            child: const Text('复制链接'),
                          ),
                      ],
                    ),
                  ),
                if (_purchase.busy)
                  FadeIn(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        BusyLine(padding: EdgeInsets.only(top: theme.space.sm)),
                        Text(
                          _refreshing ? '正在刷新余额…' : '正在与支付宝核对…',
                          style: theme.text.bodySmall,
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 一个档位一行：名称与价格在同一行，发放积分与换算在下面，右侧是这一档的
  /// 购买按钮。价格、积分与按钮不再各列一遍。
  Widget _optionRow(
    QuotaPurchaseOption option, {
    required bool enabled,
    required int? daily,
  }) {
    final theme = context.zhixin;
    final conversion = _conversion(option.quotaAmount, daily);
    return Padding(
      padding: EdgeInsets.only(top: theme.space.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        option.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.titleSmall,
                      ),
                    ),
                    SizedBox(width: theme.space.sm),
                    Text('¥${option.price}', style: theme.text.titleSmall),
                  ],
                ),
                SizedBox(height: theme.space.xs),
                Text(
                  '${groupDigits(option.quotaAmount)} 分',
                  style: theme.text.bodyMedium,
                ),
                if (conversion != null)
                  Text(
                    conversion,
                    style: theme.text.bodySmall.copyWith(
                      color: theme.colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          SizedBox(width: theme.space.md),
          forui.FButton(
            mainAxisSize: MainAxisSize.min,
            semanticsLabel: '购买 ${option.displayName}',
            onPress: enabled ? () => _buy(option) : null,
            child: const Text('购买'),
          ),
        ],
      ),
    );
  }

  /// 一档积分按当前每日免费积分折算可用天数；读不到或不限额度时不显示。
  String? _conversion(int points, int? freePoints) {
    if (freePoints == null || freePoints <= 0) return null;
    return '按当前免费额度折合 ${quotaDays(points / freePoints)} 天用量';
  }

  /// 商品不可售时说明原因。已下架与已归档只停新增购买，已有积分照常使用。
  String _statusText(String status) => switch (status) {
    'NOT_CONFIGURED' => '商品还没有配置，暂时不能购买。',
    'CONFIGURING' => '商品正在配置，暂时不能购买。',
    'PENDING' => '商品正在审核，暂时不能购买。',
    'ACTION_REQUIRED' => '商品还需要商户处理，暂时不能购买。',
    'DISABLED' => '商品已下架，已有积分仍可使用。',
    'TERMINATED' => '商品已归档，已有积分仍可使用。',
    _ => '暂时不能购买。',
  };
}
