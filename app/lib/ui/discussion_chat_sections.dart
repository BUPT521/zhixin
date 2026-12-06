part of 'discussion_chat.dart';

extension _DiscussionChatSections on DiscussionChatState {
  /// 回答下方唯一的恢复入口：只挂在最后一条回答上。
  ///
  /// 没登录时给登录入口；登录之后，本地规则回答给「用模型重新回答」，
  /// 模型失败、截断、中断或停止的回答给「重试这次回答」。失败说明随回答保存在消息里，
  /// 重新打开讨论后仍在这一条回答下方，不只是一次性提示。
  Widget? _localFooter(int index) {
    if (index != _messages.length - 1) return null;
    final message = _messages[index];
    if (message.role != MessageRole.assistant) return null;
    final payload = message.payload;
    final fromModel = payload?.fromModel == true;
    final unfinished =
        message.interrupted || message.truncated || message.stopped;
    if (fromModel && !unfinished) return null;
    final failed = payload?.modelFailed == true;
    final label = failed || unfinished ? '重试这次回答' : '用模型重新回答';
    final saved = savedAnswerStatus(message);
    // 失败说明随回答保存，重新打开讨论时由按状态重新写出的同一句话显示。
    final failureNotice = failed ? savedAnswerNoticeText(saved) : null;
    final needsConfig =
        saved.needsConfig ||
        switch (saved.failure) {
          LlmFailure.auth ||
          LlmFailure.modelNotAllowed ||
          LlmFailure.badResponse ||
          LlmFailure.toolUnsupported ||
          LlmFailure.unknown => true,
          _ => false,
        };
    // 模型只有知新服务一种来源（ADR-0050）：没登录时改设置页里的模型名或上限
    // 解决不了问题，恢复入口直接跳登录，不再给模型设置。
    final loginRequired =
        saved.failure == LlmFailure.notConfigured ||
        saved.notices.contains(Notice.modelNotConfigured);
    // 额度用完时给购买入口：只有免费额度与积分不足两种情况买积分有用；实例预算
    // 用完与余额副本同步中只让稍后再试，旧版服务端没有原因时同样不给入口。
    final purchasePoints =
        saved.failure == LlmFailure.quotaExhausted &&
            (saved.quotaReason == QuotaExhaustedReason.account ||
                saved.quotaReason == QuotaExhaustedReason.points)
        ? () => openAccount(context)
        : null;
    final theme = context.zhixin;
    return Padding(
      padding: EdgeInsets.only(top: theme.space.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 发送后提示条已经显示同一句时不再重复；重新打开讨论时只在这里显示。
          if (failureNotice != null && failureNotice != (_failure ?? _result))
            Padding(
              padding: EdgeInsets.only(bottom: theme.space.tight),
              child: Text(failureNotice, style: theme.text.bodySmall),
            ),
          ModelRecoveryButtons(
            signedIn: _configured,
            loginRequired: loginRequired,
            primaryLabel: label,
            onPrimary: _retry,
            onSignIn: _openModelAccount,
            onOpenSettings: needsConfig ? _openModelSettings : null,
            onPurchasePoints: purchasePoints,
            enabled: !(_reply.sending || _reply.retrying),
          ),
        ],
      ),
    );
  }

  /// 讨论页的标题栏：标题之外只放当前最该做的一件事。
  ///
  /// “开始作答”原来挤在状态行里，和“选择目标”“选择材料”“查找”三个标签一起
  /// 换行；现在它留在标题栏，状态行只剩几个标签和一个低频菜单，窄屏上标签
  /// 换到第二行，不再把“查找”挤出屏幕。
  Widget _header(ConversationRecord? record) {
    final title = Text(widget.startNew ? '新讨论' : '继续讨论');
    final heroId = widget.conversationId;
    return ZhixinHeader(
      title: heroId == null
          ? title
          : ZhixinHero(tag: ZhixinHeroTags.continueEntry(heroId), child: title),
      showBack: true,
      actions: [
        if (_messages.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: 4),
            child: forui.FButton(
              variant: forui.FButtonVariant.secondary,
              size: forui.FButtonSizeVariant.sm,
              mainAxisSize: MainAxisSize.min,
              onPress: _reply.sending || _reply.answering
                  ? null
                  : _startAnswering,
              prefix: _reply.answering
                  ? const forui.FCircularProgress(
                      size: forui.FCircularProgressSizeVariant.sm,
                    )
                  : const Icon(FLucideIcons.notebookPen),
              child: Text(record?.hasAttempts == true ? '继续作答' : '开始作答'),
            ),
          ),
      ],
    );
  }

  /// 低频操作收进行尾菜单：查看原文、系统学习与结束讨论。
  List<ZhixinMenuItem> _discussionMenuItems(ConversationRecord record) => [
    if (record.hasMaterial)
      ZhixinMenuItem(label: '查看原文', onSelected: () => _showSource(record)),
    if (record.hasMaterial)
      ZhixinMenuItem(
        label: '系统学习',
        enabled: !_reply.sending,
        onSelected: _startStudyPlan,
      ),
    if (record.open)
      ZhixinMenuItem(label: '结束讨论', enabled: !_reply.sending, onSelected: _end),
  ];

  /// 状态行只放目标、材料、查找、结束状态与低频菜单；一行放不下时换行。
  ///
  /// 主动作已经在标题栏里，这一行不再和按钮抢宽度；窄屏上标签换到第二行，
  /// 不会把“查找”挤出屏幕，也不需要横向滑动才找得到。
  Widget _recordBar(ZhixinTheme theme, ConversationRecord record) {
    final goal = record.goalId == null
        ? null
        : _goals.where((item) => item.id == record.goalId).firstOrNull;
    final material = record.hasMaterial;
    final chips = <Widget>[
      forui.FButton(
        variant: forui.FButtonVariant.ghost,
        size: forui.FButtonSizeVariant.sm,
        mainAxisSize: MainAxisSize.min,
        prefix: const Icon(FLucideIcons.flag),
        onPress: _reply.sending ? null : _chooseGoal,
        child: Text(goal?.title ?? '选择目标'),
      ),
      forui.FButton(
        variant: forui.FButtonVariant.ghost,
        size: forui.FButtonSizeVariant.sm,
        mainAxisSize: MainAxisSize.min,
        prefix: const Icon(FLucideIcons.bookOpen),
        onPress: _reply.sending ? null : _chooseMaterial,
        child: Text(material ? record.materialLabel : '选择材料'),
      ),
      if (_messages.isNotEmpty)
        forui.FButton(
          key: const ValueKey('discussion-search-open'),
          variant: forui.FButtonVariant.ghost,
          size: forui.FButtonSizeVariant.sm,
          mainAxisSize: MainAxisSize.min,
          prefix: const Icon(FLucideIcons.search),
          onPress: _search.open ? null : _openSearch,
          child: const Text('查找'),
        ),
      if (!record.open)
        const StatusTag(
          '已结束',
          tone: TagTone.muted,
          icon: FLucideIcons.circleCheck,
        ),
    ];
    final menuItems = _discussionMenuItems(record);
    return Container(
      width: double.infinity,
      padding: EdgeInsets.only(
        left: theme.space.page,
        right: theme.space.page,
        top: theme.space.xs,
        bottom: theme.space.sm,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.colors.outlineVariant)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Wrap(
              spacing: theme.space.tight,
              runSpacing: theme.space.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: chips,
            ),
          ),
          if (menuItems.isNotEmpty) ...[
            SizedBox(width: theme.space.sm),
            moreMenu(items: menuItems, label: '更多讨论操作'),
          ],
        ],
      ),
    );
  }

  Widget _composer() {
    final theme = context.zhixin;
    final hasSources = AppScope.of(context).broughtSources.length > 0;
    final hasPhotos = _attachments.picked.isNotEmpty;
    return SafeArea(
      top: false,
      child: _DiscussionComposerFrame(
        margin: theme.space.pageInsets(
          top: theme.space.xs,
          bottom: theme.space.sm,
        ),
        padding: EdgeInsets.all(theme.space.sm),
        child: Column(
          children: [
            ExpandReveal(
              visible: hasSources,
              child: Padding(
                padding: EdgeInsets.only(bottom: theme.space.tight),
                child: Row(
                  children: [
                    Icon(
                      FLucideIcons.listChecks,
                      size: 16,
                      color: context.zhixin.colors.primary,
                    ),
                    SizedBox(width: theme.space.xs),
                    Expanded(
                      child: Text(
                        '已加入 '
                        '${AppScope.of(context).broughtSources.length} 条来源，'
                        '发送后清除。',
                        style: context.zhixin.text.bodySmall,
                      ),
                    ),
                    forui.FButton(
                      variant: forui.FButtonVariant.ghost,
                      mainAxisSize: MainAxisSize.min,
                      onPress: () => _update(
                        () => AppScope.of(context).broughtSources.clear(),
                      ),
                      child: const Text('不带入'),
                    ),
                  ],
                ),
              ),
            ),
            ExpandReveal(
              visible: hasPhotos,
              child: Padding(
                padding: EdgeInsets.only(bottom: theme.space.tight),
                child: CapturePhotoStrip(
                  photos: _attachments.picked,
                  onRemove: _attachments.removeAt,
                ),
              ),
            ),
            Row(
              children: [
                ZhixinIconButton(
                  tooltip: '添加图片',
                  variant: forui.FButtonVariant.secondary,
                  onPressed: _reply.sending || _attachments.picking
                      ? null
                      : () => _attachments.choose(context),
                  icon: FLucideIcons.imagePlus,
                ),
                SizedBox(width: theme.space.sm),
                Expanded(
                  child: forui.FTextField(
                    control: .managed(controller: _input),
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.newline,
                    hint: _record?.open == false
                        ? '这条讨论已结束，发消息会重新打开'
                        : '输入问题或添加图片',
                    style: .delta(
                      border: .delta([.all(InputBorder.none)]),
                      color: .delta([.all(Colors.transparent)]),
                    ),
                    suffixBuilder: (_, style, _) => VoiceInputButton(
                      controller: _input,
                      iconSize: 20,
                      style: style.clearButtonStyle,
                    ),
                  ),
                ),
                SizedBox(width: theme.space.sm),
                ZhixinIconButton(
                  tooltip: _reply.sending ? '停止生成' : '发送',
                  variant: forui.FButtonVariant.primary,
                  size: forui.FButtonSizeVariant.lg,
                  iconSize: _reply.sending ? 18 : 22,
                  onPressed: _reply.sending ? _stop : _send,
                  icon: _reply.sending
                      ? FLucideIcons.square
                      : FLucideIcons.arrowUp,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 讨论输入区外框：与首页输入区一致，聚焦时只插值描边色，不改布局。
class _DiscussionComposerFrame extends StatefulWidget {
  const _DiscussionComposerFrame({
    required this.margin,
    required this.padding,
    required this.child,
  });

  final EdgeInsetsGeometry margin;
  final EdgeInsetsGeometry padding;
  final Widget child;

  @override
  State<_DiscussionComposerFrame> createState() =>
      _DiscussionComposerFrameState();
}

class _DiscussionComposerFrameState extends State<_DiscussionComposerFrame> {
  bool _focused = false;

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (value) => setState(() => _focused = value),
      child: AnimatedContainer(
        duration: context.motionOf(theme.motion.fast),
        curve: theme.motion.move,
        margin: widget.margin,
        padding: widget.padding,
        decoration: BoxDecoration(
          color: theme.colors.card,
          border: Border.all(
            color: _focused
                ? theme.colors.primary
                : theme.colors.outlineVariant,
          ),
          borderRadius: theme.radius.feature,
        ),
        child: widget.child,
      ),
    );
  }
}

/// 讨论页的时间线取数：消息、流式回答、记忆、建议、回执与说明都从当前状态读。
class _DiscussionTimeline extends BuddyTimelineAdapter {
  _DiscussionTimeline(this._state);

  final DiscussionChatState _state;

  @override
  List<BuddyTimelineEntry> get entries {
    final state = _state;
    return [
      for (var index = 0; index < state._messages.length; index++)
        BuddyMessageEntry(
          message: state._messages[index],
          footer: state._localFooter(index),
        ),
      if (state._reply.streaming) BuddyStreamingEntry(state._reply.text),
      for (final item in state._memoryItems) BuddyMemoryEntry(item),
      for (final suggestion in state._pending) BuddySuggestionEntry(suggestion),
      if (state._changes.isNotEmpty) BuddyChangesEntry(state._changes),
      if (state._failure != null)
        BuddyNoticeEntry(
          message: state._failure!,
          failed: true,
          actions: [
            // 读取失败时就地给重试入口，不再另弹一条同样的 toast。
            if (state._readFailed && !state._reply.streaming)
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                size: forui.FButtonSizeVariant.sm,
                mainAxisSize: MainAxisSize.min,
                onPress: state._retryRead,
                prefix: const Icon(FLucideIcons.refreshCw),
                child: const Text('重试'),
              ),
            if (state._retryableNotice && !state._reply.streaming)
              forui.FButton(
                variant: forui.FButtonVariant.ghost,
                mainAxisSize: MainAxisSize.min,
                onPress: state._reply.retrying ? null : state._retry,
                prefix: const Icon(FLucideIcons.refreshCw),
                child: const Text('重试这次回答'),
              ),
          ],
        ),
      if (state._result != null)
        BuddyNoticeEntry(message: state._result!, failed: false),
    ];
  }

  @override
  Widget? get emptyState => Center(
    child: EmptyState(
      icon: FLucideIcons.messageCircle,
      // 空讨论的标题写成一个动作，读者进来就知道下一步做什么。
      title: '从一个问题开始',
      description: _state.widget.emptyHint,
    ),
  );

  @override
  bool get scrollable => true;

  @override
  bool get hasOlder => _state._hasOlderMessages;

  @override
  bool get loadingOlder => _state._loadingOlder;

  @override
  Future<void> loadOlder() => _state._loadOlder();

  @override
  ScrollController get controller => _state._scroll;

  @override
  String imagePath(String stored) => _state._imagePath(stored);

  @override
  bool isHighlighted(String messageId) =>
      _state._highlightedMessageId == messageId;

  @override
  Key? messageKey(String messageId) => _state._highlightedMessageId == messageId
      ? _state._messageKey(messageId)
      : null;

  @override
  bool get revealAll => _state._search.open;

  @override
  void openCitation(Citation citation) {
    openMaterial(
      _state.context,
      citation.materialId,
      pageFrom: citation.pageNo,
      pageTo: citation.pageNo,
      stepTitle: '引用原文',
    );
  }

  @override
  void acceptMemory(MemoryItemView item) => _state._acceptMemory(item);

  @override
  void dismissMemory(MemoryItemView item) => _state._dismissMemory(item);

  @override
  void undoMemory(MemoryItemView item) => _state._undoMemory(item);

  @override
  void acceptSuggestion(PendingSuggestion suggestion, {bool start = false}) =>
      _state._accept(suggestion, start: start);

  @override
  void dismissSuggestion(PendingSuggestion suggestion) =>
      _state._dismiss(suggestion);

  @override
  void undoChange(AppliedChange change) => _state._undoChange(change);
}
