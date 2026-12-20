// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

// Schema 42（知新 1.0.0）共 12 张表（9 张同步业务表 + 3 张本机非同步辅助表）与 16 个索引，
// 作为本地库建表、Sync v2 同步清单与 docs/01-ER数据模型.md 校验的唯一结构来源。
// 9 张同步表严格按无环外键拓扑依赖顺序排列，且只保留 UUIDv7 主键。

/// 参与 Sync v2 跨端同步的 9 张业务表（按外键无环拓扑依赖顺序排列）。
const List<String> syncedTableNames = [
  'learning_goal',
  'material',
  'material_page',
  'question',
  'attempt',
  'conversation',
  'message',
  'plan_item',
  'memory',
];

/// 本地非同步辅助表（不进 Sync v2 与 `sync_outbox`）。
const Set<String> localAuxiliaryTableNames = {
  'app_meta',
  'sync_outbox',
  'action_receipt',
};

/// 导出 `.zhixin.zip` 与整库校验时包含的表（Synced 9 表 + `app_meta`）。
const List<String> backupIncludedTables = syncedTableNames;

// 列取值集合（CHECK 字符串枚举），供表约束及 value_set_test 核对。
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
const List<String> messageHelpKinds = ['hint', 'explain', 'grade'];
const List<String> planItemStatuses = ['todo', 'done'];

/// 所有带字符串 IN 枚举 CHECK 的列；键是“表名.列名”。
const Map<String, List<String>> checkValueSets = {
  'material.source_kind': materialSourceKinds,
  'material.parse_status': materialParseStatuses,
  'question.mastery': questionMasteries,
  'attempt.model_result': attemptModelResults,
  'message.role': messageRoles,
  'message.help_kind': messageHelpKinds,
  'plan_item.status': planItemStatuses,
};

/// 附件引用列：附件收集、孤立清理与 `.zhixin.zip` 打包只扫描以下四列（01 第 1 章）。
enum AttachmentReferenceKind { hash, hashArray }

const Map<String, AttachmentReferenceKind> attachmentReferenceColumns = {
  'material.source_file_hash': AttachmentReferenceKind.hash,
  'material_page.image_hash': AttachmentReferenceKind.hash,
  'question.image_hashes_json': AttachmentReferenceKind.hashArray,
  'message.image_hashes_json': AttachmentReferenceKind.hashArray,
};

@DataClassName('LearningGoalRow')
class LearningGoals extends Table {
  @override
  String get tableName => 'learning_goal';
  TextColumn get id => text()();
  TextColumn get title => text()();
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

@TableIndex(name: 'idx_conversation_updated', columns: {#updatedAt})
@TableIndex(name: 'idx_conversation_goal', columns: {#goalId})
@TableIndex(name: 'idx_conversation_material', columns: {#materialId})
@TableIndex(
  name: 'idx_conversation_attempt',
  columns: {#attemptId},
  unique: true,
)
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
  TextColumn get attemptId => text().nullable().references(
    Attempts,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_question_goal', columns: {#goalId})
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
  TextColumn get materialId => text().nullable().references(
    Materials,
    #id,
    onDelete: KeyAction.setNull,
  )();
  IntColumn get pageNo => integer().nullable().check(
    pageNo.isNull() | pageNo.isBiggerOrEqualValue(1),
  )();
  TextColumn get originLink => text().nullable()();
  TextColumn get stem => text().withDefault(const Constant(''))();
  TextColumn get imageHashesJson => text().withDefault(const Constant('[]'))();
  TextColumn get referenceSolution => text().withDefault(const Constant(''))();
  TextColumn get tags => text().withDefault(const Constant('[]'))();
  TextColumn get mastery => text()
      .withDefault(const Constant('unmastered'))
      .check(mastery.isIn(questionMasteries))();
  IntColumn get intervalDays => integer()
      .withDefault(const Constant(0))
      .check(intervalDays.isBiggerOrEqualValue(0))();
  IntColumn get reviewCount => integer()
      .withDefault(const Constant(0))
      .check(reviewCount.isBiggerOrEqualValue(0))();
  TextColumn get nextReviewAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_attempt_question', columns: {#questionId, #submittedAt})
@DataClassName('AttemptRow')
class Attempts extends Table {
  @override
  String get tableName => 'attempt';
  TextColumn get id => text()();
  TextColumn get questionId =>
      text().references(Questions, #id, onDelete: KeyAction.cascade)();
  TextColumn get sourceMessageId => text().nullable()();
  TextColumn get answerText => text().withDefault(const Constant(''))();
  TextColumn get solutionNote => text().withDefault(const Constant(''))();
  BoolColumn get isCorrect => boolean().nullable()();
  BoolColumn get usedHint => boolean().withDefault(const Constant(false))();
  TextColumn get feedback => text().withDefault(const Constant(''))();
  TextColumn get modelResult =>
      text().nullable().check(modelResult.isIn(attemptModelResults))();
  TextColumn get modelBasis => text().nullable()();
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
@DataClassName('MessageRow')
class Messages extends Table {
  @override
  String get tableName => 'message';
  TextColumn get id => text()();
  TextColumn get conversationId =>
      text().references(Conversations, #id, onDelete: KeyAction.cascade)();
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

@TableIndex(name: 'idx_plan_item_status_start', columns: {#status, #startAt})
@TableIndex(name: 'idx_plan_item_question', columns: {#questionId})
@DataClassName('PlanItemRow')
class PlanItems extends Table {
  @override
  String get tableName => 'plan_item';
  TextColumn get id => text()();
  TextColumn get questionId => text().nullable().references(
    Questions,
    #id,
    onDelete: KeyAction.setNull,
  )();
  TextColumn get title => text()();
  TextColumn get status => text()
      .withDefault(const Constant('todo'))
      .check(status.isIn(planItemStatuses))();
  TextColumn get startAt => text().nullable()();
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
@DataClassName('MemoryRow')
class Memories extends Table {
  @override
  String get tableName => 'memory';
  TextColumn get id => text()();
  TextColumn get content => text()();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  TextColumn get validUntil => text().nullable()();
  TextColumn get link => text().nullable()();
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
