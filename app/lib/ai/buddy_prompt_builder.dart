import '../domain/models/buddy_protocol.dart';
import '../domain/models/memory.dart';
import '../domain/models/question.dart';
import '../domain/rules/content_identity.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_format.dart';
import 'buddy_capabilities.dart';
import 'material_page_tool.dart';
import 'prompt_text.dart';
import 'search_sources_tool.dart';

/// 系统提示构造器：前段 `instructions` 保持可缓存稳定前缀，后段 `turn` 携带本轮上下文。
BuddyPrompt buildBuddyPrompt(BuddyContext context) {
  final text = PromptText.instance;
  final capabilities = BuddyCapabilities.of(context.mode);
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
    text['system.rule.answer_first'],
    if (capabilities.gradeAttempt)
      text['system.rule.grade_mode']
    else
      text['system.rule.no_grading'],
    if (context.hideSpoilers) text['system.rule.review_guard'],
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
    if (capabilities.getAttempts) text['system.rule.get_attempts'],
    if (capabilities.proposeQuestion) text['system.rule.propose_question'],
    if (capabilities.nextSteps) text['system.rule.next_steps'],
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
      truncateCodePoints(persona.text, personaTextLimit),
    ],
    '',
    text.format('system.goal', {
      'title': currentGoal?.title ?? text['system.goal_none'],
      'due': currentGoal?.targetDate == null
          ? ''
          : text.format('system.goal_due', {'date': currentGoal!.targetDate!}),
    }),
  ];

  if (goals.isEmpty) {
    lines.add(text['system.goals_none']);
  } else {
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

  if (context.availableTags.isNotEmpty) {
    lines.add(text['system.tags_header']);
    for (final tag in uniqueById(context.availableTags, (t) => t.id)) {
      lines.add(text.format('system.tag_line', {'name': tag.name}));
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
  } else {
    lines.add(text['system.material_none']);
  }

  // 稳定前缀截止位置（ADR-0061）。
  final splitAt = lines.length;
  lines
    ..add('')
    ..add(text.format('system.time', {'time': formatDateTime(context.now)}));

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
      (record) => record.conversationId,
    )) {
      lines.add(
        text.format('system.related_line', {
          'title': record.title ?? text['system.untitled_record'],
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
          'snippet': hit.snippet,
        }),
      );
    }
  }

  if (context.question case final question?) {
    lines.add(
      text.format('system.question', {
        'id': question.id,
        'stem': question.displayStem,
        'mastery': question.mastery.label,
      }),
    );
    if (question.tags.isNotEmpty) {
      lines.add(
        text.format('system.question_tags', {
          'tags': question.tags.map((t) => t.name).join('、'),
        }),
      );
    }
    if (context.hideSpoilers) {
      lines.add(text['system.review_spoiler_hidden']);
    } else if (question.referenceSolution.trim().isNotEmpty) {
      lines.add(
        text.format('system.question_solution', {
          'solution': question.referenceSolution.trim(),
        }),
      );
    }

    if (context.attempt case final attempt?) {
      attemptIds.add(attempt.id);
      final answerBody = attempt.submitted
          ? attempt.answerText.trim()
          : attempt.draftText.trim();
      lines.add(
        text.format('system.attempt', {
          'id': attempt.id,
          'status': attempt.submitted
              ? text['system.attempt_submitted']
              : text['system.attempt_unsubmitted'],
          'answer': answerBody.isEmpty
              ? ''
              : text.format('system.attempt_answer', {'value': answerBody}),
          'solution': attempt.solutionNote.trim().isEmpty
              ? ''
              : text.format('system.attempt_solution', {
                  'value': attempt.solutionNote.trim(),
                }),
          'hint': attempt.hintUsed
              ? text.format('system.attempt_hint', {
                  'level': '${attempt.maxHintLevel}',
                })
              : '',
          'judgment': text.format('system.attempt_judgment', {
            'label': attempt.judgmentLabel,
          }),
          'feedback': attempt.feedback.trim().isEmpty
              ? ''
              : text.format('system.attempt_feedback', {
                  'value': attempt.feedback.trim(),
                }),
        }),
      );
    }
  }

  lines.add(
    text.format('system.mode', {'label': text['mode.${context.mode.value}']}),
  );

  if (capabilities.planContext) {
    lines.add(text['system.plan_items']);
    if (context.openItems.isEmpty) {
      lines.add(text['system.plan_none']);
    } else {
      for (final item in uniqueById(context.openItems, (item) => item.id)) {
        lines.add(
          text.format('system.plan_line', {
            'id': item.id,
            'title': item.title,
            'note': item.note.trim().isEmpty
                ? ''
                : text.format('system.plan_note', {'note': item.note.trim()}),
            'due': item.dueAt == null
                ? ''
                : text.format('system.plan_due', {
                    'date': formatDateTime(item.dueAt!),
                  }),
            'priority': switch (item.priority) {
              2 => text.format('system.plan_priority', {
                'label': text['system.plan_priority_high'],
              }),
              1 => text.format('system.plan_priority', {
                'label': text['system.plan_priority_normal'],
              }),
              _ => '',
            },
            'minutes': item.estimatedMinutes == null
                ? ''
                : text.format('system.plan_minutes', {
                    'minutes': '${item.estimatedMinutes}',
                  }),
          }),
        );
      }
    }
  }

  final recent = context.hideSpoilers
      ? const <AttemptWithQuestion>[]
      : context.recentAttempts
            .where((entry) => attemptIds.add(entry.attempt.id))
            .toList(growable: false);
  if (recent.isNotEmpty) {
    lines.add(text['system.recent_attempts']);
    for (final entry in recent) {
      final attempt = entry.attempt;
      lines.add(
        text.format('system.recent_line', {
          'stem': entry.question.displayStem,
          'judgment': attempt.judgmentLabel,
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
  if (context.memories.isEmpty) {
    lines.add(text['system.memory_none']);
  } else {
    var code = 0;
    var remaining = memoryPromptBudgetChars;
    for (final memory in uniqueById(context.memories, (memory) => memory.id)) {
      final body = memory.content.trim();
      if (body.isEmpty) continue;
      final length = body.runes.length;
      if (length > remaining) break;
      remaining -= length;
      code += 1;
      final flags = [if (memory.isPinned) '常驻', memory.scopeLabel].join('·');
      lines.add(
        text.format('system.memory_line', {
          'code': 'm$code',
          'flags': flags,
          'content': body,
          'valid': memory.validUntil == null
              ? ''
              : text.format('system.memory_valid', {
                  'date': formatDate(memory.validUntil!),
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

class BuddyPrompt {
  const BuddyPrompt({required this.instructions, required this.turn});

  final String instructions;
  final String turn;

  String get text => turn.isEmpty ? instructions : '$instructions\n\n$turn';
}
