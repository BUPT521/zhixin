// ignore_for_file: recursive_getters

import 'package:drift/drift.dart';

/// Schema 43 同步表按外键依赖顺序排列。
const List<String> syncedTableNames = [
  'setting',
  'tag',
  'material',
  'material_page',
  'question',
  'attempt',
  'conversation',
  'message',
  'plan_item',
  'memory',
  'link',
];

/// 本地非同步辅助表（不进 Sync v2 与 `sync_outbox`）。
const Set<String> localAuxiliaryTableNames = {
  'app_meta',
  'sync_outbox',
  'action_receipt',
};

// 已知取值仅用于读写，不限制后续版本新增取值。
const List<String> materialSourceKinds = [
  'pdf',
  'docx',
  'pptx',
  'markdown',
  'text',
  'image',
  'note',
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

const Map<String, List<String>> checkValueSets = {
  'material.source_kind': materialSourceKinds,
  'question.mastery': questionMasteries,
  'message.role': messageRoles,
  'message.help_kind': messageHelpKinds,
  'plan_item.status': planItemStatuses,
};

@DataClassName('SettingRow')
class Settings extends Table {
  @override
  String get tableName => 'setting';
  TextColumn get id => text()();
  TextColumn get key => text()();
  TextColumn get valueJson => text()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('TagRow')
class Tags extends Table {
  @override
  String get tableName => 'tag';
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get targetDate => text().nullable()();
  BoolColumn get isPinned => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_material_source_file_hash', columns: {#sourceFileHash})
@DataClassName('MaterialRow')
class Materials extends Table {
  @override
  String get tableName => 'material';
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get sourceKind => text()();
  TextColumn get sourceFileName => text().nullable()();
  TextColumn get sourceFileHash => text().nullable()();
  IntColumn get lastReadPage => integer()
      .withDefault(const Constant(1))
      .check(lastReadPage.isBiggerOrEqualValue(1))();
  TextColumn get outlineJson => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_material_page_material', columns: {#materialId, #pageNo})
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
  TextColumn get imageHashesJson => text().withDefault(const Constant('[]'))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(name: 'idx_conversation_updated', columns: {#updatedAt})
@TableIndex(name: 'idx_conversation_attempt', columns: {#attemptId})
@DataClassName('ConversationRow')
class Conversations extends Table {
  @override
  String get tableName => 'conversation';
  TextColumn get id => text()();
  TextColumn get attemptId => text().nullable().references(
    Attempts,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(
  name: 'idx_question_review',
  columns: {#nextReviewAt, #mastery, #deletedAt},
)
@DataClassName('QuestionRow')
class Questions extends Table {
  @override
  String get tableName => 'question';
  TextColumn get id => text()();
  TextColumn get stem => text().withDefault(const Constant(''))();
  TextColumn get imageHashesJson => text().withDefault(const Constant('[]'))();
  TextColumn get referenceSolution => text().withDefault(const Constant(''))();
  TextColumn get mastery => text().withDefault(const Constant('unmastered'))();
  IntColumn get intervalDays => integer()
      .withDefault(const Constant(0))
      .check(intervalDays.isBiggerOrEqualValue(0))();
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
  TextColumn get answerText => text().withDefault(const Constant(''))();
  TextColumn get imageHashesJson => text().withDefault(const Constant('[]'))();
  TextColumn get gradingJson => text().nullable()();
  TextColumn get approach => text().withDefault(const Constant(''))();
  BoolColumn get isCorrect => boolean().nullable()();
  BoolColumn get usedHint => boolean().withDefault(const Constant(false))();
  TextColumn get feedback => text().withDefault(const Constant(''))();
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
  TextColumn get role => text()();
  TextColumn get helpKind => text().nullable()();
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
@DataClassName('PlanItemRow')
class PlanItems extends Table {
  @override
  String get tableName => 'plan_item';
  TextColumn get id => text()();
  TextColumn get title => text()();
  TextColumn get status => text().withDefault(const Constant('todo'))();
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
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();
  TextColumn get deletedAt => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@TableIndex(
  name: 'idx_link_source',
  columns: {#sourceTable, #sourceId, #kind, #deletedAt},
)
@TableIndex(
  name: 'idx_link_target',
  columns: {#targetTable, #targetId, #kind, #deletedAt},
)
@DataClassName('LinkRow')
class Links extends Table {
  @override
  String get tableName => 'link';
  TextColumn get id => text()();
  TextColumn get kind => text()();
  TextColumn get sourceTable => text()();
  TextColumn get sourceId => text()();
  TextColumn get targetTable => text()();
  TextColumn get targetId => text()();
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
  TextColumn get revertedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get expiresAt => text()();

  @override
  Set<Column> get primaryKey => {id};
}
