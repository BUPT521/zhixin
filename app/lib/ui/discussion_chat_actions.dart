part of 'discussion_chat.dart';

extension _DiscussionChatActions on DiscussionChatState {
  Future<void> _loadOlder() async {
    final id = _conversationId;
    final messages = _messages;
    if (id == null ||
        _search.open ||
        _loadingOlder ||
        !_hasOlderMessages ||
        messages.isEmpty) {
      return;
    }
    final beforeId = messages.first.id;
    final oldOffset = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    _update(() => _loadingOlder = true);
    try {
      final page = await AppScope.of(context).chat.discussion
          .historyPage(id, beforeMessageId: beforeId);
      if (!mounted) return;
      // 更早读到的几页作为整屏读法的输入交给订阅：消息接在最近一页之前，
      // 建议、记忆卡片与回执也随之重算，不再由页面另读一遍。
      _update(() {
        _olderMessages = [...page.messages, ..._olderMessages];
        _loadingOlder = false;
        _stream = _createStream();
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scroll.hasClients) return;
        _scroll.jumpTo(
          oldOffset.clamp(0.0, _scroll.position.maxScrollExtent).toDouble(),
        );
      });
    } catch (error, stack) {
      if (mounted) {
        _update(() {
          _loadingOlder = false;
          _failure = describeFailure(
            context,
            error,
            stack,
            action: '读取较早讨论',
            kind: 'discussion_read_older',
            kept: '已经看到的消息保持不变',
            next: '可以再点一次读取较早讨论',
          );
          _result = null;
        });
      }
    }
  }

  /// 用户消息已经落库：先放进页面，订阅回填之后按编号去重。
  void _showUserMessage(ChatMessage message) {
    if (!mounted || _messages.any((item) => item.id == message.id)) return;
    _update(() {
      _reply.resume();
      _draftMessages = [..._draftMessages, message];
    });
    // 发送后直接贴到底部，第一段正文出现时不用等滚动动画。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.jumpTo(0);
    });
  }

  /// 一次回答写回后的收尾：把这次的两条消息交给页面，并说明回答的状态。
  ///
  /// 记忆卡片、建议与回执不在收尾时另读一遍，订阅在写入之后会把这些一并
  /// 重读并回填（ADR-0014）；这里只处理发送流程自己的按钮与提示。
  void _settleReply(
    List<ChatMessage> messages,
    String? notice, {
    List<MemorySkip> skipped = const [],
  }) {
    final followReply = _isNearBottom;
    _reply.settle();
    _update(() {
      _draftMessages = messages;
      _failure = null;
      _result = mergeAnswerNotice(notice, skipped);
      _retryableNotice = false;
    });
    if (followReply) _jumpToEnd();
  }

  /// 发送与重答共用的开头：建取消信号、清空流式正文并进入生成状态。
  ///
  /// 重答与首次发送原先各写一遍这两步，改其中一处时另一处仍按旧写法复位；
  /// 现在只在 [retrying] 上区分要复位哪个按钮。
  LlmCancelToken _beginReply({required bool retrying}) {
    late final LlmCancelToken cancel;
    _update(() {
      cancel = _reply.begin(
        retrying: retrying,
        afterMessageId: _messages.lastOrNull?.id ?? '',
      );
      _failure = null;
      _result = null;
      _retryableNotice = false;
    });
    return cancel;
  }

  /// 一次回答没有写回时统一收起生成状态，并说明原因。
  ///
  /// 发送失败时 [fallbackConversationId] 是已经落库的那条记录：留住编号，
  /// 重试只补回答；[retryable] 为假时不显示重试入口，因为原问题也没有保存。
  void _failReply(
    String reason, {
    String? fallbackConversationId,
    bool retryable = true,
  }) {
    if (!mounted) return;
    _reply.fail();
    _update(() {
      if (fallbackConversationId != null && _conversationId == null) {
        _conversationId = fallbackConversationId;
        _stream = _createStream();
      }
      _failure = reason;
      _result = null;
      _retryableNotice = retryable;
    });
  }

  /// 一次回答结束后复位生成状态；取消信号与生成活动只清理这一次的。
  void _endReply(
    LlmCancelToken cancel, {
    required bool retrying,
    String? activityId,
  }) {
    if (activityId != null) DiscussionActivity.end(activityId);
    _reply.end(cancel, retrying: retrying);
    if (!mounted) return;
    _update(() {});
  }

  Future<void> _send() async {
    if (_reply.sending) return;
    final text = _input.text.trim();
    final submittedDraft = _input.text;
    if (text.isEmpty && _attachments.picked.isEmpty) return;
    final cancel = _beginReply(retrying: false);
    String? generatingId;
    void handleUserMessage(ChatMessage message) {
      generatingId = message.conversationId;
      DiscussionActivity.begin(generatingId!);
      _showUserMessage(message);
      // 消息已经写进记录：首页可以清掉带进来的草稿，返回时不会重复。
      widget.onSubmitted?.call();
    }

    final picks = _attachments.picked;
    AppScopeState? scope;
    var paths = const <String>[];
    var sent = false;
    try {
      scope = AppScope.of(context);
      paths = await _persistPicked(scope);
      // 从查找结果带入的来源只用于这一次回答，回答保存后即清空。
      final brought = scope.broughtSources.identities;
      final result = await scope.chat.discussion.reply(
        conversationId: _conversationId,
        text: text,
        imagePaths: paths,
        broughtIdentities: brought,
        onUserMessage: handleUserMessage,
        onPartial: _reply.showPartial,
        cancelToken: cancel,
      );
      sent = true;
      scope.broughtSources.clear();
      final id = result.userMessage.conversationId;
      if (!mounted) return;
      if (_input.text == submittedDraft) _input.clear();
      _update(() {
        _conversationId = id;
        _attachments.clear();
        _stream ??= _createStream();
      });
      // 两条消息先交给页面即时显示；记录、建议与卡片由订阅回填。
      _settleReply(
        [result.userMessage, result.assistantMessage],
        _visibleAnswerNotice(result.outcome),
        skipped: result.skipped,
      );
      // 消息已经写进库，缓存里的取图副本可以删了；发送失败时保留，用户可以再发一次。
      await deleteTemporaryCaptures(picks);
    } catch (error, stack) {
      if (!sent && scope != null && paths.isNotEmpty) {
        await discardCapturedImages(scope, paths);
      }
      if (!mounted) return;
      final saved = generatingId != null;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '发送这条消息',
        kind: 'discussion_send',
        kept: saved ? '问题已经保存在这条讨论里' : '输入的文字和图片还在页面上',
        next: saved ? '可以点下方「重试这次回答」' : '可以再试一次',
      );
      _failReply(
        message,
        fallbackConversationId: generatingId,
        retryable: saved,
      );
    } finally {
      _endReply(cancel, retrying: false, activityId: generatingId);
    }
  }

  /// 停止本次生成；服务会把已经显示的部分保存为回答。
  void _stop() {
    _reply.stop();
  }

  Future<List<String>> _persistPicked(AppScopeState scope) async {
    final picks = _attachments.picked;
    if (picks.isEmpty) return const [];
    final paths = await _attachments.persist(scope);
    if (paths.length < picks.length && mounted) {
      _showResult('图片保存失败，本次已改为发送文字。');
    }
    return paths;
  }

  /// 从这条讨论开始作答：以当时最后一条用户消息为原题，作答挂在这条记录上。
  Future<void> _startAnswering() async {
    final id = _conversationId;
    if (id == null) return;
    _update(() {
      _failure = null;
      _result = null;
    });
    await _cards.startAnswering(context, id);
  }

  Future<void> _chooseGoal() async {
    final record = _record;
    if (record == null) return;
    final choice = await showGoalChoice(
      context,
      goals: _goals,
      initialGoalId: record.goalId,
      title: '选择目标',
      note: '目标为可选项；更改归属会保留已有记录。',
    );
    if (choice == null || !mounted) return;
    final service = AppScope.of(context).chat.discussion;
    try {
      await service.setGoal(record.id, choice.goalId);
    } catch (error, stack) {
      if (!mounted) return;
      _showFailure(
        describeFailure(
          context,
          error,
          stack,
          action: '修改这条讨论的目标',
          kind: 'discussion_goal',
          kept: '原来的归属没有改动',
          next: '可以重新选择一次',
        ),
      );
    }
  }

  Future<void> _chooseMaterial() async {
    final record = _record;
    if (record == null) return;
    final selection = await showMaterialPicker(
      context,
      initialMaterialId: record.materialId,
      initialPageNo: record.pageNo,
    );
    if (selection == null || !mounted) return;
    final service = AppScope.of(context).chat.discussion;
    try {
      await service.setMaterial(
        record.id,
        materialId: selection.materialId,
        pageNo: selection.pageNo,
      );
      if (!mounted) return;
      showToast(context, '已使用材料：${selection.label}');
    } catch (error, stack) {
      if (!mounted) return;
      _showFailure(
        describeFailure(
          context,
          error,
          stack,
          action: '关联材料',
          kind: 'discussion_material',
          kept: '原来的材料没有改动',
          next: '可以重新选择一次',
        ),
      );
    }
  }

  /// 从这条讨论开始系统学习：复用同一份材料与当前页作为起点。
  Future<void> _startStudyPlan() async {
    final record = _record;
    final materialId = record?.materialId;
    if (record == null || materialId == null) return;
    final scope = AppScope.of(context);
    final material = await scope.library.material.byId(materialId);
    if (!mounted) return;
    if (material == null) {
      _showFailure('未找到这份材料');
      return;
    }
    await showStudyPlanSetup(
      context,
      material: material,
      conversationId: record.id,
      initialPage: record.pageNo ?? 1,
    );
  }

  /// 接受一条下一步建议：归属由页面选，写入与说明交给卡片操作。
  Future<void> _accept(
    PendingSuggestion suggestion, {
    bool start = false,
  }) async {
    final id = _conversationId;
    if (id == null) return;
    final choice = await showGoalChoice(
      context,
      goals: _goals,
      initialGoalId: _record?.goalId,
      title: '选择目标',
      note: '可选择目标，也可保存为独立事项。',
    );
    if (choice == null || !mounted) return;
    await _cards.acceptSuggestion(
      context,
      conversationId: id,
      suggestion: suggestion,
      goalId: choice.goalId,
      start: start,
    );
  }

  Future<void> _dismiss(PendingSuggestion suggestion) async {
    final id = _conversationId;
    if (id == null) return;
    await _cards.dismissSuggestion(
      context,
      conversationId: id,
      suggestion: suggestion,
    );
  }

  Future<void> _undoChange(AppliedChange change) =>
      _cards.undoChange(context, change);

  /// 记忆卡片与撤销之后由订阅更新页面，公共流程里的这次重读不再发起。
  Future<void> _acceptMemory(MemoryItemView item) async {
    final id = _conversationId;
    if (id == null) return;
    await _cards.acceptMemory(context, conversationId: id, item: item);
  }

  Future<void> _dismissMemory(MemoryItemView item) async {
    final id = _conversationId;
    if (id == null) return;
    await _cards.dismissMemory(context, conversationId: id, item: item);
  }

  Future<void> _undoMemory(MemoryItemView item) async {
    await _cards.undoMemory(context, item: item);
  }

  /// 只改记录状态，不离开页面；发消息会重新打开。
  Future<void> _end() async {
    final id = _conversationId;
    final record = _record;
    if (id == null || record == null || !record.open) return;
    final service = AppScope.of(context).chat.discussion;
    try {
      await service.end(id);
    } catch (error, stack) {
      if (!mounted) return;
      _showFailure(
        describeFailure(
          context,
          error,
          stack,
          action: '结束这条讨论',
          kind: 'discussion_end',
          kept: '讨论仍是进行中',
          next: '可以再试一次',
        ),
      );
    }
  }

  /// 回答卡片已经写着“本地规则”并在下面给出重新回答与模型设置入口，停止、
  /// 截断与生成中断也已经写在卡片标题上；这几种情况不再重复一条错误样式的
  /// 长说明，否则同一件事在屏幕上出现三遍。
  String? _visibleAnswerNotice(AnswerOutcome outcome) {
    const covered = {
      Notice.modelNotConfigured,
      Notice.modelConfigReadFailed,
      Notice.userStopped,
      Notice.answerTruncated,
      Notice.generationInterrupted,
    };
    if (outcome.notices.isNotEmpty && outcome.notices.every(covered.contains)) {
      return null;
    }
    return answerNoticeText(outcome);
  }

  Future<void> _openModelAccount() async {
    await openAccount(context);
    if (mounted) await _readConfigured();
  }

  /// 打开设置页并重新读取登录状态；返回后卡片上的入口随之切换。
  Future<void> _openModelSettings() async {
    final result = await openModelSettingsPage(
      context,
      kind: 'discussion_config_read',
      kept: '这条讨论没有改动',
    );
    if (!mounted) return;
    final failure = result.notice;
    if (failure != null) {
      _showFailure(failure);
      return;
    }
    final configured = result.configured;
    if (configured == null) return;
    _update(() => _configured = configured);
    showToast(
      context,
      configured ? '模型已就绪，可以重新回答上面这个问题。' : '登录之后才能使用模型，现在仍使用本地规则回答。',
    );
  }

  /// 用模型重答最后一个问题：不重复写用户消息，新回答追加在后面。
  Future<void> _retry() async {
    final id = _conversationId;
    if (id == null || _reply.sending || _reply.retrying) return;
    // 未登录时不必发请求：先给登录入口，回来之后再由按钮重新执行这一步。
    if (!_configured) {
      await _openModelAccount();
      return;
    }
    final cancel = _beginReply(retrying: true);
    DiscussionActivity.begin(id);
    try {
      final result = await AppScope.of(context).chat.discussion.reply(
        conversationId: id,
        repeatLast: true,
        onPartial: _reply.showPartial,
        cancelToken: cancel,
      );
      if (!mounted) return;
      // 新回答先按编号去重接在最后；订阅随后回填同一条消息时不会重复。
      _settleReply(
        [
          for (final message in _draftMessages)
            if (message.id != result.assistantMessage.id) message,
          result.assistantMessage,
        ],
        _visibleAnswerNotice(result.outcome),
        skipped: result.skipped,
      );
    } on LlmException catch (error) {
      final next = switch (error.failure) {
        LlmFailure.notConfigured => '登录知新服务之后再试',
        LlmFailure.auth => '请先登录，或者换一个服务端允许的模型名后再试',
        LlmFailure.contactUnverified => '先在账号页确认一种登录方式后再试',
        LlmFailure.quotaExhausted => switch (error.quotaReason) {
          QuotaExhaustedReason.account ||
          QuotaExhaustedReason.points => '可以在账号页购买积分之后继续，也可以等次日恢复',
          QuotaExhaustedReason.syncing => '积分余额正在同步，请稍后重试',
          QuotaExhaustedReason.instance || null => '额度已经用完，可以稍后再试',
        },
        _ => '可以点下方重试',
      };
      _failReply('重新回答失败（${error.shortText}）；原来的问题与回答没有改动，$next。');
    } catch (error, stack) {
      if (!mounted) return;
      _failReply(
        describeFailure(
          context,
          error,
          stack,
          action: '重新回答',
          kind: 'discussion_retry',
          kept: '原来的问题与回答没有改动',
          next: '可以点下方重试',
        ),
      );
    } finally {
      _endReply(cancel, retrying: true, activityId: id);
    }
  }

  Future<void> _showSource(ConversationRecord record) async {
    try {
      final pageNo = record.pageNo;
      final page = pageNo == null
          ? null
          : await AppScope.of(context).library.material
                .page(record.materialId!, pageNo);
      if (!mounted) return;
      await showZhixinSheet<void>(
        context: context,
        title: record.materialLabel,
        builder: (sheetContext) {
          final theme = sheetContext.zhixin;
          final content = page?.content ?? '';
          void openFull() {
            Navigator.of(sheetContext).pop();
            openMaterial(context, record.materialId!);
          }

          return SizedBox(
            height: MediaQuery.sizeOf(sheetContext).height * 0.6,
            child: SingleChildScrollView(
              padding: EdgeInsets.only(
                top: theme.space.sm,
                bottom: theme.space.lg,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (content.trim().isEmpty)
                    EmptyState(
                      icon: FLucideIcons.fileText,
                      title: '当前页暂无原文',
                      description: '补充原文后，可以在这里查看这一页。',
                      action: forui.FButton(
                        variant: forui.FButtonVariant.outline,
                        mainAxisSize: MainAxisSize.min,
                        onPress: openFull,
                        child: const Text('打开完整材料'),
                      ),
                    )
                  else ...[
                    SelectableText(content, style: theme.text.bodyLarge),
                    SizedBox(height: theme.space.lg),
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: forui.FButton(
                        variant: forui.FButtonVariant.outline,
                        mainAxisSize: MainAxisSize.min,
                        onPress: openFull,
                        child: const Text('打开完整材料'),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      );
    } catch (error, stack) {
      if (!mounted) return;
      final message = describeFailure(
        context,
        error,
        stack,
        action: '读取材料原文',
        kind: 'discussion_source_read',
        kept: '讨论记录没有改动',
        next: '可以再打开一次',
      );
      showToast(context, message);
    }
  }
}
