import '../domain/models/buddy_protocol.dart';
import '../domain/models/chat_message.dart';
import '../domain/models/evidence.dart';
import '../domain/models/material.dart';
import '../domain/models/memory.dart';
import '../domain/models/question.dart';
import '../domain/rules/text.dart';
import '../domain/rules/time_format.dart';
import 'agent_tools.dart';
import 'buddy_capabilities.dart';
import 'llm_client.dart';
import 'material_page_tool.dart';
import 'prompt_text.dart';
import 'search_sources_tool.dart';

/// 过渡期 8 个扁平业务 JSON Schema 工具（ADR-0123 / ADR-0124 / ADR-0154 / ADR-0166）：
/// - 只读查询 [QueryTool]：`search_sources`、`search_memories`、`read_material_page`、`get_attempts`
/// - 结构化暂存 [EmitTool]：`propose_questions`、`grade_attempt`、`update_memory`、`propose_citations`
/// 待真实上游模型完成正文内联 `[S1]` 核对评测后退役 `propose_citations` 并回到 7 项。
const String searchMemoriesTool = 'search_memories';
const String getAttemptsTool = 'get_attempts';
const String proposeQuestionsTool = 'propose_questions';
const String gradeAttemptTool = 'grade_attempt';
const String proposeCitationsTool = 'propose_citations';
const String updateMemoryTool = 'update_memory';

/// 本轮主动读取记忆的字数预算。
const int memoryReadBudgetChars = 4000;

/// 单次批改工具 `model_basis` 的字符上限，避免与正文重复生成长篇讲解。
const int gradeBasisMaxChars = 120;

/// 每轮独立暂存提案；只有回答成功完成时，应用层才取出并展示或写入。
class BuddyTurnTools {
  BuddyTurnTools(
    BuddyContext context, {
    String userMessage = '',
    List<String>? attachedImageHashes,
  }) : _context = context,
       _turnImageHashes = context.visibleTurnImages(attachedImageHashes) {
    for (final memory in context.promptMemories) {
      _remember(memory);
    }
    final capabilities = BuddyCapabilities.of(context.mode);
    final budget = AgentReadBudget();
    final pages = _pages = {
      for (final hit in context.additionalMaterialHits) hit.pageKey: hit,
    };
    if (context.material case final material?) {
      if (context.materialPage case final page?) {
        pages.putIfAbsent(
          page.pageKey,
          () => MaterialHit(
            materialId: material.id,
            materialTitle: material.title,
            pageNo: page.pageNo,
            content: page.content,
            label: page.label,
          ),
        );
      }
    }
    final seedKeys = pages.keys.toSet();
    registry = AgentToolSet([
      if (canSearchSources(context))
        searchSourcesReader(
          context.sourceSearch!,
          budget: budget,
          onRead: (hit) => _readHits.putIfAbsent(hit.identity, () => hit),
          providedSources: _providedSources,
          pages: pages,
          seedKeys: seedKeys,
        ),
      if (capabilities.memories) _searchMemories(),
      if (canReadMaterial(context))
        materialPageReader(
          pages,
          readBudget: budget,
          providedSources: _providedSources,
          pageLookup: context.materialPageLookup,
          attachedMaterialIds: {
            for (final file in context.attachedMaterials) file.id,
          },
          seedKeys: seedKeys,
        ),
      if (capabilities.getAttempts && context.questionAttemptsLookup != null)
        _getAttempts(),
      if (capabilities.proposeQuestion) _proposeQuestions(),
      if (capabilities.gradeAttempt && context.attempt != null) _gradeAttempt(),
      if (capabilities.citations) _proposeCitations(_citations),
      if (capabilities.memories) _updateMemory(),
    ]);
  }

  late final AgentToolSet registry;

  final BuddyContext _context;
  final List<String> _turnImageHashes;
  final _memories = _Proposals<MemoryDraft>(5, (draft) => draft.contentId);
  final _citations = _Proposals<CitationDraft>(5, (draft) => draft.contentId);
  static const _questionLimit = 5;
  final _questionProposals = <String, QuestionProposalDraft>{};
  final _providedSources = <CitationSource>[];
  late final Map<(String, int), MaterialHit> _pages;
  final _readHits = <String, EvidenceHit>{};
  final _providedAttempts = <Attempt>[];

  BuddyRequestSources sources({
    required List<ChatMessage> history,
    required List<String> imageHashes,
  }) => (
    memories: _seenMemories.values,
    pages: _pages.values,
    hits: _readHits.values,
    attempts: _providedAttempts,
    history: history,
    imageHashes: imageHashes,
  );
  GradeAttemptDraft? _gradeResult;

  String? gradeSummary() {
    final result = _gradeResult;
    if (result == null) return null;
    return [
      result.modelResult.label,
      if (result.modelBasis.isNotEmpty) result.modelBasis,
    ].join('。');
  }

  final _seenMemories = <String, Memory>{};
  final _memoryCodes = <String, String>{};
  final _memoryReadBudget = AgentReadBudget(memoryReadBudgetChars);
  final _readAttempts = <String>{};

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

  QueryTool _getAttempts() => QueryTool(
    serialGroup: 'attempt_read',
    schema: _getAttemptsSchema,
    execute: (args, _) async {
      final lookup = _context.questionAttemptsLookup;
      if (lookup == null) {
        return const AgentToolResult.unchanged('本轮未开放作答历史查询');
      }
      final currentId = _context.question?.id ?? _context.attempt?.questionId;
      final questionId = _optionalText(args, 'question_id') ?? currentId ?? '';
      if (questionId.isEmpty) {
        return const AgentToolResult.invalid('缺少 question_id，且当前上下文没有关联题目');
      }
      if (_context.mode != BuddyMode.chat && questionId != currentId) {
        return const AgentToolResult.unchanged('本次求助只读取当前题目的作答');
      }
      final limit = (args['limit'] as int? ?? 5).clamp(1, 10);
      final records = await lookup(questionId, limit: limit);
      final list = records
          .where((a) => a.questionId == questionId && a.submitted && !a.deleted)
          .take(limit);
      if (list.isEmpty) {
        return const AgentToolResult.unchanged('本轮范围内未查到这道题的已提交作答');
      }
      final fresh = list.where((a) => _readAttempts.add(a.id)).toList();
      if (fresh.isEmpty) {
        return const AgentToolResult.unchanged('这些作答本轮已经返回过，请使用已有记录');
      }
      _providedAttempts.addAll(fresh);
      return AgentToolResult({
        'question_id': questionId,
        'attempts': [
          for (final a in fresh)
            {
              'attempt_id': a.id,
              'submitted_at': formatDateTime(a.submittedAt!),
              'judgment': a.judgmentLabel,
              'used_hint': a.hintUsed,
              if (a.modelResult case final result?)
                'model_result': result.value,
              if (a.modelBasis?.trim().isNotEmpty == true)
                'model_basis': a.modelBasis!.trim(),
              if (a.fullAnswerText.isNotEmpty) 'answer': a.fullAnswerText,
              if (a.imageHashes.isNotEmpty) 'image_count': a.imageHashes.length,
              if (a.feedback.trim().isNotEmpty) 'feedback': a.feedback.trim(),
            },
        ],
      });
    },
  );

  EmitTool _proposeQuestions() => EmitTool(
    schema: _proposeQuestionsSchema,
    partialList: 'items',
    validateItem: (item) {
      if (item['stem'] case final List lines) {
        if (lines.cast<String>().every((line) => line.trim().isEmpty)) {
          return 'stem 不能为空';
        }
      }
      if (item['image_indices'] case final List indices) {
        final count = _turnImageHashes.length;
        for (final index in indices.cast<int>()) {
          if (index >= count) {
            return count == 0
                ? 'image_indices 本轮无图，请省略'
                : 'image_indices 请使用 0 至 ${count - 1}';
          }
        }
      }
      return null;
    },
    execute: (args, _) {
      final items = args['items'] as List;
      final before = _questionProposals.length;
      var duplicates = 0;
      var overflow = 0;
      for (final rawItem in items) {
        final item = rawItem is String
            ? <String, Object?>{'stem': rawItem}
            : rawItem as ToolArguments;
        final tags = <String>[
          if (item['suggested_tags'] case final List raw)
            for (final tag in raw.cast<String>()) tag.trim(),
        ];
        final imageHashes = <String>[
          if (item['image_indices'] case final List indices)
            for (final index in indices.cast<int>().toSet())
              _turnImageHashes[index],
        ];
        // 材料与页码必须成对，避免拼出另一份材料的页码。
        final materialId = _optionalText(item, 'material_id');
        final pageNo = item['page_no'] as int?;
        final paired = materialId != null && pageNo != null;
        final draft = QuestionProposalDraft(
          title:
              _optionalText(item, 'title')?.replaceAll(RegExp(r'\s+'), ' ') ??
              '',
          stem: _questionText(item['stem']),
          referenceSolution: _questionText(item['reference_solution']),
          suggestedTags: tags,
          materialId: paired ? materialId : _context.material?.id,
          pageNo: paired ? pageNo : _context.materialPage?.pageNo,
          imageHashes: imageHashes,
        );
        final id = draft.contentId;
        if (_questionProposals.containsKey(id)) {
          duplicates++;
        } else if (_questionProposals.length >= _questionLimit) {
          overflow++;
        } else {
          _questionProposals[id] = draft;
        }
      }
      final count = _questionProposals.length;
      final summary = [
        '新增 ${count - before} 题待确认',
        if (duplicates > 0) '重复 $duplicates 题',
        if (overflow > 0) '超限 $overflow 题未提案',
        '本轮剩余 ${_questionLimit - count} 题',
      ].join('，');
      return count > before
          ? AgentToolResult(summary)
          : AgentToolResult.unchanged(summary);
    },
  );

  EmitTool _gradeAttempt() => EmitTool(
    schema: _gradeAttemptSchema,
    execute: (args, _) {
      if (_gradeResult != null) return _alreadyStaged;
      final attempt = _context.attempt;
      if (attempt == null || attempt.id.isEmpty) {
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
      final mastery = QuestionMastery.rated
          .where((level) => level.value == masteryRaw)
          .firstOrNull;
      final tags = <String>[
        if (args['suggested_tags'] case final List raw)
          for (final item in raw)
            if (item is String && item.trim().isNotEmpty) item.trim(),
      ];
      _gradeResult = GradeAttemptDraft(
        attemptId: attempt.id,
        modelResult: result,
        modelBasis: _optionalText(args, 'model_basis') ?? '',
        firstErrorPoint: _optionalText(args, 'first_error_point'),
        errorLine:
            attempt.imageHashes.isNotEmpty && attempt.fullAnswerText.isEmpty
            ? null
            : args['error_line'] as int?,
        suggestedMastery: mastery,
        suggestedTags: tags,
      );
      return _staged;
    },
  );

  /// 全局长期记忆只读检索：独立使用 4000 字符预算，结果不可作为教材引文。
  QueryTool _searchMemories() => QueryTool(
    serialGroup: 'memory_read',
    schema: _searchMemoriesSchema,
    execute: (args, _) => _execMemorySearch(args),
  );

  /// 长期记忆写入草案：不接受 `source` 字段，全部写入一律进入待确认状态，
  /// 相似旧记忆查重交由应用服务与确认卡片完成（ADR-0166）。
  EmitTool _updateMemory() => EmitTool(
    schema: _updateMemorySchema,
    execute: (args, _) {
      final op = (args['op'] as String).trim();
      switch (op) {
        case 'add':
          return _execMemoryAdd(args);
        case 'edit':
          return _execMemoryUpdate(args);
        case 'remove':
          return _execMemoryDelete(args);
        default:
          return const AgentToolResult.invalid('op 应为 add、edit 或 remove');
      }
    },
  );

  Future<AgentToolResult> _execMemorySearch(ToolArguments args) async {
    final reference = _optionalText(args, 'id') ?? '';
    if (reference.isNotEmpty) {
      final memory = await _lookup(reference);
      if (memory == null ||
          !memory.isValidAt(_context.now) ||
          memory.content.trim().isEmpty) {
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
      return const AgentToolResult.invalid('search_memories 需要提供 query 或 id');
    }
    if (_memoryReadBudget.exhausted) return _readLimit;
    final search = _context.memorySearch;
    if (search == null) {
      return const AgentToolResult.unchanged(
        '本轮没有可读的记忆，请根据已有内容回答',
        continuesTurn: true,
      );
    }
    final found = (await search(query, 5)).where(
      (memory) =>
          memory.isValidAt(_context.now) && memory.content.trim().isNotEmpty,
    );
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

  AgentToolResult _execMemoryAdd(ToolArguments args) {
    final content = _optionalText(args, 'content') ?? '';
    if (content.isEmpty) {
      return const AgentToolResult.invalid('add 需要非空 content');
    }
    final expiry = _validUntil(args);
    if (expiry.problem != null) {
      return AgentToolResult.invalid(expiry.problem!);
    }
    final isPinned = args['is_pinned'] == true;
    return _memories.addAll([
      MemoryDraft(
        content: content,
        isPinned: isPinned,
        validUntil: expiry.at,
        source: MemorySource.inferred,
      ),
    ]);
  }

  Future<AgentToolResult> _execMemoryUpdate(ToolArguments args) async {
    final ref = _optionalText(args, 'id') ?? '';
    if (ref.isEmpty) {
      return const AgentToolResult.invalid('edit 需要提供 id');
    }
    final target = await _lookup(ref, seenOnly: true);
    if (target == null) return _notSeen;
    if (!target.active || !target.isValidAt(_context.now)) {
      return const AgentToolResult.error('memory_unavailable', '这条记忆已经删除或过期');
    }
    final content = _optionalText(args, 'content') ?? '';
    if (content.isEmpty) {
      return const AgentToolResult.invalid('edit 需要非空 content');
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
    return _memories.addAll([
      MemoryDraft(
        action: MemoryCardAction.update,
        targetId: target.id,
        previousContent: target.content,
        previous: MemoryDraftSnapshot.of(target),
        isPinned: args['is_pinned'] is bool
            ? args['is_pinned']! as bool
            : target.isPinned,
        content: content,
        validUntil: validUntil,
        source: MemorySource.inferred,
      ),
    ]);
  }

  Future<AgentToolResult> _execMemoryDelete(ToolArguments args) async {
    final ref = _optionalText(args, 'id') ?? '';
    if (ref.isEmpty) {
      return const AgentToolResult.invalid('remove 需要提供 id');
    }
    final target = await _lookup(ref, seenOnly: true);
    if (target == null) return _notSeen;
    if (!target.active || !target.isValidAt(_context.now)) {
      return const AgentToolResult.error('memory_unavailable', '这条记忆已经删除或过期');
    }
    return _memories.addAll([
      MemoryDraft(
        action: MemoryCardAction.delete,
        targetId: target.id,
        previousContent: target.content,
        previous: MemoryDraftSnapshot.of(target),
        isPinned: target.isPinned,
        content: target.content,
        validUntil: target.validUntil,
        source: MemorySource.inferred,
      ),
    ]);
  }

  static const _readLimit = AgentToolResult.error(
    'read_limit',
    '本轮记忆读取已达上限，请根据已有内容回答',
  );

  static const _notSeen = AgentToolResult.error(
    'memory_not_seen',
    '这条记忆本轮没有看过；先用 search_memories 找到它，或只改提示词里带编号的条目',
  );

  /// 同一轮的编号只代表当时读到的版本，重读与提议修改前复查当前可用性。
  Future<Memory?> _lookup(String reference, {bool seenOnly = false}) async {
    final seen = _memoryOf(reference);
    if (seenOnly && seen == null) return null;
    final lookup = _context.memoryLookup;
    if (lookup == null) return seen;
    final id = seen?.id ?? reference;
    try {
      final latest = await lookup(id);
      if (latest == null || latest.id != id || !latest.active) return null;
      if (seen != null && !MemoryDraftSnapshot.of(seen).matches(latest)) {
        return null;
      }
      return latest;
    } catch (_) {
      return null;
    }
  }

  Map<String, Object?> _memoryResult(Memory memory) => {
    'id': _memoryCodes[memory.id],
    'is_pinned': memory.isPinned,
    'valid': memory.validLabel,
    if (memory.validUntil case final until?)
      'valid_until': formatDateTime(until),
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
      citations: _citations.values,
      questionProposals: List.unmodifiable(_questionProposals.values),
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

EmitTool _proposeCitations(_Proposals<CitationDraft> proposals) => EmitTool(
  schema: _citationsSchema,
  partialList: 'citations',
  execute: (args, _) => proposals.addAll([
    for (final item in (args['citations'] as List).cast<ToolArguments>())
      CitationDraft(
        materialId: (item['material_id'] as String).trim(),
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
          'type': ['string', 'null'],
          'description': text['tool.get_attempts.question_id'],
        },
        'limit': {
          'type': ['integer', 'null'],
          'minimum': 1,
          'maximum': 10,
          'description': text['tool.get_attempts.limit'],
        },
      },
      'additionalProperties': false,
    },
  );
}

String _questionText(Object? value) =>
    (value is List ? value.join('\n') : value as String? ?? '').trim();

LlmTool get _proposeQuestionsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeQuestionsTool,
    description: text['tool.propose_questions'],
    parameters: {
      'type': 'object',
      'properties': {
        'items': {
          'type': 'array',
          'minItems': 1,
          'maxItems': BuddyTurnTools._questionLimit,
          'description': text['tool.propose_questions.items'],
          'items': {
            'type': ['string', 'object'],
            'minLength': 1,
            'properties': {
              'stem': {
                'type': ['string', 'array'],
                'minLength': 1,
                'minItems': 1,
                'items': {'type': 'string'},
                'description': text['tool.propose_questions.stem'],
              },
              'title': {
                'type': ['string', 'null'],
                'description': text['tool.propose_questions.title'],
              },
              'reference_solution': {
                'type': ['string', 'array', 'null'],
                'items': {'type': 'string'},
                'description':
                    text['tool.propose_questions.reference_solution'],
              },
              'suggested_tags': {
                'type': ['array', 'null'],
                'maxItems': 5,
                'items': {'type': 'string', 'minLength': 1},
                'description': text['tool.propose_questions.suggested_tags'],
              },
              'material_id': {
                'type': ['string', 'null'],
                'description': text['tool.propose_questions.material_id'],
              },
              'page_no': {
                'type': ['integer', 'null'],
                'minimum': 1,
                'description': text['tool.propose_questions.page_no'],
              },
              'image_indices': {
                'type': ['array', 'null'],
                'items': {'type': 'integer', 'minimum': 0},
                'description': text['tool.propose_questions.image_indices'],
              },
            },
            'required': ['stem'],
            'additionalProperties': false,
          },
        },
      },
      'required': ['items'],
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
        'model_result': {
          'type': 'string',
          'enum': ['correct', 'partial', 'wrong', 'uncertain'],
          'description': text['tool.grade_attempt.model_result'],
        },
        'model_basis': {
          'type': ['string', 'null'],
          'maxLength': gradeBasisMaxChars,
          'description': text['tool.grade_attempt.model_basis'],
        },
        'error_line': {
          'type': ['integer', 'null'],
          'minimum': 1,
          'description': text['tool.grade_attempt.error_line'],
        },
        'first_error_point': {
          'type': ['string', 'null'],
          'description': text['tool.grade_attempt.first_error_point'],
        },
        'suggested_mastery': {
          'type': ['string', 'null'],
          'enum': [
            for (final level in QuestionMastery.rated) level.value,
            null,
          ],
          'description': text['tool.grade_attempt.suggested_mastery'],
        },
        'suggested_tags': {
          'type': ['array', 'null'],
          'maxItems': 5,
          'items': {'type': 'string', 'minLength': 1},
          'description': text['tool.grade_attempt.suggested_tags'],
        },
      },
      'required': ['model_result'],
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

LlmTool get _searchMemoriesSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: searchMemoriesTool,
    description: text['tool.search_memories'],
    parameters: {
      'type': 'object',
      'properties': {
        'query': {
          'type': ['string', 'null'],
          'description': text['tool.search_memories.query'],
        },
        'id': {
          'type': ['string', 'null'],
          'description': text['tool.search_memories.id'],
        },
      },
      'additionalProperties': false,
    },
  );
}

LlmTool get _updateMemorySchema {
  final text = PromptText.instance;
  return LlmTool(
    name: updateMemoryTool,
    description: text['tool.update_memory'],
    parameters: {
      'type': 'object',
      'properties': {
        'op': {
          'type': 'string',
          'enum': ['add', 'edit', 'remove'],
          'description': text['tool.update_memory.op'],
        },
        'id': {
          'type': ['string', 'null'],
          'description': text['tool.update_memory.id'],
        },
        'content': {
          'type': ['string', 'null'],
          'maxLength': memoryContentLimit,
          'description': text.format('tool.update_memory.content', {
            'limit': '$memoryContentLimit',
          }),
        },
        'is_pinned': {
          'type': ['boolean', 'null'],
          'description': text['tool.update_memory.is_pinned'],
        },
        'valid_until': {
          'type': ['string', 'null'],
          'description': text['tool.update_memory.valid_until'],
        },
      },
      'required': ['op'],
      'additionalProperties': false,
    },
  );
}
