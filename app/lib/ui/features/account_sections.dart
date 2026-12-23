part of 'account_page.dart';

extension _AccountSections on _AccountPageState {
  /// 验证码的发送按钮：冷却期间不可点，把还要等多久写在按钮上。
  ///
  /// [expand] 为真时占满一行，作为这一步唯一的主操作；验证码发出之后退为次要
  /// 的描边按钮，主操作让给后面的确认或重设。
  Widget _sendCodeButton({
    required AccountAction action,
    required VoidCallback send,
    bool expand = false,
    forui.FButtonVariant variant = forui.FButtonVariant.primary,
  }) {
    final cooling = _state.cooling;
    return forui.FButton(
      variant: variant,
      mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
      onPress: (_state.busy || cooling) ? null : send,
      child: Text(
        cooling
            ? '${waitText(_state.resendWait)}后可重发'
            : (_state.codeSentFor(action) ? '重新发送' : '发送验证码'),
      ),
    );
  }

  /// 共享额度按积分显示，服务端已经折好，这里不再换算（docs/积分规则.md 第 10 条）。
  String _modelQuotaText() {
    final quota = _quota;
    if (quota == null) return '额度暂时无法读取';
    return '今日模型已用 ${groupDigits(quota.usedPoints)} 积分 · '
        '${freeQuotaText(quota.freePoints)}';
  }

  String _quotaDetailText() {
    final quota = _quota;
    if (quota == null) return '可以稍后重新进入这一页；备份与同步不受影响。';
    return '用量按实际成本折算为积分并向上取整，按 ${quota.day} 统计，'
        '每天 0 点（北京时间）重置。';
  }

  Widget _content(BuildContext context) {
    final theme = context.zhixin;
    final snapshot = _snapshot;
    final signedIn = snapshot?.signedIn ?? false;
    final focused = _focusedReset;
    final firstSection = _notice == null;
    return ListView(
      controller: _scroll,
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: theme.space.scrollInsets(context, bottom: 96),
      children: [
        if (_notice case final notice?)
          InlineNotice(message: notice, onRetry: _noticeRetry),
        // 未登录时这一页先给登录入口，本机空间与说明都排在它下面：用户从“我的”
        // 点进来是要登录，不是来管理数据的。登录之后才按账号页原来的顺序，
        // 本机空间排在最上面。
        if (!signedIn) ..._loggedOut(context),
        if (signedIn) ..._loggedIn(context, snapshot!),
        if (!focused && _spaces.isNotEmpty) ...[
          if (!signedIn) SizedBox(height: theme.space.md),
          ..._localSpaces(context, first: firstSection && signedIn),
        ],
        if (!focused) ...[
          SizedBox(height: theme.space.md),
          Text(
            '学习记录默认保存在本机，登录之后才会使用服务端的备份、同步与模型代理；'
            '调用模型时只发送当次所需内容。令牌只保存在这台设备的 Keystore 里。',
            style: theme.text.bodySmall,
          ),
        ],
      ],
    );
  }

  /// 本机空间一节：每个空间一行，收进同一张卡片；只有一张时也是这张卡片，
  /// 与账号页其他分组入口一致。
  ///
  /// [first] 为真表示这一节是页面第一节：登录之后本机空间排在最上面，未登录时
  /// 排在登录卡下面，因此上方的留白不同。
  List<Widget> _localSpaces(BuildContext context, {required bool first}) {
    final scope = AppScope.of(context);
    return [
      SectionHeading(title: '本机空间', first: first),
      GroupCard(
        children: [
          for (final space in _spaces)
            GroupRow(
              icon: FLucideIcons.hardDrive,
              title: space.id == scope.spaceId
                  ? '${space.label}（当前）'
                  : space.label,
              subtitle: formatBytes(space.bytes),
              suffix: const Icon(FLucideIcons.trash2, size: 16),
              onPress: _state.busy ? null : () => _deleteLocalSpace(space),
            ),
        ],
      ),
    ];
  }

  List<Widget> _loggedOut(BuildContext context) {
    final theme = context.zhixin;
    // 同意状态没有写进设备文件时（本机模式）不提供登录入口：登录会把内容发到
    // 服务端，先要把用户须知与隐私政策同意回来。
    if (!NetworkAllowedScope.of(context)) return _localModeOnly(context);
    // 页头已经是“登录”或“找回密码”，这里不再放一条同名节标题，只留一句说明。
    return [
      if (_notice != null) SizedBox(height: theme.space.md),
      Text(
        _showReset
            ? '向已经登记的邮箱发一封六位验证码，验证之后设置新密码；其他设备会退出登录。'
            : '登录之后可以上传整库备份、在多台设备之间同步，并使用知新服务的模型额度。',
        style: theme.text.bodySmall.copyWith(
          color: theme.colors.onSurfaceVariant,
        ),
      ),
      SizedBox(height: theme.space.sm),
      // 登录与找回密码两套表单在原地换，旧的一套收起、新的一套展开，页面高度
      // 跟着变，不在同一帧里整块换掉。表单不套卡片：输入框自己就是一块卡片色
      // 的面，外面再包一层白卡只是把同一块面画两遍。
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExpandReveal(visible: !_showReset, child: _loginForm(context)),
          ExpandReveal(visible: _showReset, child: _resetForm(context)),
        ],
      ),
    ];
  }

  /// 登录表单：与首次启动引导的登录页共用同一个表单。
  Widget _loginForm(BuildContext context) => AccountLoginForm(
    identifier: _identifier,
    onSignedIn: _signedIn,
    onModeChanged: (register) {
      if (_registerMode == register) return;
      _update(() => _registerMode = register);
    },
    onOpenTerms: () => openUserTerms(context),
    onOpenPrivacy: () => openPrivacyPolicy(context),
    onForgotPassword: () {
      _update(() {
        _showReset = true;
        _notice = null;
      });
      _actions.clearCode();
      _actions.clearCooldown();
    },
  );

  void _backToLogin() => _update(() {
    _showReset = false;
    _notice = null;
    _actions.clearCode();
    _actions.clearCooldown();
    _resetCode.clear();
    _newPassword.clear();
  });

  /// 找回密码的表单，分两步：先填邮箱收验证码，验证码发出之后在同一张卡里
  /// 填验证码与新密码。邮箱与登录卡共用同一个输入框控制器。
  Widget _resetForm(BuildContext context) {
    final theme = context.zhixin;
    final codeSent = _state.codeSentFor(AccountAction.sendResetCode);
    final muted = theme.text.bodySmall.copyWith(
      color: theme.colors.onSurfaceVariant,
    );
    final busy = _state.busy;
    // 与登录表单同一套输入外观：表单直接排在页面底色上，不套卡片。
    final fieldStyle = pageFieldStyle(context);
    return AutofillGroup(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _resetSteps(context, second: codeSent),
          SizedBox(height: theme.space.lg),
          forui.FTextField.email(
            control: .managed(controller: _identifier),
            style: fieldStyle,
            label: const Text('邮箱'),
            hint: 'name@example.com',
            prefixBuilder: (context, style, variants) =>
                forui.FTextField.prefixIconBuilder(
                  context,
                  style,
                  variants,
                  const Icon(FLucideIcons.mail),
                ),
            enabled: !busy,
            textInputAction: codeSent ? .next : .done,
            onSubmit: codeSent ? null : (_) => _sendResetCode(),
          ),
          // 发码之后验证码、新密码与重设按钮一起换上来：两段各按高度展开与
          // 收起，主操作从“发送验证码”过渡到“重设密码”，不在抬起手指时跳走。
          ExpandReveal(
            visible: !codeSent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: theme.space.lg),
                _sendCodeButton(
                  action: AccountAction.sendResetCode,
                  send: _sendResetCode,
                  expand: true,
                ),
              ],
            ),
          ),
          ExpandReveal(
            visible: codeSent,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: theme.space.md),
                ZhixinCodeField(
                  controller: _resetCode,
                  style: fieldStyle,
                  label: '邮件里的六位验证码',
                  textInputAction: .next,
                  enabled: !busy,
                ),
                SizedBox(height: theme.space.md),
                ZhixinPasswordField(
                  controller: _newPassword,
                  style: fieldStyle,
                  label: '新密码',
                  hint: '至少 8 位',
                  autofillHints: const [AutofillHints.newPassword],
                  textInputAction: .done,
                  enabled: !busy,
                  onSubmitted: (_) => _resetPassword(),
                ),
                SizedBox(height: theme.space.lg),
                forui.FButton(
                  onPress: busy ? null : _resetPassword,
                  child: const Text('重设密码'),
                ),
                SizedBox(height: theme.space.sm),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '没收到先看垃圾邮件；一分钟内只能发一封，反复重发要等几小时。',
                        style: muted,
                      ),
                    ),
                    SizedBox(width: theme.space.sm),
                    _sendCodeButton(
                      action: AccountAction.sendResetCode,
                      send: _sendResetCode,
                      variant: forui.FButtonVariant.outline,
                    ),
                  ],
                ),
              ],
            ),
          ),
          SizedBox(height: theme.space.xs),
          Center(
            child: forui.FButton(
              variant: forui.FButtonVariant.ghost,
              mainAxisSize: MainAxisSize.min,
              onPress: busy ? null : _backToLogin,
              prefix: const Icon(FLucideIcons.arrowLeft),
              child: const Text('返回登录'),
            ),
          ),
        ],
      ),
    );
  }

  /// 找回密码的两步进度：当前一步用主题色，已经走过的一步打勾。
  Widget _resetSteps(BuildContext context, {required bool second}) {
    final theme = context.zhixin;
    Widget step(int index, String label) {
      final active = index == (second ? 2 : 1);
      final done = second && index == 1;
      final color = active || done
          ? theme.colors.primary
          : theme.colors.onSurfaceVariant;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 20,
            height: 20,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? theme.colors.primary : null,
              border: Border.all(color: color),
            ),
            child: done
                ? Icon(FLucideIcons.check, size: 12, color: color)
                : Text(
                    '$index',
                    style: theme.text.labelSmall.copyWith(
                      color: active ? theme.colors.onPrimary : color,
                    ),
                  ),
          ),
          SizedBox(width: theme.space.xs),
          Text(
            label,
            style: theme.text.labelLarge.copyWith(
              color: active ? theme.colors.onSurface : color,
            ),
          ),
        ],
      );
    }

    return Semantics(
      label: second ? '第 2 步，共 2 步：设置新密码' : '第 1 步，共 2 步：接收验证码',
      excludeSemantics: true,
      child: Row(
        children: [
          step(1, '接收验证码'),
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: theme.space.sm),
              // 两步之间的连接线同卡片内的分隔线：一像素高、取描边色，
              // 当前到哪一步由两端的圆圈与对勾表示。
              child: const CardDivider(gap: 0),
            ),
          ),
          step(2, '设置新密码'),
        ],
      ),
    );
  }

  /// 本机模式下账号页的替代内容：说明现在停用了哪些联网功能，并给同意入口。
  List<Widget> _localModeOnly(BuildContext context) {
    final theme = context.zhixin;
    return [
      if (_notice != null) SizedBox(height: theme.space.md),
      Text(
        '同意状态还没有写进这台设备；同意用户须知与隐私政策之后才能登录。',
        style: theme.text.bodySmall.copyWith(
          color: theme.colors.onSurfaceVariant,
        ),
      ),
      SizedBox(height: theme.space.sm),
      forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '现在匿名使用统计、更新检查与登录都已停用，学习记录、材料、查找、'
                '导出与恢复照常可用。',
                style: theme.text.bodyMedium,
              ),
              SizedBox(height: theme.space.md),
              forui.FButton(
                mainAxisSize: MainAxisSize.max,
                onPress: () => openUserTerms(context),
                child: const Text('查看并同意用户须知'),
              ),
            ],
          ),
        ),
      ),
    ];
  }

  List<Widget> _loggedIn(BuildContext context, AccountSnapshot snapshot) {
    final theme = context.zhixin;
    final networkAllowed = NetworkAllowedScope.of(context);
    final sync = _sync;
    // 确认登录方式的卡片用这一份：验证码只对“确认登录方式”那一次流程生效。
    final codeSent = _state.codeSentFor(AccountAction.sendIdentityCode);
    return [
      if (!networkAllowed) ...[
        if (_notice != null) SizedBox(height: theme.space.md),
        forui.FCard(
          child: Padding(
            padding: EdgeInsets.all(theme.space.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '现在只在本机使用；同意《用户须知》与《隐私政策》之后恢复云同步、'
                  '云端备份与模型额度。',
                  style: theme.text.bodyMedium,
                ),
                SizedBox(height: theme.space.md),
                forui.FButton(
                  mainAxisSize: MainAxisSize.max,
                  onPress: () => openUserTerms(context),
                  child: const Text('查看并同意用户须知'),
                ),
              ],
            ),
          ),
        ),
        SizedBox(height: theme.space.sm),
      ],
      SectionHeading(
        title: '账号',
        first: _notice == null && networkAllowed,
        subtitle: '一个账号对应一个人的学习数据；退出登录不删除云端数据。',
        action: const StatusTag('已登录', tone: TagTone.accent),
      ),
      forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 登录方式列表：现在只有一条邮箱，以后加手机号或微信时这里自然多
              // 出一行，页面结构不用改。
              for (final identity
                  in snapshot.profile?.identities ?? const <AccountIdentity>[])
                Padding(
                  padding: EdgeInsets.only(bottom: theme.space.xs),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${identity.kindLabel}：${identity.identifier}',
                          style: theme.text.bodyMedium,
                        ),
                      ),
                      StatusTag(
                        identity.verified ? '已确认' : '未确认',
                        tone: identity.verified
                            ? TagTone.accent
                            : TagTone.attention,
                      ),
                    ],
                  ),
                ),
              if ((snapshot.profile?.identities ?? const []).isEmpty)
                Text('登录方式暂时无法读取', style: theme.text.bodyMedium),
              SizedBox(height: theme.space.xs),
              Text(
                snapshot.contactVerified
                    ? '至少一种登录方式已确认，忘记密码时可以收到验证码。'
                    : '还没有确认任何登录方式；先确认一种，忘记密码时才能收到重设验证码。',
                style: theme.text.bodySmall.copyWith(
                  color: snapshot.contactVerified
                      ? theme.colors.onSurfaceVariant
                      : theme.colors.error,
                ),
              ),
              SizedBox(height: theme.space.sm),
              ZhixinSwitch(
                label: const Text('自动同步'),
                description: const Text('写入之后在后台推送；关闭后只在上面的“立即同步”里执行。'),
                value: snapshot.autoSync,
                onChange: _state.busy || !networkAllowed ? null : _setAutoSync,
              ),
            ],
          ),
        ),
      ),
      // 确认登录方式要等账号数据刷新回来才出现，插进列表时按高度展开，下面的
      // “同步”一节不会整块跳下去。
      ExpandReveal(
        visible: networkAllowed && _unverifiedIdentity != null,
        child: !networkAllowed || _unverifiedIdentity == null
            ? const SizedBox.shrink()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SectionHeading(
                    title: '确认登录方式',
                    subtitle: '验证码发到这条登录方式，十分钟内有效；确认之后找回密码才能用。',
                  ),
                  forui.FCard(
                    child: Padding(
                      padding: EdgeInsets.all(theme.space.lg),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '${_unverifiedIdentity!.kindLabel} ${_unverifiedIdentity!.identifier}',
                            style: theme.text.bodyMedium,
                          ),
                          if (codeSent) SizedBox(height: theme.space.md),
                          if (codeSent)
                            ZhixinCodeField(
                              controller: _verifyCode,
                              label: '邮件里的六位验证码',
                              prefixIcon: null,
                            ),
                          SizedBox(height: theme.space.md),
                          Wrap(
                            spacing: theme.space.sm,
                            runSpacing: theme.space.sm,
                            children: [
                              _sendCodeButton(
                                action: AccountAction.sendIdentityCode,
                                send: _sendVerification,
                              ),
                              if (codeSent)
                                forui.FButton(
                                  variant: forui.FButtonVariant.outline,
                                  mainAxisSize: MainAxisSize.min,
                                  onPress: _state.busy
                                      ? null
                                      : _confirmVerification,
                                  child: const Text('确认验证码'),
                                ),
                            ],
                          ),
                          if (codeSent) ...[
                            SizedBox(height: theme.space.sm),
                            Text(
                              '没收到先看垃圾邮件；同一条登录方式一分钟内只能发一封，反复重发要等几小时。',
                              style: theme.text.bodySmall.copyWith(
                                color: theme.colors.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              ),
      ),
      SectionHeading(
        title: '同步',
        subtitle: '服务端保存同一条记录序列的另一份；两台设备同时修改同一字段时后到达的覆盖先到达的。',
        action: StatusTag(
          sync?.legacyBaseline == true
              ? '待重建云端'
              : (sync?.syncing == true
                    ? '同步中'
                    : (sync?.lastError == null ? '空闲' : '上次失败')),
          tone: sync?.legacyBaseline == true || sync?.lastError != null
              ? TagTone.attention
              : TagTone.muted,
        ),
      ),
      forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(_syncSummary(sync), style: theme.text.bodyMedium),
              if (sync?.restoreNeedsConfirmation == true) ...[
                SizedBox(height: theme.space.xs),
                Text(
                  '恢复之后需要重新对齐：下一步同步会把云端改成恢复后的内容，'
                  '点“立即同步”之后确认。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
              if (sync?.baselineNeedsConfirmation == true) ...[
                SizedBox(height: theme.space.xs),
                Text(
                  '本机已有学习记录，请点“立即同步”确认上传或备份后接收云端记录。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
              if (sync?.legacyBaseline == true) ...[
                SizedBox(height: theme.space.xs),
                Text(
                  '这个账号在升级前已有云端数据，服务端先拦住了推送与拉取。'
                  '需要在这台设备确认用本机记录重建云端，其他设备之后接收新基线；'
                  '本机记录不会删除，取消则保持现状。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
              if (sync?.lastError != null && sync?.legacyBaseline != true) ...[
                SizedBox(height: theme.space.sm),
                InlineNotice(
                  message: sync!.lastError!,
                  onRetry: _state.busy ? null : _syncNow,
                ),
              ],
              SizedBox(height: theme.space.md),
              Wrap(
                spacing: theme.space.sm,
                runSpacing: theme.space.sm,
                children: [
                  forui.FButton(
                    mainAxisSize: MainAxisSize.min,
                    onPress:
                        _state.busy || !networkAllowed || sync?.syncing == true
                        ? null
                        : _syncNow,
                    prefix: const Icon(FLucideIcons.refreshCw),
                    child: const Text('立即同步'),
                  ),
                  forui.FButton(
                    variant: forui.FButtonVariant.outline,
                    mainAxisSize: MainAxisSize.min,
                    onPress: _state.busy || !networkAllowed
                        ? null
                        : () => openCloudBackup(context),
                    child: const Text('云端备份'),
                  ),
                  if (sync?.legacyBaseline == true)
                    forui.FButton(
                      mainAxisSize: MainAxisSize.min,
                      onPress:
                          _state.busy ||
                              !networkAllowed ||
                              sync?.syncing == true
                          ? null
                          : _rebuildLegacyCloud,
                      prefix: const Icon(FLucideIcons.cloudUpload),
                      child: const Text('重建云端'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      ..._devicesSection(context),
      SectionHeading(
        title: '模型额度',
        subtitle: '聊天、嵌入与 PDF 精细解析共用每日免费额度，用完后扣购买积分。',
      ),
      forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 额度要走一次网络：先显示“额度暂时无法读取”，读回来之后换数字时
              // 淡入；多出来的两行按高度展开，下面的说明与购买入口不整块跳。
              AnimatedLabel(
                _modelQuotaText(),
                style: theme.text.bodyMedium,
                maxLines: 2,
                alignment: Alignment.centerLeft,
              ),
              ExpandReveal(
                visible: _quota != null,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_quota case final quota?)
                      Text(
                        modelUsageText(
                          chatPoints: quota.chatUsedPoints,
                          embeddingPoints: quota.embeddingUsedPoints,
                          pdfPoints: quota.pdfUsedPoints,
                        ),
                        style: theme.text.bodyMedium,
                      ),
                    if (pointsQuotaText(
                          chargedPoints: _quota?.chargedPoints,
                          remainingPoints: _quota?.remainingPoints,
                        )
                        case final pointsText when pointsText.isNotEmpty)
                      Text(pointsText, style: theme.text.bodyMedium),
                  ],
                ),
              ),
              SizedBox(height: theme.space.xs),
              AnimatedLabel(
                _quotaDetailText(),
                maxLines: 4,
                alignment: Alignment.centerLeft,
                style: theme.text.bodySmall.copyWith(
                  color: theme.colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      // 购买积分面板要等账号确认过登录方式之后才有，插进列表时同样按高度展开，
      // 后面的“账号与数据管理”不会整块跳下去。
      ExpandReveal(
        visible: networkAllowed && _snapshot?.contactVerified == true,
        child: !networkAllowed || _snapshot?.contactVerified != true
            ? const SizedBox.shrink()
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  QuotaPurchasePanel(
                    key: ValueKey((
                      _snapshot!.serverBaseUrl,
                      _snapshot!.session!.userId,
                    )),
                    account: AppScope.of(context).accountServices.account,
                    enabled: !_state.busy,
                    freePoints: _quota?.freePoints,
                    onPaid: _load,
                  ),
                ],
              ),
      ),
      SectionHeading(title: '账号与数据管理'),
      GroupCard(
        children: [
          GroupRow(
            icon: FLucideIcons.cloudOff,
            title: '清除全部数据',
            subtitle: '清空当前本机空间和云端数据，保留账号与登录状态。',
            destructive: true,
            suffix: Icon(
              FLucideIcons.trash2,
              size: 16,
              color: theme.colors.error,
            ),
            onPress: _state.busy || !networkAllowed ? null : _clearAllData,
          ),
          GroupRow(
            icon: FLucideIcons.userX,
            title: '删除账号',
            subtitle: '删除账号、云端数据及这个账号的本机空间。',
            destructive: true,
            suffix: Icon(
              FLucideIcons.trash2,
              size: 16,
              color: theme.colors.error,
            ),
            onPress: _state.busy || !networkAllowed ? null : _deleteAccount,
          ),
          GroupRow(
            icon: FLucideIcons.logOut,
            title: '退出登录',
            subtitle: '退出这台设备；云端数据保留，下次登录可以继续同步。',
            onPress: _state.busy ? null : _logout,
          ),
        ],
      ),
    ];
  }

  /// 设备一节：名册里的每台设备一行，本机标“本机”，行尾提供改名（ADR-0048）。
  ///
  /// 名册只记录发过同步请求的设备；缓存为空时说明原因，不显示一张只有空白的卡片。
  List<Widget> _devicesSection(BuildContext context) {
    final theme = context.zhixin;
    final sync = AppScope.of(context).accountServices.sync;
    return [
      const SectionHeading(
        title: '设备',
        subtitle: '这个账号发过同步请求的设备；别名只影响显示，不影响同步与已经推送的记录。',
      ),
      forui.FCard(
        child: Padding(
          padding: EdgeInsets.all(theme.space.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (sync.devices.isEmpty)
                Text(
                  '还没有设备同步过这个账号；这台设备同步一次之后会出现在这里。',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                )
              else
                for (final device in sync.devices)
                  _deviceRow(
                    theme,
                    sync,
                    device,
                    networkAllowed: NetworkAllowedScope.of(context),
                  ),
            ],
          ),
        ),
      ),
    ];
  }

  /// 一台设备一行：别名或“未命名设备”、标识前 8 位、最近出现时间与本机标记。
  Widget _deviceRow(
    ZhixinTheme theme,
    SyncService sync,
    SyncRosterDevice device, {
    required bool networkAllowed,
  }) {
    final name = device.trimmedAlias.isEmpty ? '未命名设备' : device.trimmedAlias;
    final local = _localDeviceId != null && device.deviceId == _localDeviceId;
    return Padding(
      padding: EdgeInsets.only(top: theme.space.tight),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.text.bodyMedium,
                      ),
                    ),
                    if (local) ...[
                      SizedBox(width: theme.space.xs),
                      const StatusTag('本机', tone: TagTone.accent),
                    ],
                  ],
                ),
                Text(
                  '${maskedDeviceId(device.deviceId)} · ${_deviceSeen(device.lastSeen)}',
                  style: theme.text.bodySmall.copyWith(
                    color: theme.colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(width: theme.space.sm),
          forui.FButton(
            variant: forui.FButtonVariant.outline,
            size: forui.FButtonSizeVariant.sm,
            mainAxisSize: MainAxisSize.min,
            onPress: _state.busy || !networkAllowed
                ? null
                : () => _renameDevice(device),
            child: const Text('改名'),
          ),
        ],
      ),
    );
  }

  /// 最近出现时间：读不出时写“时间未知”，与提交列表同一套短时间格式。
  String _deviceSeen(DateTime? lastSeen) =>
      lastSeen == null ? '最近出现时间未知' : '最近出现 ${shortTime(lastSeen)}';

  /// 账号区块的“重建云端”入口：复用云同步提示里的确认流程，成功后清掉
  /// legacy_baseline 状态并刷新页面。
  Future<void> _rebuildLegacyCloud() => _run(AccountAction.sync, () async {
    final result = await runLegacyRebaseline(
      context,
      AppScope.of(context).accountServices.sync,
    );
    if (!mounted || result == null) return null;
    ZhixinHaptics.medium();
    return AccountActionResult.ok(syncResultNotice(result), reload: true);
  });

  String _syncSummary(SyncStatus? sync) {
    if (sync == null) return '同步状态暂时无法读取。';
    if (!sync.signedIn) return '还没有登录。';
    final last = sync.lastSyncedAt;
    final lastText = last == null ? '还没有同步过' : '上次同步 ${shortTime(last)}';
    final serverHead = sync.serverHead;
    final pending = sync.legacyBaseline
        ? '等待确认重建云端'
        : (sync.restoreNeedsConfirmation
              ? '恢复后待对齐'
              : (sync.needsBootstrap ? '首次同步' : '${sync.pendingCommits} 条记录'));
    return '$lastText · 本机游标 ${sync.localHead}'
        '${serverHead == null ? '' : ' · 服务端位置 $serverHead'}'
        ' · 待同步 $pending';
  }
}
