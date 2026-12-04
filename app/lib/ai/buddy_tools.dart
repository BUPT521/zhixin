import '../domain/rules/content_identity.dart';
import '../domain/rules/text.dart';
import '../domain/models/buddy_protocol.dart';
import '../domain/models/evidence.dart';
import '../domain/models/memory.dart';
import '../domain/models/study_plan.dart' show StudyStepDraft;
import '../domain/rules/study_plan_steps.dart';
import 'agent_read_budget.dart';
import 'agent_tools.dart';
import 'buddy_capabilities.dart';
import 'llm_client.dart';
import 'prompt_text.dart';
import 'material_page_tool.dart';
import 'search_sources_tool.dart';

/// 模型维护记忆的三个工具：新增、修改、删除（ADR-0051 决定第 3 条）。
const String addMemoryTool = 'add_memory';
const String updateMemoryTool = 'update_memory';
const String deleteMemoryTool = 'delete_memory';

/// 模型按需读记忆；本轮没有进入提示词的条目靠它找到。
const String searchMemoryTool = 'search_memory';

/// 主动搜索记忆一轮能读的字数与调用次数；两个数都是初值，按内测数据调。
const int memoryReadBudgetChars = 4000;
const int memorySearchMaxCalls = 3;

/// 普通问答可以提交的下一步建议。
const String proposeNextStepsTool = 'propose_next_steps';

/// 普通问答可以提交的材料引用。
const String proposeCitationsTool = 'propose_citations';

/// 检查作答时可以提交的学习判断。
const String proposeAssessmentTool = 'propose_assessment';

/// 系统学习时可以提交的学习步骤。
const String proposeStudyStepsTool = 'propose_study_steps';

/// 每轮独立暂存提案。只有回答成功时，应用才取出这些提案。
class BuddyTurnTools {
  BuddyTurnTools(BuddyContext context, {String userMessage = ''})
    : _context = context,
      _userMessage = userMessage.trim(),
      _unit = context.material?.isDocx == true ? '片段' : '页' {
    // 本轮已经看过的记忆：提示词里带编号的条目先算看过，工具结果再补。
    for (final memory in uniqueById(context.memories, (memory) => memory.id)) {
      _remember(memory);
    }
    // 这一轮开哪些提案工具只从这里读，与提示词里列出的能力保持同一份判断。
    final capabilities = BuddyCapabilities.of(context.mode);
    final budget = AgentReadBudget();
    // 首轮材料页与本轮补搜到的页放在同一份可补读集合里，读取工具都能分段读。
    final pages = {
      for (final hit in context.additionalMaterialHits) hit.pageKey: hit,
    };
    registry = AgentToolSet([
      if (capabilities.memories) ...[
        _addMemory(),
        // 修改与删除要有可指名的条目，或者能先搜索；两者都没有时不必声明。
        if (context.memories.isNotEmpty || context.memorySearch != null) ...[
          _updateMemory(),
          _deleteMemory(),
        ],
        if (context.memorySearch != null) _searchMemory(),
      ],
      if (capabilities.nextSteps) _proposeNextSteps(_nextSteps),
      if (capabilities.citations) _proposeCitations(_citations),
      if (capabilities.assessment) _proposeAssessment(),
      if (capabilities.studySteps)
        _proposeStudySteps(
          context.uniqueOutlinePages.map((page) => page.pageNo).toSet().toList()
            ..sort(),
        ),
      if (canReadMaterial(context))
        materialPageReader(pages, readBudget: budget),
      if (canSearchSources(context))
        searchSourcesReader(
          context.sourceSearch!,
          budget: budget,
          providedSources: _providedSources,
          pages: pages,
        ),
    ], requiredTool: capabilities.studySteps ? proposeStudyStepsTool : null);
  }

  late final AgentToolSet registry;

  final BuddyContext _context;

  /// 本轮用户的原话：模型声称“用户明说”时用它逐字核对。
  final String _userMessage;

  /// 本次范围的单位：文档材料按片段编号，其余按页码；工具出错时用它说明范围。
  final String _unit;
  final _memories = _Proposals<MemoryDraft>(5, (draft) => draft.contentId);
  final _nextSteps = _Proposals<NextStepDraft>(3, (draft) => draft.contentId);
  final _citations = _Proposals<CitationDraft>(5, (draft) => draft.contentId);
  final _providedSources = <CitationSource>[];
  var _studySteps = <StudyStepDraft>[];
  AssessmentDraft? _assessment;

  /// 本轮已经看过的记忆，按记忆编号索引；提示词里的条目与工具返回的候选都算。
  final _seenMemories = <String, Memory>{};

  /// 记忆编号到本轮短编号（`m1` 这类）；提示词里的编号与工具参数共用一份。
  final _memoryCodes = <String, String>{};

  /// 本轮主动搜索记忆的读取预算与调用次数上限。
  final _memoryReadBudget = AgentReadBudget(memoryReadBudgetChars);
  var _memorySearches = 0;

  /// 把一条记忆记为“本轮看过”，并给它一个短编号；已经看过的不重复编号。
  Memory _remember(Memory memory) {
    final known = _seenMemories[memory.id];
    if (known != null) return known;
    _seenMemories[memory.id] = memory;
    _memoryCodes[memory.id] = 'm${_memoryCodes.length + 1}';
    return memory;
  }

  /// 工具参数里的记忆编号：既接受短编号，也接受完整编号。
  Memory? _memoryOf(String reference) {
    final id = reference.trim();
    if (id.isEmpty) return null;
    for (final entry in _memoryCodes.entries) {
      if (entry.value == id) return _seenMemories[entry.key];
    }
    return _seenMemories[id];
  }

  /// 用户明说与模型推断的区分：声称明说时附一句原话，核对不到就降为推断。
  ({MemorySource source, bool downgraded}) _sourceOf(ToolArguments args) {
    if (args['source'] != MemorySource.user.value) {
      return (source: MemorySource.inferred, downgraded: false);
    }
    final quote = (args['quote'] as String?)?.trim() ?? '';
    if (quote.isNotEmpty && _userMessage.contains(quote)) {
      return (source: MemorySource.user, downgraded: false);
    }
    return (source: MemorySource.inferred, downgraded: true);
  }

  /// 新增一条记忆；写入前先摆出同标签、同范围的相似条目，没看过时先不写。
  AgentTool _addMemory() => AgentTool(
    schema: _addMemorySchema,
    continuesAfterText: false,
    execute: (args, _) async {
      final kind = MemoryKind.fromValue(args['kind'] as String?);
      if (kind == MemoryKind.unknown) {
        return const AgentToolResult.invalid(
          'kind 应为 episodic、semantic 或 procedural',
        );
      }
      final content = (args['content'] as String).trim();
      if (content.isEmpty) {
        return const AgentToolResult.invalid('content 不能为空');
      }
      final expiry = _validUntil(args);
      if (expiry.problem != null) {
        return AgentToolResult.invalid(expiry.problem!);
      }
      final candidates = await _similarMemories(kind, content);
      if (candidates.isNotEmpty) {
        // 候选随这次结果进入本轮已看过的集合：模型再调用一次新增就直接写入。
        for (final memory in candidates) {
          _remember(memory);
        }
        return AgentToolResult({
          'saved': false,
          'candidates': [
            for (final memory in candidates)
              {
                'id': _memoryCodes[memory.id],
                'kind': memory.kind.label,
                'content': memory.content,
              },
          ],
          'hint':
              '这些可能是同一件事：是同一件事就用 update_memory 合并进去；'
              '确实是新的，再调用一次 add_memory。',
        });
      }
      final source = _sourceOf(args);
      final staged = _memories.addAll([
        MemoryDraft(
          kind: kind,
          content: content,
          validUntil: expiry.at,
          searchTerms: _searchTermsOf(args),
          source: source.source,
        ),
      ]);
      if (!source.downgraded) return staged;
      return const AgentToolResult('已暂存提案；没有核对到用户原话，按推断处理，等用户确认');
    },
  );

  /// 原地修改一条看过的记忆；[previousContent] 带进卡片，确认时能看到改动前后。
  AgentTool _updateMemory() => AgentTool(
    schema: _updateMemorySchema,
    continuesAfterText: false,
    execute: (args, _) {
      final target = _memoryOf((args['memory_id'] as String).trim());
      if (target == null) return _notSeen;
      if (!target.active || !target.isValidAt(_context.now)) {
        return const AgentToolResult.error('memory_unavailable', '这条记忆已经删除或过期');
      }
      final kind = args.containsKey('kind')
          ? MemoryKind.fromValue(args['kind'] as String?)
          : target.kind;
      if (kind == MemoryKind.unknown) {
        return const AgentToolResult.invalid(
          'kind 应为 episodic、semantic 或 procedural',
        );
      }
      final content = (args['content'] as String).trim();
      if (content.isEmpty) {
        return const AgentToolResult.invalid('content 不能为空');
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
      final source = _sourceOf(args);
      final staged = _memories.addAll([
        MemoryDraft(
          action: MemoryCardAction.update,
          targetId: target.id,
          previousContent: target.content,
          kind: kind,
          content: content,
          validUntil: validUntil,
          searchTerms: args.containsKey('search_terms')
              ? _searchTermsOf(args)
              : target.searchTerms,
          source: source.source,
        ),
      ]);
      if (!source.downgraded) return staged;
      return const AgentToolResult('已暂存修改；没有核对到用户原话，按推断处理，等用户确认');
    },
  );

  /// 删除一条看过的记忆；软删除，撤销后恢复为有效。
  AgentTool _deleteMemory() => AgentTool(
    schema: _deleteMemorySchema,
    continuesAfterText: false,
    execute: (args, _) {
      final target = _memoryOf((args['memory_id'] as String).trim());
      if (target == null) return _notSeen;
      if (!target.active || !target.isValidAt(_context.now)) {
        return const AgentToolResult.error('memory_unavailable', '这条记忆已经删除或过期');
      }
      final source = _sourceOf(args);
      final staged = _memories.addAll([
        MemoryDraft(
          action: MemoryCardAction.delete,
          targetId: target.id,
          previousContent: target.content,
          kind: target.kind,
          content: target.content,
          validUntil: target.validUntil,
          source: source.source,
        ),
      ]);
      if (!source.downgraded) return staged;
      return const AgentToolResult('已暂存删除；没有核对到用户原话，按推断处理，等用户确认');
    },
  );

  /// 按查询或编号读记忆；返回的条目录入本轮已看过的集合。
  AgentTool _searchMemory() => AgentTool(
    schema: _searchMemorySchema,
    continuesAfterText: true,
    execute: (args, _) async {
      final reference = (args['memory_id'] as String?)?.trim() ?? '';
      if (reference.isNotEmpty) {
        final memory = _memoryOf(reference) ?? await _lookup(reference);
        if (memory == null || !memory.isValidAt(_context.now)) {
          return const AgentToolResult.error('memory_not_found', '没有找到这条记忆');
        }
        if (!_memoryReadBudget.take(memory.content.runes.length)) {
          return _readLimit;
        }
        _remember(memory);
        _context.onMemoryRead?.call(memory);
        return AgentToolResult({
          'results': [_memoryResult(memory)],
          'budget_left': _memoryReadBudget.remaining,
        });
      }
      final query = (args['query'] as String?)?.trim() ?? '';
      if (query.isEmpty) {
        return const AgentToolResult.invalid('query 与 memory_id 至少给一个');
      }
      if (_memorySearches >= memorySearchMaxCalls) {
        return const AgentToolResult.error(
          'search_limit',
          '本轮主动搜索记忆已经达到上限，请根据已有内容回答',
        );
      }
      if (_memoryReadBudget.exhausted) return _readLimit;
      _memorySearches++;
      final search = _context.memorySearch;
      if (search == null) {
        return const AgentToolResult.unchanged('本轮没有可读的记忆，请根据已有内容回答');
      }
      final found = await search(query, 5);
      if (found.isEmpty) {
        return const AgentToolResult.unchanged('没有找到相关的记忆，请根据已有内容回答');
      }
      final results = <Map<String, Object?>>[];
      var cut = false;
      for (final memory in found) {
        final text = memory.content;
        if (!_memoryReadBudget.take(text.runes.length)) {
          cut = true;
          break;
        }
        _remember(memory);
        // 只有真正交给模型的条目才记一次“被读到”；候选查询不算。
        _context.onMemoryRead?.call(memory);
        results.add(_memoryResult(memory));
      }
      if (results.isEmpty) return _readLimit;
      return AgentToolResult({
        'results': results,
        'budget_left': _memoryReadBudget.remaining,
        if (cut) 'note': '读取预算已经用完，还有结果没有读出；可以缩小查询再读。',
      });
    },
  );

  static const _readLimit = AgentToolResult.error(
    'read_limit',
    '本轮记忆读取已达上限，请根据已有内容回答',
  );

  static const _notSeen = AgentToolResult.error(
    'memory_not_seen',
    '这条记忆本轮没有看过；先用 search_memory 找到它，或只改提示词里带编号的条目',
  );

  /// 写入前查候选：同标签、同范围或全局、本轮没看过的相似条目，最多三条。
  Future<List<Memory>> _similarMemories(MemoryKind kind, String content) async {
    final search = _context.memorySearch;
    if (search == null) return const [];
    try {
      final found = await search(content, 5);
      return [
        for (final memory in found)
          if (memory.kind == kind &&
              memory.content.trim() != content &&
              !_seenMemories.containsKey(memory.id))
            memory,
      ].take(3).toList(growable: false);
    } catch (_) {
      // 候选查询失败只影响要不要多看一眼，不影响正常写入。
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
    'kind': memory.kind.label,
    'scope': memory.scope ?? '全局',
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
    // 与记忆整理、手工设置共用同一条范围判断：过去或超过十年的日期写进去
    // 也不会被召回，等于一条永远不生效的记忆。
    return (at: parsed, problem: memoryValidUntilProblem(parsed, _context.now));
  }

  static String _searchTermsOf(ToolArguments args) =>
      (_optionalText(args, 'search_terms') ?? '').trim();

  BuddyReply finish(String text) {
    final body = text.trim();
    if (registry.requiredTool != null ? _studySteps.isEmpty : body.isEmpty) {
      throw FormatException(
        registry.requiredTool != null ? '模型没有返回学习步骤' : '回答没有正文',
      );
    }
    return BuddyReply(
      text: body,
      memories: _memories.values,
      nextSteps: _nextSteps.values,
      citations: _citations.values,
      studySteps: List.unmodifiable(_studySteps),
      assessment: _assessment,
      providedSources: List.unmodifiable(_providedSources),
    );
  }

  AgentTool _proposeAssessment() => AgentTool(
    schema: _assessmentSchema,
    continuesAfterText: false,
    execute: (args, _) {
      if (_assessment != null) return _alreadyStaged;
      _assessment = AssessmentDraft(
        result: args['result'] as String,
        basis: _optionalText(args, 'basis'),
      );
      return _staged;
    },
  );

  AgentTool _proposeStudySteps(List<int> pageNos) => AgentTool(
    schema: _studyStepsSchema,
    continuesAfterText: false,
    execute: (args, _) {
      if (_studySteps.isNotEmpty) return _alreadyStaged;
      final steps = [
        for (final item in (args['steps'] as List).cast<ToolArguments>())
          StudyStepDraft(
            title: (item['title'] as String).trim(),
            pageFrom: item['page_from'] as int?,
            pageTo: item['page_to'] as int?,
            note: _optionalText(item, 'note'),
            isPrerequisite: item['is_prerequisite'] == true,
          ),
      ];
      if (pageNos.isNotEmpty) {
        final problem = studyStepsProblem(
          steps: steps,
          pageNos: pageNos,
          pageFrom: pageNos.first,
          pageTo: pageNos.last,
        );
        if (problem != null) {
          return AgentToolResult.error(
            'invalid_study_plan',
            '$problem；本次范围共 ${pageNos.length} $_unit，最多 ${pageNos.length} 步，'
                '每一$_unit只出现一次并连续覆盖，请重新提交完整方案',
          );
        }
      }
      final unique = {for (final step in steps) step.contentId: step};
      _studySteps = unique.values.toList(growable: false);
      return const AgentToolResult('已暂存提案', concludesTurn: true);
    },
  );
}

const _staged = AgentToolResult('已暂存提案');
const _alreadyStaged = AgentToolResult.unchanged('本轮已有同类提案，请继续回答');

/// 以规范化内容去重，单轮内保留最先提交的条目。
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
        action: _optionalText(item, 'action'),
        endCondition: _optionalText(item, 'end_condition'),
        minutes: item['minutes'] as int?,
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

/// 工具参数按代码调用发送时，接口看到的输入只有一段 JSON 文本；文本的形状
/// 记在 `zod.properties` 里，执行之前先把文本转成对象。
Map<String, Object?> _parameters(Map<String, Object?> properties) => {
  'type': 'object',
  'properties': {
    'input': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'type': {
            'type': 'string',
            'enum': ['input_text'],
          },
          'text': {
            'type': 'string',
            'description': '参数的 JSON 文本，形状见 zod.properties',
          },
          'zod': _zod(properties),
        },
        'required': ['type', 'text', 'zod'],
      },
    },
  },
  'required': ['input'],
  'additionalProperties': false,
};

/// 文本的内容形状；JSON 校验器按它在本地核对参数。
Map<String, Object?> _zod(Map<String, Object?> properties) => {
  'type': 'object',
  'description': '参数依靠代码执行的形状声明，内容等同于参数的 JSON Schema',
  'properties': {'kind': _zodKind, 'properties': properties},
};

const Map<String, Object?> _zodKind = {
  'type': 'object',
  'description': '表示一段要按代码执行才能得到对象的文字：{"code": "…"}',
};

LlmTool get _addMemorySchema {
  final text = PromptText.instance;
  return LlmTool(
    name: addMemoryTool,
    description: text['tool.add_memory'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'kind': {
          'type': 'string',
          'enum': ['episodic', 'semantic', 'procedural'],
        },
        'content': {
          'type': 'string',
          'minLength': 1,
          'maxLength': memoryContentLimit,
          'description': text.format('tool.add_memory.content', {
            'limit': '$memoryContentLimit',
          }),
        },
        'valid_until': {
          'type': ['string', 'null'],
          'description': text['tool.add_memory.valid_until'],
        },
        'search_terms': {
          'type': ['string', 'null'],
          'description': text['tool.add_memory.search_terms'],
        },
        'source': {
          'type': 'string',
          'enum': ['user', 'inferred'],
          'description': text['tool.add_memory.source'],
        },
        'quote': {
          'type': ['string', 'null'],
          'description': text['tool.add_memory.quote'],
        },
      },
      'required': ['kind', 'content', 'source'],
    }),
  );
}

LlmTool get _updateMemorySchema {
  final text = PromptText.instance;
  return LlmTool(
    name: updateMemoryTool,
    description: text['tool.update_memory'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'memory_id': {
          'type': 'string',
          'minLength': 1,
          'description': text['tool.update_memory.memory_id'],
        },
        'content': {
          'type': 'string',
          'minLength': 1,
          'maxLength': memoryContentLimit,
          'description': text.format('tool.update_memory.content', {
            'limit': '$memoryContentLimit',
          }),
        },
        'kind': {
          'type': 'string',
          'enum': ['episodic', 'semantic', 'procedural'],
          'description': text['tool.update_memory.kind'],
        },
        'valid_until': {
          'type': ['string', 'null'],
          'description': text['tool.update_memory.valid_until'],
        },
        'search_terms': {
          'type': ['string', 'null'],
          'description': text['tool.update_memory.search_terms'],
        },
        'source': {
          'type': 'string',
          'enum': ['user', 'inferred'],
          'description': text['tool.update_memory.source'],
        },
        'quote': {
          'type': ['string', 'null'],
          'description': text['tool.update_memory.quote'],
        },
      },
      'required': ['memory_id', 'content', 'source'],
    }),
  );
}

LlmTool get _deleteMemorySchema {
  final text = PromptText.instance;
  return LlmTool(
    name: deleteMemoryTool,
    description: text['tool.delete_memory'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'memory_id': {
          'type': 'string',
          'minLength': 1,
          'description': text['tool.delete_memory.memory_id'],
        },
        'source': {
          'type': 'string',
          'enum': ['user', 'inferred'],
          'description': text['tool.delete_memory.source'],
        },
        'quote': {
          'type': ['string', 'null'],
          'description': text['tool.delete_memory.quote'],
        },
      },
      'required': ['memory_id', 'source'],
    }),
  );
}

LlmTool get _searchMemorySchema {
  final text = PromptText.instance;
  return LlmTool(
    name: searchMemoryTool,
    description: text['tool.search_memory'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'query': {
          'type': ['string', 'null'],
          'description': text['tool.search_memory.query'],
        },
        'memory_id': {
          'type': ['string', 'null'],
          'description': text['tool.search_memory.memory_id'],
        },
      },
      'required': const <String>[],
    }),
  );
}

LlmTool get _nextStepsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeNextStepsTool,
    description: text['tool.propose_next_steps'],
    parameters: _parameters({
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
              'action': {
                'type': ['string', 'null'],
                'description': text['tool.propose_next_steps.action'],
              },
              'end_condition': {
                'type': ['string', 'null'],
                'description': text['tool.propose_next_steps.end_condition'],
              },
              'minutes': {
                'type': ['integer', 'null'],
                'description': text['tool.propose_next_steps.minutes'],
              },
            },
            'required': ['title'],
          },
        },
      },
      'required': ['steps'],
    }),
  );
}

LlmTool get _citationsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeCitationsTool,
    description: text['tool.propose_citations'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'citations': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 5,
          'items': {
            'type': 'object',
            'properties': {
              'material_id': {'type': 'string'},
              'page_no': {'type': 'integer'},
              'quote': {
                'type': 'string',
                'minLength': 1,
                'description': text['tool.propose_citations.quote'],
              },
            },
            'required': ['material_id', 'page_no', 'quote'],
          },
        },
      },
      'required': ['citations'],
    }),
  );
}

LlmTool get _assessmentSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeAssessmentTool,
    description: text['tool.propose_assessment'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'result': {
          'type': 'string',
          'enum': ['独立完成', '辅助完成', '待核实'],
        },
        'basis': {
          'type': ['string', 'null'],
          'description': text['tool.propose_assessment.basis'],
        },
      },
      'required': ['result'],
    }),
  );
}

LlmTool get _studyStepsSchema {
  final text = PromptText.instance;
  return LlmTool(
    name: proposeStudyStepsTool,
    description: text['tool.propose_study_steps'],
    parameters: _parameters({
      'type': 'object',
      'properties': {
        'steps': {
          'type': 'array',
          'minItems': 1,
          'maxItems': 8,
          'items': {
            'type': 'object',
            'properties': {
              'title': {
                'type': 'string',
                'minLength': 1,
                'description': text['tool.propose_study_steps.title'],
              },
              'page_from': {'type': 'integer', 'description': '这一步的起始页码或片段编号'},
              'page_to': {'type': 'integer', 'description': '这一步的结束页码或片段编号'},
              'note': {
                'type': ['string', 'null'],
                'description': text['tool.propose_study_steps.note'],
              },
              'is_prerequisite': {'type': 'boolean'},
            },
            'required': ['title', 'page_from', 'page_to'],
          },
        },
      },
      'required': ['steps'],
    }),
  );
}
