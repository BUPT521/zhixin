// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

// Schema 37（知新 1.0.0）共 17 张表（12 张同步业务表 + 5 张本机非同步辅助表）与 33 个索引，
// 作为本地库建表、Sync v2 同步清单与 docs/01-ER数据模型.md 校验的唯一结构来源。

/// 参与 Sync v2 跨端同步的 12 张业务表（按外键无环拓扑依赖顺序排列）。
const List<String> syncedTableNames = [
  'learning_goal',
  'material',
  'material_page',
  'knowledge_tag',
  'conversation',
  'question',
  'question_tag',
  'attempt',
  'message',
  'plan_item',
  'study_log',
  'memory',
];

/// 本地非同步辅助表（不进 Sync v2 与 `sync_outbox`）。
const Set<String> localAuxiliaryTableNames = {
  'app_meta',
  'asset_object',
  'sync_outbox',
  'action_receipt',
  'memory_usage',
};

/// 导出 `.zhixin.zip` 与整库校验时包含的表（Synced 12 表 + `memory_usage` + `app_meta`）。
const List<String> backupIncludedTables = [...syncedTableNames, 'memory_usage'];

// 列取值集合（CHECK 字符串枚举），供表约束及 value_set_test 核对。
const List<String> learningGoalStatuses = ['active', 'paused', 'done'];
const List<String> materialSourceKinds = [
  'pdf',
  'docx',
  'pptx',
  'markdown',
  'text',
  'image',
  'manual',
];
const List<String> materialParseStatuses = ['pending', 'ready', 'failed'];
const List<String> questionMasteries = [
  'unmastered',
  'vague',
  'basic',
  'mastered',
];
const List<String> attemptModelResults = [
  'correct',
  'partial',
  'wrong',
  'uncertain',
];
const List<String> messageRoles = ['user', 'assistant'];
const List<String> messageHelpKinds = ['hint', 'explain', 'check', 'grade'];
const List<String> planItemStatuses = ['todo', 'doing', 'done', 'deferred'];
const List<String> studyLogModes = ['active', 'focus', 'manual'];
const List<String> memorySourceKinds = [
  'user',
  'conversation',
  'question',
  'attempt',
  'manual',
];

/// 所有带字符串 IN 枚举 CHECK 的列；键是“表名.列名”。
const Map<String, List<String>> checkValueSets = {
  'learning_goal.status': learningGoalStatuses,
  'material.source_kind': materialSourceKinds,
  'material.parse_status': materialParseStatuses,
  'question.mastery': questionMasteries,
  'attempt.model_result': attemptModelResults,
  'message.role': messageRoles,
  'message.help_kind': messageHelpKinds,
  'plan_item.status': planItemStatuses,
  'study_log.mode': studyLogModes,
  'memory.source_kind': memorySourceKinds,
};

/// 附件引用列：附件收集、孤立清理与 `.zhixin.zip` 打包只扫描以下四列（01 第 1 章）。
enum AttachmentReferenceKind { hash, hashArray }

const Map<String, AttachmentReferenceKind> attachmentReferenceColumns = {
  'material.source_file_hash': AttachmentReferenceKind.hash,
  'material_page.image_hash': AttachmentReferenceKind.hash,
  'question.image_hashes_json': AttachmentReferenceKind.hashArray,
  'message.image_hashes_json': AttachmentReferenceKind.hashArray,
};

@TableIndex(name: 'idx_learning_goal_status', columns: {#status, #deletedAt})
@DataClassName('LearningGoalRow')
class LearningGoals extends Table {
  @override
  String get tableName => 'learning_goal';
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get status => text()
      .withDefault(const Constant('active'))
      .check(status.isIn(learningGoalStatuses))();
  TextColumn get targetDate => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_material_goal', columns: {#goalId})
@TableIndex(name: 'idx_material_source_file_hash', columns: {#sourceFileHash})
@DataClassName('MaterialRow')
class Materials extends Table {
  @override
  String get tableName => 'material';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get title => text()();
  TextColumn get sourceKind =>
      text().check(sourceKind.isIn(materialSourceKinds))();
  TextColumn get sourceFileName => text().nullable()();
  TextColumn get sourceFileHash => text().nullable()();
  IntColumn get lastReadPage => integer()
      .withDefault(const Constant(1))
      .check(lastReadPage.isBiggerOrEqualValue(1))();
  IntColumn get totalPages => integer()
      .withDefault(const Constant(0))
      .check(totalPages.isBiggerOrEqualValue(0))();
  TextColumn get outlineJson => text().nullable()();
  TextColumn get parseStatus => text()
      .withDefault(const Constant('ready'))
      .check(parseStatus.isIn(materialParseStatuses))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_material_page_image_hash', columns: {#imageHash})
@DataClassName('MaterialPageRow')
class MaterialPages extends Table {
  @override
  String get tableName => 'material_page';
  TextColumn get id => text()();
  TextColumn get materialId =>
      text().references(Materials, #id, onDelete: KeyAction.cascade)();
  IntColumn get pageNo => integer().check(pageNo.isBiggerOrEqualValue(1))();
  TextColumn get label => text().withDefault(const Constant(''))();
  TextColumn get content => text().withDefault(const Constant(''))();
  TextColumn get semanticBlocksJson => text().nullable()();
  TextColumn get imageHash => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {materialId, pageNo},
  ];

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_knowledge_tag_goal', columns: {#goalId})
@TableIndex(name: 'idx_knowledge_tag_norm', columns: {#normalizedName})
@DataClassName('KnowledgeTagRow')
class KnowledgeTags extends Table {
  @override
  String get tableName => 'knowledge_tag';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get name => text()();
  TextColumn get normalizedName => text()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_conversation_updated', columns: {#updatedAt})
@TableIndex(name: 'idx_conversation_goal', columns: {#goalId})
@TableIndex(name: 'idx_conversation_material', columns: {#materialId})
@DataClassName('ConversationRow')
class Conversations extends Table {
  @override
  String get tableName => 'conversation';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get materialId => text().nullable().references(
    Materials,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get endedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_question_goal', columns: {#goalId})
@TableIndex(name: 'idx_question_conversation', columns: {#conversationId})
@TableIndex(name: 'idx_question_material', columns: {#materialId})
@TableIndex(
  name: 'idx_question_review',
  columns: {#nextReviewAt, #mastery, #deletedAt},
)
@DataClassName('QuestionRow')
class Questions extends Table {
  @override
  String get tableName => 'question';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get conversationId => text().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get originMessageId => text().nullable()();
  TextColumn get materialId => text().nullable().references(
    Materials,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get pageNo => integer().nullable().check(
    pageNo.isNull() | pageNo.isBiggerOrEqualValue(1),
  )();
  TextColumn get stem => text().withDefault(const Constant(''))();
  TextColumn get imageHashesJson => text().withDefault(const Constant('[]'))();
  TextColumn get referenceSolution => text().withDefault(const Constant(''))();
  TextColumn get mastery => text()
      .withDefault(const Constant('unmastered'))
      .check(mastery.isIn(questionMasteries))();
  IntColumn get hintLevel => integer()
      .withDefault(const Constant(0))
      .check(hintLevel.isBetweenValues(0, 5))();
  IntColumn get intervalDays => integer()
      .withDefault(const Constant(0))
      .check(intervalDays.isBiggerOrEqualValue(0))();
  IntColumn get reviewCount => integer()
      .withDefault(const Constant(0))
      .check(reviewCount.isBiggerOrEqualValue(0))();
  TextColumn get nextReviewAt => text().nullable()();
  TextColumn get lastAttemptedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_question_tag_tag', columns: {#tagId})
@DataClassName('QuestionTagRow')
class QuestionTags extends Table {
  @override
  String get tableName => 'question_tag';
  TextColumn get id => text()();
  TextColumn get questionId =>
      text().references(Questions, #id, onDelete: KeyAction.cascade)();
  TextColumn get tagId =>
      text().references(KnowledgeTags, #id, onDelete: KeyAction.cascade)();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  List<Set<Column>> get uniqueKeys => [
    {questionId, tagId},
  ];

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_attempt_question', columns: {#questionId, #submittedAt})
@TableIndex(name: 'idx_attempt_redo', columns: {#redoOfAttemptId})
@DataClassName('AttemptRow')
class Attempts extends Table {
  @override
  String get tableName => 'attempt';
  TextColumn get id => text()();
  TextColumn get questionId =>
      text().references(Questions, #id, onDelete: KeyAction.cascade)();
  TextColumn get sourceMessageId => text().nullable()();
  TextColumn get answerText => text().withDefault(const Constant(''))();
  TextColumn get draftText => text().withDefault(const Constant(''))();
  TextColumn get solutionNote => text().withDefault(const Constant(''))();
  BoolColumn get isCorrect => boolean().nullable()();
  IntColumn get maxHintLevel => integer()
      .withDefault(const Constant(0))
      .check(maxHintLevel.isBetweenValues(0, 5))();
  TextColumn get feedback => text().withDefault(const Constant(''))();
  TextColumn get modelResult =>
      text().nullable().check(modelResult.isIn(attemptModelResults))();
  TextColumn get modelBasis => text().nullable()();
  TextColumn get userBasis => text().nullable()();
  TextColumn get redoOfAttemptId => text().nullable().references(
    Attempts,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get submittedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(
  name: 'idx_message_conversation',
  columns: {#conversationId, #createdAt},
)
@TableIndex(name: 'idx_message_question', columns: {#questionId})
@TableIndex(name: 'idx_message_attempt', columns: {#attemptId})
@DataClassName('MessageRow')
class Messages extends Table {
  @override
  String get tableName => 'message';
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
  TextColumn get questionId => text().nullable().references(
    Questions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get attemptId => text().nullable().references(
    Attempts,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get role => text().check(role.isIn(messageRoles))();
  TextColumn get helpKind =>
      text().nullable().check(helpKind.isIn(messageHelpKinds))();
  TextColumn get content => text().withDefault(const Constant(''))();
  TextColumn get imageHashesJson => text().withDefault(const Constant('[]'))();
  TextColumn get structuredJson => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_plan_item_status_due', columns: {#status, #dueAt})
@TableIndex(name: 'idx_plan_item_goal', columns: {#goalId})
@TableIndex(name: 'idx_plan_item_conversation', columns: {#conversationId})
@TableIndex(name: 'idx_plan_item_question', columns: {#questionId})
@TableIndex(name: 'idx_plan_item_material', columns: {#materialId})
@DataClassName('PlanItemRow')
class PlanItems extends Table {
  @override
  String get tableName => 'plan_item';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get conversationId => text().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get questionId => text().nullable().references(
    Questions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get materialId => text().nullable().references(
    Materials,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get pageNo => integer().nullable().check(
    pageNo.isNull() | pageNo.isBiggerOrEqualValue(1),
  )();
  TextColumn get title => text()();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get status => text()
      .withDefault(const Constant('todo'))
      .check(status.isIn(planItemStatuses))();
  IntColumn get priority => integer().withDefault(const Constant(0))();
  IntColumn get estimatedMinutes => integer().nullable().check(
    estimatedMinutes.isNull() | estimatedMinutes.isBetweenValues(5, 240),
  )();
  TextColumn get dueAt => text().nullable()();
  TextColumn get completedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_study_log_started', columns: {#startedAt})
@TableIndex(name: 'idx_study_log_goal', columns: {#goalId})
@TableIndex(name: 'idx_study_log_material', columns: {#materialId})
@TableIndex(name: 'idx_study_log_conversation', columns: {#conversationId})
@TableIndex(name: 'idx_study_log_question', columns: {#questionId})
@DataClassName('StudyLogRow')
class StudyLogs extends Table {
  @override
  String get tableName => 'study_log';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get materialId => text().nullable().references(
    Materials,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get conversationId => text().nullable().references(
    Conversations,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get questionId => text().nullable().references(
    Questions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get mode => text().check(mode.isIn(studyLogModes))();
  TextColumn get startedAt => text()();
  TextColumn get endedAt => text()();
  IntColumn get durationSeconds =>
      integer().check(durationSeconds.isBiggerThanValue(0))();
  TextColumn get note => text().withDefault(const Constant(''))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(
  name: 'idx_memory_active',
  columns: {#deletedAt, #isPinned, #validUntil},
)
@TableIndex(name: 'idx_memory_goal', columns: {#goalId})
@TableIndex(name: 'idx_memory_material', columns: {#materialId})
@DataClassName('MemoryRow')
class Memories extends Table {
  @override
  String get tableName => 'memory';
  TextColumn get id => text()();
  TextColumn get goalId => text().nullable().references(
    LearningGoals,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get materialId => text().nullable().references(
    Materials,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get content => text()();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  TextColumn get validUntil => text().nullable()();
  TextColumn get sourceKind => text()
      .withDefault(const Constant('user'))
      .check(sourceKind.isIn(memorySourceKinds))();
  TextColumn get sourceId => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('AppMetaRow')
class AppMeta extends Table {
  @override
  String get tableName => 'app_meta';
  TextColumn get key => text()();
  TextColumn get value => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column> get primaryKey => {key};
}

@DataClassName('AssetObjectRow')
class AssetObjects extends Table {
  @override
  String get tableName => 'asset_object';
  TextColumn get hash => text()();
  IntColumn get byteLength =>
      integer().check(byteLength.isBiggerOrEqualValue(0))();
  TextColumn get mimeType =>
      text().withDefault(const Constant('application/octet-stream'))();
  TextColumn get createdAt => text()();

  @override
  Set<Column> get primaryKey => {hash};
}

@DataClassName('SyncOutboxRow')
class SyncOutbox extends Table {
  @override
  String get tableName => 'sync_outbox';
  @JsonKey('table_name')
  TextColumn get targetTable => text().named('table_name')();
  TextColumn get rowId => text()();
  TextColumn get queuedAt => text()();

  @override
  Set<Column> get primaryKey => {targetTable, rowId};
}

@TableIndex(name: 'idx_action_receipt_created', columns: {#createdAt})
@DataClassName('ActionReceiptRow')
class ActionReceipts extends Table {
  @override
  String get tableName => 'action_receipt';
  TextColumn get id => text()();
  TextColumn get actionKind => text()();
  TextColumn get summary => text()();
  TextColumn get undoPayloadJson => text()();
  TextColumn get conversationId => text().nullable()();
  TextColumn get revertedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get expiresAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('MemoryUsageRow')
class MemoryUsages extends Table {
  @override
  String get tableName => 'memory_usage';
  TextColumn get memoryId =>
      text().references(Memories, #id, onDelete: KeyAction.cascade)();
  IntColumn get recallCount => integer()
      .withDefault(const Constant(0))
      .check(recallCount.isBiggerOrEqualValue(0))();
  IntColumn get searchCount => integer()
      .withDefault(const Constant(0))
      .check(searchCount.isBiggerOrEqualValue(0))();
  TextColumn get lastUsedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {memoryId};
}
