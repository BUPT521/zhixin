// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
class $LearningGoalsTable extends LearningGoals
    with TableInfo<$LearningGoalsTable, LearningGoalRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LearningGoalsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _descriptionMeta = const VerificationMeta(
    'description',
  );
  @override
  late final GeneratedColumn<String> description = GeneratedColumn<String>(
    'description',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    check: () => status.isIn(learningGoalStatuses),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('active'),
  );
  static const VerificationMeta _targetDateMeta = const VerificationMeta(
    'targetDate',
  );
  @override
  late final GeneratedColumn<String> targetDate = GeneratedColumn<String>(
    'target_date',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    title,
    description,
    status,
    targetDate,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'learning_goal';
  @override
  VerificationContext validateIntegrity(
    Insertable<LearningGoalRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('description')) {
      context.handle(
        _descriptionMeta,
        description.isAcceptableOrUnknown(
          data['description']!,
          _descriptionMeta,
        ),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('target_date')) {
      context.handle(
        _targetDateMeta,
        targetDate.isAcceptableOrUnknown(data['target_date']!, _targetDateMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  LearningGoalRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LearningGoalRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      description: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}description'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      targetDate: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}target_date'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $LearningGoalsTable createAlias(String alias) {
    return $LearningGoalsTable(attachedDatabase, alias);
  }
}

class LearningGoalRow extends DataClass implements Insertable<LearningGoalRow> {
  final String id;
  final String title;
  final String description;
  final String status;
  final String? targetDate;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const LearningGoalRow({
    required this.id,
    required this.title,
    required this.description,
    required this.status,
    this.targetDate,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['description'] = Variable<String>(description);
    map['status'] = Variable<String>(status);
    if (!nullToAbsent || targetDate != null) {
      map['target_date'] = Variable<String>(targetDate);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  LearningGoalsCompanion toCompanion(bool nullToAbsent) {
    return LearningGoalsCompanion(
      id: Value(id),
      title: Value(title),
      description: Value(description),
      status: Value(status),
      targetDate: targetDate == null && nullToAbsent
          ? const Value.absent()
          : Value(targetDate),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory LearningGoalRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LearningGoalRow(
      id: serializer.fromJson<String>(json['id']),
      title: serializer.fromJson<String>(json['title']),
      description: serializer.fromJson<String>(json['description']),
      status: serializer.fromJson<String>(json['status']),
      targetDate: serializer.fromJson<String?>(json['targetDate']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'title': serializer.toJson<String>(title),
      'description': serializer.toJson<String>(description),
      'status': serializer.toJson<String>(status),
      'targetDate': serializer.toJson<String?>(targetDate),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  LearningGoalRow copyWith({
    String? id,
    String? title,
    String? description,
    String? status,
    Value<String?> targetDate = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => LearningGoalRow(
    id: id ?? this.id,
    title: title ?? this.title,
    description: description ?? this.description,
    status: status ?? this.status,
    targetDate: targetDate.present ? targetDate.value : this.targetDate,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  LearningGoalRow copyWithCompanion(LearningGoalsCompanion data) {
    return LearningGoalRow(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      description: data.description.present
          ? data.description.value
          : this.description,
      status: data.status.present ? data.status.value : this.status,
      targetDate: data.targetDate.present
          ? data.targetDate.value
          : this.targetDate,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LearningGoalRow(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('description: $description, ')
          ..write('status: $status, ')
          ..write('targetDate: $targetDate, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    title,
    description,
    status,
    targetDate,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LearningGoalRow &&
          other.id == this.id &&
          other.title == this.title &&
          other.description == this.description &&
          other.status == this.status &&
          other.targetDate == this.targetDate &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class LearningGoalsCompanion extends UpdateCompanion<LearningGoalRow> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> description;
  final Value<String> status;
  final Value<String?> targetDate;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const LearningGoalsCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.description = const Value.absent(),
    this.status = const Value.absent(),
    this.targetDate = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LearningGoalsCompanion.insert({
    required String id,
    required String title,
    this.description = const Value.absent(),
    this.status = const Value.absent(),
    this.targetDate = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       title = Value(title),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<LearningGoalRow> custom({
    Expression<String>? id,
    Expression<String>? title,
    Expression<String>? description,
    Expression<String>? status,
    Expression<String>? targetDate,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (description != null) 'description': description,
      if (status != null) 'status': status,
      if (targetDate != null) 'target_date': targetDate,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LearningGoalsCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? description,
    Value<String>? status,
    Value<String?>? targetDate,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return LearningGoalsCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      description: description ?? this.description,
      status: status ?? this.status,
      targetDate: targetDate ?? this.targetDate,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (description.present) {
      map['description'] = Variable<String>(description.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (targetDate.present) {
      map['target_date'] = Variable<String>(targetDate.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('LearningGoalsCompanion(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('description: $description, ')
          ..write('status: $status, ')
          ..write('targetDate: $targetDate, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MaterialsTable extends Materials
    with TableInfo<$MaterialsTable, MaterialRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MaterialsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceKindMeta = const VerificationMeta(
    'sourceKind',
  );
  @override
  late final GeneratedColumn<String> sourceKind = GeneratedColumn<String>(
    'source_kind',
    aliasedName,
    false,
    check: () => sourceKind.isIn(materialSourceKinds),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceFileNameMeta = const VerificationMeta(
    'sourceFileName',
  );
  @override
  late final GeneratedColumn<String> sourceFileName = GeneratedColumn<String>(
    'source_file_name',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sourceFileHashMeta = const VerificationMeta(
    'sourceFileHash',
  );
  @override
  late final GeneratedColumn<String> sourceFileHash = GeneratedColumn<String>(
    'source_file_hash',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastReadPageMeta = const VerificationMeta(
    'lastReadPage',
  );
  @override
  late final GeneratedColumn<int> lastReadPage = GeneratedColumn<int>(
    'last_read_page',
    aliasedName,
    false,
    check: () => ComparableExpr(lastReadPage).isBiggerOrEqualValue(1),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(1),
  );
  static const VerificationMeta _totalPagesMeta = const VerificationMeta(
    'totalPages',
  );
  @override
  late final GeneratedColumn<int> totalPages = GeneratedColumn<int>(
    'total_pages',
    aliasedName,
    false,
    check: () => ComparableExpr(totalPages).isBiggerOrEqualValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _outlineJsonMeta = const VerificationMeta(
    'outlineJson',
  );
  @override
  late final GeneratedColumn<String> outlineJson = GeneratedColumn<String>(
    'outline_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _parseStatusMeta = const VerificationMeta(
    'parseStatus',
  );
  @override
  late final GeneratedColumn<String> parseStatus = GeneratedColumn<String>(
    'parse_status',
    aliasedName,
    false,
    check: () => parseStatus.isIn(materialParseStatuses),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('ready'),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    title,
    sourceKind,
    sourceFileName,
    sourceFileHash,
    lastReadPage,
    totalPages,
    outlineJson,
    parseStatus,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'material';
  @override
  VerificationContext validateIntegrity(
    Insertable<MaterialRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('source_kind')) {
      context.handle(
        _sourceKindMeta,
        sourceKind.isAcceptableOrUnknown(data['source_kind']!, _sourceKindMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceKindMeta);
    }
    if (data.containsKey('source_file_name')) {
      context.handle(
        _sourceFileNameMeta,
        sourceFileName.isAcceptableOrUnknown(
          data['source_file_name']!,
          _sourceFileNameMeta,
        ),
      );
    }
    if (data.containsKey('source_file_hash')) {
      context.handle(
        _sourceFileHashMeta,
        sourceFileHash.isAcceptableOrUnknown(
          data['source_file_hash']!,
          _sourceFileHashMeta,
        ),
      );
    }
    if (data.containsKey('last_read_page')) {
      context.handle(
        _lastReadPageMeta,
        lastReadPage.isAcceptableOrUnknown(
          data['last_read_page']!,
          _lastReadPageMeta,
        ),
      );
    }
    if (data.containsKey('total_pages')) {
      context.handle(
        _totalPagesMeta,
        totalPages.isAcceptableOrUnknown(data['total_pages']!, _totalPagesMeta),
      );
    }
    if (data.containsKey('outline_json')) {
      context.handle(
        _outlineJsonMeta,
        outlineJson.isAcceptableOrUnknown(
          data['outline_json']!,
          _outlineJsonMeta,
        ),
      );
    }
    if (data.containsKey('parse_status')) {
      context.handle(
        _parseStatusMeta,
        parseStatus.isAcceptableOrUnknown(
          data['parse_status']!,
          _parseStatusMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  MaterialRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MaterialRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      sourceKind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_kind'],
      )!,
      sourceFileName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_file_name'],
      ),
      sourceFileHash: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_file_hash'],
      ),
      lastReadPage: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}last_read_page'],
      )!,
      totalPages: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}total_pages'],
      )!,
      outlineJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}outline_json'],
      ),
      parseStatus: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}parse_status'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $MaterialsTable createAlias(String alias) {
    return $MaterialsTable(attachedDatabase, alias);
  }
}

class MaterialRow extends DataClass implements Insertable<MaterialRow> {
  final String id;
  final String? goalId;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final int totalPages;
  final String? outlineJson;
  final String parseStatus;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MaterialRow({
    required this.id,
    this.goalId,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    required this.totalPages,
    this.outlineJson,
    required this.parseStatus,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    map['title'] = Variable<String>(title);
    map['source_kind'] = Variable<String>(sourceKind);
    if (!nullToAbsent || sourceFileName != null) {
      map['source_file_name'] = Variable<String>(sourceFileName);
    }
    if (!nullToAbsent || sourceFileHash != null) {
      map['source_file_hash'] = Variable<String>(sourceFileHash);
    }
    map['last_read_page'] = Variable<int>(lastReadPage);
    map['total_pages'] = Variable<int>(totalPages);
    if (!nullToAbsent || outlineJson != null) {
      map['outline_json'] = Variable<String>(outlineJson);
    }
    map['parse_status'] = Variable<String>(parseStatus);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  MaterialsCompanion toCompanion(bool nullToAbsent) {
    return MaterialsCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      title: Value(title),
      sourceKind: Value(sourceKind),
      sourceFileName: sourceFileName == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceFileName),
      sourceFileHash: sourceFileHash == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceFileHash),
      lastReadPage: Value(lastReadPage),
      totalPages: Value(totalPages),
      outlineJson: outlineJson == null && nullToAbsent
          ? const Value.absent()
          : Value(outlineJson),
      parseStatus: Value(parseStatus),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory MaterialRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MaterialRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      title: serializer.fromJson<String>(json['title']),
      sourceKind: serializer.fromJson<String>(json['sourceKind']),
      sourceFileName: serializer.fromJson<String?>(json['sourceFileName']),
      sourceFileHash: serializer.fromJson<String?>(json['sourceFileHash']),
      lastReadPage: serializer.fromJson<int>(json['lastReadPage']),
      totalPages: serializer.fromJson<int>(json['totalPages']),
      outlineJson: serializer.fromJson<String?>(json['outlineJson']),
      parseStatus: serializer.fromJson<String>(json['parseStatus']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'title': serializer.toJson<String>(title),
      'sourceKind': serializer.toJson<String>(sourceKind),
      'sourceFileName': serializer.toJson<String?>(sourceFileName),
      'sourceFileHash': serializer.toJson<String?>(sourceFileHash),
      'lastReadPage': serializer.toJson<int>(lastReadPage),
      'totalPages': serializer.toJson<int>(totalPages),
      'outlineJson': serializer.toJson<String?>(outlineJson),
      'parseStatus': serializer.toJson<String>(parseStatus),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  MaterialRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    String? title,
    String? sourceKind,
    Value<String?> sourceFileName = const Value.absent(),
    Value<String?> sourceFileHash = const Value.absent(),
    int? lastReadPage,
    int? totalPages,
    Value<String?> outlineJson = const Value.absent(),
    String? parseStatus,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MaterialRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    title: title ?? this.title,
    sourceKind: sourceKind ?? this.sourceKind,
    sourceFileName: sourceFileName.present
        ? sourceFileName.value
        : this.sourceFileName,
    sourceFileHash: sourceFileHash.present
        ? sourceFileHash.value
        : this.sourceFileHash,
    lastReadPage: lastReadPage ?? this.lastReadPage,
    totalPages: totalPages ?? this.totalPages,
    outlineJson: outlineJson.present ? outlineJson.value : this.outlineJson,
    parseStatus: parseStatus ?? this.parseStatus,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  MaterialRow copyWithCompanion(MaterialsCompanion data) {
    return MaterialRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      title: data.title.present ? data.title.value : this.title,
      sourceKind: data.sourceKind.present
          ? data.sourceKind.value
          : this.sourceKind,
      sourceFileName: data.sourceFileName.present
          ? data.sourceFileName.value
          : this.sourceFileName,
      sourceFileHash: data.sourceFileHash.present
          ? data.sourceFileHash.value
          : this.sourceFileHash,
      lastReadPage: data.lastReadPage.present
          ? data.lastReadPage.value
          : this.lastReadPage,
      totalPages: data.totalPages.present
          ? data.totalPages.value
          : this.totalPages,
      outlineJson: data.outlineJson.present
          ? data.outlineJson.value
          : this.outlineJson,
      parseStatus: data.parseStatus.present
          ? data.parseStatus.value
          : this.parseStatus,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MaterialRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('title: $title, ')
          ..write('sourceKind: $sourceKind, ')
          ..write('sourceFileName: $sourceFileName, ')
          ..write('sourceFileHash: $sourceFileHash, ')
          ..write('lastReadPage: $lastReadPage, ')
          ..write('totalPages: $totalPages, ')
          ..write('outlineJson: $outlineJson, ')
          ..write('parseStatus: $parseStatus, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    title,
    sourceKind,
    sourceFileName,
    sourceFileHash,
    lastReadPage,
    totalPages,
    outlineJson,
    parseStatus,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MaterialRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.title == this.title &&
          other.sourceKind == this.sourceKind &&
          other.sourceFileName == this.sourceFileName &&
          other.sourceFileHash == this.sourceFileHash &&
          other.lastReadPage == this.lastReadPage &&
          other.totalPages == this.totalPages &&
          other.outlineJson == this.outlineJson &&
          other.parseStatus == this.parseStatus &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class MaterialsCompanion extends UpdateCompanion<MaterialRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String> title;
  final Value<String> sourceKind;
  final Value<String?> sourceFileName;
  final Value<String?> sourceFileHash;
  final Value<int> lastReadPage;
  final Value<int> totalPages;
  final Value<String?> outlineJson;
  final Value<String> parseStatus;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const MaterialsCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.title = const Value.absent(),
    this.sourceKind = const Value.absent(),
    this.sourceFileName = const Value.absent(),
    this.sourceFileHash = const Value.absent(),
    this.lastReadPage = const Value.absent(),
    this.totalPages = const Value.absent(),
    this.outlineJson = const Value.absent(),
    this.parseStatus = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MaterialsCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    required String title,
    required String sourceKind,
    this.sourceFileName = const Value.absent(),
    this.sourceFileHash = const Value.absent(),
    this.lastReadPage = const Value.absent(),
    this.totalPages = const Value.absent(),
    this.outlineJson = const Value.absent(),
    this.parseStatus = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       title = Value(title),
       sourceKind = Value(sourceKind),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<MaterialRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? title,
    Expression<String>? sourceKind,
    Expression<String>? sourceFileName,
    Expression<String>? sourceFileHash,
    Expression<int>? lastReadPage,
    Expression<int>? totalPages,
    Expression<String>? outlineJson,
    Expression<String>? parseStatus,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (title != null) 'title': title,
      if (sourceKind != null) 'source_kind': sourceKind,
      if (sourceFileName != null) 'source_file_name': sourceFileName,
      if (sourceFileHash != null) 'source_file_hash': sourceFileHash,
      if (lastReadPage != null) 'last_read_page': lastReadPage,
      if (totalPages != null) 'total_pages': totalPages,
      if (outlineJson != null) 'outline_json': outlineJson,
      if (parseStatus != null) 'parse_status': parseStatus,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MaterialsCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String>? title,
    Value<String>? sourceKind,
    Value<String?>? sourceFileName,
    Value<String?>? sourceFileHash,
    Value<int>? lastReadPage,
    Value<int>? totalPages,
    Value<String?>? outlineJson,
    Value<String>? parseStatus,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return MaterialsCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      title: title ?? this.title,
      sourceKind: sourceKind ?? this.sourceKind,
      sourceFileName: sourceFileName ?? this.sourceFileName,
      sourceFileHash: sourceFileHash ?? this.sourceFileHash,
      lastReadPage: lastReadPage ?? this.lastReadPage,
      totalPages: totalPages ?? this.totalPages,
      outlineJson: outlineJson ?? this.outlineJson,
      parseStatus: parseStatus ?? this.parseStatus,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (sourceKind.present) {
      map['source_kind'] = Variable<String>(sourceKind.value);
    }
    if (sourceFileName.present) {
      map['source_file_name'] = Variable<String>(sourceFileName.value);
    }
    if (sourceFileHash.present) {
      map['source_file_hash'] = Variable<String>(sourceFileHash.value);
    }
    if (lastReadPage.present) {
      map['last_read_page'] = Variable<int>(lastReadPage.value);
    }
    if (totalPages.present) {
      map['total_pages'] = Variable<int>(totalPages.value);
    }
    if (outlineJson.present) {
      map['outline_json'] = Variable<String>(outlineJson.value);
    }
    if (parseStatus.present) {
      map['parse_status'] = Variable<String>(parseStatus.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MaterialsCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('title: $title, ')
          ..write('sourceKind: $sourceKind, ')
          ..write('sourceFileName: $sourceFileName, ')
          ..write('sourceFileHash: $sourceFileHash, ')
          ..write('lastReadPage: $lastReadPage, ')
          ..write('totalPages: $totalPages, ')
          ..write('outlineJson: $outlineJson, ')
          ..write('parseStatus: $parseStatus, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ConversationsTable extends Conversations
    with TableInfo<$ConversationsTable, ConversationRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ConversationsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _materialIdMeta = const VerificationMeta(
    'materialId',
  );
  @override
  late final GeneratedColumn<String> materialId = GeneratedColumn<String>(
    'material_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES material (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _endedAtMeta = const VerificationMeta(
    'endedAt',
  );
  @override
  late final GeneratedColumn<String> endedAt = GeneratedColumn<String>(
    'ended_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    materialId,
    title,
    endedAt,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'conversation';
  @override
  VerificationContext validateIntegrity(
    Insertable<ConversationRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('material_id')) {
      context.handle(
        _materialIdMeta,
        materialId.isAcceptableOrUnknown(data['material_id']!, _materialIdMeta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    }
    if (data.containsKey('ended_at')) {
      context.handle(
        _endedAtMeta,
        endedAt.isAcceptableOrUnknown(data['ended_at']!, _endedAtMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ConversationRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ConversationRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      materialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}material_id'],
      ),
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      endedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}ended_at'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $ConversationsTable createAlias(String alias) {
    return $ConversationsTable(attachedDatabase, alias);
  }
}

class ConversationRow extends DataClass implements Insertable<ConversationRow> {
  final String id;
  final String? goalId;
  final String? materialId;
  final String title;
  final String? endedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const ConversationRow({
    required this.id,
    this.goalId,
    this.materialId,
    required this.title,
    this.endedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    if (!nullToAbsent || materialId != null) {
      map['material_id'] = Variable<String>(materialId);
    }
    map['title'] = Variable<String>(title);
    if (!nullToAbsent || endedAt != null) {
      map['ended_at'] = Variable<String>(endedAt);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  ConversationsCompanion toCompanion(bool nullToAbsent) {
    return ConversationsCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      materialId: materialId == null && nullToAbsent
          ? const Value.absent()
          : Value(materialId),
      title: Value(title),
      endedAt: endedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(endedAt),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory ConversationRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ConversationRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      materialId: serializer.fromJson<String?>(json['materialId']),
      title: serializer.fromJson<String>(json['title']),
      endedAt: serializer.fromJson<String?>(json['endedAt']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'materialId': serializer.toJson<String?>(materialId),
      'title': serializer.toJson<String>(title),
      'endedAt': serializer.toJson<String?>(endedAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  ConversationRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    Value<String?> materialId = const Value.absent(),
    String? title,
    Value<String?> endedAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => ConversationRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    materialId: materialId.present ? materialId.value : this.materialId,
    title: title ?? this.title,
    endedAt: endedAt.present ? endedAt.value : this.endedAt,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  ConversationRow copyWithCompanion(ConversationsCompanion data) {
    return ConversationRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      materialId: data.materialId.present
          ? data.materialId.value
          : this.materialId,
      title: data.title.present ? data.title.value : this.title,
      endedAt: data.endedAt.present ? data.endedAt.value : this.endedAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ConversationRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('materialId: $materialId, ')
          ..write('title: $title, ')
          ..write('endedAt: $endedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    materialId,
    title,
    endedAt,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ConversationRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.materialId == this.materialId &&
          other.title == this.title &&
          other.endedAt == this.endedAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class ConversationsCompanion extends UpdateCompanion<ConversationRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String?> materialId;
  final Value<String> title;
  final Value<String?> endedAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const ConversationsCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.title = const Value.absent(),
    this.endedAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ConversationsCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.title = const Value.absent(),
    this.endedAt = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<ConversationRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? materialId,
    Expression<String>? title,
    Expression<String>? endedAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (materialId != null) 'material_id': materialId,
      if (title != null) 'title': title,
      if (endedAt != null) 'ended_at': endedAt,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ConversationsCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String?>? materialId,
    Value<String>? title,
    Value<String?>? endedAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return ConversationsCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      materialId: materialId ?? this.materialId,
      title: title ?? this.title,
      endedAt: endedAt ?? this.endedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (materialId.present) {
      map['material_id'] = Variable<String>(materialId.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (endedAt.present) {
      map['ended_at'] = Variable<String>(endedAt.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ConversationsCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('materialId: $materialId, ')
          ..write('title: $title, ')
          ..write('endedAt: $endedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $QuestionsTable extends Questions
    with TableInfo<$QuestionsTable, QuestionRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $QuestionsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _conversationIdMeta = const VerificationMeta(
    'conversationId',
  );
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
    'conversation_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES conversation (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _originMessageIdMeta = const VerificationMeta(
    'originMessageId',
  );
  @override
  late final GeneratedColumn<String> originMessageId = GeneratedColumn<String>(
    'origin_message_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _materialIdMeta = const VerificationMeta(
    'materialId',
  );
  @override
  late final GeneratedColumn<String> materialId = GeneratedColumn<String>(
    'material_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES material (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _pageNoMeta = const VerificationMeta('pageNo');
  @override
  late final GeneratedColumn<int> pageNo = GeneratedColumn<int>(
    'page_no',
    aliasedName,
    true,
    check: () =>
        pageNo.isNull() | ComparableExpr(pageNo).isBiggerOrEqualValue(1),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _stemMeta = const VerificationMeta('stem');
  @override
  late final GeneratedColumn<String> stem = GeneratedColumn<String>(
    'stem',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _imageHashesJsonMeta = const VerificationMeta(
    'imageHashesJson',
  );
  @override
  late final GeneratedColumn<String> imageHashesJson = GeneratedColumn<String>(
    'image_hashes_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _referenceSolutionMeta = const VerificationMeta(
    'referenceSolution',
  );
  @override
  late final GeneratedColumn<String> referenceSolution =
      GeneratedColumn<String>(
        'reference_solution',
        aliasedName,
        false,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
        defaultValue: const Constant(''),
      );
  static const VerificationMeta _masteryMeta = const VerificationMeta(
    'mastery',
  );
  @override
  late final GeneratedColumn<String> mastery = GeneratedColumn<String>(
    'mastery',
    aliasedName,
    false,
    check: () => mastery.isIn(questionMasteries),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('unmastered'),
  );
  static const VerificationMeta _hintLevelMeta = const VerificationMeta(
    'hintLevel',
  );
  @override
  late final GeneratedColumn<int> hintLevel = GeneratedColumn<int>(
    'hint_level',
    aliasedName,
    false,
    check: () => ComparableExpr(hintLevel).isBetweenValues(0, 5),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _intervalDaysMeta = const VerificationMeta(
    'intervalDays',
  );
  @override
  late final GeneratedColumn<int> intervalDays = GeneratedColumn<int>(
    'interval_days',
    aliasedName,
    false,
    check: () => ComparableExpr(intervalDays).isBiggerOrEqualValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _reviewCountMeta = const VerificationMeta(
    'reviewCount',
  );
  @override
  late final GeneratedColumn<int> reviewCount = GeneratedColumn<int>(
    'review_count',
    aliasedName,
    false,
    check: () => ComparableExpr(reviewCount).isBiggerOrEqualValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _nextReviewAtMeta = const VerificationMeta(
    'nextReviewAt',
  );
  @override
  late final GeneratedColumn<String> nextReviewAt = GeneratedColumn<String>(
    'next_review_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _lastAttemptedAtMeta = const VerificationMeta(
    'lastAttemptedAt',
  );
  @override
  late final GeneratedColumn<String> lastAttemptedAt = GeneratedColumn<String>(
    'last_attempted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    conversationId,
    originMessageId,
    materialId,
    pageNo,
    stem,
    imageHashesJson,
    referenceSolution,
    mastery,
    hintLevel,
    intervalDays,
    reviewCount,
    nextReviewAt,
    lastAttemptedAt,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'question';
  @override
  VerificationContext validateIntegrity(
    Insertable<QuestionRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
        _conversationIdMeta,
        conversationId.isAcceptableOrUnknown(
          data['conversation_id']!,
          _conversationIdMeta,
        ),
      );
    }
    if (data.containsKey('origin_message_id')) {
      context.handle(
        _originMessageIdMeta,
        originMessageId.isAcceptableOrUnknown(
          data['origin_message_id']!,
          _originMessageIdMeta,
        ),
      );
    }
    if (data.containsKey('material_id')) {
      context.handle(
        _materialIdMeta,
        materialId.isAcceptableOrUnknown(data['material_id']!, _materialIdMeta),
      );
    }
    if (data.containsKey('page_no')) {
      context.handle(
        _pageNoMeta,
        pageNo.isAcceptableOrUnknown(data['page_no']!, _pageNoMeta),
      );
    }
    if (data.containsKey('stem')) {
      context.handle(
        _stemMeta,
        stem.isAcceptableOrUnknown(data['stem']!, _stemMeta),
      );
    }
    if (data.containsKey('image_hashes_json')) {
      context.handle(
        _imageHashesJsonMeta,
        imageHashesJson.isAcceptableOrUnknown(
          data['image_hashes_json']!,
          _imageHashesJsonMeta,
        ),
      );
    }
    if (data.containsKey('reference_solution')) {
      context.handle(
        _referenceSolutionMeta,
        referenceSolution.isAcceptableOrUnknown(
          data['reference_solution']!,
          _referenceSolutionMeta,
        ),
      );
    }
    if (data.containsKey('mastery')) {
      context.handle(
        _masteryMeta,
        mastery.isAcceptableOrUnknown(data['mastery']!, _masteryMeta),
      );
    }
    if (data.containsKey('hint_level')) {
      context.handle(
        _hintLevelMeta,
        hintLevel.isAcceptableOrUnknown(data['hint_level']!, _hintLevelMeta),
      );
    }
    if (data.containsKey('interval_days')) {
      context.handle(
        _intervalDaysMeta,
        intervalDays.isAcceptableOrUnknown(
          data['interval_days']!,
          _intervalDaysMeta,
        ),
      );
    }
    if (data.containsKey('review_count')) {
      context.handle(
        _reviewCountMeta,
        reviewCount.isAcceptableOrUnknown(
          data['review_count']!,
          _reviewCountMeta,
        ),
      );
    }
    if (data.containsKey('next_review_at')) {
      context.handle(
        _nextReviewAtMeta,
        nextReviewAt.isAcceptableOrUnknown(
          data['next_review_at']!,
          _nextReviewAtMeta,
        ),
      );
    }
    if (data.containsKey('last_attempted_at')) {
      context.handle(
        _lastAttemptedAtMeta,
        lastAttemptedAt.isAcceptableOrUnknown(
          data['last_attempted_at']!,
          _lastAttemptedAtMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  QuestionRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return QuestionRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      conversationId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}conversation_id'],
      ),
      originMessageId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}origin_message_id'],
      ),
      materialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}material_id'],
      ),
      pageNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_no'],
      ),
      stem: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}stem'],
      )!,
      imageHashesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}image_hashes_json'],
      )!,
      referenceSolution: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}reference_solution'],
      )!,
      mastery: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mastery'],
      )!,
      hintLevel: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}hint_level'],
      )!,
      intervalDays: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}interval_days'],
      )!,
      reviewCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}review_count'],
      )!,
      nextReviewAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}next_review_at'],
      ),
      lastAttemptedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_attempted_at'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $QuestionsTable createAlias(String alias) {
    return $QuestionsTable(attachedDatabase, alias);
  }
}

class QuestionRow extends DataClass implements Insertable<QuestionRow> {
  final String id;
  final String? goalId;
  final String? conversationId;
  final String? originMessageId;
  final String? materialId;
  final int? pageNo;
  final String stem;
  final String imageHashesJson;
  final String referenceSolution;
  final String mastery;
  final int hintLevel;
  final int intervalDays;
  final int reviewCount;
  final String? nextReviewAt;
  final String? lastAttemptedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const QuestionRow({
    required this.id,
    this.goalId,
    this.conversationId,
    this.originMessageId,
    this.materialId,
    this.pageNo,
    required this.stem,
    required this.imageHashesJson,
    required this.referenceSolution,
    required this.mastery,
    required this.hintLevel,
    required this.intervalDays,
    required this.reviewCount,
    this.nextReviewAt,
    this.lastAttemptedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    if (!nullToAbsent || conversationId != null) {
      map['conversation_id'] = Variable<String>(conversationId);
    }
    if (!nullToAbsent || originMessageId != null) {
      map['origin_message_id'] = Variable<String>(originMessageId);
    }
    if (!nullToAbsent || materialId != null) {
      map['material_id'] = Variable<String>(materialId);
    }
    if (!nullToAbsent || pageNo != null) {
      map['page_no'] = Variable<int>(pageNo);
    }
    map['stem'] = Variable<String>(stem);
    map['image_hashes_json'] = Variable<String>(imageHashesJson);
    map['reference_solution'] = Variable<String>(referenceSolution);
    map['mastery'] = Variable<String>(mastery);
    map['hint_level'] = Variable<int>(hintLevel);
    map['interval_days'] = Variable<int>(intervalDays);
    map['review_count'] = Variable<int>(reviewCount);
    if (!nullToAbsent || nextReviewAt != null) {
      map['next_review_at'] = Variable<String>(nextReviewAt);
    }
    if (!nullToAbsent || lastAttemptedAt != null) {
      map['last_attempted_at'] = Variable<String>(lastAttemptedAt);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  QuestionsCompanion toCompanion(bool nullToAbsent) {
    return QuestionsCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      conversationId: conversationId == null && nullToAbsent
          ? const Value.absent()
          : Value(conversationId),
      originMessageId: originMessageId == null && nullToAbsent
          ? const Value.absent()
          : Value(originMessageId),
      materialId: materialId == null && nullToAbsent
          ? const Value.absent()
          : Value(materialId),
      pageNo: pageNo == null && nullToAbsent
          ? const Value.absent()
          : Value(pageNo),
      stem: Value(stem),
      imageHashesJson: Value(imageHashesJson),
      referenceSolution: Value(referenceSolution),
      mastery: Value(mastery),
      hintLevel: Value(hintLevel),
      intervalDays: Value(intervalDays),
      reviewCount: Value(reviewCount),
      nextReviewAt: nextReviewAt == null && nullToAbsent
          ? const Value.absent()
          : Value(nextReviewAt),
      lastAttemptedAt: lastAttemptedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastAttemptedAt),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory QuestionRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return QuestionRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      conversationId: serializer.fromJson<String?>(json['conversationId']),
      originMessageId: serializer.fromJson<String?>(json['originMessageId']),
      materialId: serializer.fromJson<String?>(json['materialId']),
      pageNo: serializer.fromJson<int?>(json['pageNo']),
      stem: serializer.fromJson<String>(json['stem']),
      imageHashesJson: serializer.fromJson<String>(json['imageHashesJson']),
      referenceSolution: serializer.fromJson<String>(json['referenceSolution']),
      mastery: serializer.fromJson<String>(json['mastery']),
      hintLevel: serializer.fromJson<int>(json['hintLevel']),
      intervalDays: serializer.fromJson<int>(json['intervalDays']),
      reviewCount: serializer.fromJson<int>(json['reviewCount']),
      nextReviewAt: serializer.fromJson<String?>(json['nextReviewAt']),
      lastAttemptedAt: serializer.fromJson<String?>(json['lastAttemptedAt']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'conversationId': serializer.toJson<String?>(conversationId),
      'originMessageId': serializer.toJson<String?>(originMessageId),
      'materialId': serializer.toJson<String?>(materialId),
      'pageNo': serializer.toJson<int?>(pageNo),
      'stem': serializer.toJson<String>(stem),
      'imageHashesJson': serializer.toJson<String>(imageHashesJson),
      'referenceSolution': serializer.toJson<String>(referenceSolution),
      'mastery': serializer.toJson<String>(mastery),
      'hintLevel': serializer.toJson<int>(hintLevel),
      'intervalDays': serializer.toJson<int>(intervalDays),
      'reviewCount': serializer.toJson<int>(reviewCount),
      'nextReviewAt': serializer.toJson<String?>(nextReviewAt),
      'lastAttemptedAt': serializer.toJson<String?>(lastAttemptedAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  QuestionRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    Value<String?> conversationId = const Value.absent(),
    Value<String?> originMessageId = const Value.absent(),
    Value<String?> materialId = const Value.absent(),
    Value<int?> pageNo = const Value.absent(),
    String? stem,
    String? imageHashesJson,
    String? referenceSolution,
    String? mastery,
    int? hintLevel,
    int? intervalDays,
    int? reviewCount,
    Value<String?> nextReviewAt = const Value.absent(),
    Value<String?> lastAttemptedAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => QuestionRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    conversationId: conversationId.present
        ? conversationId.value
        : this.conversationId,
    originMessageId: originMessageId.present
        ? originMessageId.value
        : this.originMessageId,
    materialId: materialId.present ? materialId.value : this.materialId,
    pageNo: pageNo.present ? pageNo.value : this.pageNo,
    stem: stem ?? this.stem,
    imageHashesJson: imageHashesJson ?? this.imageHashesJson,
    referenceSolution: referenceSolution ?? this.referenceSolution,
    mastery: mastery ?? this.mastery,
    hintLevel: hintLevel ?? this.hintLevel,
    intervalDays: intervalDays ?? this.intervalDays,
    reviewCount: reviewCount ?? this.reviewCount,
    nextReviewAt: nextReviewAt.present ? nextReviewAt.value : this.nextReviewAt,
    lastAttemptedAt: lastAttemptedAt.present
        ? lastAttemptedAt.value
        : this.lastAttemptedAt,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  QuestionRow copyWithCompanion(QuestionsCompanion data) {
    return QuestionRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      originMessageId: data.originMessageId.present
          ? data.originMessageId.value
          : this.originMessageId,
      materialId: data.materialId.present
          ? data.materialId.value
          : this.materialId,
      pageNo: data.pageNo.present ? data.pageNo.value : this.pageNo,
      stem: data.stem.present ? data.stem.value : this.stem,
      imageHashesJson: data.imageHashesJson.present
          ? data.imageHashesJson.value
          : this.imageHashesJson,
      referenceSolution: data.referenceSolution.present
          ? data.referenceSolution.value
          : this.referenceSolution,
      mastery: data.mastery.present ? data.mastery.value : this.mastery,
      hintLevel: data.hintLevel.present ? data.hintLevel.value : this.hintLevel,
      intervalDays: data.intervalDays.present
          ? data.intervalDays.value
          : this.intervalDays,
      reviewCount: data.reviewCount.present
          ? data.reviewCount.value
          : this.reviewCount,
      nextReviewAt: data.nextReviewAt.present
          ? data.nextReviewAt.value
          : this.nextReviewAt,
      lastAttemptedAt: data.lastAttemptedAt.present
          ? data.lastAttemptedAt.value
          : this.lastAttemptedAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('QuestionRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('conversationId: $conversationId, ')
          ..write('originMessageId: $originMessageId, ')
          ..write('materialId: $materialId, ')
          ..write('pageNo: $pageNo, ')
          ..write('stem: $stem, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('referenceSolution: $referenceSolution, ')
          ..write('mastery: $mastery, ')
          ..write('hintLevel: $hintLevel, ')
          ..write('intervalDays: $intervalDays, ')
          ..write('reviewCount: $reviewCount, ')
          ..write('nextReviewAt: $nextReviewAt, ')
          ..write('lastAttemptedAt: $lastAttemptedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    conversationId,
    originMessageId,
    materialId,
    pageNo,
    stem,
    imageHashesJson,
    referenceSolution,
    mastery,
    hintLevel,
    intervalDays,
    reviewCount,
    nextReviewAt,
    lastAttemptedAt,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is QuestionRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.conversationId == this.conversationId &&
          other.originMessageId == this.originMessageId &&
          other.materialId == this.materialId &&
          other.pageNo == this.pageNo &&
          other.stem == this.stem &&
          other.imageHashesJson == this.imageHashesJson &&
          other.referenceSolution == this.referenceSolution &&
          other.mastery == this.mastery &&
          other.hintLevel == this.hintLevel &&
          other.intervalDays == this.intervalDays &&
          other.reviewCount == this.reviewCount &&
          other.nextReviewAt == this.nextReviewAt &&
          other.lastAttemptedAt == this.lastAttemptedAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class QuestionsCompanion extends UpdateCompanion<QuestionRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String?> conversationId;
  final Value<String?> originMessageId;
  final Value<String?> materialId;
  final Value<int?> pageNo;
  final Value<String> stem;
  final Value<String> imageHashesJson;
  final Value<String> referenceSolution;
  final Value<String> mastery;
  final Value<int> hintLevel;
  final Value<int> intervalDays;
  final Value<int> reviewCount;
  final Value<String?> nextReviewAt;
  final Value<String?> lastAttemptedAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const QuestionsCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.originMessageId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.stem = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.referenceSolution = const Value.absent(),
    this.mastery = const Value.absent(),
    this.hintLevel = const Value.absent(),
    this.intervalDays = const Value.absent(),
    this.reviewCount = const Value.absent(),
    this.nextReviewAt = const Value.absent(),
    this.lastAttemptedAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  QuestionsCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.originMessageId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.stem = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.referenceSolution = const Value.absent(),
    this.mastery = const Value.absent(),
    this.hintLevel = const Value.absent(),
    this.intervalDays = const Value.absent(),
    this.reviewCount = const Value.absent(),
    this.nextReviewAt = const Value.absent(),
    this.lastAttemptedAt = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<QuestionRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? conversationId,
    Expression<String>? originMessageId,
    Expression<String>? materialId,
    Expression<int>? pageNo,
    Expression<String>? stem,
    Expression<String>? imageHashesJson,
    Expression<String>? referenceSolution,
    Expression<String>? mastery,
    Expression<int>? hintLevel,
    Expression<int>? intervalDays,
    Expression<int>? reviewCount,
    Expression<String>? nextReviewAt,
    Expression<String>? lastAttemptedAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (conversationId != null) 'conversation_id': conversationId,
      if (originMessageId != null) 'origin_message_id': originMessageId,
      if (materialId != null) 'material_id': materialId,
      if (pageNo != null) 'page_no': pageNo,
      if (stem != null) 'stem': stem,
      if (imageHashesJson != null) 'image_hashes_json': imageHashesJson,
      if (referenceSolution != null) 'reference_solution': referenceSolution,
      if (mastery != null) 'mastery': mastery,
      if (hintLevel != null) 'hint_level': hintLevel,
      if (intervalDays != null) 'interval_days': intervalDays,
      if (reviewCount != null) 'review_count': reviewCount,
      if (nextReviewAt != null) 'next_review_at': nextReviewAt,
      if (lastAttemptedAt != null) 'last_attempted_at': lastAttemptedAt,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  QuestionsCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String?>? conversationId,
    Value<String?>? originMessageId,
    Value<String?>? materialId,
    Value<int?>? pageNo,
    Value<String>? stem,
    Value<String>? imageHashesJson,
    Value<String>? referenceSolution,
    Value<String>? mastery,
    Value<int>? hintLevel,
    Value<int>? intervalDays,
    Value<int>? reviewCount,
    Value<String?>? nextReviewAt,
    Value<String?>? lastAttemptedAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return QuestionsCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      conversationId: conversationId ?? this.conversationId,
      originMessageId: originMessageId ?? this.originMessageId,
      materialId: materialId ?? this.materialId,
      pageNo: pageNo ?? this.pageNo,
      stem: stem ?? this.stem,
      imageHashesJson: imageHashesJson ?? this.imageHashesJson,
      referenceSolution: referenceSolution ?? this.referenceSolution,
      mastery: mastery ?? this.mastery,
      hintLevel: hintLevel ?? this.hintLevel,
      intervalDays: intervalDays ?? this.intervalDays,
      reviewCount: reviewCount ?? this.reviewCount,
      nextReviewAt: nextReviewAt ?? this.nextReviewAt,
      lastAttemptedAt: lastAttemptedAt ?? this.lastAttemptedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (originMessageId.present) {
      map['origin_message_id'] = Variable<String>(originMessageId.value);
    }
    if (materialId.present) {
      map['material_id'] = Variable<String>(materialId.value);
    }
    if (pageNo.present) {
      map['page_no'] = Variable<int>(pageNo.value);
    }
    if (stem.present) {
      map['stem'] = Variable<String>(stem.value);
    }
    if (imageHashesJson.present) {
      map['image_hashes_json'] = Variable<String>(imageHashesJson.value);
    }
    if (referenceSolution.present) {
      map['reference_solution'] = Variable<String>(referenceSolution.value);
    }
    if (mastery.present) {
      map['mastery'] = Variable<String>(mastery.value);
    }
    if (hintLevel.present) {
      map['hint_level'] = Variable<int>(hintLevel.value);
    }
    if (intervalDays.present) {
      map['interval_days'] = Variable<int>(intervalDays.value);
    }
    if (reviewCount.present) {
      map['review_count'] = Variable<int>(reviewCount.value);
    }
    if (nextReviewAt.present) {
      map['next_review_at'] = Variable<String>(nextReviewAt.value);
    }
    if (lastAttemptedAt.present) {
      map['last_attempted_at'] = Variable<String>(lastAttemptedAt.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('QuestionsCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('conversationId: $conversationId, ')
          ..write('originMessageId: $originMessageId, ')
          ..write('materialId: $materialId, ')
          ..write('pageNo: $pageNo, ')
          ..write('stem: $stem, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('referenceSolution: $referenceSolution, ')
          ..write('mastery: $mastery, ')
          ..write('hintLevel: $hintLevel, ')
          ..write('intervalDays: $intervalDays, ')
          ..write('reviewCount: $reviewCount, ')
          ..write('nextReviewAt: $nextReviewAt, ')
          ..write('lastAttemptedAt: $lastAttemptedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $StudyLogsTable extends StudyLogs
    with TableInfo<$StudyLogsTable, StudyLogRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $StudyLogsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _materialIdMeta = const VerificationMeta(
    'materialId',
  );
  @override
  late final GeneratedColumn<String> materialId = GeneratedColumn<String>(
    'material_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES material (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _conversationIdMeta = const VerificationMeta(
    'conversationId',
  );
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
    'conversation_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES conversation (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _questionIdMeta = const VerificationMeta(
    'questionId',
  );
  @override
  late final GeneratedColumn<String> questionId = GeneratedColumn<String>(
    'question_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES question (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _modeMeta = const VerificationMeta('mode');
  @override
  late final GeneratedColumn<String> mode = GeneratedColumn<String>(
    'mode',
    aliasedName,
    false,
    check: () => mode.isIn(studyLogModes),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _startedAtMeta = const VerificationMeta(
    'startedAt',
  );
  @override
  late final GeneratedColumn<String> startedAt = GeneratedColumn<String>(
    'started_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _endedAtMeta = const VerificationMeta(
    'endedAt',
  );
  @override
  late final GeneratedColumn<String> endedAt = GeneratedColumn<String>(
    'ended_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _durationSecondsMeta = const VerificationMeta(
    'durationSeconds',
  );
  @override
  late final GeneratedColumn<int> durationSeconds = GeneratedColumn<int>(
    'duration_seconds',
    aliasedName,
    false,
    check: () => ComparableExpr(durationSeconds).isBiggerThanValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _noteMeta = const VerificationMeta('note');
  @override
  late final GeneratedColumn<String> note = GeneratedColumn<String>(
    'note',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    materialId,
    conversationId,
    questionId,
    mode,
    startedAt,
    endedAt,
    durationSeconds,
    note,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'study_log';
  @override
  VerificationContext validateIntegrity(
    Insertable<StudyLogRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('material_id')) {
      context.handle(
        _materialIdMeta,
        materialId.isAcceptableOrUnknown(data['material_id']!, _materialIdMeta),
      );
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
        _conversationIdMeta,
        conversationId.isAcceptableOrUnknown(
          data['conversation_id']!,
          _conversationIdMeta,
        ),
      );
    }
    if (data.containsKey('question_id')) {
      context.handle(
        _questionIdMeta,
        questionId.isAcceptableOrUnknown(data['question_id']!, _questionIdMeta),
      );
    }
    if (data.containsKey('mode')) {
      context.handle(
        _modeMeta,
        mode.isAcceptableOrUnknown(data['mode']!, _modeMeta),
      );
    } else if (isInserting) {
      context.missing(_modeMeta);
    }
    if (data.containsKey('started_at')) {
      context.handle(
        _startedAtMeta,
        startedAt.isAcceptableOrUnknown(data['started_at']!, _startedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_startedAtMeta);
    }
    if (data.containsKey('ended_at')) {
      context.handle(
        _endedAtMeta,
        endedAt.isAcceptableOrUnknown(data['ended_at']!, _endedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_endedAtMeta);
    }
    if (data.containsKey('duration_seconds')) {
      context.handle(
        _durationSecondsMeta,
        durationSeconds.isAcceptableOrUnknown(
          data['duration_seconds']!,
          _durationSecondsMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_durationSecondsMeta);
    }
    if (data.containsKey('note')) {
      context.handle(
        _noteMeta,
        note.isAcceptableOrUnknown(data['note']!, _noteMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  StudyLogRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return StudyLogRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      materialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}material_id'],
      ),
      conversationId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}conversation_id'],
      ),
      questionId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}question_id'],
      ),
      mode: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mode'],
      )!,
      startedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}started_at'],
      )!,
      endedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}ended_at'],
      )!,
      durationSeconds: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}duration_seconds'],
      )!,
      note: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}note'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $StudyLogsTable createAlias(String alias) {
    return $StudyLogsTable(attachedDatabase, alias);
  }
}

class StudyLogRow extends DataClass implements Insertable<StudyLogRow> {
  final String id;
  final String? goalId;
  final String? materialId;
  final String? conversationId;
  final String? questionId;
  final String mode;
  final String startedAt;
  final String endedAt;
  final int durationSeconds;
  final String note;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const StudyLogRow({
    required this.id,
    this.goalId,
    this.materialId,
    this.conversationId,
    this.questionId,
    required this.mode,
    required this.startedAt,
    required this.endedAt,
    required this.durationSeconds,
    required this.note,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    if (!nullToAbsent || materialId != null) {
      map['material_id'] = Variable<String>(materialId);
    }
    if (!nullToAbsent || conversationId != null) {
      map['conversation_id'] = Variable<String>(conversationId);
    }
    if (!nullToAbsent || questionId != null) {
      map['question_id'] = Variable<String>(questionId);
    }
    map['mode'] = Variable<String>(mode);
    map['started_at'] = Variable<String>(startedAt);
    map['ended_at'] = Variable<String>(endedAt);
    map['duration_seconds'] = Variable<int>(durationSeconds);
    map['note'] = Variable<String>(note);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  StudyLogsCompanion toCompanion(bool nullToAbsent) {
    return StudyLogsCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      materialId: materialId == null && nullToAbsent
          ? const Value.absent()
          : Value(materialId),
      conversationId: conversationId == null && nullToAbsent
          ? const Value.absent()
          : Value(conversationId),
      questionId: questionId == null && nullToAbsent
          ? const Value.absent()
          : Value(questionId),
      mode: Value(mode),
      startedAt: Value(startedAt),
      endedAt: Value(endedAt),
      durationSeconds: Value(durationSeconds),
      note: Value(note),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory StudyLogRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return StudyLogRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      materialId: serializer.fromJson<String?>(json['materialId']),
      conversationId: serializer.fromJson<String?>(json['conversationId']),
      questionId: serializer.fromJson<String?>(json['questionId']),
      mode: serializer.fromJson<String>(json['mode']),
      startedAt: serializer.fromJson<String>(json['startedAt']),
      endedAt: serializer.fromJson<String>(json['endedAt']),
      durationSeconds: serializer.fromJson<int>(json['durationSeconds']),
      note: serializer.fromJson<String>(json['note']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'materialId': serializer.toJson<String?>(materialId),
      'conversationId': serializer.toJson<String?>(conversationId),
      'questionId': serializer.toJson<String?>(questionId),
      'mode': serializer.toJson<String>(mode),
      'startedAt': serializer.toJson<String>(startedAt),
      'endedAt': serializer.toJson<String>(endedAt),
      'durationSeconds': serializer.toJson<int>(durationSeconds),
      'note': serializer.toJson<String>(note),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  StudyLogRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    Value<String?> materialId = const Value.absent(),
    Value<String?> conversationId = const Value.absent(),
    Value<String?> questionId = const Value.absent(),
    String? mode,
    String? startedAt,
    String? endedAt,
    int? durationSeconds,
    String? note,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => StudyLogRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    materialId: materialId.present ? materialId.value : this.materialId,
    conversationId: conversationId.present
        ? conversationId.value
        : this.conversationId,
    questionId: questionId.present ? questionId.value : this.questionId,
    mode: mode ?? this.mode,
    startedAt: startedAt ?? this.startedAt,
    endedAt: endedAt ?? this.endedAt,
    durationSeconds: durationSeconds ?? this.durationSeconds,
    note: note ?? this.note,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  StudyLogRow copyWithCompanion(StudyLogsCompanion data) {
    return StudyLogRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      materialId: data.materialId.present
          ? data.materialId.value
          : this.materialId,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      questionId: data.questionId.present
          ? data.questionId.value
          : this.questionId,
      mode: data.mode.present ? data.mode.value : this.mode,
      startedAt: data.startedAt.present ? data.startedAt.value : this.startedAt,
      endedAt: data.endedAt.present ? data.endedAt.value : this.endedAt,
      durationSeconds: data.durationSeconds.present
          ? data.durationSeconds.value
          : this.durationSeconds,
      note: data.note.present ? data.note.value : this.note,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('StudyLogRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('materialId: $materialId, ')
          ..write('conversationId: $conversationId, ')
          ..write('questionId: $questionId, ')
          ..write('mode: $mode, ')
          ..write('startedAt: $startedAt, ')
          ..write('endedAt: $endedAt, ')
          ..write('durationSeconds: $durationSeconds, ')
          ..write('note: $note, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    materialId,
    conversationId,
    questionId,
    mode,
    startedAt,
    endedAt,
    durationSeconds,
    note,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is StudyLogRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.materialId == this.materialId &&
          other.conversationId == this.conversationId &&
          other.questionId == this.questionId &&
          other.mode == this.mode &&
          other.startedAt == this.startedAt &&
          other.endedAt == this.endedAt &&
          other.durationSeconds == this.durationSeconds &&
          other.note == this.note &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class StudyLogsCompanion extends UpdateCompanion<StudyLogRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String?> materialId;
  final Value<String?> conversationId;
  final Value<String?> questionId;
  final Value<String> mode;
  final Value<String> startedAt;
  final Value<String> endedAt;
  final Value<int> durationSeconds;
  final Value<String> note;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const StudyLogsCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.questionId = const Value.absent(),
    this.mode = const Value.absent(),
    this.startedAt = const Value.absent(),
    this.endedAt = const Value.absent(),
    this.durationSeconds = const Value.absent(),
    this.note = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  StudyLogsCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.questionId = const Value.absent(),
    required String mode,
    required String startedAt,
    required String endedAt,
    required int durationSeconds,
    this.note = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       mode = Value(mode),
       startedAt = Value(startedAt),
       endedAt = Value(endedAt),
       durationSeconds = Value(durationSeconds),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<StudyLogRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? materialId,
    Expression<String>? conversationId,
    Expression<String>? questionId,
    Expression<String>? mode,
    Expression<String>? startedAt,
    Expression<String>? endedAt,
    Expression<int>? durationSeconds,
    Expression<String>? note,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (materialId != null) 'material_id': materialId,
      if (conversationId != null) 'conversation_id': conversationId,
      if (questionId != null) 'question_id': questionId,
      if (mode != null) 'mode': mode,
      if (startedAt != null) 'started_at': startedAt,
      if (endedAt != null) 'ended_at': endedAt,
      if (durationSeconds != null) 'duration_seconds': durationSeconds,
      if (note != null) 'note': note,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  StudyLogsCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String?>? materialId,
    Value<String?>? conversationId,
    Value<String?>? questionId,
    Value<String>? mode,
    Value<String>? startedAt,
    Value<String>? endedAt,
    Value<int>? durationSeconds,
    Value<String>? note,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return StudyLogsCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      materialId: materialId ?? this.materialId,
      conversationId: conversationId ?? this.conversationId,
      questionId: questionId ?? this.questionId,
      mode: mode ?? this.mode,
      startedAt: startedAt ?? this.startedAt,
      endedAt: endedAt ?? this.endedAt,
      durationSeconds: durationSeconds ?? this.durationSeconds,
      note: note ?? this.note,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (materialId.present) {
      map['material_id'] = Variable<String>(materialId.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (questionId.present) {
      map['question_id'] = Variable<String>(questionId.value);
    }
    if (mode.present) {
      map['mode'] = Variable<String>(mode.value);
    }
    if (startedAt.present) {
      map['started_at'] = Variable<String>(startedAt.value);
    }
    if (endedAt.present) {
      map['ended_at'] = Variable<String>(endedAt.value);
    }
    if (durationSeconds.present) {
      map['duration_seconds'] = Variable<int>(durationSeconds.value);
    }
    if (note.present) {
      map['note'] = Variable<String>(note.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('StudyLogsCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('materialId: $materialId, ')
          ..write('conversationId: $conversationId, ')
          ..write('questionId: $questionId, ')
          ..write('mode: $mode, ')
          ..write('startedAt: $startedAt, ')
          ..write('endedAt: $endedAt, ')
          ..write('durationSeconds: $durationSeconds, ')
          ..write('note: $note, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MaterialPagesTable extends MaterialPages
    with TableInfo<$MaterialPagesTable, MaterialPageRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MaterialPagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _materialIdMeta = const VerificationMeta(
    'materialId',
  );
  @override
  late final GeneratedColumn<String> materialId = GeneratedColumn<String>(
    'material_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES material (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _pageNoMeta = const VerificationMeta('pageNo');
  @override
  late final GeneratedColumn<int> pageNo = GeneratedColumn<int>(
    'page_no',
    aliasedName,
    false,
    check: () => ComparableExpr(pageNo).isBiggerOrEqualValue(1),
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _labelMeta = const VerificationMeta('label');
  @override
  late final GeneratedColumn<String> label = GeneratedColumn<String>(
    'label',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'content',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _semanticBlocksJsonMeta =
      const VerificationMeta('semanticBlocksJson');
  @override
  late final GeneratedColumn<String> semanticBlocksJson =
      GeneratedColumn<String>(
        'semantic_blocks_json',
        aliasedName,
        true,
        type: DriftSqlType.string,
        requiredDuringInsert: false,
      );
  static const VerificationMeta _imageHashMeta = const VerificationMeta(
    'imageHash',
  );
  @override
  late final GeneratedColumn<String> imageHash = GeneratedColumn<String>(
    'image_hash',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    materialId,
    pageNo,
    label,
    content,
    semanticBlocksJson,
    imageHash,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'material_page';
  @override
  VerificationContext validateIntegrity(
    Insertable<MaterialPageRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('material_id')) {
      context.handle(
        _materialIdMeta,
        materialId.isAcceptableOrUnknown(data['material_id']!, _materialIdMeta),
      );
    } else if (isInserting) {
      context.missing(_materialIdMeta);
    }
    if (data.containsKey('page_no')) {
      context.handle(
        _pageNoMeta,
        pageNo.isAcceptableOrUnknown(data['page_no']!, _pageNoMeta),
      );
    } else if (isInserting) {
      context.missing(_pageNoMeta);
    }
    if (data.containsKey('label')) {
      context.handle(
        _labelMeta,
        label.isAcceptableOrUnknown(data['label']!, _labelMeta),
      );
    }
    if (data.containsKey('content')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['content']!, _contentMeta),
      );
    }
    if (data.containsKey('semantic_blocks_json')) {
      context.handle(
        _semanticBlocksJsonMeta,
        semanticBlocksJson.isAcceptableOrUnknown(
          data['semantic_blocks_json']!,
          _semanticBlocksJsonMeta,
        ),
      );
    }
    if (data.containsKey('image_hash')) {
      context.handle(
        _imageHashMeta,
        imageHash.isAcceptableOrUnknown(data['image_hash']!, _imageHashMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  List<Set<GeneratedColumn>> get uniqueKeys => [
    {materialId, pageNo},
  ];
  @override
  MaterialPageRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MaterialPageRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      materialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}material_id'],
      )!,
      pageNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_no'],
      )!,
      label: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}label'],
      )!,
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content'],
      )!,
      semanticBlocksJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}semantic_blocks_json'],
      ),
      imageHash: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}image_hash'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $MaterialPagesTable createAlias(String alias) {
    return $MaterialPagesTable(attachedDatabase, alias);
  }
}

class MaterialPageRow extends DataClass implements Insertable<MaterialPageRow> {
  final String id;
  final String materialId;
  final int pageNo;
  final String label;
  final String content;
  final String? semanticBlocksJson;
  final String? imageHash;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MaterialPageRow({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.label,
    required this.content,
    this.semanticBlocksJson,
    this.imageHash,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['material_id'] = Variable<String>(materialId);
    map['page_no'] = Variable<int>(pageNo);
    map['label'] = Variable<String>(label);
    map['content'] = Variable<String>(content);
    if (!nullToAbsent || semanticBlocksJson != null) {
      map['semantic_blocks_json'] = Variable<String>(semanticBlocksJson);
    }
    if (!nullToAbsent || imageHash != null) {
      map['image_hash'] = Variable<String>(imageHash);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  MaterialPagesCompanion toCompanion(bool nullToAbsent) {
    return MaterialPagesCompanion(
      id: Value(id),
      materialId: Value(materialId),
      pageNo: Value(pageNo),
      label: Value(label),
      content: Value(content),
      semanticBlocksJson: semanticBlocksJson == null && nullToAbsent
          ? const Value.absent()
          : Value(semanticBlocksJson),
      imageHash: imageHash == null && nullToAbsent
          ? const Value.absent()
          : Value(imageHash),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory MaterialPageRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MaterialPageRow(
      id: serializer.fromJson<String>(json['id']),
      materialId: serializer.fromJson<String>(json['materialId']),
      pageNo: serializer.fromJson<int>(json['pageNo']),
      label: serializer.fromJson<String>(json['label']),
      content: serializer.fromJson<String>(json['content']),
      semanticBlocksJson: serializer.fromJson<String?>(
        json['semanticBlocksJson'],
      ),
      imageHash: serializer.fromJson<String?>(json['imageHash']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'materialId': serializer.toJson<String>(materialId),
      'pageNo': serializer.toJson<int>(pageNo),
      'label': serializer.toJson<String>(label),
      'content': serializer.toJson<String>(content),
      'semanticBlocksJson': serializer.toJson<String?>(semanticBlocksJson),
      'imageHash': serializer.toJson<String?>(imageHash),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  MaterialPageRow copyWith({
    String? id,
    String? materialId,
    int? pageNo,
    String? label,
    String? content,
    Value<String?> semanticBlocksJson = const Value.absent(),
    Value<String?> imageHash = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MaterialPageRow(
    id: id ?? this.id,
    materialId: materialId ?? this.materialId,
    pageNo: pageNo ?? this.pageNo,
    label: label ?? this.label,
    content: content ?? this.content,
    semanticBlocksJson: semanticBlocksJson.present
        ? semanticBlocksJson.value
        : this.semanticBlocksJson,
    imageHash: imageHash.present ? imageHash.value : this.imageHash,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  MaterialPageRow copyWithCompanion(MaterialPagesCompanion data) {
    return MaterialPageRow(
      id: data.id.present ? data.id.value : this.id,
      materialId: data.materialId.present
          ? data.materialId.value
          : this.materialId,
      pageNo: data.pageNo.present ? data.pageNo.value : this.pageNo,
      label: data.label.present ? data.label.value : this.label,
      content: data.content.present ? data.content.value : this.content,
      semanticBlocksJson: data.semanticBlocksJson.present
          ? data.semanticBlocksJson.value
          : this.semanticBlocksJson,
      imageHash: data.imageHash.present ? data.imageHash.value : this.imageHash,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MaterialPageRow(')
          ..write('id: $id, ')
          ..write('materialId: $materialId, ')
          ..write('pageNo: $pageNo, ')
          ..write('label: $label, ')
          ..write('content: $content, ')
          ..write('semanticBlocksJson: $semanticBlocksJson, ')
          ..write('imageHash: $imageHash, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    materialId,
    pageNo,
    label,
    content,
    semanticBlocksJson,
    imageHash,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MaterialPageRow &&
          other.id == this.id &&
          other.materialId == this.materialId &&
          other.pageNo == this.pageNo &&
          other.label == this.label &&
          other.content == this.content &&
          other.semanticBlocksJson == this.semanticBlocksJson &&
          other.imageHash == this.imageHash &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class MaterialPagesCompanion extends UpdateCompanion<MaterialPageRow> {
  final Value<String> id;
  final Value<String> materialId;
  final Value<int> pageNo;
  final Value<String> label;
  final Value<String> content;
  final Value<String?> semanticBlocksJson;
  final Value<String?> imageHash;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const MaterialPagesCompanion({
    this.id = const Value.absent(),
    this.materialId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.label = const Value.absent(),
    this.content = const Value.absent(),
    this.semanticBlocksJson = const Value.absent(),
    this.imageHash = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MaterialPagesCompanion.insert({
    required String id,
    required String materialId,
    required int pageNo,
    this.label = const Value.absent(),
    this.content = const Value.absent(),
    this.semanticBlocksJson = const Value.absent(),
    this.imageHash = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       materialId = Value(materialId),
       pageNo = Value(pageNo),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<MaterialPageRow> custom({
    Expression<String>? id,
    Expression<String>? materialId,
    Expression<int>? pageNo,
    Expression<String>? label,
    Expression<String>? content,
    Expression<String>? semanticBlocksJson,
    Expression<String>? imageHash,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (materialId != null) 'material_id': materialId,
      if (pageNo != null) 'page_no': pageNo,
      if (label != null) 'label': label,
      if (content != null) 'content': content,
      if (semanticBlocksJson != null)
        'semantic_blocks_json': semanticBlocksJson,
      if (imageHash != null) 'image_hash': imageHash,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MaterialPagesCompanion copyWith({
    Value<String>? id,
    Value<String>? materialId,
    Value<int>? pageNo,
    Value<String>? label,
    Value<String>? content,
    Value<String?>? semanticBlocksJson,
    Value<String?>? imageHash,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return MaterialPagesCompanion(
      id: id ?? this.id,
      materialId: materialId ?? this.materialId,
      pageNo: pageNo ?? this.pageNo,
      label: label ?? this.label,
      content: content ?? this.content,
      semanticBlocksJson: semanticBlocksJson ?? this.semanticBlocksJson,
      imageHash: imageHash ?? this.imageHash,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (materialId.present) {
      map['material_id'] = Variable<String>(materialId.value);
    }
    if (pageNo.present) {
      map['page_no'] = Variable<int>(pageNo.value);
    }
    if (label.present) {
      map['label'] = Variable<String>(label.value);
    }
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (semanticBlocksJson.present) {
      map['semantic_blocks_json'] = Variable<String>(semanticBlocksJson.value);
    }
    if (imageHash.present) {
      map['image_hash'] = Variable<String>(imageHash.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MaterialPagesCompanion(')
          ..write('id: $id, ')
          ..write('materialId: $materialId, ')
          ..write('pageNo: $pageNo, ')
          ..write('label: $label, ')
          ..write('content: $content, ')
          ..write('semanticBlocksJson: $semanticBlocksJson, ')
          ..write('imageHash: $imageHash, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $KnowledgeTagsTable extends KnowledgeTags
    with TableInfo<$KnowledgeTagsTable, KnowledgeTagRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $KnowledgeTagsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _nameMeta = const VerificationMeta('name');
  @override
  late final GeneratedColumn<String> name = GeneratedColumn<String>(
    'name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _normalizedNameMeta = const VerificationMeta(
    'normalizedName',
  );
  @override
  late final GeneratedColumn<String> normalizedName = GeneratedColumn<String>(
    'normalized_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    name,
    normalizedName,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'knowledge_tag';
  @override
  VerificationContext validateIntegrity(
    Insertable<KnowledgeTagRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('normalized_name')) {
      context.handle(
        _normalizedNameMeta,
        normalizedName.isAcceptableOrUnknown(
          data['normalized_name']!,
          _normalizedNameMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_normalizedNameMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  KnowledgeTagRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return KnowledgeTagRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      normalizedName: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}normalized_name'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $KnowledgeTagsTable createAlias(String alias) {
    return $KnowledgeTagsTable(attachedDatabase, alias);
  }
}

class KnowledgeTagRow extends DataClass implements Insertable<KnowledgeTagRow> {
  final String id;
  final String? goalId;
  final String name;
  final String normalizedName;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const KnowledgeTagRow({
    required this.id,
    this.goalId,
    required this.name,
    required this.normalizedName,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    map['name'] = Variable<String>(name);
    map['normalized_name'] = Variable<String>(normalizedName);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  KnowledgeTagsCompanion toCompanion(bool nullToAbsent) {
    return KnowledgeTagsCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      name: Value(name),
      normalizedName: Value(normalizedName),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory KnowledgeTagRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return KnowledgeTagRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      name: serializer.fromJson<String>(json['name']),
      normalizedName: serializer.fromJson<String>(json['normalizedName']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'name': serializer.toJson<String>(name),
      'normalizedName': serializer.toJson<String>(normalizedName),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  KnowledgeTagRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    String? name,
    String? normalizedName,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => KnowledgeTagRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    name: name ?? this.name,
    normalizedName: normalizedName ?? this.normalizedName,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  KnowledgeTagRow copyWithCompanion(KnowledgeTagsCompanion data) {
    return KnowledgeTagRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      name: data.name.present ? data.name.value : this.name,
      normalizedName: data.normalizedName.present
          ? data.normalizedName.value
          : this.normalizedName,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('KnowledgeTagRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('name: $name, ')
          ..write('normalizedName: $normalizedName, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    name,
    normalizedName,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is KnowledgeTagRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.name == this.name &&
          other.normalizedName == this.normalizedName &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class KnowledgeTagsCompanion extends UpdateCompanion<KnowledgeTagRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String> name;
  final Value<String> normalizedName;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const KnowledgeTagsCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.name = const Value.absent(),
    this.normalizedName = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  KnowledgeTagsCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    required String name,
    required String normalizedName,
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       name = Value(name),
       normalizedName = Value(normalizedName),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<KnowledgeTagRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? name,
    Expression<String>? normalizedName,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (name != null) 'name': name,
      if (normalizedName != null) 'normalized_name': normalizedName,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  KnowledgeTagsCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String>? name,
    Value<String>? normalizedName,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return KnowledgeTagsCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      name: name ?? this.name,
      normalizedName: normalizedName ?? this.normalizedName,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (normalizedName.present) {
      map['normalized_name'] = Variable<String>(normalizedName.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('KnowledgeTagsCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('name: $name, ')
          ..write('normalizedName: $normalizedName, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $QuestionTagsTable extends QuestionTags
    with TableInfo<$QuestionTagsTable, QuestionTagRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $QuestionTagsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _questionIdMeta = const VerificationMeta(
    'questionId',
  );
  @override
  late final GeneratedColumn<String> questionId = GeneratedColumn<String>(
    'question_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES question (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _tagIdMeta = const VerificationMeta('tagId');
  @override
  late final GeneratedColumn<String> tagId = GeneratedColumn<String>(
    'tag_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES knowledge_tag (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    questionId,
    tagId,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'question_tag';
  @override
  VerificationContext validateIntegrity(
    Insertable<QuestionTagRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('question_id')) {
      context.handle(
        _questionIdMeta,
        questionId.isAcceptableOrUnknown(data['question_id']!, _questionIdMeta),
      );
    } else if (isInserting) {
      context.missing(_questionIdMeta);
    }
    if (data.containsKey('tag_id')) {
      context.handle(
        _tagIdMeta,
        tagId.isAcceptableOrUnknown(data['tag_id']!, _tagIdMeta),
      );
    } else if (isInserting) {
      context.missing(_tagIdMeta);
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  List<Set<GeneratedColumn>> get uniqueKeys => [
    {questionId, tagId},
  ];
  @override
  QuestionTagRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return QuestionTagRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      questionId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}question_id'],
      )!,
      tagId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}tag_id'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $QuestionTagsTable createAlias(String alias) {
    return $QuestionTagsTable(attachedDatabase, alias);
  }
}

class QuestionTagRow extends DataClass implements Insertable<QuestionTagRow> {
  final String id;
  final String questionId;
  final String tagId;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const QuestionTagRow({
    required this.id,
    required this.questionId,
    required this.tagId,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['question_id'] = Variable<String>(questionId);
    map['tag_id'] = Variable<String>(tagId);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  QuestionTagsCompanion toCompanion(bool nullToAbsent) {
    return QuestionTagsCompanion(
      id: Value(id),
      questionId: Value(questionId),
      tagId: Value(tagId),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory QuestionTagRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return QuestionTagRow(
      id: serializer.fromJson<String>(json['id']),
      questionId: serializer.fromJson<String>(json['questionId']),
      tagId: serializer.fromJson<String>(json['tagId']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'questionId': serializer.toJson<String>(questionId),
      'tagId': serializer.toJson<String>(tagId),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  QuestionTagRow copyWith({
    String? id,
    String? questionId,
    String? tagId,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => QuestionTagRow(
    id: id ?? this.id,
    questionId: questionId ?? this.questionId,
    tagId: tagId ?? this.tagId,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  QuestionTagRow copyWithCompanion(QuestionTagsCompanion data) {
    return QuestionTagRow(
      id: data.id.present ? data.id.value : this.id,
      questionId: data.questionId.present
          ? data.questionId.value
          : this.questionId,
      tagId: data.tagId.present ? data.tagId.value : this.tagId,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('QuestionTagRow(')
          ..write('id: $id, ')
          ..write('questionId: $questionId, ')
          ..write('tagId: $tagId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, questionId, tagId, createdAt, updatedAt, deletedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is QuestionTagRow &&
          other.id == this.id &&
          other.questionId == this.questionId &&
          other.tagId == this.tagId &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class QuestionTagsCompanion extends UpdateCompanion<QuestionTagRow> {
  final Value<String> id;
  final Value<String> questionId;
  final Value<String> tagId;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const QuestionTagsCompanion({
    this.id = const Value.absent(),
    this.questionId = const Value.absent(),
    this.tagId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  QuestionTagsCompanion.insert({
    required String id,
    required String questionId,
    required String tagId,
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       questionId = Value(questionId),
       tagId = Value(tagId),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<QuestionTagRow> custom({
    Expression<String>? id,
    Expression<String>? questionId,
    Expression<String>? tagId,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (questionId != null) 'question_id': questionId,
      if (tagId != null) 'tag_id': tagId,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  QuestionTagsCompanion copyWith({
    Value<String>? id,
    Value<String>? questionId,
    Value<String>? tagId,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return QuestionTagsCompanion(
      id: id ?? this.id,
      questionId: questionId ?? this.questionId,
      tagId: tagId ?? this.tagId,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (questionId.present) {
      map['question_id'] = Variable<String>(questionId.value);
    }
    if (tagId.present) {
      map['tag_id'] = Variable<String>(tagId.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('QuestionTagsCompanion(')
          ..write('id: $id, ')
          ..write('questionId: $questionId, ')
          ..write('tagId: $tagId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $AttemptsTable extends Attempts
    with TableInfo<$AttemptsTable, AttemptRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AttemptsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _questionIdMeta = const VerificationMeta(
    'questionId',
  );
  @override
  late final GeneratedColumn<String> questionId = GeneratedColumn<String>(
    'question_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES question (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _sourceMessageIdMeta = const VerificationMeta(
    'sourceMessageId',
  );
  @override
  late final GeneratedColumn<String> sourceMessageId = GeneratedColumn<String>(
    'source_message_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _answerTextMeta = const VerificationMeta(
    'answerText',
  );
  @override
  late final GeneratedColumn<String> answerText = GeneratedColumn<String>(
    'answer_text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _draftTextMeta = const VerificationMeta(
    'draftText',
  );
  @override
  late final GeneratedColumn<String> draftText = GeneratedColumn<String>(
    'draft_text',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _solutionNoteMeta = const VerificationMeta(
    'solutionNote',
  );
  @override
  late final GeneratedColumn<String> solutionNote = GeneratedColumn<String>(
    'solution_note',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _isCorrectMeta = const VerificationMeta(
    'isCorrect',
  );
  @override
  late final GeneratedColumn<bool> isCorrect = GeneratedColumn<bool>(
    'is_correct',
    aliasedName,
    true,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_correct" IN (0, 1))',
    ),
  );
  static const VerificationMeta _maxHintLevelMeta = const VerificationMeta(
    'maxHintLevel',
  );
  @override
  late final GeneratedColumn<int> maxHintLevel = GeneratedColumn<int>(
    'max_hint_level',
    aliasedName,
    false,
    check: () => ComparableExpr(maxHintLevel).isBetweenValues(0, 5),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _feedbackMeta = const VerificationMeta(
    'feedback',
  );
  @override
  late final GeneratedColumn<String> feedback = GeneratedColumn<String>(
    'feedback',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _modelResultMeta = const VerificationMeta(
    'modelResult',
  );
  @override
  late final GeneratedColumn<String> modelResult = GeneratedColumn<String>(
    'model_result',
    aliasedName,
    true,
    check: () => modelResult.isIn(attemptModelResults),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _modelBasisMeta = const VerificationMeta(
    'modelBasis',
  );
  @override
  late final GeneratedColumn<String> modelBasis = GeneratedColumn<String>(
    'model_basis',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _userBasisMeta = const VerificationMeta(
    'userBasis',
  );
  @override
  late final GeneratedColumn<String> userBasis = GeneratedColumn<String>(
    'user_basis',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _redoOfAttemptIdMeta = const VerificationMeta(
    'redoOfAttemptId',
  );
  @override
  late final GeneratedColumn<String> redoOfAttemptId = GeneratedColumn<String>(
    'redo_of_attempt_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES attempt (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _submittedAtMeta = const VerificationMeta(
    'submittedAt',
  );
  @override
  late final GeneratedColumn<String> submittedAt = GeneratedColumn<String>(
    'submitted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    questionId,
    sourceMessageId,
    answerText,
    draftText,
    solutionNote,
    isCorrect,
    maxHintLevel,
    feedback,
    modelResult,
    modelBasis,
    userBasis,
    redoOfAttemptId,
    submittedAt,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'attempt';
  @override
  VerificationContext validateIntegrity(
    Insertable<AttemptRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('question_id')) {
      context.handle(
        _questionIdMeta,
        questionId.isAcceptableOrUnknown(data['question_id']!, _questionIdMeta),
      );
    } else if (isInserting) {
      context.missing(_questionIdMeta);
    }
    if (data.containsKey('source_message_id')) {
      context.handle(
        _sourceMessageIdMeta,
        sourceMessageId.isAcceptableOrUnknown(
          data['source_message_id']!,
          _sourceMessageIdMeta,
        ),
      );
    }
    if (data.containsKey('answer_text')) {
      context.handle(
        _answerTextMeta,
        answerText.isAcceptableOrUnknown(data['answer_text']!, _answerTextMeta),
      );
    }
    if (data.containsKey('draft_text')) {
      context.handle(
        _draftTextMeta,
        draftText.isAcceptableOrUnknown(data['draft_text']!, _draftTextMeta),
      );
    }
    if (data.containsKey('solution_note')) {
      context.handle(
        _solutionNoteMeta,
        solutionNote.isAcceptableOrUnknown(
          data['solution_note']!,
          _solutionNoteMeta,
        ),
      );
    }
    if (data.containsKey('is_correct')) {
      context.handle(
        _isCorrectMeta,
        isCorrect.isAcceptableOrUnknown(data['is_correct']!, _isCorrectMeta),
      );
    }
    if (data.containsKey('max_hint_level')) {
      context.handle(
        _maxHintLevelMeta,
        maxHintLevel.isAcceptableOrUnknown(
          data['max_hint_level']!,
          _maxHintLevelMeta,
        ),
      );
    }
    if (data.containsKey('feedback')) {
      context.handle(
        _feedbackMeta,
        feedback.isAcceptableOrUnknown(data['feedback']!, _feedbackMeta),
      );
    }
    if (data.containsKey('model_result')) {
      context.handle(
        _modelResultMeta,
        modelResult.isAcceptableOrUnknown(
          data['model_result']!,
          _modelResultMeta,
        ),
      );
    }
    if (data.containsKey('model_basis')) {
      context.handle(
        _modelBasisMeta,
        modelBasis.isAcceptableOrUnknown(data['model_basis']!, _modelBasisMeta),
      );
    }
    if (data.containsKey('user_basis')) {
      context.handle(
        _userBasisMeta,
        userBasis.isAcceptableOrUnknown(data['user_basis']!, _userBasisMeta),
      );
    }
    if (data.containsKey('redo_of_attempt_id')) {
      context.handle(
        _redoOfAttemptIdMeta,
        redoOfAttemptId.isAcceptableOrUnknown(
          data['redo_of_attempt_id']!,
          _redoOfAttemptIdMeta,
        ),
      );
    }
    if (data.containsKey('submitted_at')) {
      context.handle(
        _submittedAtMeta,
        submittedAt.isAcceptableOrUnknown(
          data['submitted_at']!,
          _submittedAtMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  AttemptRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return AttemptRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      questionId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}question_id'],
      )!,
      sourceMessageId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_message_id'],
      ),
      answerText: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}answer_text'],
      )!,
      draftText: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}draft_text'],
      )!,
      solutionNote: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}solution_note'],
      )!,
      isCorrect: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_correct'],
      ),
      maxHintLevel: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}max_hint_level'],
      )!,
      feedback: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}feedback'],
      )!,
      modelResult: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}model_result'],
      ),
      modelBasis: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}model_basis'],
      ),
      userBasis: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}user_basis'],
      ),
      redoOfAttemptId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}redo_of_attempt_id'],
      ),
      submittedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}submitted_at'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $AttemptsTable createAlias(String alias) {
    return $AttemptsTable(attachedDatabase, alias);
  }
}

class AttemptRow extends DataClass implements Insertable<AttemptRow> {
  final String id;
  final String questionId;
  final String? sourceMessageId;
  final String answerText;
  final String draftText;
  final String solutionNote;
  final bool? isCorrect;
  final int maxHintLevel;
  final String feedback;
  final String? modelResult;
  final String? modelBasis;
  final String? userBasis;
  final String? redoOfAttemptId;
  final String? submittedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const AttemptRow({
    required this.id,
    required this.questionId,
    this.sourceMessageId,
    required this.answerText,
    required this.draftText,
    required this.solutionNote,
    this.isCorrect,
    required this.maxHintLevel,
    required this.feedback,
    this.modelResult,
    this.modelBasis,
    this.userBasis,
    this.redoOfAttemptId,
    this.submittedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['question_id'] = Variable<String>(questionId);
    if (!nullToAbsent || sourceMessageId != null) {
      map['source_message_id'] = Variable<String>(sourceMessageId);
    }
    map['answer_text'] = Variable<String>(answerText);
    map['draft_text'] = Variable<String>(draftText);
    map['solution_note'] = Variable<String>(solutionNote);
    if (!nullToAbsent || isCorrect != null) {
      map['is_correct'] = Variable<bool>(isCorrect);
    }
    map['max_hint_level'] = Variable<int>(maxHintLevel);
    map['feedback'] = Variable<String>(feedback);
    if (!nullToAbsent || modelResult != null) {
      map['model_result'] = Variable<String>(modelResult);
    }
    if (!nullToAbsent || modelBasis != null) {
      map['model_basis'] = Variable<String>(modelBasis);
    }
    if (!nullToAbsent || userBasis != null) {
      map['user_basis'] = Variable<String>(userBasis);
    }
    if (!nullToAbsent || redoOfAttemptId != null) {
      map['redo_of_attempt_id'] = Variable<String>(redoOfAttemptId);
    }
    if (!nullToAbsent || submittedAt != null) {
      map['submitted_at'] = Variable<String>(submittedAt);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  AttemptsCompanion toCompanion(bool nullToAbsent) {
    return AttemptsCompanion(
      id: Value(id),
      questionId: Value(questionId),
      sourceMessageId: sourceMessageId == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceMessageId),
      answerText: Value(answerText),
      draftText: Value(draftText),
      solutionNote: Value(solutionNote),
      isCorrect: isCorrect == null && nullToAbsent
          ? const Value.absent()
          : Value(isCorrect),
      maxHintLevel: Value(maxHintLevel),
      feedback: Value(feedback),
      modelResult: modelResult == null && nullToAbsent
          ? const Value.absent()
          : Value(modelResult),
      modelBasis: modelBasis == null && nullToAbsent
          ? const Value.absent()
          : Value(modelBasis),
      userBasis: userBasis == null && nullToAbsent
          ? const Value.absent()
          : Value(userBasis),
      redoOfAttemptId: redoOfAttemptId == null && nullToAbsent
          ? const Value.absent()
          : Value(redoOfAttemptId),
      submittedAt: submittedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(submittedAt),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory AttemptRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return AttemptRow(
      id: serializer.fromJson<String>(json['id']),
      questionId: serializer.fromJson<String>(json['questionId']),
      sourceMessageId: serializer.fromJson<String?>(json['sourceMessageId']),
      answerText: serializer.fromJson<String>(json['answerText']),
      draftText: serializer.fromJson<String>(json['draftText']),
      solutionNote: serializer.fromJson<String>(json['solutionNote']),
      isCorrect: serializer.fromJson<bool?>(json['isCorrect']),
      maxHintLevel: serializer.fromJson<int>(json['maxHintLevel']),
      feedback: serializer.fromJson<String>(json['feedback']),
      modelResult: serializer.fromJson<String?>(json['modelResult']),
      modelBasis: serializer.fromJson<String?>(json['modelBasis']),
      userBasis: serializer.fromJson<String?>(json['userBasis']),
      redoOfAttemptId: serializer.fromJson<String?>(json['redoOfAttemptId']),
      submittedAt: serializer.fromJson<String?>(json['submittedAt']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'questionId': serializer.toJson<String>(questionId),
      'sourceMessageId': serializer.toJson<String?>(sourceMessageId),
      'answerText': serializer.toJson<String>(answerText),
      'draftText': serializer.toJson<String>(draftText),
      'solutionNote': serializer.toJson<String>(solutionNote),
      'isCorrect': serializer.toJson<bool?>(isCorrect),
      'maxHintLevel': serializer.toJson<int>(maxHintLevel),
      'feedback': serializer.toJson<String>(feedback),
      'modelResult': serializer.toJson<String?>(modelResult),
      'modelBasis': serializer.toJson<String?>(modelBasis),
      'userBasis': serializer.toJson<String?>(userBasis),
      'redoOfAttemptId': serializer.toJson<String?>(redoOfAttemptId),
      'submittedAt': serializer.toJson<String?>(submittedAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  AttemptRow copyWith({
    String? id,
    String? questionId,
    Value<String?> sourceMessageId = const Value.absent(),
    String? answerText,
    String? draftText,
    String? solutionNote,
    Value<bool?> isCorrect = const Value.absent(),
    int? maxHintLevel,
    String? feedback,
    Value<String?> modelResult = const Value.absent(),
    Value<String?> modelBasis = const Value.absent(),
    Value<String?> userBasis = const Value.absent(),
    Value<String?> redoOfAttemptId = const Value.absent(),
    Value<String?> submittedAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => AttemptRow(
    id: id ?? this.id,
    questionId: questionId ?? this.questionId,
    sourceMessageId: sourceMessageId.present
        ? sourceMessageId.value
        : this.sourceMessageId,
    answerText: answerText ?? this.answerText,
    draftText: draftText ?? this.draftText,
    solutionNote: solutionNote ?? this.solutionNote,
    isCorrect: isCorrect.present ? isCorrect.value : this.isCorrect,
    maxHintLevel: maxHintLevel ?? this.maxHintLevel,
    feedback: feedback ?? this.feedback,
    modelResult: modelResult.present ? modelResult.value : this.modelResult,
    modelBasis: modelBasis.present ? modelBasis.value : this.modelBasis,
    userBasis: userBasis.present ? userBasis.value : this.userBasis,
    redoOfAttemptId: redoOfAttemptId.present
        ? redoOfAttemptId.value
        : this.redoOfAttemptId,
    submittedAt: submittedAt.present ? submittedAt.value : this.submittedAt,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  AttemptRow copyWithCompanion(AttemptsCompanion data) {
    return AttemptRow(
      id: data.id.present ? data.id.value : this.id,
      questionId: data.questionId.present
          ? data.questionId.value
          : this.questionId,
      sourceMessageId: data.sourceMessageId.present
          ? data.sourceMessageId.value
          : this.sourceMessageId,
      answerText: data.answerText.present
          ? data.answerText.value
          : this.answerText,
      draftText: data.draftText.present ? data.draftText.value : this.draftText,
      solutionNote: data.solutionNote.present
          ? data.solutionNote.value
          : this.solutionNote,
      isCorrect: data.isCorrect.present ? data.isCorrect.value : this.isCorrect,
      maxHintLevel: data.maxHintLevel.present
          ? data.maxHintLevel.value
          : this.maxHintLevel,
      feedback: data.feedback.present ? data.feedback.value : this.feedback,
      modelResult: data.modelResult.present
          ? data.modelResult.value
          : this.modelResult,
      modelBasis: data.modelBasis.present
          ? data.modelBasis.value
          : this.modelBasis,
      userBasis: data.userBasis.present ? data.userBasis.value : this.userBasis,
      redoOfAttemptId: data.redoOfAttemptId.present
          ? data.redoOfAttemptId.value
          : this.redoOfAttemptId,
      submittedAt: data.submittedAt.present
          ? data.submittedAt.value
          : this.submittedAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AttemptRow(')
          ..write('id: $id, ')
          ..write('questionId: $questionId, ')
          ..write('sourceMessageId: $sourceMessageId, ')
          ..write('answerText: $answerText, ')
          ..write('draftText: $draftText, ')
          ..write('solutionNote: $solutionNote, ')
          ..write('isCorrect: $isCorrect, ')
          ..write('maxHintLevel: $maxHintLevel, ')
          ..write('feedback: $feedback, ')
          ..write('modelResult: $modelResult, ')
          ..write('modelBasis: $modelBasis, ')
          ..write('userBasis: $userBasis, ')
          ..write('redoOfAttemptId: $redoOfAttemptId, ')
          ..write('submittedAt: $submittedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    questionId,
    sourceMessageId,
    answerText,
    draftText,
    solutionNote,
    isCorrect,
    maxHintLevel,
    feedback,
    modelResult,
    modelBasis,
    userBasis,
    redoOfAttemptId,
    submittedAt,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AttemptRow &&
          other.id == this.id &&
          other.questionId == this.questionId &&
          other.sourceMessageId == this.sourceMessageId &&
          other.answerText == this.answerText &&
          other.draftText == this.draftText &&
          other.solutionNote == this.solutionNote &&
          other.isCorrect == this.isCorrect &&
          other.maxHintLevel == this.maxHintLevel &&
          other.feedback == this.feedback &&
          other.modelResult == this.modelResult &&
          other.modelBasis == this.modelBasis &&
          other.userBasis == this.userBasis &&
          other.redoOfAttemptId == this.redoOfAttemptId &&
          other.submittedAt == this.submittedAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class AttemptsCompanion extends UpdateCompanion<AttemptRow> {
  final Value<String> id;
  final Value<String> questionId;
  final Value<String?> sourceMessageId;
  final Value<String> answerText;
  final Value<String> draftText;
  final Value<String> solutionNote;
  final Value<bool?> isCorrect;
  final Value<int> maxHintLevel;
  final Value<String> feedback;
  final Value<String?> modelResult;
  final Value<String?> modelBasis;
  final Value<String?> userBasis;
  final Value<String?> redoOfAttemptId;
  final Value<String?> submittedAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const AttemptsCompanion({
    this.id = const Value.absent(),
    this.questionId = const Value.absent(),
    this.sourceMessageId = const Value.absent(),
    this.answerText = const Value.absent(),
    this.draftText = const Value.absent(),
    this.solutionNote = const Value.absent(),
    this.isCorrect = const Value.absent(),
    this.maxHintLevel = const Value.absent(),
    this.feedback = const Value.absent(),
    this.modelResult = const Value.absent(),
    this.modelBasis = const Value.absent(),
    this.userBasis = const Value.absent(),
    this.redoOfAttemptId = const Value.absent(),
    this.submittedAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  AttemptsCompanion.insert({
    required String id,
    required String questionId,
    this.sourceMessageId = const Value.absent(),
    this.answerText = const Value.absent(),
    this.draftText = const Value.absent(),
    this.solutionNote = const Value.absent(),
    this.isCorrect = const Value.absent(),
    this.maxHintLevel = const Value.absent(),
    this.feedback = const Value.absent(),
    this.modelResult = const Value.absent(),
    this.modelBasis = const Value.absent(),
    this.userBasis = const Value.absent(),
    this.redoOfAttemptId = const Value.absent(),
    this.submittedAt = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       questionId = Value(questionId),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<AttemptRow> custom({
    Expression<String>? id,
    Expression<String>? questionId,
    Expression<String>? sourceMessageId,
    Expression<String>? answerText,
    Expression<String>? draftText,
    Expression<String>? solutionNote,
    Expression<bool>? isCorrect,
    Expression<int>? maxHintLevel,
    Expression<String>? feedback,
    Expression<String>? modelResult,
    Expression<String>? modelBasis,
    Expression<String>? userBasis,
    Expression<String>? redoOfAttemptId,
    Expression<String>? submittedAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (questionId != null) 'question_id': questionId,
      if (sourceMessageId != null) 'source_message_id': sourceMessageId,
      if (answerText != null) 'answer_text': answerText,
      if (draftText != null) 'draft_text': draftText,
      if (solutionNote != null) 'solution_note': solutionNote,
      if (isCorrect != null) 'is_correct': isCorrect,
      if (maxHintLevel != null) 'max_hint_level': maxHintLevel,
      if (feedback != null) 'feedback': feedback,
      if (modelResult != null) 'model_result': modelResult,
      if (modelBasis != null) 'model_basis': modelBasis,
      if (userBasis != null) 'user_basis': userBasis,
      if (redoOfAttemptId != null) 'redo_of_attempt_id': redoOfAttemptId,
      if (submittedAt != null) 'submitted_at': submittedAt,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  AttemptsCompanion copyWith({
    Value<String>? id,
    Value<String>? questionId,
    Value<String?>? sourceMessageId,
    Value<String>? answerText,
    Value<String>? draftText,
    Value<String>? solutionNote,
    Value<bool?>? isCorrect,
    Value<int>? maxHintLevel,
    Value<String>? feedback,
    Value<String?>? modelResult,
    Value<String?>? modelBasis,
    Value<String?>? userBasis,
    Value<String?>? redoOfAttemptId,
    Value<String?>? submittedAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return AttemptsCompanion(
      id: id ?? this.id,
      questionId: questionId ?? this.questionId,
      sourceMessageId: sourceMessageId ?? this.sourceMessageId,
      answerText: answerText ?? this.answerText,
      draftText: draftText ?? this.draftText,
      solutionNote: solutionNote ?? this.solutionNote,
      isCorrect: isCorrect ?? this.isCorrect,
      maxHintLevel: maxHintLevel ?? this.maxHintLevel,
      feedback: feedback ?? this.feedback,
      modelResult: modelResult ?? this.modelResult,
      modelBasis: modelBasis ?? this.modelBasis,
      userBasis: userBasis ?? this.userBasis,
      redoOfAttemptId: redoOfAttemptId ?? this.redoOfAttemptId,
      submittedAt: submittedAt ?? this.submittedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (questionId.present) {
      map['question_id'] = Variable<String>(questionId.value);
    }
    if (sourceMessageId.present) {
      map['source_message_id'] = Variable<String>(sourceMessageId.value);
    }
    if (answerText.present) {
      map['answer_text'] = Variable<String>(answerText.value);
    }
    if (draftText.present) {
      map['draft_text'] = Variable<String>(draftText.value);
    }
    if (solutionNote.present) {
      map['solution_note'] = Variable<String>(solutionNote.value);
    }
    if (isCorrect.present) {
      map['is_correct'] = Variable<bool>(isCorrect.value);
    }
    if (maxHintLevel.present) {
      map['max_hint_level'] = Variable<int>(maxHintLevel.value);
    }
    if (feedback.present) {
      map['feedback'] = Variable<String>(feedback.value);
    }
    if (modelResult.present) {
      map['model_result'] = Variable<String>(modelResult.value);
    }
    if (modelBasis.present) {
      map['model_basis'] = Variable<String>(modelBasis.value);
    }
    if (userBasis.present) {
      map['user_basis'] = Variable<String>(userBasis.value);
    }
    if (redoOfAttemptId.present) {
      map['redo_of_attempt_id'] = Variable<String>(redoOfAttemptId.value);
    }
    if (submittedAt.present) {
      map['submitted_at'] = Variable<String>(submittedAt.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AttemptsCompanion(')
          ..write('id: $id, ')
          ..write('questionId: $questionId, ')
          ..write('sourceMessageId: $sourceMessageId, ')
          ..write('answerText: $answerText, ')
          ..write('draftText: $draftText, ')
          ..write('solutionNote: $solutionNote, ')
          ..write('isCorrect: $isCorrect, ')
          ..write('maxHintLevel: $maxHintLevel, ')
          ..write('feedback: $feedback, ')
          ..write('modelResult: $modelResult, ')
          ..write('modelBasis: $modelBasis, ')
          ..write('userBasis: $userBasis, ')
          ..write('redoOfAttemptId: $redoOfAttemptId, ')
          ..write('submittedAt: $submittedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MessagesTable extends Messages
    with TableInfo<$MessagesTable, MessageRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MessagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _conversationIdMeta = const VerificationMeta(
    'conversationId',
  );
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
    'conversation_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES conversation (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _questionIdMeta = const VerificationMeta(
    'questionId',
  );
  @override
  late final GeneratedColumn<String> questionId = GeneratedColumn<String>(
    'question_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES question (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _attemptIdMeta = const VerificationMeta(
    'attemptId',
  );
  @override
  late final GeneratedColumn<String> attemptId = GeneratedColumn<String>(
    'attempt_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES attempt (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _roleMeta = const VerificationMeta('role');
  @override
  late final GeneratedColumn<String> role = GeneratedColumn<String>(
    'role',
    aliasedName,
    false,
    check: () => role.isIn(messageRoles),
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _helpKindMeta = const VerificationMeta(
    'helpKind',
  );
  @override
  late final GeneratedColumn<String> helpKind = GeneratedColumn<String>(
    'help_kind',
    aliasedName,
    true,
    check: () => helpKind.isIn(messageHelpKinds),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'content',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _imageHashesJsonMeta = const VerificationMeta(
    'imageHashesJson',
  );
  @override
  late final GeneratedColumn<String> imageHashesJson = GeneratedColumn<String>(
    'image_hashes_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('[]'),
  );
  static const VerificationMeta _structuredJsonMeta = const VerificationMeta(
    'structuredJson',
  );
  @override
  late final GeneratedColumn<String> structuredJson = GeneratedColumn<String>(
    'structured_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    conversationId,
    questionId,
    attemptId,
    role,
    helpKind,
    content,
    imageHashesJson,
    structuredJson,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'message';
  @override
  VerificationContext validateIntegrity(
    Insertable<MessageRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
        _conversationIdMeta,
        conversationId.isAcceptableOrUnknown(
          data['conversation_id']!,
          _conversationIdMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_conversationIdMeta);
    }
    if (data.containsKey('question_id')) {
      context.handle(
        _questionIdMeta,
        questionId.isAcceptableOrUnknown(data['question_id']!, _questionIdMeta),
      );
    }
    if (data.containsKey('attempt_id')) {
      context.handle(
        _attemptIdMeta,
        attemptId.isAcceptableOrUnknown(data['attempt_id']!, _attemptIdMeta),
      );
    }
    if (data.containsKey('role')) {
      context.handle(
        _roleMeta,
        role.isAcceptableOrUnknown(data['role']!, _roleMeta),
      );
    } else if (isInserting) {
      context.missing(_roleMeta);
    }
    if (data.containsKey('help_kind')) {
      context.handle(
        _helpKindMeta,
        helpKind.isAcceptableOrUnknown(data['help_kind']!, _helpKindMeta),
      );
    }
    if (data.containsKey('content')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['content']!, _contentMeta),
      );
    }
    if (data.containsKey('image_hashes_json')) {
      context.handle(
        _imageHashesJsonMeta,
        imageHashesJson.isAcceptableOrUnknown(
          data['image_hashes_json']!,
          _imageHashesJsonMeta,
        ),
      );
    }
    if (data.containsKey('structured_json')) {
      context.handle(
        _structuredJsonMeta,
        structuredJson.isAcceptableOrUnknown(
          data['structured_json']!,
          _structuredJsonMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  MessageRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MessageRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      conversationId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}conversation_id'],
      )!,
      questionId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}question_id'],
      ),
      attemptId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}attempt_id'],
      ),
      role: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}role'],
      )!,
      helpKind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}help_kind'],
      ),
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content'],
      )!,
      imageHashesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}image_hashes_json'],
      )!,
      structuredJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}structured_json'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $MessagesTable createAlias(String alias) {
    return $MessagesTable(attachedDatabase, alias);
  }
}

class MessageRow extends DataClass implements Insertable<MessageRow> {
  final String id;
  final String conversationId;
  final String? questionId;
  final String? attemptId;
  final String role;
  final String? helpKind;
  final String content;
  final String imageHashesJson;
  final String? structuredJson;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MessageRow({
    required this.id,
    required this.conversationId,
    this.questionId,
    this.attemptId,
    required this.role,
    this.helpKind,
    required this.content,
    required this.imageHashesJson,
    this.structuredJson,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['conversation_id'] = Variable<String>(conversationId);
    if (!nullToAbsent || questionId != null) {
      map['question_id'] = Variable<String>(questionId);
    }
    if (!nullToAbsent || attemptId != null) {
      map['attempt_id'] = Variable<String>(attemptId);
    }
    map['role'] = Variable<String>(role);
    if (!nullToAbsent || helpKind != null) {
      map['help_kind'] = Variable<String>(helpKind);
    }
    map['content'] = Variable<String>(content);
    map['image_hashes_json'] = Variable<String>(imageHashesJson);
    if (!nullToAbsent || structuredJson != null) {
      map['structured_json'] = Variable<String>(structuredJson);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  MessagesCompanion toCompanion(bool nullToAbsent) {
    return MessagesCompanion(
      id: Value(id),
      conversationId: Value(conversationId),
      questionId: questionId == null && nullToAbsent
          ? const Value.absent()
          : Value(questionId),
      attemptId: attemptId == null && nullToAbsent
          ? const Value.absent()
          : Value(attemptId),
      role: Value(role),
      helpKind: helpKind == null && nullToAbsent
          ? const Value.absent()
          : Value(helpKind),
      content: Value(content),
      imageHashesJson: Value(imageHashesJson),
      structuredJson: structuredJson == null && nullToAbsent
          ? const Value.absent()
          : Value(structuredJson),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory MessageRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MessageRow(
      id: serializer.fromJson<String>(json['id']),
      conversationId: serializer.fromJson<String>(json['conversationId']),
      questionId: serializer.fromJson<String?>(json['questionId']),
      attemptId: serializer.fromJson<String?>(json['attemptId']),
      role: serializer.fromJson<String>(json['role']),
      helpKind: serializer.fromJson<String?>(json['helpKind']),
      content: serializer.fromJson<String>(json['content']),
      imageHashesJson: serializer.fromJson<String>(json['imageHashesJson']),
      structuredJson: serializer.fromJson<String?>(json['structuredJson']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'conversationId': serializer.toJson<String>(conversationId),
      'questionId': serializer.toJson<String?>(questionId),
      'attemptId': serializer.toJson<String?>(attemptId),
      'role': serializer.toJson<String>(role),
      'helpKind': serializer.toJson<String?>(helpKind),
      'content': serializer.toJson<String>(content),
      'imageHashesJson': serializer.toJson<String>(imageHashesJson),
      'structuredJson': serializer.toJson<String?>(structuredJson),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  MessageRow copyWith({
    String? id,
    String? conversationId,
    Value<String?> questionId = const Value.absent(),
    Value<String?> attemptId = const Value.absent(),
    String? role,
    Value<String?> helpKind = const Value.absent(),
    String? content,
    String? imageHashesJson,
    Value<String?> structuredJson = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MessageRow(
    id: id ?? this.id,
    conversationId: conversationId ?? this.conversationId,
    questionId: questionId.present ? questionId.value : this.questionId,
    attemptId: attemptId.present ? attemptId.value : this.attemptId,
    role: role ?? this.role,
    helpKind: helpKind.present ? helpKind.value : this.helpKind,
    content: content ?? this.content,
    imageHashesJson: imageHashesJson ?? this.imageHashesJson,
    structuredJson: structuredJson.present
        ? structuredJson.value
        : this.structuredJson,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  MessageRow copyWithCompanion(MessagesCompanion data) {
    return MessageRow(
      id: data.id.present ? data.id.value : this.id,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      questionId: data.questionId.present
          ? data.questionId.value
          : this.questionId,
      attemptId: data.attemptId.present ? data.attemptId.value : this.attemptId,
      role: data.role.present ? data.role.value : this.role,
      helpKind: data.helpKind.present ? data.helpKind.value : this.helpKind,
      content: data.content.present ? data.content.value : this.content,
      imageHashesJson: data.imageHashesJson.present
          ? data.imageHashesJson.value
          : this.imageHashesJson,
      structuredJson: data.structuredJson.present
          ? data.structuredJson.value
          : this.structuredJson,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MessageRow(')
          ..write('id: $id, ')
          ..write('conversationId: $conversationId, ')
          ..write('questionId: $questionId, ')
          ..write('attemptId: $attemptId, ')
          ..write('role: $role, ')
          ..write('helpKind: $helpKind, ')
          ..write('content: $content, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('structuredJson: $structuredJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    conversationId,
    questionId,
    attemptId,
    role,
    helpKind,
    content,
    imageHashesJson,
    structuredJson,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MessageRow &&
          other.id == this.id &&
          other.conversationId == this.conversationId &&
          other.questionId == this.questionId &&
          other.attemptId == this.attemptId &&
          other.role == this.role &&
          other.helpKind == this.helpKind &&
          other.content == this.content &&
          other.imageHashesJson == this.imageHashesJson &&
          other.structuredJson == this.structuredJson &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class MessagesCompanion extends UpdateCompanion<MessageRow> {
  final Value<String> id;
  final Value<String> conversationId;
  final Value<String?> questionId;
  final Value<String?> attemptId;
  final Value<String> role;
  final Value<String?> helpKind;
  final Value<String> content;
  final Value<String> imageHashesJson;
  final Value<String?> structuredJson;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const MessagesCompanion({
    this.id = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.questionId = const Value.absent(),
    this.attemptId = const Value.absent(),
    this.role = const Value.absent(),
    this.helpKind = const Value.absent(),
    this.content = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.structuredJson = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MessagesCompanion.insert({
    required String id,
    required String conversationId,
    this.questionId = const Value.absent(),
    this.attemptId = const Value.absent(),
    required String role,
    this.helpKind = const Value.absent(),
    this.content = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.structuredJson = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       conversationId = Value(conversationId),
       role = Value(role),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<MessageRow> custom({
    Expression<String>? id,
    Expression<String>? conversationId,
    Expression<String>? questionId,
    Expression<String>? attemptId,
    Expression<String>? role,
    Expression<String>? helpKind,
    Expression<String>? content,
    Expression<String>? imageHashesJson,
    Expression<String>? structuredJson,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (conversationId != null) 'conversation_id': conversationId,
      if (questionId != null) 'question_id': questionId,
      if (attemptId != null) 'attempt_id': attemptId,
      if (role != null) 'role': role,
      if (helpKind != null) 'help_kind': helpKind,
      if (content != null) 'content': content,
      if (imageHashesJson != null) 'image_hashes_json': imageHashesJson,
      if (structuredJson != null) 'structured_json': structuredJson,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MessagesCompanion copyWith({
    Value<String>? id,
    Value<String>? conversationId,
    Value<String?>? questionId,
    Value<String?>? attemptId,
    Value<String>? role,
    Value<String?>? helpKind,
    Value<String>? content,
    Value<String>? imageHashesJson,
    Value<String?>? structuredJson,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return MessagesCompanion(
      id: id ?? this.id,
      conversationId: conversationId ?? this.conversationId,
      questionId: questionId ?? this.questionId,
      attemptId: attemptId ?? this.attemptId,
      role: role ?? this.role,
      helpKind: helpKind ?? this.helpKind,
      content: content ?? this.content,
      imageHashesJson: imageHashesJson ?? this.imageHashesJson,
      structuredJson: structuredJson ?? this.structuredJson,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (questionId.present) {
      map['question_id'] = Variable<String>(questionId.value);
    }
    if (attemptId.present) {
      map['attempt_id'] = Variable<String>(attemptId.value);
    }
    if (role.present) {
      map['role'] = Variable<String>(role.value);
    }
    if (helpKind.present) {
      map['help_kind'] = Variable<String>(helpKind.value);
    }
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (imageHashesJson.present) {
      map['image_hashes_json'] = Variable<String>(imageHashesJson.value);
    }
    if (structuredJson.present) {
      map['structured_json'] = Variable<String>(structuredJson.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MessagesCompanion(')
          ..write('id: $id, ')
          ..write('conversationId: $conversationId, ')
          ..write('questionId: $questionId, ')
          ..write('attemptId: $attemptId, ')
          ..write('role: $role, ')
          ..write('helpKind: $helpKind, ')
          ..write('content: $content, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('structuredJson: $structuredJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $PlanItemsTable extends PlanItems
    with TableInfo<$PlanItemsTable, PlanItemRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $PlanItemsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _conversationIdMeta = const VerificationMeta(
    'conversationId',
  );
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
    'conversation_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES conversation (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _questionIdMeta = const VerificationMeta(
    'questionId',
  );
  @override
  late final GeneratedColumn<String> questionId = GeneratedColumn<String>(
    'question_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES question (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _materialIdMeta = const VerificationMeta(
    'materialId',
  );
  @override
  late final GeneratedColumn<String> materialId = GeneratedColumn<String>(
    'material_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES material (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _pageNoMeta = const VerificationMeta('pageNo');
  @override
  late final GeneratedColumn<int> pageNo = GeneratedColumn<int>(
    'page_no',
    aliasedName,
    true,
    check: () =>
        pageNo.isNull() | ComparableExpr(pageNo).isBiggerOrEqualValue(1),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _noteMeta = const VerificationMeta('note');
  @override
  late final GeneratedColumn<String> note = GeneratedColumn<String>(
    'note',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant(''),
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    check: () => status.isIn(planItemStatuses),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('todo'),
  );
  static const VerificationMeta _priorityMeta = const VerificationMeta(
    'priority',
  );
  @override
  late final GeneratedColumn<int> priority = GeneratedColumn<int>(
    'priority',
    aliasedName,
    false,
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _estimatedMinutesMeta = const VerificationMeta(
    'estimatedMinutes',
  );
  @override
  late final GeneratedColumn<int> estimatedMinutes = GeneratedColumn<int>(
    'estimated_minutes',
    aliasedName,
    true,
    check: () =>
        estimatedMinutes.isNull() |
        ComparableExpr(estimatedMinutes).isBetweenValues(5, 240),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _dueAtMeta = const VerificationMeta('dueAt');
  @override
  late final GeneratedColumn<String> dueAt = GeneratedColumn<String>(
    'due_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _completedAtMeta = const VerificationMeta(
    'completedAt',
  );
  @override
  late final GeneratedColumn<String> completedAt = GeneratedColumn<String>(
    'completed_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    conversationId,
    questionId,
    materialId,
    pageNo,
    title,
    note,
    status,
    priority,
    estimatedMinutes,
    dueAt,
    completedAt,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'plan_item';
  @override
  VerificationContext validateIntegrity(
    Insertable<PlanItemRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
        _conversationIdMeta,
        conversationId.isAcceptableOrUnknown(
          data['conversation_id']!,
          _conversationIdMeta,
        ),
      );
    }
    if (data.containsKey('question_id')) {
      context.handle(
        _questionIdMeta,
        questionId.isAcceptableOrUnknown(data['question_id']!, _questionIdMeta),
      );
    }
    if (data.containsKey('material_id')) {
      context.handle(
        _materialIdMeta,
        materialId.isAcceptableOrUnknown(data['material_id']!, _materialIdMeta),
      );
    }
    if (data.containsKey('page_no')) {
      context.handle(
        _pageNoMeta,
        pageNo.isAcceptableOrUnknown(data['page_no']!, _pageNoMeta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('note')) {
      context.handle(
        _noteMeta,
        note.isAcceptableOrUnknown(data['note']!, _noteMeta),
      );
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('priority')) {
      context.handle(
        _priorityMeta,
        priority.isAcceptableOrUnknown(data['priority']!, _priorityMeta),
      );
    }
    if (data.containsKey('estimated_minutes')) {
      context.handle(
        _estimatedMinutesMeta,
        estimatedMinutes.isAcceptableOrUnknown(
          data['estimated_minutes']!,
          _estimatedMinutesMeta,
        ),
      );
    }
    if (data.containsKey('due_at')) {
      context.handle(
        _dueAtMeta,
        dueAt.isAcceptableOrUnknown(data['due_at']!, _dueAtMeta),
      );
    }
    if (data.containsKey('completed_at')) {
      context.handle(
        _completedAtMeta,
        completedAt.isAcceptableOrUnknown(
          data['completed_at']!,
          _completedAtMeta,
        ),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  PlanItemRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return PlanItemRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      conversationId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}conversation_id'],
      ),
      questionId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}question_id'],
      ),
      materialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}material_id'],
      ),
      pageNo: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}page_no'],
      ),
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      note: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}note'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      priority: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}priority'],
      )!,
      estimatedMinutes: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}estimated_minutes'],
      ),
      dueAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}due_at'],
      ),
      completedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}completed_at'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $PlanItemsTable createAlias(String alias) {
    return $PlanItemsTable(attachedDatabase, alias);
  }
}

class PlanItemRow extends DataClass implements Insertable<PlanItemRow> {
  final String id;
  final String? goalId;
  final String? conversationId;
  final String? questionId;
  final String? materialId;
  final int? pageNo;
  final String title;
  final String note;
  final String status;
  final int priority;
  final int? estimatedMinutes;
  final String? dueAt;
  final String? completedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const PlanItemRow({
    required this.id,
    this.goalId,
    this.conversationId,
    this.questionId,
    this.materialId,
    this.pageNo,
    required this.title,
    required this.note,
    required this.status,
    required this.priority,
    this.estimatedMinutes,
    this.dueAt,
    this.completedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    if (!nullToAbsent || conversationId != null) {
      map['conversation_id'] = Variable<String>(conversationId);
    }
    if (!nullToAbsent || questionId != null) {
      map['question_id'] = Variable<String>(questionId);
    }
    if (!nullToAbsent || materialId != null) {
      map['material_id'] = Variable<String>(materialId);
    }
    if (!nullToAbsent || pageNo != null) {
      map['page_no'] = Variable<int>(pageNo);
    }
    map['title'] = Variable<String>(title);
    map['note'] = Variable<String>(note);
    map['status'] = Variable<String>(status);
    map['priority'] = Variable<int>(priority);
    if (!nullToAbsent || estimatedMinutes != null) {
      map['estimated_minutes'] = Variable<int>(estimatedMinutes);
    }
    if (!nullToAbsent || dueAt != null) {
      map['due_at'] = Variable<String>(dueAt);
    }
    if (!nullToAbsent || completedAt != null) {
      map['completed_at'] = Variable<String>(completedAt);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  PlanItemsCompanion toCompanion(bool nullToAbsent) {
    return PlanItemsCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      conversationId: conversationId == null && nullToAbsent
          ? const Value.absent()
          : Value(conversationId),
      questionId: questionId == null && nullToAbsent
          ? const Value.absent()
          : Value(questionId),
      materialId: materialId == null && nullToAbsent
          ? const Value.absent()
          : Value(materialId),
      pageNo: pageNo == null && nullToAbsent
          ? const Value.absent()
          : Value(pageNo),
      title: Value(title),
      note: Value(note),
      status: Value(status),
      priority: Value(priority),
      estimatedMinutes: estimatedMinutes == null && nullToAbsent
          ? const Value.absent()
          : Value(estimatedMinutes),
      dueAt: dueAt == null && nullToAbsent
          ? const Value.absent()
          : Value(dueAt),
      completedAt: completedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(completedAt),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory PlanItemRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return PlanItemRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      conversationId: serializer.fromJson<String?>(json['conversationId']),
      questionId: serializer.fromJson<String?>(json['questionId']),
      materialId: serializer.fromJson<String?>(json['materialId']),
      pageNo: serializer.fromJson<int?>(json['pageNo']),
      title: serializer.fromJson<String>(json['title']),
      note: serializer.fromJson<String>(json['note']),
      status: serializer.fromJson<String>(json['status']),
      priority: serializer.fromJson<int>(json['priority']),
      estimatedMinutes: serializer.fromJson<int?>(json['estimatedMinutes']),
      dueAt: serializer.fromJson<String?>(json['dueAt']),
      completedAt: serializer.fromJson<String?>(json['completedAt']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'conversationId': serializer.toJson<String?>(conversationId),
      'questionId': serializer.toJson<String?>(questionId),
      'materialId': serializer.toJson<String?>(materialId),
      'pageNo': serializer.toJson<int?>(pageNo),
      'title': serializer.toJson<String>(title),
      'note': serializer.toJson<String>(note),
      'status': serializer.toJson<String>(status),
      'priority': serializer.toJson<int>(priority),
      'estimatedMinutes': serializer.toJson<int?>(estimatedMinutes),
      'dueAt': serializer.toJson<String?>(dueAt),
      'completedAt': serializer.toJson<String?>(completedAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  PlanItemRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    Value<String?> conversationId = const Value.absent(),
    Value<String?> questionId = const Value.absent(),
    Value<String?> materialId = const Value.absent(),
    Value<int?> pageNo = const Value.absent(),
    String? title,
    String? note,
    String? status,
    int? priority,
    Value<int?> estimatedMinutes = const Value.absent(),
    Value<String?> dueAt = const Value.absent(),
    Value<String?> completedAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => PlanItemRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    conversationId: conversationId.present
        ? conversationId.value
        : this.conversationId,
    questionId: questionId.present ? questionId.value : this.questionId,
    materialId: materialId.present ? materialId.value : this.materialId,
    pageNo: pageNo.present ? pageNo.value : this.pageNo,
    title: title ?? this.title,
    note: note ?? this.note,
    status: status ?? this.status,
    priority: priority ?? this.priority,
    estimatedMinutes: estimatedMinutes.present
        ? estimatedMinutes.value
        : this.estimatedMinutes,
    dueAt: dueAt.present ? dueAt.value : this.dueAt,
    completedAt: completedAt.present ? completedAt.value : this.completedAt,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  PlanItemRow copyWithCompanion(PlanItemsCompanion data) {
    return PlanItemRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      questionId: data.questionId.present
          ? data.questionId.value
          : this.questionId,
      materialId: data.materialId.present
          ? data.materialId.value
          : this.materialId,
      pageNo: data.pageNo.present ? data.pageNo.value : this.pageNo,
      title: data.title.present ? data.title.value : this.title,
      note: data.note.present ? data.note.value : this.note,
      status: data.status.present ? data.status.value : this.status,
      priority: data.priority.present ? data.priority.value : this.priority,
      estimatedMinutes: data.estimatedMinutes.present
          ? data.estimatedMinutes.value
          : this.estimatedMinutes,
      dueAt: data.dueAt.present ? data.dueAt.value : this.dueAt,
      completedAt: data.completedAt.present
          ? data.completedAt.value
          : this.completedAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PlanItemRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('conversationId: $conversationId, ')
          ..write('questionId: $questionId, ')
          ..write('materialId: $materialId, ')
          ..write('pageNo: $pageNo, ')
          ..write('title: $title, ')
          ..write('note: $note, ')
          ..write('status: $status, ')
          ..write('priority: $priority, ')
          ..write('estimatedMinutes: $estimatedMinutes, ')
          ..write('dueAt: $dueAt, ')
          ..write('completedAt: $completedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    conversationId,
    questionId,
    materialId,
    pageNo,
    title,
    note,
    status,
    priority,
    estimatedMinutes,
    dueAt,
    completedAt,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PlanItemRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.conversationId == this.conversationId &&
          other.questionId == this.questionId &&
          other.materialId == this.materialId &&
          other.pageNo == this.pageNo &&
          other.title == this.title &&
          other.note == this.note &&
          other.status == this.status &&
          other.priority == this.priority &&
          other.estimatedMinutes == this.estimatedMinutes &&
          other.dueAt == this.dueAt &&
          other.completedAt == this.completedAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class PlanItemsCompanion extends UpdateCompanion<PlanItemRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String?> conversationId;
  final Value<String?> questionId;
  final Value<String?> materialId;
  final Value<int?> pageNo;
  final Value<String> title;
  final Value<String> note;
  final Value<String> status;
  final Value<int> priority;
  final Value<int?> estimatedMinutes;
  final Value<String?> dueAt;
  final Value<String?> completedAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const PlanItemsCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.questionId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.pageNo = const Value.absent(),
    this.title = const Value.absent(),
    this.note = const Value.absent(),
    this.status = const Value.absent(),
    this.priority = const Value.absent(),
    this.estimatedMinutes = const Value.absent(),
    this.dueAt = const Value.absent(),
    this.completedAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  PlanItemsCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.questionId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.pageNo = const Value.absent(),
    required String title,
    this.note = const Value.absent(),
    this.status = const Value.absent(),
    this.priority = const Value.absent(),
    this.estimatedMinutes = const Value.absent(),
    this.dueAt = const Value.absent(),
    this.completedAt = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       title = Value(title),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<PlanItemRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? conversationId,
    Expression<String>? questionId,
    Expression<String>? materialId,
    Expression<int>? pageNo,
    Expression<String>? title,
    Expression<String>? note,
    Expression<String>? status,
    Expression<int>? priority,
    Expression<int>? estimatedMinutes,
    Expression<String>? dueAt,
    Expression<String>? completedAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (conversationId != null) 'conversation_id': conversationId,
      if (questionId != null) 'question_id': questionId,
      if (materialId != null) 'material_id': materialId,
      if (pageNo != null) 'page_no': pageNo,
      if (title != null) 'title': title,
      if (note != null) 'note': note,
      if (status != null) 'status': status,
      if (priority != null) 'priority': priority,
      if (estimatedMinutes != null) 'estimated_minutes': estimatedMinutes,
      if (dueAt != null) 'due_at': dueAt,
      if (completedAt != null) 'completed_at': completedAt,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  PlanItemsCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String?>? conversationId,
    Value<String?>? questionId,
    Value<String?>? materialId,
    Value<int?>? pageNo,
    Value<String>? title,
    Value<String>? note,
    Value<String>? status,
    Value<int>? priority,
    Value<int?>? estimatedMinutes,
    Value<String?>? dueAt,
    Value<String?>? completedAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return PlanItemsCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      conversationId: conversationId ?? this.conversationId,
      questionId: questionId ?? this.questionId,
      materialId: materialId ?? this.materialId,
      pageNo: pageNo ?? this.pageNo,
      title: title ?? this.title,
      note: note ?? this.note,
      status: status ?? this.status,
      priority: priority ?? this.priority,
      estimatedMinutes: estimatedMinutes ?? this.estimatedMinutes,
      dueAt: dueAt ?? this.dueAt,
      completedAt: completedAt ?? this.completedAt,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (questionId.present) {
      map['question_id'] = Variable<String>(questionId.value);
    }
    if (materialId.present) {
      map['material_id'] = Variable<String>(materialId.value);
    }
    if (pageNo.present) {
      map['page_no'] = Variable<int>(pageNo.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
    }
    if (note.present) {
      map['note'] = Variable<String>(note.value);
    }
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (priority.present) {
      map['priority'] = Variable<int>(priority.value);
    }
    if (estimatedMinutes.present) {
      map['estimated_minutes'] = Variable<int>(estimatedMinutes.value);
    }
    if (dueAt.present) {
      map['due_at'] = Variable<String>(dueAt.value);
    }
    if (completedAt.present) {
      map['completed_at'] = Variable<String>(completedAt.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('PlanItemsCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('conversationId: $conversationId, ')
          ..write('questionId: $questionId, ')
          ..write('materialId: $materialId, ')
          ..write('pageNo: $pageNo, ')
          ..write('title: $title, ')
          ..write('note: $note, ')
          ..write('status: $status, ')
          ..write('priority: $priority, ')
          ..write('estimatedMinutes: $estimatedMinutes, ')
          ..write('dueAt: $dueAt, ')
          ..write('completedAt: $completedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MemoriesTable extends Memories
    with TableInfo<$MemoriesTable, MemoryRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MemoriesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _goalIdMeta = const VerificationMeta('goalId');
  @override
  late final GeneratedColumn<String> goalId = GeneratedColumn<String>(
    'goal_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES learning_goal (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _materialIdMeta = const VerificationMeta(
    'materialId',
  );
  @override
  late final GeneratedColumn<String> materialId = GeneratedColumn<String>(
    'material_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES material (id) ON DELETE SET NULL',
    ),
  );
  static const VerificationMeta _contentMeta = const VerificationMeta(
    'content',
  );
  @override
  late final GeneratedColumn<String> content = GeneratedColumn<String>(
    'content',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _isPinnedMeta = const VerificationMeta(
    'isPinned',
  );
  @override
  late final GeneratedColumn<bool> isPinned = GeneratedColumn<bool>(
    'is_pinned',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("is_pinned" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
  );
  static const VerificationMeta _validUntilMeta = const VerificationMeta(
    'validUntil',
  );
  @override
  late final GeneratedColumn<String> validUntil = GeneratedColumn<String>(
    'valid_until',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _sourceKindMeta = const VerificationMeta(
    'sourceKind',
  );
  @override
  late final GeneratedColumn<String> sourceKind = GeneratedColumn<String>(
    'source_kind',
    aliasedName,
    false,
    check: () => sourceKind.isIn(memorySourceKinds),
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('user'),
  );
  static const VerificationMeta _sourceIdMeta = const VerificationMeta(
    'sourceId',
  );
  @override
  late final GeneratedColumn<String> sourceId = GeneratedColumn<String>(
    'source_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _deletedAtMeta = const VerificationMeta(
    'deletedAt',
  );
  @override
  late final GeneratedColumn<String> deletedAt = GeneratedColumn<String>(
    'deleted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    goalId,
    materialId,
    content,
    isPinned,
    validUntil,
    sourceKind,
    sourceId,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'memory';
  @override
  VerificationContext validateIntegrity(
    Insertable<MemoryRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('goal_id')) {
      context.handle(
        _goalIdMeta,
        goalId.isAcceptableOrUnknown(data['goal_id']!, _goalIdMeta),
      );
    }
    if (data.containsKey('material_id')) {
      context.handle(
        _materialIdMeta,
        materialId.isAcceptableOrUnknown(data['material_id']!, _materialIdMeta),
      );
    }
    if (data.containsKey('content')) {
      context.handle(
        _contentMeta,
        content.isAcceptableOrUnknown(data['content']!, _contentMeta),
      );
    } else if (isInserting) {
      context.missing(_contentMeta);
    }
    if (data.containsKey('is_pinned')) {
      context.handle(
        _isPinnedMeta,
        isPinned.isAcceptableOrUnknown(data['is_pinned']!, _isPinnedMeta),
      );
    }
    if (data.containsKey('valid_until')) {
      context.handle(
        _validUntilMeta,
        validUntil.isAcceptableOrUnknown(data['valid_until']!, _validUntilMeta),
      );
    }
    if (data.containsKey('source_kind')) {
      context.handle(
        _sourceKindMeta,
        sourceKind.isAcceptableOrUnknown(data['source_kind']!, _sourceKindMeta),
      );
    }
    if (data.containsKey('source_id')) {
      context.handle(
        _sourceIdMeta,
        sourceId.isAcceptableOrUnknown(data['source_id']!, _sourceIdMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    if (data.containsKey('deleted_at')) {
      context.handle(
        _deletedAtMeta,
        deletedAt.isAcceptableOrUnknown(data['deleted_at']!, _deletedAtMeta),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  MemoryRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MemoryRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      goalId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}goal_id'],
      ),
      materialId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}material_id'],
      ),
      content: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}content'],
      )!,
      isPinned: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_pinned'],
      )!,
      validUntil: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}valid_until'],
      ),
      sourceKind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_kind'],
      )!,
      sourceId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_id'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
      deletedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}deleted_at'],
      ),
    );
  }

  @override
  $MemoriesTable createAlias(String alias) {
    return $MemoriesTable(attachedDatabase, alias);
  }
}

class MemoryRow extends DataClass implements Insertable<MemoryRow> {
  final String id;
  final String? goalId;
  final String? materialId;
  final String content;
  final bool isPinned;
  final String? validUntil;
  final String sourceKind;
  final String? sourceId;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MemoryRow({
    required this.id,
    this.goalId,
    this.materialId,
    required this.content,
    required this.isPinned,
    this.validUntil,
    required this.sourceKind,
    this.sourceId,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || goalId != null) {
      map['goal_id'] = Variable<String>(goalId);
    }
    if (!nullToAbsent || materialId != null) {
      map['material_id'] = Variable<String>(materialId);
    }
    map['content'] = Variable<String>(content);
    map['is_pinned'] = Variable<bool>(isPinned);
    if (!nullToAbsent || validUntil != null) {
      map['valid_until'] = Variable<String>(validUntil);
    }
    map['source_kind'] = Variable<String>(sourceKind);
    if (!nullToAbsent || sourceId != null) {
      map['source_id'] = Variable<String>(sourceId);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  MemoriesCompanion toCompanion(bool nullToAbsent) {
    return MemoriesCompanion(
      id: Value(id),
      goalId: goalId == null && nullToAbsent
          ? const Value.absent()
          : Value(goalId),
      materialId: materialId == null && nullToAbsent
          ? const Value.absent()
          : Value(materialId),
      content: Value(content),
      isPinned: Value(isPinned),
      validUntil: validUntil == null && nullToAbsent
          ? const Value.absent()
          : Value(validUntil),
      sourceKind: Value(sourceKind),
      sourceId: sourceId == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceId),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory MemoryRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MemoryRow(
      id: serializer.fromJson<String>(json['id']),
      goalId: serializer.fromJson<String?>(json['goalId']),
      materialId: serializer.fromJson<String?>(json['materialId']),
      content: serializer.fromJson<String>(json['content']),
      isPinned: serializer.fromJson<bool>(json['isPinned']),
      validUntil: serializer.fromJson<String?>(json['validUntil']),
      sourceKind: serializer.fromJson<String>(json['sourceKind']),
      sourceId: serializer.fromJson<String?>(json['sourceId']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
      deletedAt: serializer.fromJson<String?>(json['deletedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'goalId': serializer.toJson<String?>(goalId),
      'materialId': serializer.toJson<String?>(materialId),
      'content': serializer.toJson<String>(content),
      'isPinned': serializer.toJson<bool>(isPinned),
      'validUntil': serializer.toJson<String?>(validUntil),
      'sourceKind': serializer.toJson<String>(sourceKind),
      'sourceId': serializer.toJson<String?>(sourceId),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  MemoryRow copyWith({
    String? id,
    Value<String?> goalId = const Value.absent(),
    Value<String?> materialId = const Value.absent(),
    String? content,
    bool? isPinned,
    Value<String?> validUntil = const Value.absent(),
    String? sourceKind,
    Value<String?> sourceId = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MemoryRow(
    id: id ?? this.id,
    goalId: goalId.present ? goalId.value : this.goalId,
    materialId: materialId.present ? materialId.value : this.materialId,
    content: content ?? this.content,
    isPinned: isPinned ?? this.isPinned,
    validUntil: validUntil.present ? validUntil.value : this.validUntil,
    sourceKind: sourceKind ?? this.sourceKind,
    sourceId: sourceId.present ? sourceId.value : this.sourceId,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  MemoryRow copyWithCompanion(MemoriesCompanion data) {
    return MemoryRow(
      id: data.id.present ? data.id.value : this.id,
      goalId: data.goalId.present ? data.goalId.value : this.goalId,
      materialId: data.materialId.present
          ? data.materialId.value
          : this.materialId,
      content: data.content.present ? data.content.value : this.content,
      isPinned: data.isPinned.present ? data.isPinned.value : this.isPinned,
      validUntil: data.validUntil.present
          ? data.validUntil.value
          : this.validUntil,
      sourceKind: data.sourceKind.present
          ? data.sourceKind.value
          : this.sourceKind,
      sourceId: data.sourceId.present ? data.sourceId.value : this.sourceId,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MemoryRow(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('materialId: $materialId, ')
          ..write('content: $content, ')
          ..write('isPinned: $isPinned, ')
          ..write('validUntil: $validUntil, ')
          ..write('sourceKind: $sourceKind, ')
          ..write('sourceId: $sourceId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    goalId,
    materialId,
    content,
    isPinned,
    validUntil,
    sourceKind,
    sourceId,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MemoryRow &&
          other.id == this.id &&
          other.goalId == this.goalId &&
          other.materialId == this.materialId &&
          other.content == this.content &&
          other.isPinned == this.isPinned &&
          other.validUntil == this.validUntil &&
          other.sourceKind == this.sourceKind &&
          other.sourceId == this.sourceId &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class MemoriesCompanion extends UpdateCompanion<MemoryRow> {
  final Value<String> id;
  final Value<String?> goalId;
  final Value<String?> materialId;
  final Value<String> content;
  final Value<bool> isPinned;
  final Value<String?> validUntil;
  final Value<String> sourceKind;
  final Value<String?> sourceId;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const MemoriesCompanion({
    this.id = const Value.absent(),
    this.goalId = const Value.absent(),
    this.materialId = const Value.absent(),
    this.content = const Value.absent(),
    this.isPinned = const Value.absent(),
    this.validUntil = const Value.absent(),
    this.sourceKind = const Value.absent(),
    this.sourceId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MemoriesCompanion.insert({
    required String id,
    this.goalId = const Value.absent(),
    this.materialId = const Value.absent(),
    required String content,
    this.isPinned = const Value.absent(),
    this.validUntil = const Value.absent(),
    this.sourceKind = const Value.absent(),
    this.sourceId = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       content = Value(content),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<MemoryRow> custom({
    Expression<String>? id,
    Expression<String>? goalId,
    Expression<String>? materialId,
    Expression<String>? content,
    Expression<bool>? isPinned,
    Expression<String>? validUntil,
    Expression<String>? sourceKind,
    Expression<String>? sourceId,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (goalId != null) 'goal_id': goalId,
      if (materialId != null) 'material_id': materialId,
      if (content != null) 'content': content,
      if (isPinned != null) 'is_pinned': isPinned,
      if (validUntil != null) 'valid_until': validUntil,
      if (sourceKind != null) 'source_kind': sourceKind,
      if (sourceId != null) 'source_id': sourceId,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MemoriesCompanion copyWith({
    Value<String>? id,
    Value<String?>? goalId,
    Value<String?>? materialId,
    Value<String>? content,
    Value<bool>? isPinned,
    Value<String?>? validUntil,
    Value<String>? sourceKind,
    Value<String?>? sourceId,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return MemoriesCompanion(
      id: id ?? this.id,
      goalId: goalId ?? this.goalId,
      materialId: materialId ?? this.materialId,
      content: content ?? this.content,
      isPinned: isPinned ?? this.isPinned,
      validUntil: validUntil ?? this.validUntil,
      sourceKind: sourceKind ?? this.sourceKind,
      sourceId: sourceId ?? this.sourceId,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      deletedAt: deletedAt ?? this.deletedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (goalId.present) {
      map['goal_id'] = Variable<String>(goalId.value);
    }
    if (materialId.present) {
      map['material_id'] = Variable<String>(materialId.value);
    }
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (isPinned.present) {
      map['is_pinned'] = Variable<bool>(isPinned.value);
    }
    if (validUntil.present) {
      map['valid_until'] = Variable<String>(validUntil.value);
    }
    if (sourceKind.present) {
      map['source_kind'] = Variable<String>(sourceKind.value);
    }
    if (sourceId.present) {
      map['source_id'] = Variable<String>(sourceId.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (deletedAt.present) {
      map['deleted_at'] = Variable<String>(deletedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MemoriesCompanion(')
          ..write('id: $id, ')
          ..write('goalId: $goalId, ')
          ..write('materialId: $materialId, ')
          ..write('content: $content, ')
          ..write('isPinned: $isPinned, ')
          ..write('validUntil: $validUntil, ')
          ..write('sourceKind: $sourceKind, ')
          ..write('sourceId: $sourceId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $AppMetaTable extends AppMeta with TableInfo<$AppMetaTable, AppMetaRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AppMetaTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueMeta = const VerificationMeta('value');
  @override
  late final GeneratedColumn<String> value = GeneratedColumn<String>(
    'value',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _updatedAtMeta = const VerificationMeta(
    'updatedAt',
  );
  @override
  late final GeneratedColumn<String> updatedAt = GeneratedColumn<String>(
    'updated_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [key, value, updatedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'app_meta';
  @override
  VerificationContext validateIntegrity(
    Insertable<AppMetaRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value')) {
      context.handle(
        _valueMeta,
        value.isAcceptableOrUnknown(data['value']!, _valueMeta),
      );
    } else if (isInserting) {
      context.missing(_valueMeta);
    }
    if (data.containsKey('updated_at')) {
      context.handle(
        _updatedAtMeta,
        updatedAt.isAcceptableOrUnknown(data['updated_at']!, _updatedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_updatedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {key};
  @override
  AppMetaRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return AppMetaRow(
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      value: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value'],
      )!,
      updatedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}updated_at'],
      )!,
    );
  }

  @override
  $AppMetaTable createAlias(String alias) {
    return $AppMetaTable(attachedDatabase, alias);
  }
}

class AppMetaRow extends DataClass implements Insertable<AppMetaRow> {
  final String key;
  final String value;
  final String updatedAt;
  const AppMetaRow({
    required this.key,
    required this.value,
    required this.updatedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['key'] = Variable<String>(key);
    map['value'] = Variable<String>(value);
    map['updated_at'] = Variable<String>(updatedAt);
    return map;
  }

  AppMetaCompanion toCompanion(bool nullToAbsent) {
    return AppMetaCompanion(
      key: Value(key),
      value: Value(value),
      updatedAt: Value(updatedAt),
    );
  }

  factory AppMetaRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return AppMetaRow(
      key: serializer.fromJson<String>(json['key']),
      value: serializer.fromJson<String>(json['value']),
      updatedAt: serializer.fromJson<String>(json['updatedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'key': serializer.toJson<String>(key),
      'value': serializer.toJson<String>(value),
      'updatedAt': serializer.toJson<String>(updatedAt),
    };
  }

  AppMetaRow copyWith({String? key, String? value, String? updatedAt}) =>
      AppMetaRow(
        key: key ?? this.key,
        value: value ?? this.value,
        updatedAt: updatedAt ?? this.updatedAt,
      );
  AppMetaRow copyWithCompanion(AppMetaCompanion data) {
    return AppMetaRow(
      key: data.key.present ? data.key.value : this.key,
      value: data.value.present ? data.value.value : this.value,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AppMetaRow(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('updatedAt: $updatedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(key, value, updatedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AppMetaRow &&
          other.key == this.key &&
          other.value == this.value &&
          other.updatedAt == this.updatedAt);
}

class AppMetaCompanion extends UpdateCompanion<AppMetaRow> {
  final Value<String> key;
  final Value<String> value;
  final Value<String> updatedAt;
  final Value<int> rowid;
  const AppMetaCompanion({
    this.key = const Value.absent(),
    this.value = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  AppMetaCompanion.insert({
    required String key,
    required String value,
    required String updatedAt,
    this.rowid = const Value.absent(),
  }) : key = Value(key),
       value = Value(value),
       updatedAt = Value(updatedAt);
  static Insertable<AppMetaRow> custom({
    Expression<String>? key,
    Expression<String>? value,
    Expression<String>? updatedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (key != null) 'key': key,
      if (value != null) 'value': value,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  AppMetaCompanion copyWith({
    Value<String>? key,
    Value<String>? value,
    Value<String>? updatedAt,
    Value<int>? rowid,
  }) {
    return AppMetaCompanion(
      key: key ?? this.key,
      value: value ?? this.value,
      updatedAt: updatedAt ?? this.updatedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (value.present) {
      map['value'] = Variable<String>(value.value);
    }
    if (updatedAt.present) {
      map['updated_at'] = Variable<String>(updatedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AppMetaCompanion(')
          ..write('key: $key, ')
          ..write('value: $value, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $AssetObjectsTable extends AssetObjects
    with TableInfo<$AssetObjectsTable, AssetObjectRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $AssetObjectsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _hashMeta = const VerificationMeta('hash');
  @override
  late final GeneratedColumn<String> hash = GeneratedColumn<String>(
    'hash',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _byteLengthMeta = const VerificationMeta(
    'byteLength',
  );
  @override
  late final GeneratedColumn<int> byteLength = GeneratedColumn<int>(
    'byte_length',
    aliasedName,
    false,
    check: () => ComparableExpr(byteLength).isBiggerOrEqualValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _mimeTypeMeta = const VerificationMeta(
    'mimeType',
  );
  @override
  late final GeneratedColumn<String> mimeType = GeneratedColumn<String>(
    'mime_type',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('application/octet-stream'),
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [hash, byteLength, mimeType, createdAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'asset_object';
  @override
  VerificationContext validateIntegrity(
    Insertable<AssetObjectRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('hash')) {
      context.handle(
        _hashMeta,
        hash.isAcceptableOrUnknown(data['hash']!, _hashMeta),
      );
    } else if (isInserting) {
      context.missing(_hashMeta);
    }
    if (data.containsKey('byte_length')) {
      context.handle(
        _byteLengthMeta,
        byteLength.isAcceptableOrUnknown(data['byte_length']!, _byteLengthMeta),
      );
    } else if (isInserting) {
      context.missing(_byteLengthMeta);
    }
    if (data.containsKey('mime_type')) {
      context.handle(
        _mimeTypeMeta,
        mimeType.isAcceptableOrUnknown(data['mime_type']!, _mimeTypeMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {hash};
  @override
  AssetObjectRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return AssetObjectRow(
      hash: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}hash'],
      )!,
      byteLength: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}byte_length'],
      )!,
      mimeType: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}mime_type'],
      )!,
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
    );
  }

  @override
  $AssetObjectsTable createAlias(String alias) {
    return $AssetObjectsTable(attachedDatabase, alias);
  }
}

class AssetObjectRow extends DataClass implements Insertable<AssetObjectRow> {
  final String hash;
  final int byteLength;
  final String mimeType;
  final String createdAt;
  const AssetObjectRow({
    required this.hash,
    required this.byteLength,
    required this.mimeType,
    required this.createdAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['hash'] = Variable<String>(hash);
    map['byte_length'] = Variable<int>(byteLength);
    map['mime_type'] = Variable<String>(mimeType);
    map['created_at'] = Variable<String>(createdAt);
    return map;
  }

  AssetObjectsCompanion toCompanion(bool nullToAbsent) {
    return AssetObjectsCompanion(
      hash: Value(hash),
      byteLength: Value(byteLength),
      mimeType: Value(mimeType),
      createdAt: Value(createdAt),
    );
  }

  factory AssetObjectRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return AssetObjectRow(
      hash: serializer.fromJson<String>(json['hash']),
      byteLength: serializer.fromJson<int>(json['byteLength']),
      mimeType: serializer.fromJson<String>(json['mimeType']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'hash': serializer.toJson<String>(hash),
      'byteLength': serializer.toJson<int>(byteLength),
      'mimeType': serializer.toJson<String>(mimeType),
      'createdAt': serializer.toJson<String>(createdAt),
    };
  }

  AssetObjectRow copyWith({
    String? hash,
    int? byteLength,
    String? mimeType,
    String? createdAt,
  }) => AssetObjectRow(
    hash: hash ?? this.hash,
    byteLength: byteLength ?? this.byteLength,
    mimeType: mimeType ?? this.mimeType,
    createdAt: createdAt ?? this.createdAt,
  );
  AssetObjectRow copyWithCompanion(AssetObjectsCompanion data) {
    return AssetObjectRow(
      hash: data.hash.present ? data.hash.value : this.hash,
      byteLength: data.byteLength.present
          ? data.byteLength.value
          : this.byteLength,
      mimeType: data.mimeType.present ? data.mimeType.value : this.mimeType,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('AssetObjectRow(')
          ..write('hash: $hash, ')
          ..write('byteLength: $byteLength, ')
          ..write('mimeType: $mimeType, ')
          ..write('createdAt: $createdAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(hash, byteLength, mimeType, createdAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is AssetObjectRow &&
          other.hash == this.hash &&
          other.byteLength == this.byteLength &&
          other.mimeType == this.mimeType &&
          other.createdAt == this.createdAt);
}

class AssetObjectsCompanion extends UpdateCompanion<AssetObjectRow> {
  final Value<String> hash;
  final Value<int> byteLength;
  final Value<String> mimeType;
  final Value<String> createdAt;
  final Value<int> rowid;
  const AssetObjectsCompanion({
    this.hash = const Value.absent(),
    this.byteLength = const Value.absent(),
    this.mimeType = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  AssetObjectsCompanion.insert({
    required String hash,
    required int byteLength,
    this.mimeType = const Value.absent(),
    required String createdAt,
    this.rowid = const Value.absent(),
  }) : hash = Value(hash),
       byteLength = Value(byteLength),
       createdAt = Value(createdAt);
  static Insertable<AssetObjectRow> custom({
    Expression<String>? hash,
    Expression<int>? byteLength,
    Expression<String>? mimeType,
    Expression<String>? createdAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (hash != null) 'hash': hash,
      if (byteLength != null) 'byte_length': byteLength,
      if (mimeType != null) 'mime_type': mimeType,
      if (createdAt != null) 'created_at': createdAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  AssetObjectsCompanion copyWith({
    Value<String>? hash,
    Value<int>? byteLength,
    Value<String>? mimeType,
    Value<String>? createdAt,
    Value<int>? rowid,
  }) {
    return AssetObjectsCompanion(
      hash: hash ?? this.hash,
      byteLength: byteLength ?? this.byteLength,
      mimeType: mimeType ?? this.mimeType,
      createdAt: createdAt ?? this.createdAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (hash.present) {
      map['hash'] = Variable<String>(hash.value);
    }
    if (byteLength.present) {
      map['byte_length'] = Variable<int>(byteLength.value);
    }
    if (mimeType.present) {
      map['mime_type'] = Variable<String>(mimeType.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('AssetObjectsCompanion(')
          ..write('hash: $hash, ')
          ..write('byteLength: $byteLength, ')
          ..write('mimeType: $mimeType, ')
          ..write('createdAt: $createdAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $SyncOutboxTable extends SyncOutbox
    with TableInfo<$SyncOutboxTable, SyncOutboxRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SyncOutboxTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _targetTableMeta = const VerificationMeta(
    'targetTable',
  );
  @override
  late final GeneratedColumn<String> targetTable = GeneratedColumn<String>(
    'table_name',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _rowIdMeta = const VerificationMeta('rowId');
  @override
  late final GeneratedColumn<String> rowId = GeneratedColumn<String>(
    'row_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _queuedAtMeta = const VerificationMeta(
    'queuedAt',
  );
  @override
  late final GeneratedColumn<String> queuedAt = GeneratedColumn<String>(
    'queued_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [targetTable, rowId, queuedAt];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'sync_outbox';
  @override
  VerificationContext validateIntegrity(
    Insertable<SyncOutboxRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('table_name')) {
      context.handle(
        _targetTableMeta,
        targetTable.isAcceptableOrUnknown(
          data['table_name']!,
          _targetTableMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_targetTableMeta);
    }
    if (data.containsKey('row_id')) {
      context.handle(
        _rowIdMeta,
        rowId.isAcceptableOrUnknown(data['row_id']!, _rowIdMeta),
      );
    } else if (isInserting) {
      context.missing(_rowIdMeta);
    }
    if (data.containsKey('queued_at')) {
      context.handle(
        _queuedAtMeta,
        queuedAt.isAcceptableOrUnknown(data['queued_at']!, _queuedAtMeta),
      );
    } else if (isInserting) {
      context.missing(_queuedAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {targetTable, rowId};
  @override
  SyncOutboxRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SyncOutboxRow(
      targetTable: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}table_name'],
      )!,
      rowId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}row_id'],
      )!,
      queuedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}queued_at'],
      )!,
    );
  }

  @override
  $SyncOutboxTable createAlias(String alias) {
    return $SyncOutboxTable(attachedDatabase, alias);
  }
}

class SyncOutboxRow extends DataClass implements Insertable<SyncOutboxRow> {
  final String targetTable;
  final String rowId;
  final String queuedAt;
  const SyncOutboxRow({
    required this.targetTable,
    required this.rowId,
    required this.queuedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['table_name'] = Variable<String>(targetTable);
    map['row_id'] = Variable<String>(rowId);
    map['queued_at'] = Variable<String>(queuedAt);
    return map;
  }

  SyncOutboxCompanion toCompanion(bool nullToAbsent) {
    return SyncOutboxCompanion(
      targetTable: Value(targetTable),
      rowId: Value(rowId),
      queuedAt: Value(queuedAt),
    );
  }

  factory SyncOutboxRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SyncOutboxRow(
      targetTable: serializer.fromJson<String>(json['table_name']),
      rowId: serializer.fromJson<String>(json['rowId']),
      queuedAt: serializer.fromJson<String>(json['queuedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'table_name': serializer.toJson<String>(targetTable),
      'rowId': serializer.toJson<String>(rowId),
      'queuedAt': serializer.toJson<String>(queuedAt),
    };
  }

  SyncOutboxRow copyWith({
    String? targetTable,
    String? rowId,
    String? queuedAt,
  }) => SyncOutboxRow(
    targetTable: targetTable ?? this.targetTable,
    rowId: rowId ?? this.rowId,
    queuedAt: queuedAt ?? this.queuedAt,
  );
  SyncOutboxRow copyWithCompanion(SyncOutboxCompanion data) {
    return SyncOutboxRow(
      targetTable: data.targetTable.present
          ? data.targetTable.value
          : this.targetTable,
      rowId: data.rowId.present ? data.rowId.value : this.rowId,
      queuedAt: data.queuedAt.present ? data.queuedAt.value : this.queuedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SyncOutboxRow(')
          ..write('targetTable: $targetTable, ')
          ..write('rowId: $rowId, ')
          ..write('queuedAt: $queuedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(targetTable, rowId, queuedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SyncOutboxRow &&
          other.targetTable == this.targetTable &&
          other.rowId == this.rowId &&
          other.queuedAt == this.queuedAt);
}

class SyncOutboxCompanion extends UpdateCompanion<SyncOutboxRow> {
  final Value<String> targetTable;
  final Value<String> rowId;
  final Value<String> queuedAt;
  final Value<int> rowid;
  const SyncOutboxCompanion({
    this.targetTable = const Value.absent(),
    this.rowId = const Value.absent(),
    this.queuedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SyncOutboxCompanion.insert({
    required String targetTable,
    required String rowId,
    required String queuedAt,
    this.rowid = const Value.absent(),
  }) : targetTable = Value(targetTable),
       rowId = Value(rowId),
       queuedAt = Value(queuedAt);
  static Insertable<SyncOutboxRow> custom({
    Expression<String>? targetTable,
    Expression<String>? rowId,
    Expression<String>? queuedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (targetTable != null) 'table_name': targetTable,
      if (rowId != null) 'row_id': rowId,
      if (queuedAt != null) 'queued_at': queuedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SyncOutboxCompanion copyWith({
    Value<String>? targetTable,
    Value<String>? rowId,
    Value<String>? queuedAt,
    Value<int>? rowid,
  }) {
    return SyncOutboxCompanion(
      targetTable: targetTable ?? this.targetTable,
      rowId: rowId ?? this.rowId,
      queuedAt: queuedAt ?? this.queuedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (targetTable.present) {
      map['table_name'] = Variable<String>(targetTable.value);
    }
    if (rowId.present) {
      map['row_id'] = Variable<String>(rowId.value);
    }
    if (queuedAt.present) {
      map['queued_at'] = Variable<String>(queuedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('SyncOutboxCompanion(')
          ..write('targetTable: $targetTable, ')
          ..write('rowId: $rowId, ')
          ..write('queuedAt: $queuedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $ActionReceiptsTable extends ActionReceipts
    with TableInfo<$ActionReceiptsTable, ActionReceiptRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $ActionReceiptsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _actionKindMeta = const VerificationMeta(
    'actionKind',
  );
  @override
  late final GeneratedColumn<String> actionKind = GeneratedColumn<String>(
    'action_kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _summaryMeta = const VerificationMeta(
    'summary',
  );
  @override
  late final GeneratedColumn<String> summary = GeneratedColumn<String>(
    'summary',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _undoPayloadJsonMeta = const VerificationMeta(
    'undoPayloadJson',
  );
  @override
  late final GeneratedColumn<String> undoPayloadJson = GeneratedColumn<String>(
    'undo_payload_json',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _conversationIdMeta = const VerificationMeta(
    'conversationId',
  );
  @override
  late final GeneratedColumn<String> conversationId = GeneratedColumn<String>(
    'conversation_id',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _revertedAtMeta = const VerificationMeta(
    'revertedAt',
  );
  @override
  late final GeneratedColumn<String> revertedAt = GeneratedColumn<String>(
    'reverted_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _createdAtMeta = const VerificationMeta(
    'createdAt',
  );
  @override
  late final GeneratedColumn<String> createdAt = GeneratedColumn<String>(
    'created_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _expiresAtMeta = const VerificationMeta(
    'expiresAt',
  );
  @override
  late final GeneratedColumn<String> expiresAt = GeneratedColumn<String>(
    'expires_at',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  @override
  List<GeneratedColumn> get $columns => [
    id,
    actionKind,
    summary,
    undoPayloadJson,
    conversationId,
    revertedAt,
    createdAt,
    expiresAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'action_receipt';
  @override
  VerificationContext validateIntegrity(
    Insertable<ActionReceiptRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('action_kind')) {
      context.handle(
        _actionKindMeta,
        actionKind.isAcceptableOrUnknown(data['action_kind']!, _actionKindMeta),
      );
    } else if (isInserting) {
      context.missing(_actionKindMeta);
    }
    if (data.containsKey('summary')) {
      context.handle(
        _summaryMeta,
        summary.isAcceptableOrUnknown(data['summary']!, _summaryMeta),
      );
    } else if (isInserting) {
      context.missing(_summaryMeta);
    }
    if (data.containsKey('undo_payload_json')) {
      context.handle(
        _undoPayloadJsonMeta,
        undoPayloadJson.isAcceptableOrUnknown(
          data['undo_payload_json']!,
          _undoPayloadJsonMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_undoPayloadJsonMeta);
    }
    if (data.containsKey('conversation_id')) {
      context.handle(
        _conversationIdMeta,
        conversationId.isAcceptableOrUnknown(
          data['conversation_id']!,
          _conversationIdMeta,
        ),
      );
    }
    if (data.containsKey('reverted_at')) {
      context.handle(
        _revertedAtMeta,
        revertedAt.isAcceptableOrUnknown(data['reverted_at']!, _revertedAtMeta),
      );
    }
    if (data.containsKey('created_at')) {
      context.handle(
        _createdAtMeta,
        createdAt.isAcceptableOrUnknown(data['created_at']!, _createdAtMeta),
      );
    } else if (isInserting) {
      context.missing(_createdAtMeta);
    }
    if (data.containsKey('expires_at')) {
      context.handle(
        _expiresAtMeta,
        expiresAt.isAcceptableOrUnknown(data['expires_at']!, _expiresAtMeta),
      );
    } else if (isInserting) {
      context.missing(_expiresAtMeta);
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {id};
  @override
  ActionReceiptRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return ActionReceiptRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      actionKind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}action_kind'],
      )!,
      summary: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}summary'],
      )!,
      undoPayloadJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}undo_payload_json'],
      )!,
      conversationId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}conversation_id'],
      ),
      revertedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}reverted_at'],
      ),
      createdAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}created_at'],
      )!,
      expiresAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}expires_at'],
      )!,
    );
  }

  @override
  $ActionReceiptsTable createAlias(String alias) {
    return $ActionReceiptsTable(attachedDatabase, alias);
  }
}

class ActionReceiptRow extends DataClass
    implements Insertable<ActionReceiptRow> {
  final String id;
  final String actionKind;
  final String summary;
  final String undoPayloadJson;
  final String? conversationId;
  final String? revertedAt;
  final String createdAt;
  final String expiresAt;
  const ActionReceiptRow({
    required this.id,
    required this.actionKind,
    required this.summary,
    required this.undoPayloadJson,
    this.conversationId,
    this.revertedAt,
    required this.createdAt,
    required this.expiresAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['action_kind'] = Variable<String>(actionKind);
    map['summary'] = Variable<String>(summary);
    map['undo_payload_json'] = Variable<String>(undoPayloadJson);
    if (!nullToAbsent || conversationId != null) {
      map['conversation_id'] = Variable<String>(conversationId);
    }
    if (!nullToAbsent || revertedAt != null) {
      map['reverted_at'] = Variable<String>(revertedAt);
    }
    map['created_at'] = Variable<String>(createdAt);
    map['expires_at'] = Variable<String>(expiresAt);
    return map;
  }

  ActionReceiptsCompanion toCompanion(bool nullToAbsent) {
    return ActionReceiptsCompanion(
      id: Value(id),
      actionKind: Value(actionKind),
      summary: Value(summary),
      undoPayloadJson: Value(undoPayloadJson),
      conversationId: conversationId == null && nullToAbsent
          ? const Value.absent()
          : Value(conversationId),
      revertedAt: revertedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(revertedAt),
      createdAt: Value(createdAt),
      expiresAt: Value(expiresAt),
    );
  }

  factory ActionReceiptRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return ActionReceiptRow(
      id: serializer.fromJson<String>(json['id']),
      actionKind: serializer.fromJson<String>(json['actionKind']),
      summary: serializer.fromJson<String>(json['summary']),
      undoPayloadJson: serializer.fromJson<String>(json['undoPayloadJson']),
      conversationId: serializer.fromJson<String?>(json['conversationId']),
      revertedAt: serializer.fromJson<String?>(json['revertedAt']),
      createdAt: serializer.fromJson<String>(json['createdAt']),
      expiresAt: serializer.fromJson<String>(json['expiresAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'id': serializer.toJson<String>(id),
      'actionKind': serializer.toJson<String>(actionKind),
      'summary': serializer.toJson<String>(summary),
      'undoPayloadJson': serializer.toJson<String>(undoPayloadJson),
      'conversationId': serializer.toJson<String?>(conversationId),
      'revertedAt': serializer.toJson<String?>(revertedAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'expiresAt': serializer.toJson<String>(expiresAt),
    };
  }

  ActionReceiptRow copyWith({
    String? id,
    String? actionKind,
    String? summary,
    String? undoPayloadJson,
    Value<String?> conversationId = const Value.absent(),
    Value<String?> revertedAt = const Value.absent(),
    String? createdAt,
    String? expiresAt,
  }) => ActionReceiptRow(
    id: id ?? this.id,
    actionKind: actionKind ?? this.actionKind,
    summary: summary ?? this.summary,
    undoPayloadJson: undoPayloadJson ?? this.undoPayloadJson,
    conversationId: conversationId.present
        ? conversationId.value
        : this.conversationId,
    revertedAt: revertedAt.present ? revertedAt.value : this.revertedAt,
    createdAt: createdAt ?? this.createdAt,
    expiresAt: expiresAt ?? this.expiresAt,
  );
  ActionReceiptRow copyWithCompanion(ActionReceiptsCompanion data) {
    return ActionReceiptRow(
      id: data.id.present ? data.id.value : this.id,
      actionKind: data.actionKind.present
          ? data.actionKind.value
          : this.actionKind,
      summary: data.summary.present ? data.summary.value : this.summary,
      undoPayloadJson: data.undoPayloadJson.present
          ? data.undoPayloadJson.value
          : this.undoPayloadJson,
      conversationId: data.conversationId.present
          ? data.conversationId.value
          : this.conversationId,
      revertedAt: data.revertedAt.present
          ? data.revertedAt.value
          : this.revertedAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      expiresAt: data.expiresAt.present ? data.expiresAt.value : this.expiresAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ActionReceiptRow(')
          ..write('id: $id, ')
          ..write('actionKind: $actionKind, ')
          ..write('summary: $summary, ')
          ..write('undoPayloadJson: $undoPayloadJson, ')
          ..write('conversationId: $conversationId, ')
          ..write('revertedAt: $revertedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('expiresAt: $expiresAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    actionKind,
    summary,
    undoPayloadJson,
    conversationId,
    revertedAt,
    createdAt,
    expiresAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ActionReceiptRow &&
          other.id == this.id &&
          other.actionKind == this.actionKind &&
          other.summary == this.summary &&
          other.undoPayloadJson == this.undoPayloadJson &&
          other.conversationId == this.conversationId &&
          other.revertedAt == this.revertedAt &&
          other.createdAt == this.createdAt &&
          other.expiresAt == this.expiresAt);
}

class ActionReceiptsCompanion extends UpdateCompanion<ActionReceiptRow> {
  final Value<String> id;
  final Value<String> actionKind;
  final Value<String> summary;
  final Value<String> undoPayloadJson;
  final Value<String?> conversationId;
  final Value<String?> revertedAt;
  final Value<String> createdAt;
  final Value<String> expiresAt;
  final Value<int> rowid;
  const ActionReceiptsCompanion({
    this.id = const Value.absent(),
    this.actionKind = const Value.absent(),
    this.summary = const Value.absent(),
    this.undoPayloadJson = const Value.absent(),
    this.conversationId = const Value.absent(),
    this.revertedAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.expiresAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ActionReceiptsCompanion.insert({
    required String id,
    required String actionKind,
    required String summary,
    required String undoPayloadJson,
    this.conversationId = const Value.absent(),
    this.revertedAt = const Value.absent(),
    required String createdAt,
    required String expiresAt,
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       actionKind = Value(actionKind),
       summary = Value(summary),
       undoPayloadJson = Value(undoPayloadJson),
       createdAt = Value(createdAt),
       expiresAt = Value(expiresAt);
  static Insertable<ActionReceiptRow> custom({
    Expression<String>? id,
    Expression<String>? actionKind,
    Expression<String>? summary,
    Expression<String>? undoPayloadJson,
    Expression<String>? conversationId,
    Expression<String>? revertedAt,
    Expression<String>? createdAt,
    Expression<String>? expiresAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (actionKind != null) 'action_kind': actionKind,
      if (summary != null) 'summary': summary,
      if (undoPayloadJson != null) 'undo_payload_json': undoPayloadJson,
      if (conversationId != null) 'conversation_id': conversationId,
      if (revertedAt != null) 'reverted_at': revertedAt,
      if (createdAt != null) 'created_at': createdAt,
      if (expiresAt != null) 'expires_at': expiresAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ActionReceiptsCompanion copyWith({
    Value<String>? id,
    Value<String>? actionKind,
    Value<String>? summary,
    Value<String>? undoPayloadJson,
    Value<String?>? conversationId,
    Value<String?>? revertedAt,
    Value<String>? createdAt,
    Value<String>? expiresAt,
    Value<int>? rowid,
  }) {
    return ActionReceiptsCompanion(
      id: id ?? this.id,
      actionKind: actionKind ?? this.actionKind,
      summary: summary ?? this.summary,
      undoPayloadJson: undoPayloadJson ?? this.undoPayloadJson,
      conversationId: conversationId ?? this.conversationId,
      revertedAt: revertedAt ?? this.revertedAt,
      createdAt: createdAt ?? this.createdAt,
      expiresAt: expiresAt ?? this.expiresAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (id.present) {
      map['id'] = Variable<String>(id.value);
    }
    if (actionKind.present) {
      map['action_kind'] = Variable<String>(actionKind.value);
    }
    if (summary.present) {
      map['summary'] = Variable<String>(summary.value);
    }
    if (undoPayloadJson.present) {
      map['undo_payload_json'] = Variable<String>(undoPayloadJson.value);
    }
    if (conversationId.present) {
      map['conversation_id'] = Variable<String>(conversationId.value);
    }
    if (revertedAt.present) {
      map['reverted_at'] = Variable<String>(revertedAt.value);
    }
    if (createdAt.present) {
      map['created_at'] = Variable<String>(createdAt.value);
    }
    if (expiresAt.present) {
      map['expires_at'] = Variable<String>(expiresAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('ActionReceiptsCompanion(')
          ..write('id: $id, ')
          ..write('actionKind: $actionKind, ')
          ..write('summary: $summary, ')
          ..write('undoPayloadJson: $undoPayloadJson, ')
          ..write('conversationId: $conversationId, ')
          ..write('revertedAt: $revertedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('expiresAt: $expiresAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $MemoryUsagesTable extends MemoryUsages
    with TableInfo<$MemoryUsagesTable, MemoryUsageRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $MemoryUsagesTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _memoryIdMeta = const VerificationMeta(
    'memoryId',
  );
  @override
  late final GeneratedColumn<String> memoryId = GeneratedColumn<String>(
    'memory_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'REFERENCES memory (id) ON DELETE CASCADE',
    ),
  );
  static const VerificationMeta _recallCountMeta = const VerificationMeta(
    'recallCount',
  );
  @override
  late final GeneratedColumn<int> recallCount = GeneratedColumn<int>(
    'recall_count',
    aliasedName,
    false,
    check: () => ComparableExpr(recallCount).isBiggerOrEqualValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _searchCountMeta = const VerificationMeta(
    'searchCount',
  );
  @override
  late final GeneratedColumn<int> searchCount = GeneratedColumn<int>(
    'search_count',
    aliasedName,
    false,
    check: () => ComparableExpr(searchCount).isBiggerOrEqualValue(0),
    type: DriftSqlType.int,
    requiredDuringInsert: false,
    defaultValue: const Constant(0),
  );
  static const VerificationMeta _lastUsedAtMeta = const VerificationMeta(
    'lastUsedAt',
  );
  @override
  late final GeneratedColumn<String> lastUsedAt = GeneratedColumn<String>(
    'last_used_at',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  @override
  List<GeneratedColumn> get $columns => [
    memoryId,
    recallCount,
    searchCount,
    lastUsedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'memory_usage';
  @override
  VerificationContext validateIntegrity(
    Insertable<MemoryUsageRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('memory_id')) {
      context.handle(
        _memoryIdMeta,
        memoryId.isAcceptableOrUnknown(data['memory_id']!, _memoryIdMeta),
      );
    } else if (isInserting) {
      context.missing(_memoryIdMeta);
    }
    if (data.containsKey('recall_count')) {
      context.handle(
        _recallCountMeta,
        recallCount.isAcceptableOrUnknown(
          data['recall_count']!,
          _recallCountMeta,
        ),
      );
    }
    if (data.containsKey('search_count')) {
      context.handle(
        _searchCountMeta,
        searchCount.isAcceptableOrUnknown(
          data['search_count']!,
          _searchCountMeta,
        ),
      );
    }
    if (data.containsKey('last_used_at')) {
      context.handle(
        _lastUsedAtMeta,
        lastUsedAt.isAcceptableOrUnknown(
          data['last_used_at']!,
          _lastUsedAtMeta,
        ),
      );
    }
    return context;
  }

  @override
  Set<GeneratedColumn> get $primaryKey => {memoryId};
  @override
  MemoryUsageRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return MemoryUsageRow(
      memoryId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}memory_id'],
      )!,
      recallCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}recall_count'],
      )!,
      searchCount: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}search_count'],
      )!,
      lastUsedAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}last_used_at'],
      ),
    );
  }

  @override
  $MemoryUsagesTable createAlias(String alias) {
    return $MemoryUsagesTable(attachedDatabase, alias);
  }
}

class MemoryUsageRow extends DataClass implements Insertable<MemoryUsageRow> {
  final String memoryId;
  final int recallCount;
  final int searchCount;
  final String? lastUsedAt;
  const MemoryUsageRow({
    required this.memoryId,
    required this.recallCount,
    required this.searchCount,
    this.lastUsedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['memory_id'] = Variable<String>(memoryId);
    map['recall_count'] = Variable<int>(recallCount);
    map['search_count'] = Variable<int>(searchCount);
    if (!nullToAbsent || lastUsedAt != null) {
      map['last_used_at'] = Variable<String>(lastUsedAt);
    }
    return map;
  }

  MemoryUsagesCompanion toCompanion(bool nullToAbsent) {
    return MemoryUsagesCompanion(
      memoryId: Value(memoryId),
      recallCount: Value(recallCount),
      searchCount: Value(searchCount),
      lastUsedAt: lastUsedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(lastUsedAt),
    );
  }

  factory MemoryUsageRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return MemoryUsageRow(
      memoryId: serializer.fromJson<String>(json['memoryId']),
      recallCount: serializer.fromJson<int>(json['recallCount']),
      searchCount: serializer.fromJson<int>(json['searchCount']),
      lastUsedAt: serializer.fromJson<String?>(json['lastUsedAt']),
    );
  }
  @override
  Map<String, dynamic> toJson({ValueSerializer? serializer}) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return <String, dynamic>{
      'memoryId': serializer.toJson<String>(memoryId),
      'recallCount': serializer.toJson<int>(recallCount),
      'searchCount': serializer.toJson<int>(searchCount),
      'lastUsedAt': serializer.toJson<String?>(lastUsedAt),
    };
  }

  MemoryUsageRow copyWith({
    String? memoryId,
    int? recallCount,
    int? searchCount,
    Value<String?> lastUsedAt = const Value.absent(),
  }) => MemoryUsageRow(
    memoryId: memoryId ?? this.memoryId,
    recallCount: recallCount ?? this.recallCount,
    searchCount: searchCount ?? this.searchCount,
    lastUsedAt: lastUsedAt.present ? lastUsedAt.value : this.lastUsedAt,
  );
  MemoryUsageRow copyWithCompanion(MemoryUsagesCompanion data) {
    return MemoryUsageRow(
      memoryId: data.memoryId.present ? data.memoryId.value : this.memoryId,
      recallCount: data.recallCount.present
          ? data.recallCount.value
          : this.recallCount,
      searchCount: data.searchCount.present
          ? data.searchCount.value
          : this.searchCount,
      lastUsedAt: data.lastUsedAt.present
          ? data.lastUsedAt.value
          : this.lastUsedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MemoryUsageRow(')
          ..write('memoryId: $memoryId, ')
          ..write('recallCount: $recallCount, ')
          ..write('searchCount: $searchCount, ')
          ..write('lastUsedAt: $lastUsedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(memoryId, recallCount, searchCount, lastUsedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MemoryUsageRow &&
          other.memoryId == this.memoryId &&
          other.recallCount == this.recallCount &&
          other.searchCount == this.searchCount &&
          other.lastUsedAt == this.lastUsedAt);
}

class MemoryUsagesCompanion extends UpdateCompanion<MemoryUsageRow> {
  final Value<String> memoryId;
  final Value<int> recallCount;
  final Value<int> searchCount;
  final Value<String?> lastUsedAt;
  final Value<int> rowid;
  const MemoryUsagesCompanion({
    this.memoryId = const Value.absent(),
    this.recallCount = const Value.absent(),
    this.searchCount = const Value.absent(),
    this.lastUsedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MemoryUsagesCompanion.insert({
    required String memoryId,
    this.recallCount = const Value.absent(),
    this.searchCount = const Value.absent(),
    this.lastUsedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : memoryId = Value(memoryId);
  static Insertable<MemoryUsageRow> custom({
    Expression<String>? memoryId,
    Expression<int>? recallCount,
    Expression<int>? searchCount,
    Expression<String>? lastUsedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (memoryId != null) 'memory_id': memoryId,
      if (recallCount != null) 'recall_count': recallCount,
      if (searchCount != null) 'search_count': searchCount,
      if (lastUsedAt != null) 'last_used_at': lastUsedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MemoryUsagesCompanion copyWith({
    Value<String>? memoryId,
    Value<int>? recallCount,
    Value<int>? searchCount,
    Value<String?>? lastUsedAt,
    Value<int>? rowid,
  }) {
    return MemoryUsagesCompanion(
      memoryId: memoryId ?? this.memoryId,
      recallCount: recallCount ?? this.recallCount,
      searchCount: searchCount ?? this.searchCount,
      lastUsedAt: lastUsedAt ?? this.lastUsedAt,
      rowid: rowid ?? this.rowid,
    );
  }

  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    if (memoryId.present) {
      map['memory_id'] = Variable<String>(memoryId.value);
    }
    if (recallCount.present) {
      map['recall_count'] = Variable<int>(recallCount.value);
    }
    if (searchCount.present) {
      map['search_count'] = Variable<int>(searchCount.value);
    }
    if (lastUsedAt.present) {
      map['last_used_at'] = Variable<String>(lastUsedAt.value);
    }
    if (rowid.present) {
      map['rowid'] = Variable<int>(rowid.value);
    }
    return map;
  }

  @override
  String toString() {
    return (StringBuffer('MemoryUsagesCompanion(')
          ..write('memoryId: $memoryId, ')
          ..write('recallCount: $recallCount, ')
          ..write('searchCount: $searchCount, ')
          ..write('lastUsedAt: $lastUsedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  late final $LearningGoalsTable learningGoals = $LearningGoalsTable(this);
  late final $MaterialsTable materials = $MaterialsTable(this);
  late final $ConversationsTable conversations = $ConversationsTable(this);
  late final $QuestionsTable questions = $QuestionsTable(this);
  late final $StudyLogsTable studyLogs = $StudyLogsTable(this);
  late final $MaterialPagesTable materialPages = $MaterialPagesTable(this);
  late final $KnowledgeTagsTable knowledgeTags = $KnowledgeTagsTable(this);
  late final $QuestionTagsTable questionTags = $QuestionTagsTable(this);
  late final $AttemptsTable attempts = $AttemptsTable(this);
  late final $MessagesTable messages = $MessagesTable(this);
  late final $PlanItemsTable planItems = $PlanItemsTable(this);
  late final $MemoriesTable memories = $MemoriesTable(this);
  late final $AppMetaTable appMeta = $AppMetaTable(this);
  late final $AssetObjectsTable assetObjects = $AssetObjectsTable(this);
  late final $SyncOutboxTable syncOutbox = $SyncOutboxTable(this);
  late final $ActionReceiptsTable actionReceipts = $ActionReceiptsTable(this);
  late final $MemoryUsagesTable memoryUsages = $MemoryUsagesTable(this);
  late final Index idxLearningGoalStatus = Index(
    'idx_learning_goal_status',
    'CREATE INDEX idx_learning_goal_status ON learning_goal (status, deleted_at)',
  );
  late final Index idxMaterialGoal = Index(
    'idx_material_goal',
    'CREATE INDEX idx_material_goal ON material (goal_id)',
  );
  late final Index idxMaterialSourceFileHash = Index(
    'idx_material_source_file_hash',
    'CREATE INDEX idx_material_source_file_hash ON material (source_file_hash)',
  );
  late final Index idxMaterialPageImageHash = Index(
    'idx_material_page_image_hash',
    'CREATE INDEX idx_material_page_image_hash ON material_page (image_hash)',
  );
  late final Index idxKnowledgeTagGoal = Index(
    'idx_knowledge_tag_goal',
    'CREATE INDEX idx_knowledge_tag_goal ON knowledge_tag (goal_id)',
  );
  late final Index idxKnowledgeTagNorm = Index(
    'idx_knowledge_tag_norm',
    'CREATE INDEX idx_knowledge_tag_norm ON knowledge_tag (normalized_name)',
  );
  late final Index idxConversationUpdated = Index(
    'idx_conversation_updated',
    'CREATE INDEX idx_conversation_updated ON conversation (updated_at)',
  );
  late final Index idxConversationGoal = Index(
    'idx_conversation_goal',
    'CREATE INDEX idx_conversation_goal ON conversation (goal_id)',
  );
  late final Index idxConversationMaterial = Index(
    'idx_conversation_material',
    'CREATE INDEX idx_conversation_material ON conversation (material_id)',
  );
  late final Index idxQuestionGoal = Index(
    'idx_question_goal',
    'CREATE INDEX idx_question_goal ON question (goal_id)',
  );
  late final Index idxQuestionConversation = Index(
    'idx_question_conversation',
    'CREATE INDEX idx_question_conversation ON question (conversation_id)',
  );
  late final Index idxQuestionMaterial = Index(
    'idx_question_material',
    'CREATE INDEX idx_question_material ON question (material_id)',
  );
  late final Index idxQuestionReview = Index(
    'idx_question_review',
    'CREATE INDEX idx_question_review ON question (next_review_at, mastery, deleted_at)',
  );
  late final Index idxQuestionTagTag = Index(
    'idx_question_tag_tag',
    'CREATE INDEX idx_question_tag_tag ON question_tag (tag_id)',
  );
  late final Index idxAttemptQuestion = Index(
    'idx_attempt_question',
    'CREATE INDEX idx_attempt_question ON attempt (question_id, submitted_at)',
  );
  late final Index idxAttemptRedo = Index(
    'idx_attempt_redo',
    'CREATE INDEX idx_attempt_redo ON attempt (redo_of_attempt_id)',
  );
  late final Index idxMessageConversation = Index(
    'idx_message_conversation',
    'CREATE INDEX idx_message_conversation ON message (conversation_id, created_at)',
  );
  late final Index idxMessageQuestion = Index(
    'idx_message_question',
    'CREATE INDEX idx_message_question ON message (question_id)',
  );
  late final Index idxMessageAttempt = Index(
    'idx_message_attempt',
    'CREATE INDEX idx_message_attempt ON message (attempt_id)',
  );
  late final Index idxPlanItemStatusDue = Index(
    'idx_plan_item_status_due',
    'CREATE INDEX idx_plan_item_status_due ON plan_item (status, due_at)',
  );
  late final Index idxPlanItemGoal = Index(
    'idx_plan_item_goal',
    'CREATE INDEX idx_plan_item_goal ON plan_item (goal_id)',
  );
  late final Index idxPlanItemConversation = Index(
    'idx_plan_item_conversation',
    'CREATE INDEX idx_plan_item_conversation ON plan_item (conversation_id)',
  );
  late final Index idxPlanItemQuestion = Index(
    'idx_plan_item_question',
    'CREATE INDEX idx_plan_item_question ON plan_item (question_id)',
  );
  late final Index idxPlanItemMaterial = Index(
    'idx_plan_item_material',
    'CREATE INDEX idx_plan_item_material ON plan_item (material_id)',
  );
  late final Index idxStudyLogStarted = Index(
    'idx_study_log_started',
    'CREATE INDEX idx_study_log_started ON study_log (started_at)',
  );
  late final Index idxStudyLogGoal = Index(
    'idx_study_log_goal',
    'CREATE INDEX idx_study_log_goal ON study_log (goal_id)',
  );
  late final Index idxStudyLogMaterial = Index(
    'idx_study_log_material',
    'CREATE INDEX idx_study_log_material ON study_log (material_id)',
  );
  late final Index idxStudyLogConversation = Index(
    'idx_study_log_conversation',
    'CREATE INDEX idx_study_log_conversation ON study_log (conversation_id)',
  );
  late final Index idxStudyLogQuestion = Index(
    'idx_study_log_question',
    'CREATE INDEX idx_study_log_question ON study_log (question_id)',
  );
  late final Index idxMemoryActive = Index(
    'idx_memory_active',
    'CREATE INDEX idx_memory_active ON memory (deleted_at, is_pinned, valid_until)',
  );
  late final Index idxMemoryGoal = Index(
    'idx_memory_goal',
    'CREATE INDEX idx_memory_goal ON memory (goal_id)',
  );
  late final Index idxMemoryMaterial = Index(
    'idx_memory_material',
    'CREATE INDEX idx_memory_material ON memory (material_id)',
  );
  late final Index idxActionReceiptCreated = Index(
    'idx_action_receipt_created',
    'CREATE INDEX idx_action_receipt_created ON action_receipt (created_at)',
  );
  Selectable<StudyLogRow> studyLogById(String id) {
    return customSelect(
      'SELECT * FROM study_log WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.studyLogs},
    ).asyncMap(this.studyLogs.mapFromRow);
  }

  Selectable<StudyLogRow> studyLogsInRange(
    String? fromUtcIso,
    String? toUtcIso,
    String? goalId,
    String? mode,
  ) {
    return customSelect(
      'SELECT * FROM study_log WHERE deleted_at IS NULL AND (?1 IS NULL OR ended_at > ?1) AND (?2 IS NULL OR started_at < ?2) AND (?3 IS NULL OR goal_id = ?3) AND (?4 IS NULL OR mode = ?4) ORDER BY started_at DESC, id DESC',
      variables: [
        Variable<String>(fromUtcIso),
        Variable<String>(toUtcIso),
        Variable<String>(goalId),
        Variable<String>(mode),
      ],
      readsFrom: {this.studyLogs},
    ).asyncMap(this.studyLogs.mapFromRow);
  }

  Future<int> insertStudyLog(
    String id,
    String? goalId,
    String? materialId,
    String? conversationId,
    String? questionId,
    String mode,
    String startedAt,
    String endedAt,
    int durationSeconds,
    String note,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO study_log (id, goal_id, material_id, conversation_id, question_id, mode, started_at, ended_at, duration_seconds, note, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?11, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(conversationId),
        Variable<String>(questionId),
        Variable<String>(mode),
        Variable<String>(startedAt),
        Variable<String>(endedAt),
        Variable<int>(durationSeconds),
        Variable<String>(note),
        Variable<String>(stamp),
      ],
      updates: {this.studyLogs},
    );
  }

  Future<int> extendActiveStudyLog(
    String endedAt,
    int durationSeconds,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE study_log SET ended_at = ?1, duration_seconds = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL AND mode = \'active\'',
      variables: [
        Variable<String>(endedAt),
        Variable<int>(durationSeconds),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.studyLogs},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteStudyLog(String? stamp, String id) {
    return customUpdate(
      'UPDATE study_log SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.studyLogs},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreStudyLog(String stamp, String id) {
    return customUpdate(
      'UPDATE study_log SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.studyLogs},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<int> cutoffHour() {
    return customSelect(
      'SELECT CAST(a.value AS INT) AS day_cutoff_hour FROM app_meta AS a WHERE a."key" = \'day_cutoff_hour\' LIMIT 1',
      variables: [],
      readsFrom: {this.appMeta},
    ).map((QueryRow row) => row.read<int>('day_cutoff_hour'));
  }

  Selectable<String> appMetaValue(String metaKey) {
    return customSelect(
      'SELECT a.value AS meta_value FROM app_meta AS a WHERE a."key" = ?1 LIMIT 1',
      variables: [Variable<String>(metaKey)],
      readsFrom: {this.appMeta},
    ).map((QueryRow row) => row.read<String>('meta_value'));
  }

  Selectable<AppMetaRow> allAppMeta() {
    return customSelect(
      'SELECT * FROM app_meta ORDER BY "key"',
      variables: [],
      readsFrom: {this.appMeta},
    ).asyncMap(this.appMeta.mapFromRow);
  }

  Future<int> setCutoffHour(String hour, String stamp) {
    return customInsert(
      'INSERT INTO app_meta ("key", value, updated_at) VALUES (\'day_cutoff_hour\', ?1, ?2) ON CONFLICT ("key") DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
      variables: [Variable<String>(hour), Variable<String>(stamp)],
      updates: {this.appMeta},
    );
  }

  Future<int> saveAppMetadata(String metaKey, String metaValue, String stamp) {
    return customInsert(
      'INSERT INTO app_meta ("key", value, updated_at) VALUES (?1, ?2, ?3) ON CONFLICT ("key") DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
      variables: [
        Variable<String>(metaKey),
        Variable<String>(metaValue),
        Variable<String>(stamp),
      ],
      updates: {this.appMeta},
    );
  }

  Future<int> deleteAppMetadata(String metaKey) {
    return customUpdate(
      'DELETE FROM app_meta WHERE "key" = ?1',
      variables: [Variable<String>(metaKey)],
      updates: {this.appMeta},
      updateKind: UpdateKind.delete,
    );
  }

  Selectable<SyncOutboxRow> listOutbox() {
    return customSelect(
      'SELECT * FROM sync_outbox ORDER BY queued_at ASC, table_name ASC, row_id ASC',
      variables: [],
      readsFrom: {this.syncOutbox},
    ).asyncMap(this.syncOutbox.mapFromRow);
  }

  Selectable<int> outboxPendingCount() {
    return customSelect(
      'SELECT COUNT(*) AS pending FROM sync_outbox',
      variables: [],
      readsFrom: {this.syncOutbox},
    ).map((QueryRow row) => row.read<int>('pending'));
  }

  Future<int> enqueueOutbox(String targetTable, String rowId, String queuedAt) {
    return customInsert(
      'INSERT INTO sync_outbox (table_name, row_id, queued_at) VALUES (?1, ?2, ?3) ON CONFLICT (table_name, row_id) DO UPDATE SET queued_at = excluded.queued_at',
      variables: [
        Variable<String>(targetTable),
        Variable<String>(rowId),
        Variable<String>(queuedAt),
      ],
      updates: {this.syncOutbox},
    );
  }

  Future<int> removeOutboxEntry(String targetTable, String rowId) {
    return customUpdate(
      'DELETE FROM sync_outbox WHERE table_name = ?1 AND row_id = ?2',
      variables: [Variable<String>(targetTable), Variable<String>(rowId)],
      updates: {this.syncOutbox},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> clearOutbox() {
    return customUpdate(
      'DELETE FROM sync_outbox',
      variables: [],
      updates: {this.syncOutbox},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> insertActionReceipt(
    String id,
    String actionKind,
    String summary,
    String undoPayloadJson,
    String? conversationId,
    String createdAt,
    String expiresAt,
  ) {
    return customInsert(
      'INSERT INTO action_receipt (id, action_kind, summary, undo_payload_json, conversation_id, reverted_at, created_at, expires_at) VALUES (?1, ?2, ?3, ?4, ?5, NULL, ?6, ?7)',
      variables: [
        Variable<String>(id),
        Variable<String>(actionKind),
        Variable<String>(summary),
        Variable<String>(undoPayloadJson),
        Variable<String>(conversationId),
        Variable<String>(createdAt),
        Variable<String>(expiresAt),
      ],
      updates: {this.actionReceipts},
    );
  }

  Selectable<ActionReceiptRow> actionReceiptById(String id) {
    return customSelect(
      'SELECT * FROM action_receipt WHERE id = ?1 LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.actionReceipts},
    ).asyncMap(this.actionReceipts.mapFromRow);
  }

  Selectable<ActionReceiptRow> activeActionReceipts(String nowUtcIso) {
    return customSelect(
      'SELECT * FROM action_receipt WHERE reverted_at IS NULL AND expires_at > ?1 ORDER BY created_at DESC, id DESC',
      variables: [Variable<String>(nowUtcIso)],
      readsFrom: {this.actionReceipts},
    ).asyncMap(this.actionReceipts.mapFromRow);
  }

  Future<int> markActionReceiptReverted(String? stamp, String id) {
    return customUpdate(
      'UPDATE action_receipt SET reverted_at = ?1 WHERE id = ?2 AND reverted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.actionReceipts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> pruneExpiredActionReceipts(String nowUtcIso) {
    return customUpdate(
      'DELETE FROM action_receipt WHERE expires_at <= ?1 OR reverted_at IS NOT NULL',
      variables: [Variable<String>(nowUtcIso)],
      updates: {this.actionReceipts},
      updateKind: UpdateKind.delete,
    );
  }

  Selectable<QuestionRow> questionById(String id) {
    return customSelect(
      'SELECT * FROM question WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<QuestionRow> questionByIdAny(String id) {
    return customSelect(
      'SELECT * FROM question WHERE id = ?1 LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<QuestionRow> questionsOfConversation(String? conversationId) {
    return customSelect(
      'SELECT * FROM question WHERE conversation_id = ?1 AND deleted_at IS NULL ORDER BY created_at ASC, id ASC',
      variables: [Variable<String>(conversationId)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<QuestionRow> dueQuestionsQueue(String? nowUtcIso) {
    return customSelect(
      'SELECT q.* FROM question AS q WHERE q.deleted_at IS NULL AND q.mastery != \'mastered\' AND q.next_review_at IS NOT NULL AND q.next_review_at <= ?1 ORDER BY q.next_review_at ASC, q.updated_at DESC',
      variables: [Variable<String>(nowUtcIso)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<int> dueQuestionCount(String? nowUtcIso) {
    return customSelect(
      'SELECT COUNT(*) AS count FROM question AS q WHERE q.deleted_at IS NULL AND q.mastery != \'mastered\' AND q.next_review_at IS NOT NULL AND q.next_review_at <= ?1',
      variables: [Variable<String>(nowUtcIso)],
      readsFrom: {this.questions},
    ).map((QueryRow row) => row.read<int>('count'));
  }

  Selectable<QuestionRow> reviewQuestions(
    String? goalId,
    String tagIds,
    String nowUtcIso,
  ) {
    return customSelect(
      'SELECT q.* FROM question AS q WHERE q.deleted_at IS NULL AND (?1 IS NULL OR q.goal_id = ?1) AND (json_array_length(?2) = 0 OR (SELECT COUNT(DISTINCT qt.tag_id) FROM question_tag AS qt WHERE qt.question_id = q.id AND qt.deleted_at IS NULL AND qt.tag_id IN (SELECT value FROM json_each(?2))) = json_array_length(?2)) ORDER BY CASE WHEN q.next_review_at IS NOT NULL AND q.next_review_at <= ?3 THEN 0 ELSE 1 END, q.last_attempted_at ASC, q.id ASC',
      variables: [
        Variable<String>(goalId),
        Variable<String>(tagIds),
        Variable<String>(nowUtcIso),
      ],
      readsFrom: {this.questions, this.questionTags},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<QuestionRow> questionsList(
    String? goalId,
    String? materialId,
    String? masteryFilter,
    String? tagId,
    int? rowLimit,
  ) {
    return customSelect(
      'SELECT q.* FROM question AS q WHERE q.deleted_at IS NULL AND (?1 IS NULL OR q.goal_id = ?1) AND (?2 IS NULL OR q.material_id = ?2) AND (?3 IS NULL OR q.mastery = ?3) AND (?4 IS NULL OR EXISTS (SELECT 1 AS _c0 FROM question_tag AS qt WHERE qt.question_id = q.id AND qt.tag_id = ?4 AND qt.deleted_at IS NULL)) ORDER BY COALESCE(q.last_attempted_at, q.updated_at) DESC, q.id DESC LIMIT COALESCE(?5, -1)',
      variables: [
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(masteryFilter),
        Variable<String>(tagId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.questions, this.questionTags},
    ).asyncMap(this.questions.mapFromRow);
  }

  Future<int> insertQuestion(
    String id,
    String? goalId,
    String? conversationId,
    String? originMessageId,
    String? materialId,
    int? pageNo,
    String stem,
    String imageHashesJson,
    String referenceSolution,
    String mastery,
    int hintLevel,
    int intervalDays,
    int reviewCount,
    String? nextReviewAt,
    String? lastAttemptedAt,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO question (id, goal_id, conversation_id, origin_message_id, material_id, page_no, stem, image_hashes_json, reference_solution, mastery, hint_level, interval_days, review_count, next_review_at, last_attempted_at, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15, ?16, ?16, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(conversationId),
        Variable<String>(originMessageId),
        Variable<String>(materialId),
        Variable<int>(pageNo),
        Variable<String>(stem),
        Variable<String>(imageHashesJson),
        Variable<String>(referenceSolution),
        Variable<String>(mastery),
        Variable<int>(hintLevel),
        Variable<int>(intervalDays),
        Variable<int>(reviewCount),
        Variable<String>(nextReviewAt),
        Variable<String>(lastAttemptedAt),
        Variable<String>(stamp),
      ],
      updates: {this.questions},
    );
  }

  Future<int> updateQuestionContent(
    String stem,
    String imageHashesJson,
    String referenceSolution,
    String? goalId,
    String? materialId,
    int? pageNo,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE question SET stem = ?1, image_hashes_json = ?2, reference_solution = ?3, goal_id = ?4, material_id = ?5, page_no = ?6, updated_at = ?7 WHERE id = ?8 AND deleted_at IS NULL',
      variables: [
        Variable<String>(stem),
        Variable<String>(imageHashesJson),
        Variable<String>(referenceSolution),
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<int>(pageNo),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> updateQuestionHintLevel(int hintLevel, String stamp, String id) {
    return customUpdate(
      'UPDATE question SET hint_level = MAX(hint_level, ?1), updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<int>(hintLevel),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> updateQuestionSchedule(
    String mastery,
    int hintLevel,
    int intervalDays,
    int reviewCount,
    String? nextReviewAt,
    String? lastAttemptedAt,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE question SET mastery = ?1, hint_level = ?2, interval_days = ?3, review_count = ?4, next_review_at = ?5, last_attempted_at = ?6, updated_at = ?7 WHERE id = ?8 AND deleted_at IS NULL',
      variables: [
        Variable<String>(mastery),
        Variable<int>(hintLevel),
        Variable<int>(intervalDays),
        Variable<int>(reviewCount),
        Variable<String>(nextReviewAt),
        Variable<String>(lastAttemptedAt),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteQuestion(String? stamp, String id) {
    return customUpdate(
      'UPDATE question SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreQuestion(String stamp, String id) {
    return customUpdate(
      'UPDATE question SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<EvidenceQuestionSourcesResult> evidenceQuestionSources() {
    return customSelect(
      'SELECT q.id, q.goal_id, q.conversation_id, q.material_id, q.page_no, q.stem, q.reference_solution, q.updated_at FROM question AS q WHERE q.deleted_at IS NULL ORDER BY q.updated_at DESC, q.id DESC',
      variables: [],
      readsFrom: {this.questions},
    ).map(
      (QueryRow row) => EvidenceQuestionSourcesResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        conversationId: row.readNullable<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
        stem: row.read<String>('stem'),
        referenceSolution: row.read<String>('reference_solution'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<EvidenceQuestionSourceByIdResult> evidenceQuestionSourceById(
    String id,
  ) {
    return customSelect(
      'SELECT q.id, q.goal_id, q.conversation_id, q.material_id, q.page_no, q.stem, q.reference_solution, q.updated_at FROM question AS q WHERE q.id = ?1 AND q.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.questions},
    ).map(
      (QueryRow row) => EvidenceQuestionSourceByIdResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        conversationId: row.readNullable<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
        stem: row.read<String>('stem'),
        referenceSolution: row.read<String>('reference_solution'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<QuestionRow> evidenceQuestionsCurrent(String questionIds) {
    return customSelect(
      'SELECT q.* FROM question AS q WHERE q.deleted_at IS NULL AND q.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(questionIds)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<PlanItemRow> itemById(String id) {
    return customSelect(
      'SELECT * FROM plan_item WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Selectable<PlanItemRow> items(
    String? goalId,
    String? statusFilter,
    int includeDone,
    int includeDeferred,
    String? dueFrom,
    String? dueTo,
  ) {
    return customSelect(
      'SELECT * FROM plan_item WHERE deleted_at IS NULL AND (?1 IS NULL OR goal_id = ?1) AND (?2 IS NULL OR status = ?2) AND (?3 = 1 OR status != \'done\') AND (?4 = 1 OR status != \'deferred\') AND (?5 IS NULL OR (due_at IS NOT NULL AND due_at >= ?5)) AND (?6 IS NULL OR (due_at IS NOT NULL AND due_at < ?6)) ORDER BY CASE status WHEN \'doing\' THEN 0 WHEN \'todo\' THEN 1 WHEN \'deferred\' THEN 2 ELSE 3 END, priority DESC, due_at IS NULL, due_at ASC, updated_at DESC, id DESC',
      variables: [
        Variable<String>(goalId),
        Variable<String>(statusFilter),
        Variable<int>(includeDone),
        Variable<int>(includeDeferred),
        Variable<String>(dueFrom),
        Variable<String>(dueTo),
      ],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Selectable<PlanItemRow> donePlanItems(
    int unassignedOnly,
    String? goalId,
    String? dueFrom,
    String? dueTo,
    String? beforeCompletedAt,
    String? beforeId,
    int rowLimit,
  ) {
    return customSelect(
      'SELECT * FROM plan_item WHERE deleted_at IS NULL AND status = \'done\' AND ((?1 = 1 AND goal_id IS NULL) OR (?1 = 0 AND (?2 IS NULL OR goal_id = ?2))) AND (?3 IS NULL OR (due_at IS NOT NULL AND due_at >= ?3)) AND (?4 IS NULL OR (due_at IS NOT NULL AND due_at < ?4)) AND (?5 IS NULL OR COALESCE(completed_at, \'\') < ?5 OR (COALESCE(completed_at, \'\') = ?5 AND id < ?6)) ORDER BY COALESCE(completed_at, \'\') DESC, id DESC LIMIT ?7',
      variables: [
        Variable<int>(unassignedOnly),
        Variable<String>(goalId),
        Variable<String>(dueFrom),
        Variable<String>(dueTo),
        Variable<String>(beforeCompletedAt),
        Variable<String>(beforeId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Selectable<int> donePlanItemCount(
    int unassignedOnly,
    String? goalId,
    String? dueFrom,
    String? dueTo,
  ) {
    return customSelect(
      'SELECT COUNT(*) AS total FROM plan_item WHERE deleted_at IS NULL AND status = \'done\' AND ((?1 = 1 AND goal_id IS NULL) OR (?1 = 0 AND (?2 IS NULL OR goal_id = ?2))) AND (?3 IS NULL OR (due_at IS NOT NULL AND due_at >= ?3)) AND (?4 IS NULL OR (due_at IS NOT NULL AND due_at < ?4))',
      variables: [
        Variable<int>(unassignedOnly),
        Variable<String>(goalId),
        Variable<String>(dueFrom),
        Variable<String>(dueTo),
      ],
      readsFrom: {this.planItems},
    ).map((QueryRow row) => row.read<int>('total'));
  }

  Future<int> insertPlanItem(
    String id,
    String? goalId,
    String? conversationId,
    String? questionId,
    String? materialId,
    int? pageNo,
    String title,
    String note,
    String status,
    int priority,
    int? estimatedMinutes,
    String? dueAt,
    String? completedAt,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO plan_item (id, goal_id, conversation_id, question_id, material_id, page_no, title, note, status, priority, estimated_minutes, due_at, completed_at, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?14, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(conversationId),
        Variable<String>(questionId),
        Variable<String>(materialId),
        Variable<int>(pageNo),
        Variable<String>(title),
        Variable<String>(note),
        Variable<String>(status),
        Variable<int>(priority),
        Variable<int>(estimatedMinutes),
        Variable<String>(dueAt),
        Variable<String>(completedAt),
        Variable<String>(stamp),
      ],
      updates: {this.planItems},
    );
  }

  Future<int> updatePlanItem(
    String? goalId,
    String title,
    String note,
    int priority,
    int? estimatedMinutes,
    String? dueAt,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE plan_item SET goal_id = ?1, title = ?2, note = ?3, priority = ?4, estimated_minutes = ?5, due_at = ?6, updated_at = ?7 WHERE id = ?8 AND deleted_at IS NULL',
      variables: [
        Variable<String>(goalId),
        Variable<String>(title),
        Variable<String>(note),
        Variable<int>(priority),
        Variable<int>(estimatedMinutes),
        Variable<String>(dueAt),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setPlanItemStatus(
    String status,
    String? completedAt,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE plan_item SET status = ?1, completed_at = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(status),
        Variable<String>(completedAt),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setPlanItemPriority(int priority, String stamp, String id) {
    return customUpdate(
      'UPDATE plan_item SET priority = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<int>(priority),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeletePlanItem(String? stamp, String id) {
    return customUpdate(
      'UPDATE plan_item SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restorePlanItem(String stamp, String id) {
    return customUpdate(
      'UPDATE plan_item SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<MessageRow> messagesOfConversation(String conversationId) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL ORDER BY created_at ASC, id ASC',
      variables: [Variable<String>(conversationId)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> recentMessages(String conversationId, int? rowLimit) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL ORDER BY created_at DESC, id DESC LIMIT COALESCE(?2, -1)',
      variables: [Variable<String>(conversationId), Variable<int>(rowLimit)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> messagesPage(
    String conversationId,
    String? beforeCreatedAt,
    String? beforeId,
    int rowLimit,
  ) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL AND (?2 IS NULL OR created_at < ?2 OR (created_at = ?2 AND id < ?3)) ORDER BY created_at DESC, id DESC LIMIT ?4',
      variables: [
        Variable<String>(conversationId),
        Variable<String>(beforeCreatedAt),
        Variable<String>(beforeId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> firstUserMessageOf(String conversationId) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL AND role = \'user\' ORDER BY created_at ASC, id ASC LIMIT 1',
      variables: [Variable<String>(conversationId)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> lastUserMessageOf(String conversationId) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL AND role = \'user\' ORDER BY created_at DESC, id DESC LIMIT 1',
      variables: [Variable<String>(conversationId)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> messagesForQuestion(String? questionId) {
    return customSelect(
      'SELECT * FROM message WHERE question_id = ?1 AND deleted_at IS NULL ORDER BY created_at ASC, id ASC',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> messagesForAttempt(String? attemptId) {
    return customSelect(
      'SELECT * FROM message WHERE attempt_id = ?1 AND deleted_at IS NULL ORDER BY created_at ASC, id ASC',
      variables: [Variable<String>(attemptId)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> messageById(String id) {
    return customSelect(
      'SELECT * FROM message WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Future<int> insertConversationMessage(
    String id,
    String conversationId,
    String? questionId,
    String? attemptId,
    String role,
    String? helpKind,
    String content,
    String imageHashesJson,
    String? structuredJson,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO message (id, conversation_id, question_id, attempt_id, role, help_kind, content, image_hashes_json, structured_json, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?10, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(conversationId),
        Variable<String>(questionId),
        Variable<String>(attemptId),
        Variable<String>(role),
        Variable<String>(helpKind),
        Variable<String>(content),
        Variable<String>(imageHashesJson),
        Variable<String>(structuredJson),
        Variable<String>(stamp),
      ],
      updates: {this.messages},
    );
  }

  Future<int> setMessageStructuredState(
    String? structuredJson,
    String stamp,
    String messageId,
  ) {
    return customUpdate(
      'UPDATE message SET structured_json = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(structuredJson),
        Variable<String>(stamp),
        Variable<String>(messageId),
      ],
      updates: {this.messages},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setMessageContentAndStructured(
    String content,
    String? structuredJson,
    String stamp,
    String messageId,
  ) {
    return customUpdate(
      'UPDATE message SET content = ?1, structured_json = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(content),
        Variable<String>(structuredJson),
        Variable<String>(stamp),
        Variable<String>(messageId),
      ],
      updates: {this.messages},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> linkMessageQuestionAndAttempt(
    String questionId,
    String attemptId,
    String stamp,
    String messageId,
  ) {
    return customUpdate(
      'UPDATE message SET question_id = COALESCE(?1, question_id), attempt_id = COALESCE(?2, attempt_id), updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(questionId),
        Variable<String>(attemptId),
        Variable<String>(stamp),
        Variable<String>(messageId),
      ],
      updates: {this.messages},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteMessage(String? stamp, String messageId) {
    return customUpdate(
      'UPDATE message SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(messageId)],
      updates: {this.messages},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteMessagesForConversation(
    String? stamp,
    String conversationId,
  ) {
    return customUpdate(
      'UPDATE message SET deleted_at = ?1, updated_at = ?1 WHERE conversation_id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.messages},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<EvidenceMessageSourcesResult> evidenceMessageSources() {
    return customSelect(
      'SELECT m.id, m.conversation_id, m.question_id, m.content, m.created_at, c.goal_id, c.material_id FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.deleted_at IS NULL AND c.deleted_at IS NULL AND m.content <> \'\' ORDER BY m.created_at DESC, m.id DESC',
      variables: [],
      readsFrom: {this.messages, this.conversations},
    ).map(
      (QueryRow row) => EvidenceMessageSourcesResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
        questionId: row.readNullable<String>('question_id'),
        content: row.read<String>('content'),
        createdAt: row.read<String>('created_at'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<EvidenceMessageSourceResult> evidenceMessageSource(
    String messageId,
  ) {
    return customSelect(
      'SELECT content, created_at FROM message WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(messageId)],
      readsFrom: {this.messages},
    ).map(
      (QueryRow row) => EvidenceMessageSourceResult(
        content: row.read<String>('content'),
        createdAt: row.read<String>('created_at'),
      ),
    );
  }

  Selectable<EvidenceMessageSourceByIdResult> evidenceMessageSourceById(
    String messageId,
  ) {
    return customSelect(
      'SELECT m.id, m.conversation_id, m.question_id, m.content, m.created_at, m.updated_at, c.goal_id, c.material_id FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.id = ?1 AND m.deleted_at IS NULL AND c.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(messageId)],
      readsFrom: {this.messages, this.conversations},
    ).map(
      (QueryRow row) => EvidenceMessageSourceByIdResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
        questionId: row.readNullable<String>('question_id'),
        content: row.read<String>('content'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<EvidenceMessagesCurrentResult> evidenceMessagesCurrent(
    String messageIds,
  ) {
    return customSelect(
      'SELECT m.id, m.content, m.created_at, m.question_id, c.id AS conversation_id, c.goal_id, c.material_id FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.deleted_at IS NULL AND c.deleted_at IS NULL AND m.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(messageIds)],
      readsFrom: {this.messages, this.conversations},
    ).map(
      (QueryRow row) => EvidenceMessagesCurrentResult(
        id: row.read<String>('id'),
        content: row.read<String>('content'),
        createdAt: row.read<String>('created_at'),
        questionId: row.readNullable<String>('question_id'),
        conversationId: row.read<String>('conversation_id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<MemoryUsageRow> usageOfMemory(String memoryId) {
    return customSelect(
      'SELECT * FROM memory_usage WHERE memory_id = ?1 LIMIT 1',
      variables: [Variable<String>(memoryId)],
      readsFrom: {this.memoryUsages},
    ).asyncMap(this.memoryUsages.mapFromRow);
  }

  Selectable<MemoryUsageRow> listAllMemoryUsages() {
    return customSelect(
      'SELECT * FROM memory_usage ORDER BY last_used_at DESC, memory_id',
      variables: [],
      readsFrom: {this.memoryUsages},
    ).asyncMap(this.memoryUsages.mapFromRow);
  }

  Future<int> recordMemoryRecall(String memoryId, String? usedAt) {
    return customInsert(
      'INSERT INTO memory_usage (memory_id, recall_count, search_count, last_used_at) VALUES (?1, 1, 0, ?2) ON CONFLICT (memory_id) DO UPDATE SET recall_count = memory_usage.recall_count + 1, last_used_at = excluded.last_used_at',
      variables: [Variable<String>(memoryId), Variable<String>(usedAt)],
      updates: {this.memoryUsages},
    );
  }

  Future<int> recordMemorySearch(String memoryId, String? usedAt) {
    return customInsert(
      'INSERT INTO memory_usage (memory_id, recall_count, search_count, last_used_at) VALUES (?1, 0, 1, ?2) ON CONFLICT (memory_id) DO UPDATE SET search_count = memory_usage.search_count + 1, last_used_at = excluded.last_used_at',
      variables: [Variable<String>(memoryId), Variable<String>(usedAt)],
      updates: {this.memoryUsages},
    );
  }

  Future<int> upsertMemoryUsage(
    String memoryId,
    int recallCount,
    int searchCount,
    String? lastUsedAt,
  ) {
    return customInsert(
      'INSERT INTO memory_usage (memory_id, recall_count, search_count, last_used_at) VALUES (?1, ?2, ?3, ?4) ON CONFLICT (memory_id) DO UPDATE SET recall_count = excluded.recall_count, search_count = excluded.search_count, last_used_at = excluded.last_used_at',
      variables: [
        Variable<String>(memoryId),
        Variable<int>(recallCount),
        Variable<int>(searchCount),
        Variable<String>(lastUsedAt),
      ],
      updates: {this.memoryUsages},
    );
  }

  Selectable<ListMemoriesResult> listMemories(
    int includeDeleted,
    String? goalId,
    String? materialId,
  ) {
    return customSelect(
      'SELECT m.*, COALESCE(u.recall_count, 0) AS recall_count, COALESCE(u.search_count, 0) AS search_count, u.last_used_at FROM memory AS m LEFT JOIN memory_usage AS u ON u.memory_id = m.id WHERE (?1 = 1 OR m.deleted_at IS NULL) AND (?2 IS NULL OR m.goal_id = ?2) AND (?3 IS NULL OR m.material_id = ?3) ORDER BY CASE WHEN m.deleted_at IS NULL THEN 0 ELSE 1 END, m.is_pinned DESC, m.updated_at DESC, m.id DESC',
      variables: [
        Variable<int>(includeDeleted),
        Variable<String>(goalId),
        Variable<String>(materialId),
      ],
      readsFrom: {this.memoryUsages, this.memories},
    ).map(
      (QueryRow row) => ListMemoriesResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        content: row.read<String>('content'),
        isPinned: row.read<bool>('is_pinned'),
        validUntil: row.readNullable<String>('valid_until'),
        sourceKind: row.read<String>('source_kind'),
        sourceId: row.readNullable<String>('source_id'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        recallCount: row.read<int>('recall_count'),
        searchCount: row.read<int>('search_count'),
        lastUsedAt: row.readNullable<String>('last_used_at'),
      ),
    );
  }

  Selectable<MemoryByIdResult> memoryById(String id) {
    return customSelect(
      'SELECT m.*, COALESCE(u.recall_count, 0) AS recall_count, COALESCE(u.search_count, 0) AS search_count, u.last_used_at FROM memory AS m LEFT JOIN memory_usage AS u ON u.memory_id = m.id WHERE m.id = ?1 AND m.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.memoryUsages, this.memories},
    ).map(
      (QueryRow row) => MemoryByIdResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        content: row.read<String>('content'),
        isPinned: row.read<bool>('is_pinned'),
        validUntil: row.readNullable<String>('valid_until'),
        sourceKind: row.read<String>('source_kind'),
        sourceId: row.readNullable<String>('source_id'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        recallCount: row.read<int>('recall_count'),
        searchCount: row.read<int>('search_count'),
        lastUsedAt: row.readNullable<String>('last_used_at'),
      ),
    );
  }

  Selectable<MemoriesForContextResult> memoriesForContext(
    String nowUtcIso,
    String? goalId,
    String? materialId,
    int? rowLimit,
  ) {
    return customSelect(
      'SELECT m.*, COALESCE(u.recall_count, 0) AS recall_count, COALESCE(u.search_count, 0) AS search_count, u.last_used_at FROM memory AS m LEFT JOIN memory_usage AS u ON u.memory_id = m.id WHERE m.deleted_at IS NULL AND (m.valid_until IS NULL OR m.valid_until > ?1) AND (m.goal_id IS NULL OR (?2 IS NOT NULL AND m.goal_id = ?2)) AND (m.material_id IS NULL OR (?3 IS NOT NULL AND m.material_id = ?3)) ORDER BY CASE WHEN m.is_pinned = 1 AND m.goal_id IS NULL AND m.material_id IS NULL THEN 0 ELSE 1 END, u.last_used_at DESC, m.updated_at DESC, m.id DESC LIMIT COALESCE(?4, -1)',
      variables: [
        Variable<String>(nowUtcIso),
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.memoryUsages, this.memories},
    ).map(
      (QueryRow row) => MemoriesForContextResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        content: row.read<String>('content'),
        isPinned: row.read<bool>('is_pinned'),
        validUntil: row.readNullable<String>('valid_until'),
        sourceKind: row.read<String>('source_kind'),
        sourceId: row.readNullable<String>('source_id'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        recallCount: row.read<int>('recall_count'),
        searchCount: row.read<int>('search_count'),
        lastUsedAt: row.readNullable<String>('last_used_at'),
      ),
    );
  }

  Future<int> insertMemory(
    String id,
    String? goalId,
    String? materialId,
    String content,
    bool isPinned,
    String? validUntil,
    String sourceKind,
    String? sourceId,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO memory (id, goal_id, material_id, content, is_pinned, valid_until, source_kind, source_id, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(content),
        Variable<bool>(isPinned),
        Variable<String>(validUntil),
        Variable<String>(sourceKind),
        Variable<String>(sourceId),
        Variable<String>(stamp),
      ],
      updates: {this.memories},
    );
  }

  Future<int> updateMemoryContent(
    String? goalId,
    String? materialId,
    String content,
    bool isPinned,
    String? validUntil,
    String stamp,
    String memoryId,
  ) {
    return customUpdate(
      'UPDATE memory SET goal_id = ?1, material_id = ?2, content = ?3, is_pinned = ?4, valid_until = ?5, updated_at = ?6 WHERE id = ?7 AND deleted_at IS NULL',
      variables: [
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(content),
        Variable<bool>(isPinned),
        Variable<String>(validUntil),
        Variable<String>(stamp),
        Variable<String>(memoryId),
      ],
      updates: {this.memories},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteMemory(String? stamp, String memoryId) {
    return customUpdate(
      'UPDATE memory SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(memoryId)],
      updates: {this.memories},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreMemory(String stamp, String memoryId) {
    return customUpdate(
      'UPDATE memory SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(memoryId)],
      updates: {this.memories},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<String?> materialFileHash(String materialId) {
    return customSelect(
      'SELECT source_file_hash FROM material WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(materialId)],
      readsFrom: {this.materials},
    ).map((QueryRow row) => row.readNullable<String>('source_file_hash'));
  }

  Selectable<MaterialByIdResult> materialById(String id) {
    return customSelect(
      'SELECT m.*, (SELECT COUNT(*) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS page_count FROM material AS m WHERE m.id = ?1 AND m.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => MaterialByIdResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        title: row.read<String>('title'),
        sourceKind: row.read<String>('source_kind'),
        sourceFileName: row.readNullable<String>('source_file_name'),
        sourceFileHash: row.readNullable<String>('source_file_hash'),
        lastReadPage: row.read<int>('last_read_page'),
        totalPages: row.read<int>('total_pages'),
        outlineJson: row.readNullable<String>('outline_json'),
        parseStatus: row.read<String>('parse_status'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        pageCount: row.read<int>('page_count'),
      ),
    );
  }

  Selectable<MaterialByIdAnyResult> materialByIdAny(String id) {
    return customSelect(
      'SELECT m.*, (SELECT COUNT(*) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS page_count FROM material AS m WHERE m.id = ?1 LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => MaterialByIdAnyResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        title: row.read<String>('title'),
        sourceKind: row.read<String>('source_kind'),
        sourceFileName: row.readNullable<String>('source_file_name'),
        sourceFileHash: row.readNullable<String>('source_file_hash'),
        lastReadPage: row.read<int>('last_read_page'),
        totalPages: row.read<int>('total_pages'),
        outlineJson: row.readNullable<String>('outline_json'),
        parseStatus: row.read<String>('parse_status'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        pageCount: row.read<int>('page_count'),
      ),
    );
  }

  Selectable<MaterialListResult> materialList(String? goalId) {
    return customSelect(
      'SELECT m.*, (SELECT COUNT(*) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS page_count FROM material AS m WHERE m.deleted_at IS NULL AND (?1 IS NULL OR m.goal_id = ?1 OR m.goal_id IS NULL) ORDER BY m.updated_at DESC, m.id DESC',
      variables: [Variable<String>(goalId)],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => MaterialListResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        title: row.read<String>('title'),
        sourceKind: row.read<String>('source_kind'),
        sourceFileName: row.readNullable<String>('source_file_name'),
        sourceFileHash: row.readNullable<String>('source_file_hash'),
        lastReadPage: row.read<int>('last_read_page'),
        totalPages: row.read<int>('total_pages'),
        outlineJson: row.readNullable<String>('outline_json'),
        parseStatus: row.read<String>('parse_status'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        pageCount: row.read<int>('page_count'),
      ),
    );
  }

  Future<int> insertMaterial(
    String id,
    String? goalId,
    String title,
    String sourceKind,
    String? fileName,
    String? fileHash,
    int lastReadPage,
    int totalPages,
    String? outlineJson,
    String parseStatus,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO material (id, goal_id, title, source_kind, source_file_name, source_file_hash, last_read_page, total_pages, outline_json, parse_status, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?11, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(title),
        Variable<String>(sourceKind),
        Variable<String>(fileName),
        Variable<String>(fileHash),
        Variable<int>(lastReadPage),
        Variable<int>(totalPages),
        Variable<String>(outlineJson),
        Variable<String>(parseStatus),
        Variable<String>(stamp),
      ],
      updates: {this.materials},
    );
  }

  Future<int> setMaterialGoal(String? goalId, String stamp, String materialId) {
    return customUpdate(
      'UPDATE material SET goal_id = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(goalId),
        Variable<String>(stamp),
        Variable<String>(materialId),
      ],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> updateMaterialReadPage(
    int lastReadPage,
    String stamp,
    String materialId,
  ) {
    return customUpdate(
      'UPDATE material SET last_read_page = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<int>(lastReadPage),
        Variable<String>(stamp),
        Variable<String>(materialId),
      ],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> updateMaterialParsed(
    int totalPages,
    String? outlineJson,
    String parseStatus,
    String stamp,
    String materialId,
  ) {
    return customUpdate(
      'UPDATE material SET total_pages = ?1, outline_json = ?2, parse_status = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<int>(totalPages),
        Variable<String>(outlineJson),
        Variable<String>(parseStatus),
        Variable<String>(stamp),
        Variable<String>(materialId),
      ],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> touchMaterial(String stamp, String materialId) {
    return customUpdate(
      'UPDATE material SET updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(materialId)],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteMaterial(String? stamp, String materialId) {
    return customUpdate(
      'UPDATE material SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(materialId)],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreMaterial(String stamp, String materialId) {
    return customUpdate(
      'UPDATE material SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(materialId)],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<MaterialPageRow> pagesOfMaterial(String materialId) {
    return customSelect(
      'SELECT * FROM material_page WHERE material_id = ?1 AND deleted_at IS NULL ORDER BY page_no',
      variables: [Variable<String>(materialId)],
      readsFrom: {this.materialPages},
    ).asyncMap(this.materialPages.mapFromRow);
  }

  Selectable<MaterialPageRow> pagesInRange(
    String materialId,
    int? pageFrom,
    int? pageTo,
  ) {
    return customSelect(
      'SELECT * FROM material_page WHERE material_id = ?1 AND deleted_at IS NULL AND (?2 IS NULL OR page_no >= ?2) AND (?3 IS NULL OR page_no <= ?3) ORDER BY page_no',
      variables: [
        Variable<String>(materialId),
        Variable<int>(pageFrom),
        Variable<int>(pageTo),
      ],
      readsFrom: {this.materialPages},
    ).asyncMap(this.materialPages.mapFromRow);
  }

  Selectable<MaterialPageRow> pageById(String pageId) {
    return customSelect(
      'SELECT * FROM material_page WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(pageId)],
      readsFrom: {this.materialPages},
    ).asyncMap(this.materialPages.mapFromRow);
  }

  Selectable<String> pageMaterialId(String pageId) {
    return customSelect(
      'SELECT material_id FROM material_page WHERE id = ?1 LIMIT 1',
      variables: [Variable<String>(pageId)],
      readsFrom: {this.materialPages},
    ).map((QueryRow row) => row.read<String>('material_id'));
  }

  Future<int> insertMaterialPage(
    String id,
    String materialId,
    int pageNo,
    String label,
    String content,
    String? semanticBlocksJson,
    String? imageHash,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO material_page (id, material_id, page_no, label, content, semantic_blocks_json, image_hash, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(materialId),
        Variable<int>(pageNo),
        Variable<String>(label),
        Variable<String>(content),
        Variable<String>(semanticBlocksJson),
        Variable<String>(imageHash),
        Variable<String>(stamp),
      ],
      updates: {this.materialPages},
    );
  }

  Future<int> updateMaterialPage(
    String content,
    String label,
    String? semanticBlocksJson,
    String stamp,
    String pageId,
  ) {
    return customUpdate(
      'UPDATE material_page SET content = ?1, label = ?2, semantic_blocks_json = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<String>(content),
        Variable<String>(label),
        Variable<String>(semanticBlocksJson),
        Variable<String>(stamp),
        Variable<String>(pageId),
      ],
      updates: {this.materialPages},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<MaterialPageBoundsResult> materialPageBounds(String materialId) {
    return customSelect(
      'SELECT MIN(page_no) AS first_page, MAX(page_no) AS last_page FROM material_page WHERE material_id = ?1 AND deleted_at IS NULL',
      variables: [Variable<String>(materialId)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => MaterialPageBoundsResult(
        firstPage: row.readNullable<int>('first_page'),
        lastPage: row.readNullable<int>('last_page'),
      ),
    );
  }

  Selectable<MaterialPageRow> materialPageByNumber(
    String materialId,
    int pageNo,
  ) {
    return customSelect(
      'SELECT * FROM material_page WHERE material_id = ?1 AND page_no = ?2 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(materialId), Variable<int>(pageNo)],
      readsFrom: {this.materialPages},
    ).asyncMap(this.materialPages.mapFromRow);
  }

  Selectable<EvidenceMaterialPagesCurrentResult> evidenceMaterialPagesCurrent(
    String materialIds,
    String pageKeys,
  ) {
    return customSelect(
      'SELECT mp.material_id, mp.page_no, mp.content, mp.semantic_blocks_json, mp.label, mp.updated_at, m.title, m.source_file_name FROM material_page AS mp JOIN material AS m ON m.id = mp.material_id WHERE mp.deleted_at IS NULL AND m.deleted_at IS NULL AND mp.material_id IN (SELECT value FROM json_each(?1)) AND (\'material_page:\' || mp.material_id || \':\' || mp.page_no) IN (SELECT value FROM json_each(?2))',
      variables: [Variable<String>(materialIds), Variable<String>(pageKeys)],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => EvidenceMaterialPagesCurrentResult(
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        semanticBlocksJson: row.readNullable<String>('semantic_blocks_json'),
        label: row.read<String>('label'),
        updatedAt: row.read<String>('updated_at'),
        title: row.read<String>('title'),
        sourceFileName: row.readNullable<String>('source_file_name'),
      ),
    );
  }

  Selectable<EvidenceMaterialPageSourcesResult> evidenceMaterialPageSources() {
    return customSelect(
      'SELECT mp.id, mp.material_id, mp.page_no, mp.content, mp.semantic_blocks_json, mp.updated_at FROM material_page AS mp JOIN material AS m ON m.id = mp.material_id WHERE mp.deleted_at IS NULL AND m.deleted_at IS NULL AND trim(mp.content, char(9, 10, 11, 12, 13, 32)) <> \'\' ORDER BY mp.updated_at DESC, mp.material_id, mp.page_no',
      variables: [],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => EvidenceMaterialPageSourcesResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        semanticBlocksJson: row.readNullable<String>('semantic_blocks_json'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<EvidenceMaterialPageSourceResult> evidenceMaterialPageSource(
    String materialId,
    int pageNo,
  ) {
    return customSelect(
      'SELECT content, semantic_blocks_json, updated_at FROM material_page WHERE material_id = ?1 AND page_no = ?2 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(materialId), Variable<int>(pageNo)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => EvidenceMaterialPageSourceResult(
        content: row.read<String>('content'),
        semanticBlocksJson: row.readNullable<String>('semantic_blocks_json'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<EvidenceMaterialPageSourceByIdResult>
  evidenceMaterialPageSourceById(String pageId) {
    return customSelect(
      'SELECT material_id, page_no, content, semantic_blocks_json, updated_at FROM material_page WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(pageId)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => EvidenceMaterialPageSourceByIdResult(
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        semanticBlocksJson: row.readNullable<String>('semantic_blocks_json'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<KnowledgeTagRow> tagsList(String? goalId) {
    return customSelect(
      'SELECT * FROM knowledge_tag WHERE deleted_at IS NULL AND (?1 IS NULL OR goal_id = ?1 OR goal_id IS NULL) ORDER BY goal_id IS NOT NULL DESC, normalized_name, id',
      variables: [Variable<String>(goalId)],
      readsFrom: {this.knowledgeTags},
    ).asyncMap(this.knowledgeTags.mapFromRow);
  }

  Selectable<KnowledgeTagRow> tagById(String id) {
    return customSelect(
      'SELECT * FROM knowledge_tag WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.knowledgeTags},
    ).asyncMap(this.knowledgeTags.mapFromRow);
  }

  Future<int> upsertKnowledgeTag(
    String id,
    String? goalId,
    String name,
    String normalizedName,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO knowledge_tag (id, goal_id, name, normalized_name, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5, NULL) ON CONFLICT (id) DO UPDATE SET name = excluded.name, deleted_at = NULL, updated_at = excluded.updated_at',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(name),
        Variable<String>(normalizedName),
        Variable<String>(stamp),
      ],
      updates: {this.knowledgeTags},
    );
  }

  Future<int> softDeleteKnowledgeTag(String? stamp, String id) {
    return customUpdate(
      'UPDATE knowledge_tag SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.knowledgeTags},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<KnowledgeTagRow> tagsForQuestion(String questionId) {
    return customSelect(
      'SELECT t.* FROM knowledge_tag AS t JOIN question_tag AS qt ON qt.tag_id = t.id WHERE qt.question_id = ?1 AND qt.deleted_at IS NULL AND t.deleted_at IS NULL ORDER BY t.normalized_name, t.id',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.knowledgeTags, this.questionTags},
    ).asyncMap(this.knowledgeTags.mapFromRow);
  }

  Selectable<TagsForQuestionsResult> tagsForQuestions(String questionIds) {
    return customSelect(
      'SELECT t.id, t.goal_id, t.name, t.normalized_name, t.created_at, t.updated_at, t.deleted_at, qt.question_id AS tagged_question_id FROM knowledge_tag AS t JOIN question_tag AS qt ON qt.tag_id = t.id WHERE qt.question_id IN (SELECT value FROM json_each(?1)) AND qt.deleted_at IS NULL AND t.deleted_at IS NULL ORDER BY qt.question_id, t.normalized_name, t.id',
      variables: [Variable<String>(questionIds)],
      readsFrom: {this.knowledgeTags, this.questionTags},
    ).map(
      (QueryRow row) => TagsForQuestionsResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        name: row.read<String>('name'),
        normalizedName: row.read<String>('normalized_name'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        taggedQuestionId: row.read<String>('tagged_question_id'),
      ),
    );
  }

  Future<int> attachQuestionTag(
    String id,
    String questionId,
    String tagId,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO question_tag (id, question_id, tag_id, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?4, NULL) ON CONFLICT (question_id, tag_id) DO UPDATE SET deleted_at = NULL, updated_at = excluded.updated_at',
      variables: [
        Variable<String>(id),
        Variable<String>(questionId),
        Variable<String>(tagId),
        Variable<String>(stamp),
      ],
      updates: {this.questionTags},
    );
  }

  Future<int> detachQuestionTag(
    String? stamp,
    String questionId,
    String tagId,
  ) {
    return customUpdate(
      'UPDATE question_tag SET deleted_at = ?1, updated_at = ?1 WHERE question_id = ?2 AND tag_id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(stamp),
        Variable<String>(questionId),
        Variable<String>(tagId),
      ],
      updates: {this.questionTags},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteQuestionTagsForQuestion(
    String? stamp,
    String questionId,
  ) {
    return customUpdate(
      'UPDATE question_tag SET deleted_at = ?1, updated_at = ?1 WHERE question_id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(questionId)],
      updates: {this.questionTags},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<LearningGoalRow> activeGoals(String status) {
    return customSelect(
      'SELECT * FROM learning_goal WHERE deleted_at IS NULL AND status = ?1 ORDER BY target_date IS NULL, target_date, id DESC',
      variables: [Variable<String>(status)],
      readsFrom: {this.learningGoals},
    ).asyncMap(this.learningGoals.mapFromRow);
  }

  Selectable<LearningGoalRow> goalById(String id) {
    return customSelect(
      'SELECT * FROM learning_goal WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.learningGoals},
    ).asyncMap(this.learningGoals.mapFromRow);
  }

  Selectable<LearningGoalRow> goalByIdAny(String id) {
    return customSelect(
      'SELECT * FROM learning_goal WHERE id = ?1 LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.learningGoals},
    ).asyncMap(this.learningGoals.mapFromRow);
  }

  Future<int> insertLearningGoal(
    String id,
    String title,
    String description,
    String status,
    String? targetDate,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO learning_goal (id, title, description, status, target_date, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?6, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(title),
        Variable<String>(description),
        Variable<String>(status),
        Variable<String>(targetDate),
        Variable<String>(stamp),
      ],
      updates: {this.learningGoals},
    );
  }

  Future<int> setLearningGoalStatus(
    String status,
    String stamp,
    String goalId,
  ) {
    return customUpdate(
      'UPDATE learning_goal SET status = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(status),
        Variable<String>(stamp),
        Variable<String>(goalId),
      ],
      updates: {this.learningGoals},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> updateLearningGoal(
    String title,
    String description,
    String? targetDate,
    String stamp,
    String goalId,
  ) {
    return customUpdate(
      'UPDATE learning_goal SET title = ?1, description = ?2, target_date = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<String>(title),
        Variable<String>(description),
        Variable<String>(targetDate),
        Variable<String>(stamp),
        Variable<String>(goalId),
      ],
      updates: {this.learningGoals},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteLearningGoal(String? stamp, String goalId) {
    return customUpdate(
      'UPDATE learning_goal SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(goalId)],
      updates: {this.learningGoals},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreLearningGoal(String stamp, String goalId) {
    return customUpdate(
      'UPDATE learning_goal SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(goalId)],
      updates: {this.learningGoals},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<LearningGoalRow> goals(
    String activeStatus,
    String pausedStatus,
    String doneStatus,
  ) {
    return customSelect(
      'SELECT * FROM learning_goal WHERE deleted_at IS NULL ORDER BY CASE status WHEN ?1 THEN 0 WHEN ?2 THEN 1 WHEN ?3 THEN 2 ELSE 3 END, id DESC',
      variables: [
        Variable<String>(activeStatus),
        Variable<String>(pausedStatus),
        Variable<String>(doneStatus),
      ],
      readsFrom: {this.learningGoals},
    ).asyncMap(this.learningGoals.mapFromRow);
  }

  Selectable<ConversationByIdResult> conversationById(String conversationId) {
    return customSelect(
      'SELECT c.*, (SELECT title FROM material WHERE id = c.material_id AND deleted_at IS NULL) AS material_title, (SELECT COUNT(*) FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL) AS message_count, (SELECT COUNT(*) FROM question AS q WHERE q.conversation_id = c.id AND q.deleted_at IS NULL) AS question_count, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL AND m.role = \'user\' ORDER BY m.created_at, m.id LIMIT 1) AS first_user_message FROM conversation AS c WHERE c.id = ?1 AND c.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(conversationId)],
      readsFrom: {
        this.materials,
        this.conversations,
        this.messages,
        this.questions,
      },
    ).map(
      (QueryRow row) => ConversationByIdResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        title: row.read<String>('title'),
        endedAt: row.readNullable<String>('ended_at'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        materialTitle: row.readNullable<String>('material_title'),
        messageCount: row.read<int>('message_count'),
        questionCount: row.read<int>('question_count'),
        firstUserMessage: row.readNullable<String>('first_user_message'),
      ),
    );
  }

  Selectable<ConversationRecordsResult> conversationRecords(
    String? goalId,
    String? materialId,
    int openOnly,
    String? beforeUpdatedAt,
    String? beforeId,
    int? rowLimit,
  ) {
    return customSelect(
      'SELECT c.*, (SELECT title FROM material WHERE id = c.material_id AND deleted_at IS NULL) AS material_title, (SELECT COUNT(*) FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL) AS message_count, (SELECT COUNT(*) FROM question AS q WHERE q.conversation_id = c.id AND q.deleted_at IS NULL) AS question_count, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS preview, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL AND m.role = \'user\' ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_user_message, (SELECT m.created_at FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_message_at FROM conversation AS c WHERE c.deleted_at IS NULL AND (?1 IS NULL OR c.goal_id = ?1) AND (?2 IS NULL OR c.material_id = ?2) AND (?3 = 0 OR c.ended_at IS NULL) AND (?4 IS NULL OR c.updated_at < ?4 OR (c.updated_at = ?4 AND c.id < ?5)) ORDER BY c.updated_at DESC, c.id DESC LIMIT COALESCE(?6, -1)',
      variables: [
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<int>(openOnly),
        Variable<String>(beforeUpdatedAt),
        Variable<String>(beforeId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {
        this.materials,
        this.conversations,
        this.messages,
        this.questions,
      },
    ).map(
      (QueryRow row) => ConversationRecordsResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        title: row.read<String>('title'),
        endedAt: row.readNullable<String>('ended_at'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        materialTitle: row.readNullable<String>('material_title'),
        messageCount: row.read<int>('message_count'),
        questionCount: row.read<int>('question_count'),
        preview: row.readNullable<String>('preview'),
        lastUserMessage: row.readNullable<String>('last_user_message'),
        lastMessageAt: row.readNullable<String>('last_message_at'),
      ),
    );
  }

  Selectable<RecentlyActiveRecordsResult> recentlyActiveRecords(int? limit) {
    return customSelect(
      'SELECT c.*, (SELECT title FROM material WHERE id = c.material_id AND deleted_at IS NULL) AS material_title, (SELECT COUNT(*) FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL) AS message_count, (SELECT COUNT(*) FROM question AS q WHERE q.conversation_id = c.id AND q.deleted_at IS NULL) AS question_count, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS preview, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL AND m.role = \'user\' ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_user_message, (SELECT m.created_at FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_message_at FROM conversation AS c WHERE c.deleted_at IS NULL ORDER BY COALESCE(last_message_at, c.updated_at) DESC, c.id DESC LIMIT COALESCE(?1, -1)',
      variables: [Variable<int>(limit)],
      readsFrom: {
        this.materials,
        this.conversations,
        this.messages,
        this.questions,
      },
    ).map(
      (QueryRow row) => RecentlyActiveRecordsResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        title: row.read<String>('title'),
        endedAt: row.readNullable<String>('ended_at'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        materialTitle: row.readNullable<String>('material_title'),
        messageCount: row.read<int>('message_count'),
        questionCount: row.read<int>('question_count'),
        preview: row.readNullable<String>('preview'),
        lastUserMessage: row.readNullable<String>('last_user_message'),
        lastMessageAt: row.readNullable<String>('last_message_at'),
      ),
    );
  }

  Future<int> insertConversationRecord(
    String id,
    String? goalId,
    String? materialId,
    String title,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO conversation (id, goal_id, material_id, title, ended_at, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, NULL, ?5, ?5, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(title),
        Variable<String>(stamp),
      ],
      updates: {this.conversations},
    );
  }

  Future<int> updateConversationTitle(
    String title,
    String stamp,
    String conversationId,
  ) {
    return customUpdate(
      'UPDATE conversation SET title = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(title),
        Variable<String>(stamp),
        Variable<String>(conversationId),
      ],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> recordLastMessageTime(String stamp, String conversationId) {
    return customUpdate(
      'UPDATE conversation SET updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setConversationGoal(
    String? goalId,
    String stamp,
    String conversationId,
  ) {
    return customUpdate(
      'UPDATE conversation SET goal_id = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(goalId),
        Variable<String>(stamp),
        Variable<String>(conversationId),
      ],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setConversationMaterial(
    String? materialId,
    String stamp,
    String conversationId,
  ) {
    return customUpdate(
      'UPDATE conversation SET material_id = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(materialId),
        Variable<String>(stamp),
        Variable<String>(conversationId),
      ],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> endConversation(String? stamp, String conversationId) {
    return customUpdate(
      'UPDATE conversation SET ended_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> reopenConversation(String stamp, String conversationId) {
    return customUpdate(
      'UPDATE conversation SET ended_at = NULL, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteConversation(String? stamp, String conversationId) {
    return customUpdate(
      'UPDATE conversation SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreConversation(String stamp, String conversationId) {
    return customUpdate(
      'UPDATE conversation SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<AttemptRow> attemptById(String id) {
    return customSelect(
      'SELECT * FROM attempt WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> attemptsForQuestion(String questionId) {
    return customSelect(
      'SELECT * FROM attempt WHERE question_id = ?1 AND deleted_at IS NULL ORDER BY COALESCE(submitted_at, created_at) DESC, id DESC',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> submittedAttemptsForQuestion(
    String questionId,
    int? rowLimit,
  ) {
    return customSelect(
      'SELECT * FROM attempt WHERE question_id = ?1 AND deleted_at IS NULL AND submitted_at IS NOT NULL ORDER BY submitted_at DESC, id DESC LIMIT COALESCE(?2, -1)',
      variables: [Variable<String>(questionId), Variable<int>(rowLimit)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> submittedAttemptsInRange(String? from, String? to) {
    return customSelect(
      'SELECT * FROM attempt WHERE deleted_at IS NULL AND submitted_at IS NOT NULL AND submitted_at >= ?1 AND submitted_at < ?2',
      variables: [Variable<String>(from), Variable<String>(to)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> openAttemptForQuestion(String questionId) {
    return customSelect(
      'SELECT * FROM attempt WHERE question_id = ?1 AND deleted_at IS NULL AND submitted_at IS NULL ORDER BY updated_at DESC, id DESC LIMIT 1',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> latestSubmittedAttemptForQuestion(String questionId) {
    return customSelect(
      'SELECT * FROM attempt WHERE question_id = ?1 AND deleted_at IS NULL AND submitted_at IS NOT NULL ORDER BY submitted_at DESC, id DESC LIMIT 1',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> latestSubmittedAttemptsForQuestions(
    String questionIds,
  ) {
    return customSelect(
      'SELECT * FROM attempt AS a WHERE a.deleted_at IS NULL AND a.submitted_at IS NOT NULL AND a.question_id IN (SELECT value FROM json_each(?1)) AND a.id = (SELECT b.id FROM attempt AS b WHERE b.question_id = a.question_id AND b.deleted_at IS NULL AND b.submitted_at IS NOT NULL ORDER BY b.submitted_at DESC, b.id DESC LIMIT 1)',
      variables: [Variable<String>(questionIds)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> openAttemptsForQuestions(String questionIds) {
    return customSelect(
      'SELECT * FROM attempt AS a WHERE a.deleted_at IS NULL AND a.submitted_at IS NULL AND a.question_id IN (SELECT value FROM json_each(?1)) AND a.id = (SELECT b.id FROM attempt AS b WHERE b.question_id = a.question_id AND b.deleted_at IS NULL AND b.submitted_at IS NULL ORDER BY b.updated_at DESC, b.id DESC LIMIT 1)',
      variables: [Variable<String>(questionIds)],
      readsFrom: {this.attempts},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Future<int> insertOpenAttempt(
    String id,
    String questionId,
    String? sourceMessageId,
    String draftText,
    String solutionNote,
    String? redoOfAttemptId,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO attempt (id, question_id, source_message_id, answer_text, draft_text, solution_note, is_correct, max_hint_level, feedback, model_result, model_basis, user_basis, redo_of_attempt_id, submitted_at, created_at, updated_at, deleted_at) SELECT ?1, ?2, ?3, \'\', ?4, ?5, NULL, 0, \'\', NULL, NULL, NULL, ?6, NULL, ?7, ?7, NULL WHERE NOT EXISTS (SELECT 1 FROM attempt WHERE question_id = ?2 AND deleted_at IS NULL AND submitted_at IS NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(questionId),
        Variable<String>(sourceMessageId),
        Variable<String>(draftText),
        Variable<String>(solutionNote),
        Variable<String>(redoOfAttemptId),
        Variable<String>(stamp),
      ],
      updates: {this.attempts},
    );
  }

  Future<int> saveOpenAttemptDraft(
    String draftText,
    String solutionNote,
    String stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET draft_text = ?1, solution_note = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL AND submitted_at IS NULL',
      variables: [
        Variable<String>(draftText),
        Variable<String>(solutionNote),
        Variable<String>(stamp),
        Variable<String>(attemptId),
      ],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setAttemptMaxHintLevel(
    int hintLevel,
    String stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET max_hint_level = MAX(max_hint_level, ?1), updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<int>(hintLevel),
        Variable<String>(stamp),
        Variable<String>(attemptId),
      ],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setAttemptModelAssessment(
    String? modelResult,
    String? modelBasis,
    String feedback,
    bool? isCorrect,
    String stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET model_result = ?1, model_basis = ?2, feedback = ?3, is_correct = COALESCE(?4, is_correct), updated_at = ?5 WHERE id = ?6 AND deleted_at IS NULL',
      variables: [
        Variable<String>(modelResult),
        Variable<String>(modelBasis),
        Variable<String>(feedback),
        Variable<bool>(isCorrect),
        Variable<String>(stamp),
        Variable<String>(attemptId),
      ],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setAttemptUserJudgment(
    bool? isCorrect,
    String? userBasis,
    String feedback,
    String stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET is_correct = ?1, user_basis = ?2, feedback = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<bool>(isCorrect),
        Variable<String>(userBasis),
        Variable<String>(feedback),
        Variable<String>(stamp),
        Variable<String>(attemptId),
      ],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> submitAttempt(
    String answerText,
    String solutionNote,
    bool? isCorrect,
    String feedback,
    String? userBasis,
    String? stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET answer_text = ?1, draft_text = \'\', solution_note = ?2, is_correct = ?3, feedback = ?4, user_basis = ?5, submitted_at = ?6, updated_at = ?6 WHERE id = ?7 AND deleted_at IS NULL',
      variables: [
        Variable<String>(answerText),
        Variable<String>(solutionNote),
        Variable<bool>(isCorrect),
        Variable<String>(feedback),
        Variable<String>(userBasis),
        Variable<String>(stamp),
        Variable<String>(attemptId),
      ],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteAttempt(String? stamp, String attemptId) {
    return customUpdate(
      'UPDATE attempt SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(attemptId)],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreAttempt(String stamp, String attemptId) {
    return customUpdate(
      'UPDATE attempt SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(attemptId)],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<EvidenceAnswerSourcesResult> evidenceAnswerSources() {
    return customSelect(
      'SELECT a.id, a.question_id, a.answer_text, a.solution_note, a.feedback, a.submitted_at, q.conversation_id, q.material_id FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL ORDER BY a.submitted_at DESC, a.id DESC',
      variables: [],
      readsFrom: {this.attempts, this.questions},
    ).map(
      (QueryRow row) => EvidenceAnswerSourcesResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        answerText: row.read<String>('answer_text'),
        solutionNote: row.read<String>('solution_note'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        conversationId: row.readNullable<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<EvidenceAnswerSourceResult> evidenceAnswerSource(
    String attemptId,
  ) {
    return customSelect(
      'SELECT a.answer_text, a.solution_note, a.feedback, a.submitted_at FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.id = ?1 AND a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL LIMIT 1',
      variables: [Variable<String>(attemptId)],
      readsFrom: {this.attempts, this.questions},
    ).map(
      (QueryRow row) => EvidenceAnswerSourceResult(
        answerText: row.read<String>('answer_text'),
        solutionNote: row.read<String>('solution_note'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
      ),
    );
  }

  Selectable<EvidenceAttemptSourceByIdResult> evidenceAttemptSourceById(
    String attemptId,
  ) {
    return customSelect(
      'SELECT a.answer_text, a.solution_note, a.feedback, a.submitted_at, a.question_id, q.conversation_id, q.material_id FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.id = ?1 AND a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL LIMIT 1',
      variables: [Variable<String>(attemptId)],
      readsFrom: {this.attempts, this.questions},
    ).map(
      (QueryRow row) => EvidenceAttemptSourceByIdResult(
        answerText: row.read<String>('answer_text'),
        solutionNote: row.read<String>('solution_note'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        questionId: row.read<String>('question_id'),
        conversationId: row.readNullable<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<EvidenceAnswersCurrentResult> evidenceAnswersCurrent(
    String attemptIds,
  ) {
    return customSelect(
      'SELECT a.id, a.question_id, a.answer_text, a.solution_note, a.feedback, a.submitted_at, q.conversation_id, q.material_id, q.page_no, q.stem FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL AND a.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(attemptIds)],
      readsFrom: {this.attempts, this.questions},
    ).map(
      (QueryRow row) => EvidenceAnswersCurrentResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        answerText: row.read<String>('answer_text'),
        solutionNote: row.read<String>('solution_note'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        conversationId: row.readNullable<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
        stem: row.read<String>('stem'),
      ),
    );
  }

  Selectable<EvidenceThreadAttemptsResult> evidenceThreadAttempts(
    String? questionId,
    String? conversationId,
    String? stem,
    String? materialId,
    int? pageNo,
    String? goalId,
    int includeUnassigned,
    String? from,
    String? to,
    int rowLimit,
  ) {
    return customSelect(
      'SELECT a.*, q.conversation_id AS thread_conversation_id, q.material_id AS thread_material_id, q.page_no AS thread_page_no, q.goal_id AS thread_goal_id, q.stem AS thread_stem FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL AND (?1 IS NULL OR q.id = ?1) AND (?2 IS NULL OR q.conversation_id = ?2) AND (?3 IS NULL OR q.stem = ?3) AND (?4 IS NULL OR (q.material_id = ?4 AND (?5 IS NULL OR q.page_no = ?5))) AND (?6 IS NULL OR q.goal_id = ?6 OR (?7 = 1 AND q.goal_id IS NULL)) AND (?8 IS NULL OR a.submitted_at >= ?8) AND (?9 IS NULL OR a.submitted_at < ?9) ORDER BY a.submitted_at DESC, a.id DESC LIMIT ?10',
      variables: [
        Variable<String>(questionId),
        Variable<String>(conversationId),
        Variable<String>(stem),
        Variable<String>(materialId),
        Variable<int>(pageNo),
        Variable<String>(goalId),
        Variable<int>(includeUnassigned),
        Variable<String>(from),
        Variable<String>(to),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.questions, this.attempts},
    ).map(
      (QueryRow row) => EvidenceThreadAttemptsResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        sourceMessageId: row.readNullable<String>('source_message_id'),
        answerText: row.read<String>('answer_text'),
        draftText: row.read<String>('draft_text'),
        solutionNote: row.read<String>('solution_note'),
        isCorrect: row.readNullable<bool>('is_correct'),
        maxHintLevel: row.read<int>('max_hint_level'),
        feedback: row.read<String>('feedback'),
        modelResult: row.readNullable<String>('model_result'),
        modelBasis: row.readNullable<String>('model_basis'),
        userBasis: row.readNullable<String>('user_basis'),
        redoOfAttemptId: row.readNullable<String>('redo_of_attempt_id'),
        submittedAt: row.readNullable<String>('submitted_at'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        threadConversationId: row.readNullable<String>(
          'thread_conversation_id',
        ),
        threadMaterialId: row.readNullable<String>('thread_material_id'),
        threadPageNo: row.readNullable<int>('thread_page_no'),
        threadGoalId: row.readNullable<String>('thread_goal_id'),
        threadStem: row.read<String>('thread_stem'),
      ),
    );
  }

  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    learningGoals,
    materials,
    conversations,
    questions,
    studyLogs,
    materialPages,
    knowledgeTags,
    questionTags,
    attempts,
    messages,
    planItems,
    memories,
    appMeta,
    assetObjects,
    syncOutbox,
    actionReceipts,
    memoryUsages,
    idxLearningGoalStatus,
    idxMaterialGoal,
    idxMaterialSourceFileHash,
    idxMaterialPageImageHash,
    idxKnowledgeTagGoal,
    idxKnowledgeTagNorm,
    idxConversationUpdated,
    idxConversationGoal,
    idxConversationMaterial,
    idxQuestionGoal,
    idxQuestionConversation,
    idxQuestionMaterial,
    idxQuestionReview,
    idxQuestionTagTag,
    idxAttemptQuestion,
    idxAttemptRedo,
    idxMessageConversation,
    idxMessageQuestion,
    idxMessageAttempt,
    idxPlanItemStatusDue,
    idxPlanItemGoal,
    idxPlanItemConversation,
    idxPlanItemQuestion,
    idxPlanItemMaterial,
    idxStudyLogStarted,
    idxStudyLogGoal,
    idxStudyLogMaterial,
    idxStudyLogConversation,
    idxStudyLogQuestion,
    idxMemoryActive,
    idxMemoryGoal,
    idxMemoryMaterial,
    idxActionReceiptCreated,
  ];
  @override
  StreamQueryUpdateRules get streamUpdateRules => const StreamQueryUpdateRules([
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('material', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('conversation', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('conversation', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('question', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'conversation',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('question', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('question', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('study_log', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('study_log', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'conversation',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('study_log', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'question',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('study_log', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('material_page', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('knowledge_tag', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'question',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('question_tag', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'knowledge_tag',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('question_tag', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'question',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('attempt', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'attempt',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('attempt', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'conversation',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('message', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'question',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('message', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'attempt',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('message', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('plan_item', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'conversation',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('plan_item', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'question',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('plan_item', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('plan_item', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'learning_goal',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('memory', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('memory', kind: UpdateKind.update)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'memory',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('memory_usage', kind: UpdateKind.delete)],
    ),
  ]);
}

class EvidenceQuestionSourcesResult {
  final String id;
  final String? goalId;
  final String? conversationId;
  final String? materialId;
  final int? pageNo;
  final String stem;
  final String referenceSolution;
  final String updatedAt;
  EvidenceQuestionSourcesResult({
    required this.id,
    this.goalId,
    this.conversationId,
    this.materialId,
    this.pageNo,
    required this.stem,
    required this.referenceSolution,
    required this.updatedAt,
  });
}

class EvidenceQuestionSourceByIdResult {
  final String id;
  final String? goalId;
  final String? conversationId;
  final String? materialId;
  final int? pageNo;
  final String stem;
  final String referenceSolution;
  final String updatedAt;
  EvidenceQuestionSourceByIdResult({
    required this.id,
    this.goalId,
    this.conversationId,
    this.materialId,
    this.pageNo,
    required this.stem,
    required this.referenceSolution,
    required this.updatedAt,
  });
}

class EvidenceMessageSourcesResult {
  final String id;
  final String conversationId;
  final String? questionId;
  final String content;
  final String createdAt;
  final String? goalId;
  final String? materialId;
  EvidenceMessageSourcesResult({
    required this.id,
    required this.conversationId,
    this.questionId,
    required this.content,
    required this.createdAt,
    this.goalId,
    this.materialId,
  });
}

class EvidenceMessageSourceResult {
  final String content;
  final String createdAt;
  EvidenceMessageSourceResult({required this.content, required this.createdAt});
}

class EvidenceMessageSourceByIdResult {
  final String id;
  final String conversationId;
  final String? questionId;
  final String content;
  final String createdAt;
  final String updatedAt;
  final String? goalId;
  final String? materialId;
  EvidenceMessageSourceByIdResult({
    required this.id,
    required this.conversationId,
    this.questionId,
    required this.content,
    required this.createdAt,
    required this.updatedAt,
    this.goalId,
    this.materialId,
  });
}

class EvidenceMessagesCurrentResult {
  final String id;
  final String content;
  final String createdAt;
  final String? questionId;
  final String conversationId;
  final String? goalId;
  final String? materialId;
  EvidenceMessagesCurrentResult({
    required this.id,
    required this.content,
    required this.createdAt,
    this.questionId,
    required this.conversationId,
    this.goalId,
    this.materialId,
  });
}

class ListMemoriesResult {
  final String id;
  final String? goalId;
  final String? materialId;
  final String content;
  final bool isPinned;
  final String? validUntil;
  final String sourceKind;
  final String? sourceId;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int recallCount;
  final int searchCount;
  final String? lastUsedAt;
  ListMemoriesResult({
    required this.id,
    this.goalId,
    this.materialId,
    required this.content,
    required this.isPinned,
    this.validUntil,
    required this.sourceKind,
    this.sourceId,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.recallCount,
    required this.searchCount,
    this.lastUsedAt,
  });
}

class MemoryByIdResult {
  final String id;
  final String? goalId;
  final String? materialId;
  final String content;
  final bool isPinned;
  final String? validUntil;
  final String sourceKind;
  final String? sourceId;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int recallCount;
  final int searchCount;
  final String? lastUsedAt;
  MemoryByIdResult({
    required this.id,
    this.goalId,
    this.materialId,
    required this.content,
    required this.isPinned,
    this.validUntil,
    required this.sourceKind,
    this.sourceId,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.recallCount,
    required this.searchCount,
    this.lastUsedAt,
  });
}

class MemoriesForContextResult {
  final String id;
  final String? goalId;
  final String? materialId;
  final String content;
  final bool isPinned;
  final String? validUntil;
  final String sourceKind;
  final String? sourceId;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int recallCount;
  final int searchCount;
  final String? lastUsedAt;
  MemoriesForContextResult({
    required this.id,
    this.goalId,
    this.materialId,
    required this.content,
    required this.isPinned,
    this.validUntil,
    required this.sourceKind,
    this.sourceId,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.recallCount,
    required this.searchCount,
    this.lastUsedAt,
  });
}

class MaterialByIdResult {
  final String id;
  final String? goalId;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final int totalPages;
  final String? outlineJson;
  final String parseStatus;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int pageCount;
  MaterialByIdResult({
    required this.id,
    this.goalId,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    required this.totalPages,
    this.outlineJson,
    required this.parseStatus,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.pageCount,
  });
}

class MaterialByIdAnyResult {
  final String id;
  final String? goalId;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final int totalPages;
  final String? outlineJson;
  final String parseStatus;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int pageCount;
  MaterialByIdAnyResult({
    required this.id,
    this.goalId,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    required this.totalPages,
    this.outlineJson,
    required this.parseStatus,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.pageCount,
  });
}

class MaterialListResult {
  final String id;
  final String? goalId;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final int totalPages;
  final String? outlineJson;
  final String parseStatus;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int pageCount;
  MaterialListResult({
    required this.id,
    this.goalId,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    required this.totalPages,
    this.outlineJson,
    required this.parseStatus,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.pageCount,
  });
}

class MaterialPageBoundsResult {
  final int? firstPage;
  final int? lastPage;
  MaterialPageBoundsResult({this.firstPage, this.lastPage});
}

class EvidenceMaterialPagesCurrentResult {
  final String materialId;
  final int pageNo;
  final String content;
  final String? semanticBlocksJson;
  final String label;
  final String updatedAt;
  final String title;
  final String? sourceFileName;
  EvidenceMaterialPagesCurrentResult({
    required this.materialId,
    required this.pageNo,
    required this.content,
    this.semanticBlocksJson,
    required this.label,
    required this.updatedAt,
    required this.title,
    this.sourceFileName,
  });
}

class EvidenceMaterialPageSourcesResult {
  final String id;
  final String materialId;
  final int pageNo;
  final String content;
  final String? semanticBlocksJson;
  final String updatedAt;
  EvidenceMaterialPageSourcesResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.content,
    this.semanticBlocksJson,
    required this.updatedAt,
  });
}

class EvidenceMaterialPageSourceResult {
  final String content;
  final String? semanticBlocksJson;
  final String updatedAt;
  EvidenceMaterialPageSourceResult({
    required this.content,
    this.semanticBlocksJson,
    required this.updatedAt,
  });
}

class EvidenceMaterialPageSourceByIdResult {
  final String materialId;
  final int pageNo;
  final String content;
  final String? semanticBlocksJson;
  final String updatedAt;
  EvidenceMaterialPageSourceByIdResult({
    required this.materialId,
    required this.pageNo,
    required this.content,
    this.semanticBlocksJson,
    required this.updatedAt,
  });
}

class TagsForQuestionsResult {
  final String id;
  final String? goalId;
  final String name;
  final String normalizedName;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String taggedQuestionId;
  TagsForQuestionsResult({
    required this.id,
    this.goalId,
    required this.name,
    required this.normalizedName,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    required this.taggedQuestionId,
  });
}

class ConversationByIdResult {
  final String id;
  final String? goalId;
  final String? materialId;
  final String title;
  final String? endedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? firstUserMessage;
  ConversationByIdResult({
    required this.id,
    this.goalId,
    this.materialId,
    required this.title,
    this.endedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.materialTitle,
    required this.messageCount,
    required this.questionCount,
    this.firstUserMessage,
  });
}

class ConversationRecordsResult {
  final String id;
  final String? goalId;
  final String? materialId;
  final String title;
  final String? endedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? preview;
  final String? lastUserMessage;
  final String? lastMessageAt;
  ConversationRecordsResult({
    required this.id,
    this.goalId,
    this.materialId,
    required this.title,
    this.endedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.materialTitle,
    required this.messageCount,
    required this.questionCount,
    this.preview,
    this.lastUserMessage,
    this.lastMessageAt,
  });
}

class RecentlyActiveRecordsResult {
  final String id;
  final String? goalId;
  final String? materialId;
  final String title;
  final String? endedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? preview;
  final String? lastUserMessage;
  final String? lastMessageAt;
  RecentlyActiveRecordsResult({
    required this.id,
    this.goalId,
    this.materialId,
    required this.title,
    this.endedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.materialTitle,
    required this.messageCount,
    required this.questionCount,
    this.preview,
    this.lastUserMessage,
    this.lastMessageAt,
  });
}

class EvidenceAnswerSourcesResult {
  final String id;
  final String questionId;
  final String answerText;
  final String solutionNote;
  final String feedback;
  final String? submittedAt;
  final String? conversationId;
  final String? materialId;
  EvidenceAnswerSourcesResult({
    required this.id,
    required this.questionId,
    required this.answerText,
    required this.solutionNote,
    required this.feedback,
    this.submittedAt,
    this.conversationId,
    this.materialId,
  });
}

class EvidenceAnswerSourceResult {
  final String answerText;
  final String solutionNote;
  final String feedback;
  final String? submittedAt;
  EvidenceAnswerSourceResult({
    required this.answerText,
    required this.solutionNote,
    required this.feedback,
    this.submittedAt,
  });
}

class EvidenceAttemptSourceByIdResult {
  final String answerText;
  final String solutionNote;
  final String feedback;
  final String? submittedAt;
  final String questionId;
  final String? conversationId;
  final String? materialId;
  EvidenceAttemptSourceByIdResult({
    required this.answerText,
    required this.solutionNote,
    required this.feedback,
    this.submittedAt,
    required this.questionId,
    this.conversationId,
    this.materialId,
  });
}

class EvidenceAnswersCurrentResult {
  final String id;
  final String questionId;
  final String answerText;
  final String solutionNote;
  final String feedback;
  final String? submittedAt;
  final String? conversationId;
  final String? materialId;
  final int? pageNo;
  final String stem;
  EvidenceAnswersCurrentResult({
    required this.id,
    required this.questionId,
    required this.answerText,
    required this.solutionNote,
    required this.feedback,
    this.submittedAt,
    this.conversationId,
    this.materialId,
    this.pageNo,
    required this.stem,
  });
}

class EvidenceThreadAttemptsResult {
  final String id;
  final String questionId;
  final String? sourceMessageId;
  final String answerText;
  final String draftText;
  final String solutionNote;
  final bool? isCorrect;
  final int maxHintLevel;
  final String feedback;
  final String? modelResult;
  final String? modelBasis;
  final String? userBasis;
  final String? redoOfAttemptId;
  final String? submittedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? threadConversationId;
  final String? threadMaterialId;
  final int? threadPageNo;
  final String? threadGoalId;
  final String threadStem;
  EvidenceThreadAttemptsResult({
    required this.id,
    required this.questionId,
    this.sourceMessageId,
    required this.answerText,
    required this.draftText,
    required this.solutionNote,
    this.isCorrect,
    required this.maxHintLevel,
    required this.feedback,
    this.modelResult,
    this.modelBasis,
    this.userBasis,
    this.redoOfAttemptId,
    this.submittedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.threadConversationId,
    this.threadMaterialId,
    this.threadPageNo,
    this.threadGoalId,
    required this.threadStem,
  });
}
