import '../domain/models/buddy_protocol.dart';
import '../domain/models/evidence.dart';
import '../domain/models/memory.dart';
import '../domain/models/question.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_format.dart';
import 'agent_read_budget.dart';
import 'agent_tools.dart';
import 'buddy_capabilities.dart';
import 'llm_client.dart';
import 'material_page_tool.dart';
import 'prompt_text.dart';
import 'search_sources_tool.dart';

/// 1.0.0 精简后的 8 个扁平业务 JSON Schema 工具（ADR-0123 / ADR-0124）：
/// 1. `search_sources` (search_sources_tool.dart)
/// 2. `read_material_page` (material_page_tool.dart)
/// 3. `get_attempts`
/// 4. `propose_question`
/// 5. `grade_attempt`
/// 6. `propose_citations`
/// 7. `propose_next_steps`
/// 8. `manage_memory`
const String getAttemptsTool = 'get_attempts';
const String proposeQuestionTool = 'propose_question';
const String gradeAttemptTool = 'grade_attempt';
const String proposeCitationsTool = 'propose_citations';
const String proposeNextStepsTool = 'propose_next_steps';
const String manageMemoryTool = 'manage_memory';

/// 本轮主动读取记忆的字数预算。
const int memoryReadBudgetChars = 4000;

/// 每轮独立暂存提案；只有回答成功完成时，应用层才取出并展示或写入。
class BuddyTurnTools {
  BuddyTurnTools(BuddyContext context, {String userMessage = ''})
    : _context = context {
    for (final memory in context.promptMemories) {
      _remember(memory);
    }
    final capabilities = BuddyCapabilities.of(context.mode);
    final budget = AgentReadBudget();
    final pages = {
      for (final hit in context.additionalMaterialHits) hit.pageKey: hit,
    };
    registry = AgentToolSet([
      if (canSearchSources(context))
        searchSourcesReader(
          context.sourceSearch!,
          budget: budget,
          providedSources: _providedSources,
          pages: pages,
        ),
      if (canReadMaterial(context))
        materialPageReader(pages, readBudget: budget),
      if (capabilities.getAttempts && context.questionAttemptsLookup != null)
        _getAttempts(),
      if (capabilities.proposeQuestion) _proposeQuestion(),
      if (capabilities.gradeAttempt && context.attempt != null) _gradeAttempt(),
      if (capabilities.citations) _proposeCitations(_citations),
      if (capabilities.nextSteps) _proposeNextSteps(_nextSteps),
      if (capabilities.memories) _manageMemory(),
    ]);
  }

  late final AgentToolSet registry;

  final BuddyContext _context;
  final _memories = _Proposals<MemoryDraft>(5, (draft) => draft.contentId);
  final _nextSteps = _Proposals<NextStepDraft>(3, (draft) => draft.contentId);
  final _citations = _Proposals<CitationDraft>(5, (draft) => draft.contentId);
  final _questionProposals = _Proposals<QuestionProposalDraft>(
    3,
    (draft) => draft.contentId,
  );
  final _providedSources = <CitationSource>[];
  GradeAttemptDraft? _gradeResult;

  final _seenMemories = <String, Memory>{};
  final _memoryCodes = <String, String>{};
  final _memoryReadBudget = AgentReadBudget(memoryReadBudgetChars);

  Memory _remember(Memory memory) {
    final known = _seenMemories[memory.id];
    if (known != null) return known;
    _seenMemories[memory.id] = memory;
    _memoryCodes[memory.id] = 'm${_memoryCodes.length + 1}';
    return memory;
  }

  Memory? _memoryOf(String reference) {
    final id = reference.trim();
    if (id.isEmpty) return null;
    for (final entry in _memoryCodes.entries) {
      if (entry.value == id) return _seenMemories[entry.key];
    }
    return _seenMemories[id];
  }

  AgentTool _getAttempts() => AgentTool(
    schema: _getAttemptsSchema,
    continuesAfterText: true,
    execute: (args, _) async {
      final lookup = _context.questionAttemptsLookup;
      if (lookup == null) {
        return const AgentToolResult.unchanged('本轮未开放作答历史查询');
      }
      final questionId = (args['question_id'] as String).trim();
      if (_context.hideSpoilers && questionId == _context.question?.id) {
        return const AgentToolResult.unchanged('当前处于复习防剧透模式，提交前隐藏这道题的历史作答');
      }
      final limit = (args['limit'] as int? ?? 5).clamp(1, 10);
      final list = await lookup(questionId, limit: limit);
      if (list.isEmpty) {
        return const AgentToolResult.unchanged('这道题暂无已提交作答');
      }
      return AgentToolResult({
        'question_id': questionId,
        'attempts': [
          for (final a in list)
            {
              'attempt_id': a.id,
              'submitted_at': a.submittedAt == null
                  ? null
                  : formatDateTime(a.submittedAt!),
              'judgment': a.judgmentLabel,
              'max_hint_level': a.maxHintLevel,
              if (a.answerText.trim().isNotEmpty) 'answer': a.answerText.trim(),
              if (a.feedback.trim().isNotEmpty) 'feedback': a.feedback.trim(),
            },
        ],
      });
    },
  );

  AgentTool _proposeQuestion() => AgentTool(
    schema: _proposeQuestionSchema,
    continuesAfterText: false,
    execute: (args, _) {
      final stem = (args['stem'] as String).trim();
      if (stem.isEmpty) {
        return const AgentToolResult.invalid('stem 不能为空');
      }
      final tags = <String>[
        if (args['suggested_tags'] case final List raw)
          for (final item in raw)
            if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
      return _questionProposals.addAll([
        QuestionProposalDraft(
          stem: stem,
          referenceSolution: _optionalText(args, 'reference_solution') ?? '',
          suggestedTags: tags,
          materialId:
              _optionalText(args, 'material_id') ?? _context.material?.id,
          pageNo: args['page_no'] as int? ?? _context.materialPage?.pageNo,
        ),
      ]);
    },
  );

  AgentTool _gradeAttempt() => AgentTool(
    schema: _gradeAttemptSchema,
    continuesAfterText: false,
    execute: (args, _) {
      if (_gradeResult != null) return _alreadyStaged;
      final currentAttempt = _context.attempt;
      final attemptId =
          _optionalText(args, 'attempt_id') ?? currentAttempt?.id ?? '';
      if (attemptId.isEmpty) {
        return const AgentToolResult.invalid('缺少可批改的作答编号');
      }
      final result = AttemptModelResult.fromValue(
        args['model_result'] as String?,
      );
      if (result == AttemptModelResult.unknown) {
        return const AgentToolResult.invalid(
          'model_result 必须为 correct、partial、wrong 或 uncertain',
        );
      }
      final masteryRaw = _optionalText(args, 'suggested_mastery');
      final mastery = masteryRaw == null
          ? null
          : QuestionMastery.fromValue(masteryRaw);
      final tags = <String>[
        if (args['suggested_tags'] case final List raw)
          for (final item in raw)
            if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
      _gradeResult = GradeAttemptDraft(
        attemptId: attemptId,
        modelResult: result,
        modelBasis: _optionalText(args, 'model_basis') ?? '',
        firstErrorPoint: _optionalText(args, 'first_error_point'),
        feedback: _optionalText(args, 'feedback') ?? '',
        suggestedMastery: mastery == QuestionMastery.unknown ? null : mastery,
        suggestedTags: tags,
      );
      return _staged;
    },
  );

  /// 统一记忆工具 `manage_memory`：支持 `search`、`add`、`update`、`delete`。
  ///
  /// `action='search'` 或 `add` 返回相似候选时置 `continuesTurn: true`，其余
  /// 提案直接暂存并在已有正文时允许同轮结束。
  AgentTool _manageMemory() => AgentTool(
    schema: _manageMemorySchema,
    continuesAfterText: false,
    execute: (args, _) async {
      final action = (args['action'] as String).trim();
      switch (action) {
        case 'search':
          return _execMemorySearch(args);
        case 'add':
          return _execMemoryAdd(args);
        case 'update':
          return _execMemoryUpdate(args);
        case 'delete':
          return _execMemoryDelete(args);
        default:
          return const AgentToolResult.invalid(
            'action 应为 search、add、update 或 delete',
          );
      }
    },
  );

  Future<AgentToolResult> _execMemorySearch(ToolArguments args) async {
    final reference = _optionalText(args, 'memory_id') ?? '';
    if (reference.isNotEmpty) {
      final memory = _memoryOf(reference) ?? await _lookup(reference);
      if (memory == null || !memory.isValidAt(_context.now)) {
        return const AgentToolResult.error('memory_not_found', '没有找到这条记忆');
      }
      if (_seenMemories.containsKey(memory.id)) {
        return AgentToolResult.unchanged({
          'results': [_memoryResult(memory)],
          'budget_left': _memoryReadBudget.remaining,
          'note': '这条记忆本轮已经读过，请直接使用之前的结果',
        }, continuesTurn: true);
      }
      if (!_memoryReadBudget.take(memory.content.runes.length)) {
        return _readLimit;
      }
      _remember(memory);
      _context.onMemoryRead?.call(memory);
      return AgentToolResult({
        'results': [_memoryResult(memory)],
        'budget_left': _memoryReadBudget.remaining,
      }, continuesTurn: true);
    }
    final query = _optionalText(args, 'query') ?? '';
    if (query.isEmpty) {
      return const AgentToolResult.invalid('search 需要提供 query 或 memory_id');
    }
    if (_memoryReadBudget.exhausted) return _readLimit;
    final search = _context.memorySearch;
    if (search == null) {
      return const AgentToolResult.unchanged(
        '本轮没有可读的记忆，请根据已有内容回答',
        continuesTurn: true,
      );
    }
    final found = await search(query, 5);
    if (found.isEmpty) {
      return const AgentToolResult.unchanged('没有找到相关的记忆', continuesTurn: true);
    }
    final results = <Map<String, Object?>>[];
    var cut = false;
    var repeated = 0;
    for (final memory in found) {
      if (_seenMemories.containsKey(memory.id)) {
        repeated++;
        continue;
      }
      final text = memory.content;
      if (!_memoryReadBudget.take(text.runes.length)) {
        cut = true;
        break;
      }
      _remember(memory);
      _context.onMemoryRead?.call(memory);
      results.add(_memoryResult(memory));
    }
    if (results.isEmpty) {
      if (cut) return _readLimit;
      if (repeated > 0) {
        return const AgentToolResult.unchanged(
          '这组记忆本轮已经读过，请直接使用之前的结果；需要新内容请换用其他查询',
          continuesTurn: true,
        );
      }
      return _readLimit;
    }
    return AgentToolResult({
      'results': results,
      'budget_left': _memoryReadBudget.remaining,
      if (cut) 'note': '读取预算已经用完，还有结果没有读出；可以缩小查询再读。',
    }, continuesTurn: true);
  }

  Future<AgentToolResult> _execMemoryAdd(ToolArguments args) async {
    final content = _optionalText(args, 'content') ?? '';
    if (content.isEmpty) {
      return const AgentToolResult.invalid('add 需要非空 content');
    }
    final expiry = _validUntil(args);
    if (expiry.problem != null) {
      return AgentToolResult.invalid(expiry.problem!);
    }
    final candidates = await _similarMemories(content);
    if (candidates.isNotEmpty) {
      // 候选正文同样交给模型，占用同一份读取预算；只为真正返回的条目编号，
      // 避免预算截断之后编号跳号。
      final shown = <Map<String, Object?>>[];
      var cut = false;
      for (final memory in candidates) {
        if (!_memoryReadBudget.take(memory.content.runes.length)) {
          cut = true;
          break;
        }
        _remember(memory);
        _context.onMemoryRead?.call(memory);
        shown.add({'id': _memoryCodes[memory.id], 'content': memory.content});
      }
      if (shown.isEmpty) return _readLimit;
      return AgentToolResult({
        'saved': false,
        'candidates': shown,
        'hint': '这些可能是同一件事：同一件事请用 action="update" 合并；确实是新的，再调一次 add。',
        'budget_left': _memoryReadBudget.remaining,
        if (cut) 'note': '读取预算已经用完，还有候选没有读出；可以缩小范围再试。',
      }, continuesTurn: true);
    }
    final isPinned = args['is_pinned'] == true;
    final source = args['source'] == MemorySource.user.value
        ? MemorySource.user
        : MemorySource.inferred;
    return _memories.addAll([
      MemoryDraft(
        content: content,
        isPinned: isPinned,
        validUntil: expiry.at,
        source: source,
      ),
    ]);
  }

  AgentToolResult _execMemoryUpdate(ToolArguments args) {
    final ref = _optionalText(args, 'memory_id') ?? '';
    if (ref.isEmpty) {
      return const AgentToolResult.invalid('update 需要提供 memory_id');
    }
    final target = _memoryOf(ref);
    if (target == null) return _notSeen;
    if (!target.active || !target.isValidAt(_context.now)) {
      return const AgentToolResult.error('memory_unavailable', '这条记忆已经删除或过期');
    }
    final content = _optionalText(args, 'content') ?? '';
    if (content.isEmpty) {
      return const AgentToolResult.invalid('update 需要非空 content');
    }
    final DateTime? validUntil;
    if (args.containsKey('valid_until')) {
      final expiry = _validUntil(args);
      if (expiry.problem != null) {
        return AgentToolResult.invalid(expiry.problem!);
      }
      validUntil = expiry.at;
    } else {
      validUntil = target.validUntil;
    }
    final source = args['source'] == MemorySource.user.value
        ? MemorySource.user
        : MemorySource.inferred;
    return _memories.addAll([
      MemoryDraft(
        action: MemoryCardAction.update,
        targetId: target.id,
        previousContent: target.content,
        previous: MemoryDraftSnapshot.of(target),
        isPinned: args.containsKey('is_pinned')
            ? args['is_pinned'] == true
            : target.isPinned,
        content: content,
        validUntil: validUntil,
        source: source,
      ),
    ]);
  }

  AgentToolResult _execMemoryDelete(ToolArguments args) {
    final ref = _optionalText(args, 'memory_id') ?? '';
    if (ref.isEmpty) {
      return const AgentToolResult.invalid('delete 需要提供 memory_id');
    }
    final target = _memoryOf(ref);
    if (target == null) return _notSeen;
    if (!target.active || !target.isValidAt(_context.now)) {
      return const AgentToolResult.error('memory_unavailable', '这条记忆已经删除或过期');
    }
    final source = args['source'] == MemorySource.user.value
        ? MemorySource.user
        : MemorySource.inferred;
    return _memories.addAll([
      MemoryDraft(
        action: MemoryCardAction.delete,
        targetId: target.id,
        previousContent: target.content,
        isPinned: target.isPinned,
        content: target.content,
        validUntil: target.validUntil,
        source: source,
      ),
    ]);
  }

  static const _readLimit = AgentToolResult.error(
    'read_limit',
    '本轮记忆读取已达上限，请根据已有内容回答',
  );

  static const _notSeen = AgentToolResult.error(
    'memory_not_seen',
    '这条记忆本轮没有看过；先用 manage_memory(action="search") 找到它，或只改提示词里带编号的条目',
  );

  Future<List<Memory>> _similarMemories(String content) async {
    final search = _context.memorySearch;
    if (search == null) return const [];
    try {
      final found = await search(content, 5);
      return [
        for (final memory in found)
          if (memory.content.trim() != content &&
              !_seenMemories.containsKey(memory.id))
            memory,
      ].take(3).toList(growable: false);
    } catch (_) {
      return const [];
    }
  }

  Future<Memory?> _lookup(String reference) async {
    final lookup = _context.memoryLookup;
    if (lookup == null) return null;
    try {
      return await lookup(reference);
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> _memoryResult(Memory memory) => {
    'id': _memoryCodes[memory.id],
    'is_pinned': memory.isPinned,
    'valid': memory.validLabel,
    'content': memory.content,
  };

  ({DateTime? at, String? problem}) _validUntil(ToolArguments args) {
    final raw = _optionalText(args, 'valid_until');
    if (raw == null) return (at: null, problem: null);
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      return (at: null, problem: 'valid_until 应为有效日期或 null');
    }
    return (at: parsed, problem: memoryValidUntilProblem(parsed, _context.now));
  }

  BuddyReply finish(String text) {
    final body = text.trim();
    if (body.isEmpty) {
      throw const FormatException('回答没有正文');
    }
    return BuddyReply(
      text: body,
      memories: _memories.values,
      nextSteps: _nextSteps.values,
      citations: _citations.values,
      questionProposals: _questionProposals.values,
      gradeResult: _gradeResult,
      providedSources: List.unmodifiable(_providedSources),
    );
  }
}

const _staged = AgentToolResult('已暂存提案');
const _alreadyStaged = AgentToolResult.unchanged('本轮已有同类提案，请继续回答');

class _Proposals<T> {
  _Proposals(this.limit, this.id);

  final int limit;
  final String Function(T value) id;
  final _values = <String, T>{};

  List<T> get values => List.unmodifiable(_values.values);

  AgentToolResult addAll(Iterable<T> drafts) {
    final before = _values.length;
    for (final draft in drafts) {
      if (_values.length >= limit) break;
      _values.putIfAbsent(id(draft), () => draft);
    }
    return _values.length > before ? _staged : _alreadyStaged;
  }
}

AgentTool _proposeNextSteps(_Proposals<NextStepDraft> proposals) => AgentTool(
  schema: _nextStepsSchema,
  continuesAfterText: false,
  partialList: 'steps',
  execute: (args, _) => proposals.addAll([
    for (final item in (args['steps'] as List).cast<ToolArguments>())
      NextStepDraft(
        title: (item['title'] as String).trim(),
        note: _optionalText(item, 'note'),
        questionId: _optionalText(item, 'question_id'),
        materialId: _optionalText(item, 'material_id'),
        pageNo: item['page_no'] as int?,
      ),
  ]),
);

AgentTool _proposeCitations(_Proposals<CitationDraft> proposals) => AgentTool(
  schema: _citationsSchema,
  continuesAfterText: false,
  partialList: 'citations',
  execute: (args, _) => proposals.addAll([
    for (final item in (args['citations'] as List).cast<ToolArguments>())
      CitationDraft(
        materialId: item['material_id'] as String,
        pageNo: item['page_no'] as int,
        quote: (item['quote'] as String).trim(),
      ),
  ]),
);

String? _optionalText(ToolArguments args, String field) =>
    nullableText(args[field] as String?);

LlmTool get _getAttemptsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: getAttemptsTool,
    description: text['tool.get_attempts'],
    parameters: {
      'type': 'object',
      'properties': {
        'question_id': {
          'type': 'string',
          'minLength': 1,
          'description': text['tool.get_attempts.question_id'],
        },
        'limit': {
          'type': ['integer', 'null'],
          'minimum': 1,
          'maximum': 10,
          'description': text['tool.get_attempts.limit'],
        },
      },
      'required': ['question_id'],
      'additionalProperties': false,
    },
  );
}

LlmTool get _proposeQuestionSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeQuestionTool,
    description: text['tool.propose_question'],
    parameters: {
      'type': 'object',
      'properties': {
        'stem': {
          'type': 'string',
          'minLength': 1,
          'description': text['tool.propose_question.stem'],
        },
        'reference_solution': {
          'type': ['string', 'null'],
          'description': text['tool.propose_question.reference_solution'],
        },
        'suggested_tags': {
          'type': ['array', 'null'],
          'maxItems': 5,
          'items': {'type': 'string', 'minLength': 1},
          'description': text['tool.propose_question.suggested_tags'],
        },
        'material_id': {
          'type': ['string', 'null'],
          'description': text['tool.propose_question.material_id'],
        },
        'page_no': {
          'type': ['integer', 'null'],
          'minimum': 1,
          'description': text['tool.propose_question.page_no'],
        },
      },
      'required': ['stem'],
      'additionalProperties': false,
    },
  );
}

LlmTool get _gradeAttemptSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: gradeAttemptTool,
    description: text['tool.grade_attempt'],
    parameters: {
      'type': 'object',
      'properties': {
        'attempt_id': {
          'type': ['string', 'null'],
          'description': text['tool.grade_attempt.attempt_id'],
        },
        'model_result': {
          'type': 'string',
          'enum': ['correct', 'partial', 'wrong', 'uncertain'],
          'description': text['tool.grade_attempt.model_result'],
        },
        'model_basis': {
          'type': 'string',
          'minLength': 1,
          'description': text['tool.grade_attempt.model_basis'],
        },
        'first_error_point': {
          'type': ['string', 'null'],
          'description': text['tool.grade_attempt.first_error_point'],
        },
        'feedback': {
          'type': ['string', 'null'],
          'description': text['tool.grade_attempt.feedback'],
        },
        'suggested_mastery': {
          'type': ['string', 'null'],
          'enum': ['unmastered', 'vague', 'basic', 'mastered', null],
          'description': text['tool.grade_attempt.suggested_mastery'],
        },
        'suggested_tags': {
          'type': ['array', 'null'],
          'maxItems': 5,
          'items': {'type': 'string', 'minLength': 1},
          'description': text['tool.grade_attempt.suggested_tags'],
        },
      },
      'required': ['model_result', 'model_basis'],
      'additionalProperties': false,
    },
  );
}

LlmTool get _nextStepsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeNextStepsTool,
    description: text['tool.propose_next_steps'],
    parameters: {
      'type': 'object',
      'properties': {
        'steps': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 3,
          'items': {
            'type': 'object',
            'properties': {
              'title': {
                'type': 'string',
                'minLength': 1,
                'description': text['tool.propose_next_steps.title'],
              },
              'note': {
                'type': ['string', 'null'],
                'description': text['tool.propose_next_steps.note'],
              },
              'question_id': {
                'type': ['string', 'null'],
              },
              'material_id': {
                'type': ['string', 'null'],
              },
              'page_no': {
                'type': ['integer', 'null'],
                'minimum': 1,
              },
            },
            'required': ['title'],
            'additionalProperties': false,
          },
        },
      },
      'required': ['steps'],
      'additionalProperties': false,
    },
  );
}

LlmTool get _citationsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeCitationsTool,
    description: text['tool.propose_citations'],
    parameters: {
      'type': 'object',
      'properties': {
        'citations': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 5,
          'items': {
            'type': 'object',
            'properties': {
              'material_id': {'type': 'string', 'minLength': 1},
              'page_no': {'type': 'integer', 'minimum': 1},
              'quote': {
                'type': 'string',
                'minLength': 1,
                'description': text['tool.propose_citations.quote'],
              },
            },
            'required': ['material_id', 'page_no', 'quote'],
            'additionalProperties': false,
          },
        },
      },
      'required': ['citations'],
      'additionalProperties': false,
    },
  );
}

LlmTool get _manageMemorySchema {
  final text = PromptText.instance;
  return LlmTool(
    name: manageMemoryTool,
    description: text['tool.manage_memory'],
    parameters: {
      'type': 'object',
      'properties': {
        'action': {
          'type': 'string',
          'enum': ['search', 'add', 'update', 'delete'],
          'description': text['tool.manage_memory.action'],
        },
        'memory_id': {
          'type': ['string', 'null'],
          'description': text['tool.manage_memory.memory_id'],
        },
        'query': {
          'type': ['string', 'null'],
          'description': text['tool.manage_memory.query'],
        },
        'content': {
          'type': ['string', 'null'],
          'maxLength': memoryContentLimit,
          'description': text.format('tool.manage_memory.content', {
            'limit': '$memoryContentLimit',
          }),
        },
        'is_pinned': {
          'type': ['boolean', 'null'],
          'description': text['tool.manage_memory.is_pinned'],
        },
        'valid_until': {
          'type': ['string', 'null'],
          'description': text['tool.manage_memory.valid_until'],
        },
        'source': {
          'type': ['string', 'null'],
          'enum': ['user', 'inferred', null],
          'description': text['tool.manage_memory.source'],
        },
      },
      'required': ['action'],
      'additionalProperties': false,
    },
  );
}
