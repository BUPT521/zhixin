import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/evidence_id.dart';
import '../domain/models/question.dart';
import '../domain/models/time_values.dart' show ClockTime;
import '../domain/rules/content_identity.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_format.dart';
import '../domain/rules/time_policy.dart' show naturalDay;
import 'buddy_capabilities.dart';
import 'evidence_excerpt.dart';
import 'material_page_tool.dart';
import 'prompt_text.dart';
import 'search_sources_tool.dart';

/// 系统提示构造器：前段 `instructions` 保持可缓存稳定前缀，后段 `turn` 携带本轮上下文。
BuddyPrompt buildBuddyPrompt(
  BuddyContext context, {
  List<String>? attachedImageHashes,
}) {
  final text = PromptText.instance;
  final capabilities = BuddyCapabilities.of(context.mode);
  final discussion = context.mode == BuddyMode.chat;
  final planRequested = capabilities.planContext && context.openItems != null;
  final currentGoal = context.goal;
  final goals = uniqueById(
    context.goals,
    (goal) => goal.id,
  ).where((goal) => goal.id != currentGoal?.id);
  final materialHits = context.additionalMaterialHits;
  final attemptIds = <String>{};
  final persona = context.persona;

  final rules = <String>[
    text['system.rule.grounded'],
    switch (context.mode) {
      BuddyMode.chat => text['system.rule.answer_first'],
      BuddyMode.hint => text['system.rule.hint'],
      BuddyMode.explain => text['system.rule.explain'],
      BuddyMode.grade => text['system.rule.grade_mode'],
    },
    text['system.rule.ambiguity'],
    text['system.rule.evidence'],
    if (!capabilities.gradeAttempt) text['system.rule.no_grading'],
    text['system.rule.length'],
    text['system.rule.markdown'],
    text['system.rule.tools'],
    if (capabilities.memories) ...[
      text['system.rule.memories'],
      text['system.rule.memory_use'],
      text['system.rule.memory_scope'],
      text['system.rule.memory_conflict'],
    ],
    if (canReadMaterial(context))
      text.format('system.rule.read_material', {'tool': readMaterialPageTool}),
    if (canSearchSources(context))
      text.format('system.rule.search_sources', {'tool': searchSourcesTool}),
    if (capabilities.getAttempts && context.questionAttemptsLookup != null)
      text['system.rule.get_attempts'],
    if (capabilities.proposeQuestion) text['system.rule.propose_question'],
    text['system.rule.no_goal'],
    if (capabilities.citations) text['system.rule.citations'],
    if (persona != null) text['system.rule.persona'],
  ];

  final lines = <String>[
    text['system.intro'],
    text['system.rules_header'],
    for (var index = 0; index < rules.length; index++)
      '${index + 1}. ${rules[index]}',
    if (persona != null) ...[
      '',
      text.format('system.persona_header', {'name': persona.name}),
      persona.promptText,
    ],
    '',
    text.format('system.goal', {
      'title': currentGoal?.title ?? text['system.goal_none'],
      'due': currentGoal?.targetDate == null
          ? ''
          : text.format('system.goal_due', {'date': currentGoal!.targetDate!}),
    }),
  ];

  if (discussion && goals.isEmpty) {
    lines.add(text['system.goals_none']);
  } else if (discussion) {
    lines.add(text['system.goals_header']);
    for (final goal in goals) {
      lines.add(
        text.format('system.goal_line', {
          'title': goal.title,
          'due': goal.targetDate == null
              ? ''
              : text.format('system.goal_due', {'date': goal.targetDate!}),
        }),
      );
    }
  }

  if (discussion && context.availableTags.isNotEmpty) {
    lines.add(text['system.tags_header']);
    for (final tag in context.availableTags.toSet()) {
      lines.add(text.format('system.tag_line', {'name': tag}));
    }
  }

  final material = context.material;
  final page = context.materialPage;
  if (material != null && page != null) {
    lines
      ..add(
        text.format('system.material', {
          'id': material.id,
          'title': material.title,
          'position': material.position(page.pageNo),
          'label': page.label.isEmpty
              ? ''
              : text.format('system.label', {'label': page.label}),
        }),
      )
      ..add(text['system.material_content'])
      ..add(page.content);
  } else if (context.attachedMaterials.isEmpty) {
    lines.add(text['system.material_none']);
  }

  // 稳定前缀截止位置（ADR-0061）。
  final splitAt = lines.length;
  lines
    ..add('')
    ..add(
      planRequested
          ? text.format('system.plan_time', {'time': _localMinute(context.now)})
          : text.format('system.time', {'time': formatDateTime(context.now)}),
    );
  if (capabilities.proposeQuestion) {
    final images = context.visibleTurnImages(attachedImageHashes);
    if (images.isNotEmpty) {
      lines.add(
        text.format('system.turn_images', {
          'count': '${images.length}',
          'max_index': '${images.length - 1}',
        }),
      );
    }
    if (images.length < context.currentTurnImageHashes.length) {
      lines.add(text['system.omitted_images']);
    } else if (images.isEmpty && attachedImageHashes?.isNotEmpty == true) {
      lines.add(text['system.earlier_images']);
    }
  }

  for (final file in context.attachedMaterials) {
    lines.add(
      text.format('system.attached_material', {
        'id': file.id,
        'title': truncateCodePoints(file.title, 60, ellipsis: '…'),
        'count': '${file.effectiveTotalPages}',
      }),
    );
  }
  if (materialHits.isNotEmpty) {
    lines.add(text['system.material_hits']);
    for (final hit in materialHits) {
      lines.add(
        text.format('system.material_hit_line', {
          'id': hit.materialId,
          'title': hit.materialTitle,
          'position': hit.position,
          'label': hit.label.isEmpty
              ? ''
              : text.format('system.label', {'label': hit.label}),
          'snippet': hit.snippet,
        }),
      );
    }
  }

  if (context.relatedRecords.isNotEmpty) {
    lines.add(text['system.related_records']);
    for (final record in uniqueById(
      context.relatedRecords,
      (record) => (record.conversationId, record.messageId),
    )) {
      final source = [
        if (record.messageRole == MessageRole.user) '用户',
        if (record.messageRole == MessageRole.assistant) '搭子',
        if (record.createdAt case final at?) formatDateTime(at),
        if (record.messageId case final id?) EvidenceId.message(id).value,
      ];
      lines.add(
        text.format('system.related_line', {
          'title': record.title?.trim().isNotEmpty == true
              ? record.title!
              : text['system.untitled_record'],
          'source': source.isEmpty ? '' : '（${source.join('，')}）',
          'snippet': record.snippet,
        }),
      );
    }
  }

  if (context.evidence.isNotEmpty) {
    lines.add(text['system.evidence']);
    for (final hit in uniqueById(context.evidence, (hit) => hit.identity)) {
      lines.add(
        text.format('system.evidence_line', {
          'kind': hit.kind.label,
          'title': hit.title,
          'identity': hit.identity,
          'when': hit.createdAt == null
              ? ''
              : '，${formatDateTime(hit.createdAt!)}',
          'snippet': evidenceExcerpt(hit, hit.snippet),
        }),
      );
    }
  }

  if (context.question case final question?) {
    lines.add(
      text.format('system.question', {
        'id': question.id,
        'stem': question.displayStem,
        'mastery': QuestionMastery.rated.contains(question.mastery)
            ? text.format('system.question_mastery', {
                'label': question.mastery.label,
              })
            : '',
      }),
    );
    final questionTags = question.tagNames;
    if (questionTags.isNotEmpty) {
      lines.add(
        text.format('system.question_tags', {'tags': questionTags.join('、')}),
      );
    }
    if (question.referenceSolution.trim().isNotEmpty) {
      lines.add(
        text.format('system.question_solution', {
          'solution': question.referenceSolution.trim(),
        }),
      );
    }

    if (context.attempt case final attempt?) {
      attemptIds.add(attempt.id);
      // 编号对应去重后实际发出的图片。试卷和作答在同一张照片上时保留两种用途。
      final sentImages = attachedImageHashes ?? const <String>[];
      void describeImages(String key, List<String> hashes) {
        final positions = [
          for (final (index, hash) in sentImages.indexed)
            if (hashes.contains(hash)) index + 1,
        ];
        if (positions.isNotEmpty) {
          lines.add(text.format(key, {'positions': positions.join('、')}));
        }
      }

      describeImages('system.question_images', question.imageHashes);
      describeImages('system.attempt_images', attempt.imageHashes);
      final answerBody = attempt.fullAnswerText;
      lines.add(
        text.format('system.attempt', {
          'id': attempt.id,
          'status': attempt.submitted
              ? text['system.attempt_submitted']
              : text['system.attempt_unsubmitted'],
          'answer': answerBody.isEmpty
              ? ''
              : text.format('system.attempt_answer', {'value': answerBody}),
          'judgment': text.format('system.attempt_judgment', {
            'label': attempt.judgmentLabel,
          }),
          'help': attempt.usedHint ? text['system.attempt_help'] : '',
          'feedback': attempt.feedback.trim().isEmpty
              ? ''
              : text.format('system.attempt_feedback', {
                  'value': attempt.feedback.trim(),
                }),
        }),
      );
      if (context.mode == BuddyMode.hint && attempt.usedHint) {
        final hasWork =
            answerBody.isNotEmpty ||
            sentImages.any(attempt.imageHashes.contains);
        lines.add(
          text[hasWork ? 'system.hint_with_work' : 'system.hint_no_work'],
        );
      }
    }
  }

  lines.add(
    text.format('system.mode', {'label': text['mode.${context.mode.value}']}),
  );

  // 没读待办的轮次（`openItems` 为 null）不写这一段，避免把“没读”说成“没有”。
  if (planRequested) {
    lines.add(text['system.plan_items']);
    if (context.planWindow case final range?) {
      lines.add(
        text.format('system.plan_window', {
          'from': _localMinute(range.start),
          'until': _localMinute(range.endExclusive),
        }),
      );
    }
    final openItems = context.openItems!;
    if (openItems.isEmpty) {
      lines.add(text['system.plan_none']);
    } else {
      for (final item in uniqueById(openItems, (item) => item.id)) {
        lines.add(
          text.format('system.plan_line', {
            'title': item.title,
            'due': item.startAt == null
                ? ''
                : text.format('system.plan_start', {
                    'date': _planStart(item.startAt!),
                  }),
          }),
        );
      }
    }
  }

  final recent = context.recentAttempts
      .where(
        (entry) =>
            entry.attempt.submitted &&
            !entry.attempt.deleted &&
            !entry.question.deleted &&
            entry.attempt.questionId == entry.question.id &&
            (context.question == null ||
                entry.question.id == context.question!.id) &&
            attemptIds.add(entry.attempt.id),
      )
      .toList(growable: false);
  if (recent.isNotEmpty) {
    lines.add(text['system.recent_attempts']);
    for (final entry in recent) {
      final attempt = entry.attempt;
      lines.add(
        text.format('system.recent_line', {
          'when': '${formatDateTime(attempt.submittedAt!)} ',
          'stem': entry.question.displayStem,
          'judgment': attempt.judgmentLabel,
          'help': _helpCondition(entry),
          'feedback': attempt.feedback.trim().isEmpty
              ? ''
              : text.format('system.recent_feedback', {
                  'feedback': attempt.feedback.trim(),
                }),
        }),
      );
    }
  }

  lines.add(text['system.memories']);
  final memories = context.promptMemories.toList();
  if (memories.isEmpty) {
    lines.add(text['system.memory_none']);
  } else {
    var code = 0;
    for (final memory in memories) {
      final body = memory.content.trim();
      code += 1;
      final flags = memory.isPinned ? '常驻' : '普通';
      lines.add(
        text.format('system.memory_line', {
          'code': 'm$code',
          'flags': flags,
          'content': body,
          'valid': memory.validUntil == null
              ? ''
              : text.format('system.memory_valid', {
                  'date': formatDateTime(memory.validUntil!),
                }),
        }),
      );
    }
  }

  return BuddyPrompt(
    instructions: lines.sublist(0, splitAt).join('\n'),
    turn: lines.sublist(splitAt + 1).join('\n'),
  );
}

String buildBuddySystemPrompt(BuddyContext context) =>
    buildBuddyPrompt(context).text;

/// 仅选日期的待办以本地零点读回，不能凭空指定开始时刻或换算成另一日。
String _planStart(DateTime at) =>
    !at.isUtc && at == naturalDay(at) ? formatDate(at) : _localMinute(at);

String _localMinute(DateTime at) {
  final local = at.toLocal();
  return '${formatDate(local)} ${ClockTime(local.hour, local.minute).format()}';
}

/// 只描述本次作答在应用内收到的帮助，缺少记录时无法判断是否独立完成。
String _helpCondition(AttemptWithQuestion entry) {
  final text = PromptText.instance;
  final kinds = entry.helpKinds;
  if (kinds.isEmpty) {
    return entry.attempt.usedHint
        ? text['system.recent_help_unrecorded']
        : text['system.recent_help_none'];
  }
  final counts = <MessageHelpKind, int>{};
  for (final kind in kinds) {
    counts[kind] = (counts[kind] ?? 0) + 1;
  }
  final parts = [
    for (final kind in MessageHelpKind.values)
      if (counts[kind] case final count?) '${kind.label} $count 次',
  ];
  return text.format('system.recent_help_used', {'kinds': parts.join('、')});
}

class BuddyPrompt {
  const BuddyPrompt({required this.instructions, required this.turn});

  final String instructions;
  final String turn;

  String get text => turn.isEmpty ? instructions : '$instructions\n\n$turn';
}
