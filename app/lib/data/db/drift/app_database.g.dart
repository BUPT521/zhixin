// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_database.dart';

// ignore_for_file: type=lint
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
  final String? revertedAt;
  final String createdAt;
  final String expiresAt;
  const ActionReceiptRow({
    required this.id,
    required this.actionKind,
    required this.summary,
    required this.undoPayloadJson,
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
    Value<String?> revertedAt = const Value.absent(),
    String? createdAt,
    String? expiresAt,
  }) => ActionReceiptRow(
    id: id ?? this.id,
    actionKind: actionKind ?? this.actionKind,
    summary: summary ?? this.summary,
    undoPayloadJson: undoPayloadJson ?? this.undoPayloadJson,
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
          other.revertedAt == this.revertedAt &&
          other.createdAt == this.createdAt &&
          other.expiresAt == this.expiresAt);
}

class ActionReceiptsCompanion extends UpdateCompanion<ActionReceiptRow> {
  final Value<String> id;
  final Value<String> actionKind;
  final Value<String> summary;
  final Value<String> undoPayloadJson;
  final Value<String?> revertedAt;
  final Value<String> createdAt;
  final Value<String> expiresAt;
  final Value<int> rowid;
  const ActionReceiptsCompanion({
    this.id = const Value.absent(),
    this.actionKind = const Value.absent(),
    this.summary = const Value.absent(),
    this.undoPayloadJson = const Value.absent(),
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
          ..write('revertedAt: $revertedAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('expiresAt: $expiresAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $SettingsTable extends Settings
    with TableInfo<$SettingsTable, SettingRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $SettingsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _keyMeta = const VerificationMeta('key');
  @override
  late final GeneratedColumn<String> key = GeneratedColumn<String>(
    'key',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _valueJsonMeta = const VerificationMeta(
    'valueJson',
  );
  @override
  late final GeneratedColumn<String> valueJson = GeneratedColumn<String>(
    'value_json',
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
    key,
    valueJson,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'setting';
  @override
  VerificationContext validateIntegrity(
    Insertable<SettingRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('key')) {
      context.handle(
        _keyMeta,
        key.isAcceptableOrUnknown(data['key']!, _keyMeta),
      );
    } else if (isInserting) {
      context.missing(_keyMeta);
    }
    if (data.containsKey('value_json')) {
      context.handle(
        _valueJsonMeta,
        valueJson.isAcceptableOrUnknown(data['value_json']!, _valueJsonMeta),
      );
    } else if (isInserting) {
      context.missing(_valueJsonMeta);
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
  SettingRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return SettingRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      key: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}key'],
      )!,
      valueJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}value_json'],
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
  $SettingsTable createAlias(String alias) {
    return $SettingsTable(attachedDatabase, alias);
  }
}

class SettingRow extends DataClass implements Insertable<SettingRow> {
  final String id;
  final String key;
  final String valueJson;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const SettingRow({
    required this.id,
    required this.key,
    required this.valueJson,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['key'] = Variable<String>(key);
    map['value_json'] = Variable<String>(valueJson);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  SettingsCompanion toCompanion(bool nullToAbsent) {
    return SettingsCompanion(
      id: Value(id),
      key: Value(key),
      valueJson: Value(valueJson),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory SettingRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return SettingRow(
      id: serializer.fromJson<String>(json['id']),
      key: serializer.fromJson<String>(json['key']),
      valueJson: serializer.fromJson<String>(json['valueJson']),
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
      'key': serializer.toJson<String>(key),
      'valueJson': serializer.toJson<String>(valueJson),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  SettingRow copyWith({
    String? id,
    String? key,
    String? valueJson,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => SettingRow(
    id: id ?? this.id,
    key: key ?? this.key,
    valueJson: valueJson ?? this.valueJson,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  SettingRow copyWithCompanion(SettingsCompanion data) {
    return SettingRow(
      id: data.id.present ? data.id.value : this.id,
      key: data.key.present ? data.key.value : this.key,
      valueJson: data.valueJson.present ? data.valueJson.value : this.valueJson,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('SettingRow(')
          ..write('id: $id, ')
          ..write('key: $key, ')
          ..write('valueJson: $valueJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, key, valueJson, createdAt, updatedAt, deletedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is SettingRow &&
          other.id == this.id &&
          other.key == this.key &&
          other.valueJson == this.valueJson &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class SettingsCompanion extends UpdateCompanion<SettingRow> {
  final Value<String> id;
  final Value<String> key;
  final Value<String> valueJson;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const SettingsCompanion({
    this.id = const Value.absent(),
    this.key = const Value.absent(),
    this.valueJson = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  SettingsCompanion.insert({
    required String id,
    required String key,
    required String valueJson,
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       key = Value(key),
       valueJson = Value(valueJson),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<SettingRow> custom({
    Expression<String>? id,
    Expression<String>? key,
    Expression<String>? valueJson,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (key != null) 'key': key,
      if (valueJson != null) 'value_json': valueJson,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  SettingsCompanion copyWith({
    Value<String>? id,
    Value<String>? key,
    Value<String>? valueJson,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return SettingsCompanion(
      id: id ?? this.id,
      key: key ?? this.key,
      valueJson: valueJson ?? this.valueJson,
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
    if (key.present) {
      map['key'] = Variable<String>(key.value);
    }
    if (valueJson.present) {
      map['value_json'] = Variable<String>(valueJson.value);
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
    return (StringBuffer('SettingsCompanion(')
          ..write('id: $id, ')
          ..write('key: $key, ')
          ..write('valueJson: $valueJson, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $TagsTable extends Tags with TableInfo<$TagsTable, TagRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $TagsTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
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
    name,
    targetDate,
    isPinned,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'tag';
  @override
  VerificationContext validateIntegrity(
    Insertable<TagRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('name')) {
      context.handle(
        _nameMeta,
        name.isAcceptableOrUnknown(data['name']!, _nameMeta),
      );
    } else if (isInserting) {
      context.missing(_nameMeta);
    }
    if (data.containsKey('target_date')) {
      context.handle(
        _targetDateMeta,
        targetDate.isAcceptableOrUnknown(data['target_date']!, _targetDateMeta),
      );
    }
    if (data.containsKey('is_pinned')) {
      context.handle(
        _isPinnedMeta,
        isPinned.isAcceptableOrUnknown(data['is_pinned']!, _isPinnedMeta),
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
  TagRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return TagRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      name: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}name'],
      )!,
      targetDate: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}target_date'],
      ),
      isPinned: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_pinned'],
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
  $TagsTable createAlias(String alias) {
    return $TagsTable(attachedDatabase, alias);
  }
}

class TagRow extends DataClass implements Insertable<TagRow> {
  final String id;
  final String name;
  final String? targetDate;
  final bool isPinned;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const TagRow({
    required this.id,
    required this.name,
    this.targetDate,
    required this.isPinned,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['name'] = Variable<String>(name);
    if (!nullToAbsent || targetDate != null) {
      map['target_date'] = Variable<String>(targetDate);
    }
    map['is_pinned'] = Variable<bool>(isPinned);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  TagsCompanion toCompanion(bool nullToAbsent) {
    return TagsCompanion(
      id: Value(id),
      name: Value(name),
      targetDate: targetDate == null && nullToAbsent
          ? const Value.absent()
          : Value(targetDate),
      isPinned: Value(isPinned),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory TagRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return TagRow(
      id: serializer.fromJson<String>(json['id']),
      name: serializer.fromJson<String>(json['name']),
      targetDate: serializer.fromJson<String?>(json['targetDate']),
      isPinned: serializer.fromJson<bool>(json['isPinned']),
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
      'name': serializer.toJson<String>(name),
      'targetDate': serializer.toJson<String?>(targetDate),
      'isPinned': serializer.toJson<bool>(isPinned),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  TagRow copyWith({
    String? id,
    String? name,
    Value<String?> targetDate = const Value.absent(),
    bool? isPinned,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => TagRow(
    id: id ?? this.id,
    name: name ?? this.name,
    targetDate: targetDate.present ? targetDate.value : this.targetDate,
    isPinned: isPinned ?? this.isPinned,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  TagRow copyWithCompanion(TagsCompanion data) {
    return TagRow(
      id: data.id.present ? data.id.value : this.id,
      name: data.name.present ? data.name.value : this.name,
      targetDate: data.targetDate.present
          ? data.targetDate.value
          : this.targetDate,
      isPinned: data.isPinned.present ? data.isPinned.value : this.isPinned,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('TagRow(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('targetDate: $targetDate, ')
          ..write('isPinned: $isPinned, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    targetDate,
    isPinned,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is TagRow &&
          other.id == this.id &&
          other.name == this.name &&
          other.targetDate == this.targetDate &&
          other.isPinned == this.isPinned &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class TagsCompanion extends UpdateCompanion<TagRow> {
  final Value<String> id;
  final Value<String> name;
  final Value<String?> targetDate;
  final Value<bool> isPinned;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const TagsCompanion({
    this.id = const Value.absent(),
    this.name = const Value.absent(),
    this.targetDate = const Value.absent(),
    this.isPinned = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  TagsCompanion.insert({
    required String id,
    required String name,
    this.targetDate = const Value.absent(),
    this.isPinned = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       name = Value(name),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<TagRow> custom({
    Expression<String>? id,
    Expression<String>? name,
    Expression<String>? targetDate,
    Expression<bool>? isPinned,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (name != null) 'name': name,
      if (targetDate != null) 'target_date': targetDate,
      if (isPinned != null) 'is_pinned': isPinned,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  TagsCompanion copyWith({
    Value<String>? id,
    Value<String>? name,
    Value<String?>? targetDate,
    Value<bool>? isPinned,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return TagsCompanion(
      id: id ?? this.id,
      name: name ?? this.name,
      targetDate: targetDate ?? this.targetDate,
      isPinned: isPinned ?? this.isPinned,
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
    if (name.present) {
      map['name'] = Variable<String>(name.value);
    }
    if (targetDate.present) {
      map['target_date'] = Variable<String>(targetDate.value);
    }
    if (isPinned.present) {
      map['is_pinned'] = Variable<bool>(isPinned.value);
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
    return (StringBuffer('TagsCompanion(')
          ..write('id: $id, ')
          ..write('name: $name, ')
          ..write('targetDate: $targetDate, ')
          ..write('isPinned: $isPinned, ')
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
    sourceKind,
    sourceFileName,
    sourceFileHash,
    lastReadPage,
    outlineJson,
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
    if (data.containsKey('outline_json')) {
      context.handle(
        _outlineJsonMeta,
        outlineJson.isAcceptableOrUnknown(
          data['outline_json']!,
          _outlineJsonMeta,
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
      outlineJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}outline_json'],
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
  $MaterialsTable createAlias(String alias) {
    return $MaterialsTable(attachedDatabase, alias);
  }
}

class MaterialRow extends DataClass implements Insertable<MaterialRow> {
  final String id;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final String? outlineJson;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MaterialRow({
    required this.id,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    this.outlineJson,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['source_kind'] = Variable<String>(sourceKind);
    if (!nullToAbsent || sourceFileName != null) {
      map['source_file_name'] = Variable<String>(sourceFileName);
    }
    if (!nullToAbsent || sourceFileHash != null) {
      map['source_file_hash'] = Variable<String>(sourceFileHash);
    }
    map['last_read_page'] = Variable<int>(lastReadPage);
    if (!nullToAbsent || outlineJson != null) {
      map['outline_json'] = Variable<String>(outlineJson);
    }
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
      title: Value(title),
      sourceKind: Value(sourceKind),
      sourceFileName: sourceFileName == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceFileName),
      sourceFileHash: sourceFileHash == null && nullToAbsent
          ? const Value.absent()
          : Value(sourceFileHash),
      lastReadPage: Value(lastReadPage),
      outlineJson: outlineJson == null && nullToAbsent
          ? const Value.absent()
          : Value(outlineJson),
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
      title: serializer.fromJson<String>(json['title']),
      sourceKind: serializer.fromJson<String>(json['sourceKind']),
      sourceFileName: serializer.fromJson<String?>(json['sourceFileName']),
      sourceFileHash: serializer.fromJson<String?>(json['sourceFileHash']),
      lastReadPage: serializer.fromJson<int>(json['lastReadPage']),
      outlineJson: serializer.fromJson<String?>(json['outlineJson']),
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
      'sourceKind': serializer.toJson<String>(sourceKind),
      'sourceFileName': serializer.toJson<String?>(sourceFileName),
      'sourceFileHash': serializer.toJson<String?>(sourceFileHash),
      'lastReadPage': serializer.toJson<int>(lastReadPage),
      'outlineJson': serializer.toJson<String?>(outlineJson),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  MaterialRow copyWith({
    String? id,
    String? title,
    String? sourceKind,
    Value<String?> sourceFileName = const Value.absent(),
    Value<String?> sourceFileHash = const Value.absent(),
    int? lastReadPage,
    Value<String?> outlineJson = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MaterialRow(
    id: id ?? this.id,
    title: title ?? this.title,
    sourceKind: sourceKind ?? this.sourceKind,
    sourceFileName: sourceFileName.present
        ? sourceFileName.value
        : this.sourceFileName,
    sourceFileHash: sourceFileHash.present
        ? sourceFileHash.value
        : this.sourceFileHash,
    lastReadPage: lastReadPage ?? this.lastReadPage,
    outlineJson: outlineJson.present ? outlineJson.value : this.outlineJson,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  MaterialRow copyWithCompanion(MaterialsCompanion data) {
    return MaterialRow(
      id: data.id.present ? data.id.value : this.id,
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
      outlineJson: data.outlineJson.present
          ? data.outlineJson.value
          : this.outlineJson,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MaterialRow(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('sourceKind: $sourceKind, ')
          ..write('sourceFileName: $sourceFileName, ')
          ..write('sourceFileHash: $sourceFileHash, ')
          ..write('lastReadPage: $lastReadPage, ')
          ..write('outlineJson: $outlineJson, ')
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
    sourceKind,
    sourceFileName,
    sourceFileHash,
    lastReadPage,
    outlineJson,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MaterialRow &&
          other.id == this.id &&
          other.title == this.title &&
          other.sourceKind == this.sourceKind &&
          other.sourceFileName == this.sourceFileName &&
          other.sourceFileHash == this.sourceFileHash &&
          other.lastReadPage == this.lastReadPage &&
          other.outlineJson == this.outlineJson &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class MaterialsCompanion extends UpdateCompanion<MaterialRow> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> sourceKind;
  final Value<String?> sourceFileName;
  final Value<String?> sourceFileHash;
  final Value<int> lastReadPage;
  final Value<String?> outlineJson;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const MaterialsCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.sourceKind = const Value.absent(),
    this.sourceFileName = const Value.absent(),
    this.sourceFileHash = const Value.absent(),
    this.lastReadPage = const Value.absent(),
    this.outlineJson = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MaterialsCompanion.insert({
    required String id,
    required String title,
    required String sourceKind,
    this.sourceFileName = const Value.absent(),
    this.sourceFileHash = const Value.absent(),
    this.lastReadPage = const Value.absent(),
    this.outlineJson = const Value.absent(),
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
    Expression<String>? title,
    Expression<String>? sourceKind,
    Expression<String>? sourceFileName,
    Expression<String>? sourceFileHash,
    Expression<int>? lastReadPage,
    Expression<String>? outlineJson,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (sourceKind != null) 'source_kind': sourceKind,
      if (sourceFileName != null) 'source_file_name': sourceFileName,
      if (sourceFileHash != null) 'source_file_hash': sourceFileHash,
      if (lastReadPage != null) 'last_read_page': lastReadPage,
      if (outlineJson != null) 'outline_json': outlineJson,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MaterialsCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? sourceKind,
    Value<String?>? sourceFileName,
    Value<String?>? sourceFileHash,
    Value<int>? lastReadPage,
    Value<String?>? outlineJson,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return MaterialsCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      sourceKind: sourceKind ?? this.sourceKind,
      sourceFileName: sourceFileName ?? this.sourceFileName,
      sourceFileHash: sourceFileHash ?? this.sourceFileHash,
      lastReadPage: lastReadPage ?? this.lastReadPage,
      outlineJson: outlineJson ?? this.outlineJson,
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
    if (outlineJson.present) {
      map['outline_json'] = Variable<String>(outlineJson.value);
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
          ..write('title: $title, ')
          ..write('sourceKind: $sourceKind, ')
          ..write('sourceFileName: $sourceFileName, ')
          ..write('sourceFileHash: $sourceFileHash, ')
          ..write('lastReadPage: $lastReadPage, ')
          ..write('outlineJson: $outlineJson, ')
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
    imageHashesJson,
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
    if (data.containsKey('image_hashes_json')) {
      context.handle(
        _imageHashesJsonMeta,
        imageHashesJson.isAcceptableOrUnknown(
          data['image_hashes_json']!,
          _imageHashesJsonMeta,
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
      imageHashesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}image_hashes_json'],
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
  final String imageHashesJson;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MaterialPageRow({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.label,
    required this.content,
    required this.imageHashesJson,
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
    map['image_hashes_json'] = Variable<String>(imageHashesJson);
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
      imageHashesJson: Value(imageHashesJson),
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
      imageHashesJson: serializer.fromJson<String>(json['imageHashesJson']),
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
      'imageHashesJson': serializer.toJson<String>(imageHashesJson),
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
    String? imageHashesJson,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MaterialPageRow(
    id: id ?? this.id,
    materialId: materialId ?? this.materialId,
    pageNo: pageNo ?? this.pageNo,
    label: label ?? this.label,
    content: content ?? this.content,
    imageHashesJson: imageHashesJson ?? this.imageHashesJson,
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
      imageHashesJson: data.imageHashesJson.present
          ? data.imageHashesJson.value
          : this.imageHashesJson,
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
          ..write('imageHashesJson: $imageHashesJson, ')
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
    imageHashesJson,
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
          other.imageHashesJson == this.imageHashesJson &&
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
  final Value<String> imageHashesJson;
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
    this.imageHashesJson = const Value.absent(),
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
    this.imageHashesJson = const Value.absent(),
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
    Expression<String>? imageHashesJson,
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
      if (imageHashesJson != null) 'image_hashes_json': imageHashesJson,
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
    Value<String>? imageHashesJson,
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
      imageHashesJson: imageHashesJson ?? this.imageHashesJson,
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
    if (imageHashesJson.present) {
      map['image_hashes_json'] = Variable<String>(imageHashesJson.value);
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
          ..write('imageHashesJson: $imageHashesJson, ')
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
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('unmastered'),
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
    stem,
    imageHashesJson,
    referenceSolution,
    mastery,
    intervalDays,
    nextReviewAt,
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
    if (data.containsKey('interval_days')) {
      context.handle(
        _intervalDaysMeta,
        intervalDays.isAcceptableOrUnknown(
          data['interval_days']!,
          _intervalDaysMeta,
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
      intervalDays: attachedDatabase.typeMapping.read(
        DriftSqlType.int,
        data['${effectivePrefix}interval_days'],
      )!,
      nextReviewAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}next_review_at'],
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
  final String stem;
  final String imageHashesJson;
  final String referenceSolution;
  final String mastery;
  final int intervalDays;
  final String? nextReviewAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const QuestionRow({
    required this.id,
    required this.stem,
    required this.imageHashesJson,
    required this.referenceSolution,
    required this.mastery,
    required this.intervalDays,
    this.nextReviewAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['stem'] = Variable<String>(stem);
    map['image_hashes_json'] = Variable<String>(imageHashesJson);
    map['reference_solution'] = Variable<String>(referenceSolution);
    map['mastery'] = Variable<String>(mastery);
    map['interval_days'] = Variable<int>(intervalDays);
    if (!nullToAbsent || nextReviewAt != null) {
      map['next_review_at'] = Variable<String>(nextReviewAt);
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
      stem: Value(stem),
      imageHashesJson: Value(imageHashesJson),
      referenceSolution: Value(referenceSolution),
      mastery: Value(mastery),
      intervalDays: Value(intervalDays),
      nextReviewAt: nextReviewAt == null && nullToAbsent
          ? const Value.absent()
          : Value(nextReviewAt),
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
      stem: serializer.fromJson<String>(json['stem']),
      imageHashesJson: serializer.fromJson<String>(json['imageHashesJson']),
      referenceSolution: serializer.fromJson<String>(json['referenceSolution']),
      mastery: serializer.fromJson<String>(json['mastery']),
      intervalDays: serializer.fromJson<int>(json['intervalDays']),
      nextReviewAt: serializer.fromJson<String?>(json['nextReviewAt']),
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
      'stem': serializer.toJson<String>(stem),
      'imageHashesJson': serializer.toJson<String>(imageHashesJson),
      'referenceSolution': serializer.toJson<String>(referenceSolution),
      'mastery': serializer.toJson<String>(mastery),
      'intervalDays': serializer.toJson<int>(intervalDays),
      'nextReviewAt': serializer.toJson<String?>(nextReviewAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  QuestionRow copyWith({
    String? id,
    String? stem,
    String? imageHashesJson,
    String? referenceSolution,
    String? mastery,
    int? intervalDays,
    Value<String?> nextReviewAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => QuestionRow(
    id: id ?? this.id,
    stem: stem ?? this.stem,
    imageHashesJson: imageHashesJson ?? this.imageHashesJson,
    referenceSolution: referenceSolution ?? this.referenceSolution,
    mastery: mastery ?? this.mastery,
    intervalDays: intervalDays ?? this.intervalDays,
    nextReviewAt: nextReviewAt.present ? nextReviewAt.value : this.nextReviewAt,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  QuestionRow copyWithCompanion(QuestionsCompanion data) {
    return QuestionRow(
      id: data.id.present ? data.id.value : this.id,
      stem: data.stem.present ? data.stem.value : this.stem,
      imageHashesJson: data.imageHashesJson.present
          ? data.imageHashesJson.value
          : this.imageHashesJson,
      referenceSolution: data.referenceSolution.present
          ? data.referenceSolution.value
          : this.referenceSolution,
      mastery: data.mastery.present ? data.mastery.value : this.mastery,
      intervalDays: data.intervalDays.present
          ? data.intervalDays.value
          : this.intervalDays,
      nextReviewAt: data.nextReviewAt.present
          ? data.nextReviewAt.value
          : this.nextReviewAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('QuestionRow(')
          ..write('id: $id, ')
          ..write('stem: $stem, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('referenceSolution: $referenceSolution, ')
          ..write('mastery: $mastery, ')
          ..write('intervalDays: $intervalDays, ')
          ..write('nextReviewAt: $nextReviewAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    stem,
    imageHashesJson,
    referenceSolution,
    mastery,
    intervalDays,
    nextReviewAt,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is QuestionRow &&
          other.id == this.id &&
          other.stem == this.stem &&
          other.imageHashesJson == this.imageHashesJson &&
          other.referenceSolution == this.referenceSolution &&
          other.mastery == this.mastery &&
          other.intervalDays == this.intervalDays &&
          other.nextReviewAt == this.nextReviewAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class QuestionsCompanion extends UpdateCompanion<QuestionRow> {
  final Value<String> id;
  final Value<String> stem;
  final Value<String> imageHashesJson;
  final Value<String> referenceSolution;
  final Value<String> mastery;
  final Value<int> intervalDays;
  final Value<String?> nextReviewAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const QuestionsCompanion({
    this.id = const Value.absent(),
    this.stem = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.referenceSolution = const Value.absent(),
    this.mastery = const Value.absent(),
    this.intervalDays = const Value.absent(),
    this.nextReviewAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  QuestionsCompanion.insert({
    required String id,
    this.stem = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.referenceSolution = const Value.absent(),
    this.mastery = const Value.absent(),
    this.intervalDays = const Value.absent(),
    this.nextReviewAt = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<QuestionRow> custom({
    Expression<String>? id,
    Expression<String>? stem,
    Expression<String>? imageHashesJson,
    Expression<String>? referenceSolution,
    Expression<String>? mastery,
    Expression<int>? intervalDays,
    Expression<String>? nextReviewAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (stem != null) 'stem': stem,
      if (imageHashesJson != null) 'image_hashes_json': imageHashesJson,
      if (referenceSolution != null) 'reference_solution': referenceSolution,
      if (mastery != null) 'mastery': mastery,
      if (intervalDays != null) 'interval_days': intervalDays,
      if (nextReviewAt != null) 'next_review_at': nextReviewAt,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  QuestionsCompanion copyWith({
    Value<String>? id,
    Value<String>? stem,
    Value<String>? imageHashesJson,
    Value<String>? referenceSolution,
    Value<String>? mastery,
    Value<int>? intervalDays,
    Value<String?>? nextReviewAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return QuestionsCompanion(
      id: id ?? this.id,
      stem: stem ?? this.stem,
      imageHashesJson: imageHashesJson ?? this.imageHashesJson,
      referenceSolution: referenceSolution ?? this.referenceSolution,
      mastery: mastery ?? this.mastery,
      intervalDays: intervalDays ?? this.intervalDays,
      nextReviewAt: nextReviewAt ?? this.nextReviewAt,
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
    if (intervalDays.present) {
      map['interval_days'] = Variable<int>(intervalDays.value);
    }
    if (nextReviewAt.present) {
      map['next_review_at'] = Variable<String>(nextReviewAt.value);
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
          ..write('stem: $stem, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('referenceSolution: $referenceSolution, ')
          ..write('mastery: $mastery, ')
          ..write('intervalDays: $intervalDays, ')
          ..write('nextReviewAt: $nextReviewAt, ')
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
  static const VerificationMeta _gradingJsonMeta = const VerificationMeta(
    'gradingJson',
  );
  @override
  late final GeneratedColumn<String> gradingJson = GeneratedColumn<String>(
    'grading_json',
    aliasedName,
    true,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
  );
  static const VerificationMeta _approachMeta = const VerificationMeta(
    'approach',
  );
  @override
  late final GeneratedColumn<String> approach = GeneratedColumn<String>(
    'approach',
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
  static const VerificationMeta _usedHintMeta = const VerificationMeta(
    'usedHint',
  );
  @override
  late final GeneratedColumn<bool> usedHint = GeneratedColumn<bool>(
    'used_hint',
    aliasedName,
    false,
    type: DriftSqlType.bool,
    requiredDuringInsert: false,
    defaultConstraints: GeneratedColumn.constraintIsAlways(
      'CHECK ("used_hint" IN (0, 1))',
    ),
    defaultValue: const Constant(false),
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
    answerText,
    imageHashesJson,
    gradingJson,
    approach,
    isCorrect,
    usedHint,
    feedback,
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
    if (data.containsKey('answer_text')) {
      context.handle(
        _answerTextMeta,
        answerText.isAcceptableOrUnknown(data['answer_text']!, _answerTextMeta),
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
    if (data.containsKey('grading_json')) {
      context.handle(
        _gradingJsonMeta,
        gradingJson.isAcceptableOrUnknown(
          data['grading_json']!,
          _gradingJsonMeta,
        ),
      );
    }
    if (data.containsKey('approach')) {
      context.handle(
        _approachMeta,
        approach.isAcceptableOrUnknown(data['approach']!, _approachMeta),
      );
    }
    if (data.containsKey('is_correct')) {
      context.handle(
        _isCorrectMeta,
        isCorrect.isAcceptableOrUnknown(data['is_correct']!, _isCorrectMeta),
      );
    }
    if (data.containsKey('used_hint')) {
      context.handle(
        _usedHintMeta,
        usedHint.isAcceptableOrUnknown(data['used_hint']!, _usedHintMeta),
      );
    }
    if (data.containsKey('feedback')) {
      context.handle(
        _feedbackMeta,
        feedback.isAcceptableOrUnknown(data['feedback']!, _feedbackMeta),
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
      answerText: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}answer_text'],
      )!,
      imageHashesJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}image_hashes_json'],
      )!,
      gradingJson: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}grading_json'],
      ),
      approach: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}approach'],
      )!,
      isCorrect: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}is_correct'],
      ),
      usedHint: attachedDatabase.typeMapping.read(
        DriftSqlType.bool,
        data['${effectivePrefix}used_hint'],
      )!,
      feedback: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}feedback'],
      )!,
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
  final String answerText;
  final String imageHashesJson;
  final String? gradingJson;
  final String approach;
  final bool? isCorrect;
  final bool usedHint;
  final String feedback;
  final String? submittedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const AttemptRow({
    required this.id,
    required this.questionId,
    required this.answerText,
    required this.imageHashesJson,
    this.gradingJson,
    required this.approach,
    this.isCorrect,
    required this.usedHint,
    required this.feedback,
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
    map['answer_text'] = Variable<String>(answerText);
    map['image_hashes_json'] = Variable<String>(imageHashesJson);
    if (!nullToAbsent || gradingJson != null) {
      map['grading_json'] = Variable<String>(gradingJson);
    }
    map['approach'] = Variable<String>(approach);
    if (!nullToAbsent || isCorrect != null) {
      map['is_correct'] = Variable<bool>(isCorrect);
    }
    map['used_hint'] = Variable<bool>(usedHint);
    map['feedback'] = Variable<String>(feedback);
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
      answerText: Value(answerText),
      imageHashesJson: Value(imageHashesJson),
      gradingJson: gradingJson == null && nullToAbsent
          ? const Value.absent()
          : Value(gradingJson),
      approach: Value(approach),
      isCorrect: isCorrect == null && nullToAbsent
          ? const Value.absent()
          : Value(isCorrect),
      usedHint: Value(usedHint),
      feedback: Value(feedback),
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
      answerText: serializer.fromJson<String>(json['answerText']),
      imageHashesJson: serializer.fromJson<String>(json['imageHashesJson']),
      gradingJson: serializer.fromJson<String?>(json['gradingJson']),
      approach: serializer.fromJson<String>(json['approach']),
      isCorrect: serializer.fromJson<bool?>(json['isCorrect']),
      usedHint: serializer.fromJson<bool>(json['usedHint']),
      feedback: serializer.fromJson<String>(json['feedback']),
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
      'answerText': serializer.toJson<String>(answerText),
      'imageHashesJson': serializer.toJson<String>(imageHashesJson),
      'gradingJson': serializer.toJson<String?>(gradingJson),
      'approach': serializer.toJson<String>(approach),
      'isCorrect': serializer.toJson<bool?>(isCorrect),
      'usedHint': serializer.toJson<bool>(usedHint),
      'feedback': serializer.toJson<String>(feedback),
      'submittedAt': serializer.toJson<String?>(submittedAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  AttemptRow copyWith({
    String? id,
    String? questionId,
    String? answerText,
    String? imageHashesJson,
    Value<String?> gradingJson = const Value.absent(),
    String? approach,
    Value<bool?> isCorrect = const Value.absent(),
    bool? usedHint,
    String? feedback,
    Value<String?> submittedAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => AttemptRow(
    id: id ?? this.id,
    questionId: questionId ?? this.questionId,
    answerText: answerText ?? this.answerText,
    imageHashesJson: imageHashesJson ?? this.imageHashesJson,
    gradingJson: gradingJson.present ? gradingJson.value : this.gradingJson,
    approach: approach ?? this.approach,
    isCorrect: isCorrect.present ? isCorrect.value : this.isCorrect,
    usedHint: usedHint ?? this.usedHint,
    feedback: feedback ?? this.feedback,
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
      answerText: data.answerText.present
          ? data.answerText.value
          : this.answerText,
      imageHashesJson: data.imageHashesJson.present
          ? data.imageHashesJson.value
          : this.imageHashesJson,
      gradingJson: data.gradingJson.present
          ? data.gradingJson.value
          : this.gradingJson,
      approach: data.approach.present ? data.approach.value : this.approach,
      isCorrect: data.isCorrect.present ? data.isCorrect.value : this.isCorrect,
      usedHint: data.usedHint.present ? data.usedHint.value : this.usedHint,
      feedback: data.feedback.present ? data.feedback.value : this.feedback,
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
          ..write('answerText: $answerText, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('gradingJson: $gradingJson, ')
          ..write('approach: $approach, ')
          ..write('isCorrect: $isCorrect, ')
          ..write('usedHint: $usedHint, ')
          ..write('feedback: $feedback, ')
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
    answerText,
    imageHashesJson,
    gradingJson,
    approach,
    isCorrect,
    usedHint,
    feedback,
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
          other.answerText == this.answerText &&
          other.imageHashesJson == this.imageHashesJson &&
          other.gradingJson == this.gradingJson &&
          other.approach == this.approach &&
          other.isCorrect == this.isCorrect &&
          other.usedHint == this.usedHint &&
          other.feedback == this.feedback &&
          other.submittedAt == this.submittedAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class AttemptsCompanion extends UpdateCompanion<AttemptRow> {
  final Value<String> id;
  final Value<String> questionId;
  final Value<String> answerText;
  final Value<String> imageHashesJson;
  final Value<String?> gradingJson;
  final Value<String> approach;
  final Value<bool?> isCorrect;
  final Value<bool> usedHint;
  final Value<String> feedback;
  final Value<String?> submittedAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const AttemptsCompanion({
    this.id = const Value.absent(),
    this.questionId = const Value.absent(),
    this.answerText = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.gradingJson = const Value.absent(),
    this.approach = const Value.absent(),
    this.isCorrect = const Value.absent(),
    this.usedHint = const Value.absent(),
    this.feedback = const Value.absent(),
    this.submittedAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  AttemptsCompanion.insert({
    required String id,
    required String questionId,
    this.answerText = const Value.absent(),
    this.imageHashesJson = const Value.absent(),
    this.gradingJson = const Value.absent(),
    this.approach = const Value.absent(),
    this.isCorrect = const Value.absent(),
    this.usedHint = const Value.absent(),
    this.feedback = const Value.absent(),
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
    Expression<String>? answerText,
    Expression<String>? imageHashesJson,
    Expression<String>? gradingJson,
    Expression<String>? approach,
    Expression<bool>? isCorrect,
    Expression<bool>? usedHint,
    Expression<String>? feedback,
    Expression<String>? submittedAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (questionId != null) 'question_id': questionId,
      if (answerText != null) 'answer_text': answerText,
      if (imageHashesJson != null) 'image_hashes_json': imageHashesJson,
      if (gradingJson != null) 'grading_json': gradingJson,
      if (approach != null) 'approach': approach,
      if (isCorrect != null) 'is_correct': isCorrect,
      if (usedHint != null) 'used_hint': usedHint,
      if (feedback != null) 'feedback': feedback,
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
    Value<String>? answerText,
    Value<String>? imageHashesJson,
    Value<String?>? gradingJson,
    Value<String>? approach,
    Value<bool?>? isCorrect,
    Value<bool>? usedHint,
    Value<String>? feedback,
    Value<String?>? submittedAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return AttemptsCompanion(
      id: id ?? this.id,
      questionId: questionId ?? this.questionId,
      answerText: answerText ?? this.answerText,
      imageHashesJson: imageHashesJson ?? this.imageHashesJson,
      gradingJson: gradingJson ?? this.gradingJson,
      approach: approach ?? this.approach,
      isCorrect: isCorrect ?? this.isCorrect,
      usedHint: usedHint ?? this.usedHint,
      feedback: feedback ?? this.feedback,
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
    if (answerText.present) {
      map['answer_text'] = Variable<String>(answerText.value);
    }
    if (imageHashesJson.present) {
      map['image_hashes_json'] = Variable<String>(imageHashesJson.value);
    }
    if (gradingJson.present) {
      map['grading_json'] = Variable<String>(gradingJson.value);
    }
    if (approach.present) {
      map['approach'] = Variable<String>(approach.value);
    }
    if (isCorrect.present) {
      map['is_correct'] = Variable<bool>(isCorrect.value);
    }
    if (usedHint.present) {
      map['used_hint'] = Variable<bool>(usedHint.value);
    }
    if (feedback.present) {
      map['feedback'] = Variable<String>(feedback.value);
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
          ..write('answerText: $answerText, ')
          ..write('imageHashesJson: $imageHashesJson, ')
          ..write('gradingJson: $gradingJson, ')
          ..write('approach: $approach, ')
          ..write('isCorrect: $isCorrect, ')
          ..write('usedHint: $usedHint, ')
          ..write('feedback: $feedback, ')
          ..write('submittedAt: $submittedAt, ')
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
      'REFERENCES attempt (id) ON DELETE CASCADE',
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
    attemptId,
    title,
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
    if (data.containsKey('attempt_id')) {
      context.handle(
        _attemptIdMeta,
        attemptId.isAcceptableOrUnknown(data['attempt_id']!, _attemptIdMeta),
      );
    }
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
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
      attemptId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}attempt_id'],
      ),
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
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
  $ConversationsTable createAlias(String alias) {
    return $ConversationsTable(attachedDatabase, alias);
  }
}

class ConversationRow extends DataClass implements Insertable<ConversationRow> {
  final String id;
  final String? attemptId;
  final String title;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const ConversationRow({
    required this.id,
    this.attemptId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    if (!nullToAbsent || attemptId != null) {
      map['attempt_id'] = Variable<String>(attemptId);
    }
    map['title'] = Variable<String>(title);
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
      attemptId: attemptId == null && nullToAbsent
          ? const Value.absent()
          : Value(attemptId),
      title: Value(title),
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
      attemptId: serializer.fromJson<String?>(json['attemptId']),
      title: serializer.fromJson<String>(json['title']),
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
      'attemptId': serializer.toJson<String?>(attemptId),
      'title': serializer.toJson<String>(title),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  ConversationRow copyWith({
    String? id,
    Value<String?> attemptId = const Value.absent(),
    String? title,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => ConversationRow(
    id: id ?? this.id,
    attemptId: attemptId.present ? attemptId.value : this.attemptId,
    title: title ?? this.title,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  ConversationRow copyWithCompanion(ConversationsCompanion data) {
    return ConversationRow(
      id: data.id.present ? data.id.value : this.id,
      attemptId: data.attemptId.present ? data.attemptId.value : this.attemptId,
      title: data.title.present ? data.title.value : this.title,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('ConversationRow(')
          ..write('id: $id, ')
          ..write('attemptId: $attemptId, ')
          ..write('title: $title, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, attemptId, title, createdAt, updatedAt, deletedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is ConversationRow &&
          other.id == this.id &&
          other.attemptId == this.attemptId &&
          other.title == this.title &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class ConversationsCompanion extends UpdateCompanion<ConversationRow> {
  final Value<String> id;
  final Value<String?> attemptId;
  final Value<String> title;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const ConversationsCompanion({
    this.id = const Value.absent(),
    this.attemptId = const Value.absent(),
    this.title = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  ConversationsCompanion.insert({
    required String id,
    this.attemptId = const Value.absent(),
    this.title = const Value.absent(),
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<ConversationRow> custom({
    Expression<String>? id,
    Expression<String>? attemptId,
    Expression<String>? title,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (attemptId != null) 'attempt_id': attemptId,
      if (title != null) 'title': title,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  ConversationsCompanion copyWith({
    Value<String>? id,
    Value<String?>? attemptId,
    Value<String>? title,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return ConversationsCompanion(
      id: id ?? this.id,
      attemptId: attemptId ?? this.attemptId,
      title: title ?? this.title,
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
    if (attemptId.present) {
      map['attempt_id'] = Variable<String>(attemptId.value);
    }
    if (title.present) {
      map['title'] = Variable<String>(title.value);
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
          ..write('attemptId: $attemptId, ')
          ..write('title: $title, ')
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
  static const VerificationMeta _roleMeta = const VerificationMeta('role');
  @override
  late final GeneratedColumn<String> role = GeneratedColumn<String>(
    'role',
    aliasedName,
    false,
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
  static const VerificationMeta _titleMeta = const VerificationMeta('title');
  @override
  late final GeneratedColumn<String> title = GeneratedColumn<String>(
    'title',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _statusMeta = const VerificationMeta('status');
  @override
  late final GeneratedColumn<String> status = GeneratedColumn<String>(
    'status',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: false,
    defaultValue: const Constant('todo'),
  );
  static const VerificationMeta _startAtMeta = const VerificationMeta(
    'startAt',
  );
  @override
  late final GeneratedColumn<String> startAt = GeneratedColumn<String>(
    'start_at',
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
    status,
    startAt,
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
    if (data.containsKey('title')) {
      context.handle(
        _titleMeta,
        title.isAcceptableOrUnknown(data['title']!, _titleMeta),
      );
    } else if (isInserting) {
      context.missing(_titleMeta);
    }
    if (data.containsKey('status')) {
      context.handle(
        _statusMeta,
        status.isAcceptableOrUnknown(data['status']!, _statusMeta),
      );
    }
    if (data.containsKey('start_at')) {
      context.handle(
        _startAtMeta,
        startAt.isAcceptableOrUnknown(data['start_at']!, _startAtMeta),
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
      title: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}title'],
      )!,
      status: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}status'],
      )!,
      startAt: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}start_at'],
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
  final String title;
  final String status;
  final String? startAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const PlanItemRow({
    required this.id,
    required this.title,
    required this.status,
    this.startAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['title'] = Variable<String>(title);
    map['status'] = Variable<String>(status);
    if (!nullToAbsent || startAt != null) {
      map['start_at'] = Variable<String>(startAt);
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
      title: Value(title),
      status: Value(status),
      startAt: startAt == null && nullToAbsent
          ? const Value.absent()
          : Value(startAt),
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
      title: serializer.fromJson<String>(json['title']),
      status: serializer.fromJson<String>(json['status']),
      startAt: serializer.fromJson<String?>(json['startAt']),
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
      'status': serializer.toJson<String>(status),
      'startAt': serializer.toJson<String?>(startAt),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  PlanItemRow copyWith({
    String? id,
    String? title,
    String? status,
    Value<String?> startAt = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => PlanItemRow(
    id: id ?? this.id,
    title: title ?? this.title,
    status: status ?? this.status,
    startAt: startAt.present ? startAt.value : this.startAt,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  PlanItemRow copyWithCompanion(PlanItemsCompanion data) {
    return PlanItemRow(
      id: data.id.present ? data.id.value : this.id,
      title: data.title.present ? data.title.value : this.title,
      status: data.status.present ? data.status.value : this.status,
      startAt: data.startAt.present ? data.startAt.value : this.startAt,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('PlanItemRow(')
          ..write('id: $id, ')
          ..write('title: $title, ')
          ..write('status: $status, ')
          ..write('startAt: $startAt, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode =>
      Object.hash(id, title, status, startAt, createdAt, updatedAt, deletedAt);
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is PlanItemRow &&
          other.id == this.id &&
          other.title == this.title &&
          other.status == this.status &&
          other.startAt == this.startAt &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class PlanItemsCompanion extends UpdateCompanion<PlanItemRow> {
  final Value<String> id;
  final Value<String> title;
  final Value<String> status;
  final Value<String?> startAt;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const PlanItemsCompanion({
    this.id = const Value.absent(),
    this.title = const Value.absent(),
    this.status = const Value.absent(),
    this.startAt = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  PlanItemsCompanion.insert({
    required String id,
    required String title,
    this.status = const Value.absent(),
    this.startAt = const Value.absent(),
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
    Expression<String>? title,
    Expression<String>? status,
    Expression<String>? startAt,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (title != null) 'title': title,
      if (status != null) 'status': status,
      if (startAt != null) 'start_at': startAt,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  PlanItemsCompanion copyWith({
    Value<String>? id,
    Value<String>? title,
    Value<String>? status,
    Value<String?>? startAt,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return PlanItemsCompanion(
      id: id ?? this.id,
      title: title ?? this.title,
      status: status ?? this.status,
      startAt: startAt ?? this.startAt,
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
    if (status.present) {
      map['status'] = Variable<String>(status.value);
    }
    if (startAt.present) {
      map['start_at'] = Variable<String>(startAt.value);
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
          ..write('title: $title, ')
          ..write('status: $status, ')
          ..write('startAt: $startAt, ')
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
    content,
    isPinned,
    validUntil,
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
  final String content;
  final bool isPinned;
  final String? validUntil;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const MemoryRow({
    required this.id,
    required this.content,
    required this.isPinned,
    this.validUntil,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['content'] = Variable<String>(content);
    map['is_pinned'] = Variable<bool>(isPinned);
    if (!nullToAbsent || validUntil != null) {
      map['valid_until'] = Variable<String>(validUntil);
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
      content: Value(content),
      isPinned: Value(isPinned),
      validUntil: validUntil == null && nullToAbsent
          ? const Value.absent()
          : Value(validUntil),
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
      content: serializer.fromJson<String>(json['content']),
      isPinned: serializer.fromJson<bool>(json['isPinned']),
      validUntil: serializer.fromJson<String?>(json['validUntil']),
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
      'content': serializer.toJson<String>(content),
      'isPinned': serializer.toJson<bool>(isPinned),
      'validUntil': serializer.toJson<String?>(validUntil),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  MemoryRow copyWith({
    String? id,
    String? content,
    bool? isPinned,
    Value<String?> validUntil = const Value.absent(),
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => MemoryRow(
    id: id ?? this.id,
    content: content ?? this.content,
    isPinned: isPinned ?? this.isPinned,
    validUntil: validUntil.present ? validUntil.value : this.validUntil,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  MemoryRow copyWithCompanion(MemoriesCompanion data) {
    return MemoryRow(
      id: data.id.present ? data.id.value : this.id,
      content: data.content.present ? data.content.value : this.content,
      isPinned: data.isPinned.present ? data.isPinned.value : this.isPinned,
      validUntil: data.validUntil.present
          ? data.validUntil.value
          : this.validUntil,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('MemoryRow(')
          ..write('id: $id, ')
          ..write('content: $content, ')
          ..write('isPinned: $isPinned, ')
          ..write('validUntil: $validUntil, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    content,
    isPinned,
    validUntil,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is MemoryRow &&
          other.id == this.id &&
          other.content == this.content &&
          other.isPinned == this.isPinned &&
          other.validUntil == this.validUntil &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class MemoriesCompanion extends UpdateCompanion<MemoryRow> {
  final Value<String> id;
  final Value<String> content;
  final Value<bool> isPinned;
  final Value<String?> validUntil;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const MemoriesCompanion({
    this.id = const Value.absent(),
    this.content = const Value.absent(),
    this.isPinned = const Value.absent(),
    this.validUntil = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  MemoriesCompanion.insert({
    required String id,
    required String content,
    this.isPinned = const Value.absent(),
    this.validUntil = const Value.absent(),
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
    Expression<String>? content,
    Expression<bool>? isPinned,
    Expression<String>? validUntil,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (content != null) 'content': content,
      if (isPinned != null) 'is_pinned': isPinned,
      if (validUntil != null) 'valid_until': validUntil,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  MemoriesCompanion copyWith({
    Value<String>? id,
    Value<String>? content,
    Value<bool>? isPinned,
    Value<String?>? validUntil,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return MemoriesCompanion(
      id: id ?? this.id,
      content: content ?? this.content,
      isPinned: isPinned ?? this.isPinned,
      validUntil: validUntil ?? this.validUntil,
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
    if (content.present) {
      map['content'] = Variable<String>(content.value);
    }
    if (isPinned.present) {
      map['is_pinned'] = Variable<bool>(isPinned.value);
    }
    if (validUntil.present) {
      map['valid_until'] = Variable<String>(validUntil.value);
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
          ..write('content: $content, ')
          ..write('isPinned: $isPinned, ')
          ..write('validUntil: $validUntil, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

class $LinksTable extends Links with TableInfo<$LinksTable, LinkRow> {
  @override
  final GeneratedDatabase attachedDatabase;
  final String? _alias;
  $LinksTable(this.attachedDatabase, [this._alias]);
  static const VerificationMeta _idMeta = const VerificationMeta('id');
  @override
  late final GeneratedColumn<String> id = GeneratedColumn<String>(
    'id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _kindMeta = const VerificationMeta('kind');
  @override
  late final GeneratedColumn<String> kind = GeneratedColumn<String>(
    'kind',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceTableMeta = const VerificationMeta(
    'sourceTable',
  );
  @override
  late final GeneratedColumn<String> sourceTable = GeneratedColumn<String>(
    'source_table',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _sourceIdMeta = const VerificationMeta(
    'sourceId',
  );
  @override
  late final GeneratedColumn<String> sourceId = GeneratedColumn<String>(
    'source_id',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _targetTableMeta = const VerificationMeta(
    'targetTable',
  );
  @override
  late final GeneratedColumn<String> targetTable = GeneratedColumn<String>(
    'target_table',
    aliasedName,
    false,
    type: DriftSqlType.string,
    requiredDuringInsert: true,
  );
  static const VerificationMeta _targetIdMeta = const VerificationMeta(
    'targetId',
  );
  @override
  late final GeneratedColumn<String> targetId = GeneratedColumn<String>(
    'target_id',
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
    kind,
    sourceTable,
    sourceId,
    targetTable,
    targetId,
    createdAt,
    updatedAt,
    deletedAt,
  ];
  @override
  String get aliasedName => _alias ?? actualTableName;
  @override
  String get actualTableName => $name;
  static const String $name = 'link';
  @override
  VerificationContext validateIntegrity(
    Insertable<LinkRow> instance, {
    bool isInserting = false,
  }) {
    final context = VerificationContext();
    final data = instance.toColumns(true);
    if (data.containsKey('id')) {
      context.handle(_idMeta, id.isAcceptableOrUnknown(data['id']!, _idMeta));
    } else if (isInserting) {
      context.missing(_idMeta);
    }
    if (data.containsKey('kind')) {
      context.handle(
        _kindMeta,
        kind.isAcceptableOrUnknown(data['kind']!, _kindMeta),
      );
    } else if (isInserting) {
      context.missing(_kindMeta);
    }
    if (data.containsKey('source_table')) {
      context.handle(
        _sourceTableMeta,
        sourceTable.isAcceptableOrUnknown(
          data['source_table']!,
          _sourceTableMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_sourceTableMeta);
    }
    if (data.containsKey('source_id')) {
      context.handle(
        _sourceIdMeta,
        sourceId.isAcceptableOrUnknown(data['source_id']!, _sourceIdMeta),
      );
    } else if (isInserting) {
      context.missing(_sourceIdMeta);
    }
    if (data.containsKey('target_table')) {
      context.handle(
        _targetTableMeta,
        targetTable.isAcceptableOrUnknown(
          data['target_table']!,
          _targetTableMeta,
        ),
      );
    } else if (isInserting) {
      context.missing(_targetTableMeta);
    }
    if (data.containsKey('target_id')) {
      context.handle(
        _targetIdMeta,
        targetId.isAcceptableOrUnknown(data['target_id']!, _targetIdMeta),
      );
    } else if (isInserting) {
      context.missing(_targetIdMeta);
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
  LinkRow map(Map<String, dynamic> data, {String? tablePrefix}) {
    final effectivePrefix = tablePrefix != null ? '$tablePrefix.' : '';
    return LinkRow(
      id: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}id'],
      )!,
      kind: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}kind'],
      )!,
      sourceTable: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_table'],
      )!,
      sourceId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}source_id'],
      )!,
      targetTable: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}target_table'],
      )!,
      targetId: attachedDatabase.typeMapping.read(
        DriftSqlType.string,
        data['${effectivePrefix}target_id'],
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
  $LinksTable createAlias(String alias) {
    return $LinksTable(attachedDatabase, alias);
  }
}

class LinkRow extends DataClass implements Insertable<LinkRow> {
  final String id;
  final String kind;
  final String sourceTable;
  final String sourceId;
  final String targetTable;
  final String targetId;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  const LinkRow({
    required this.id,
    required this.kind,
    required this.sourceTable,
    required this.sourceId,
    required this.targetTable,
    required this.targetId,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
  });
  @override
  Map<String, Expression> toColumns(bool nullToAbsent) {
    final map = <String, Expression>{};
    map['id'] = Variable<String>(id);
    map['kind'] = Variable<String>(kind);
    map['source_table'] = Variable<String>(sourceTable);
    map['source_id'] = Variable<String>(sourceId);
    map['target_table'] = Variable<String>(targetTable);
    map['target_id'] = Variable<String>(targetId);
    map['created_at'] = Variable<String>(createdAt);
    map['updated_at'] = Variable<String>(updatedAt);
    if (!nullToAbsent || deletedAt != null) {
      map['deleted_at'] = Variable<String>(deletedAt);
    }
    return map;
  }

  LinksCompanion toCompanion(bool nullToAbsent) {
    return LinksCompanion(
      id: Value(id),
      kind: Value(kind),
      sourceTable: Value(sourceTable),
      sourceId: Value(sourceId),
      targetTable: Value(targetTable),
      targetId: Value(targetId),
      createdAt: Value(createdAt),
      updatedAt: Value(updatedAt),
      deletedAt: deletedAt == null && nullToAbsent
          ? const Value.absent()
          : Value(deletedAt),
    );
  }

  factory LinkRow.fromJson(
    Map<String, dynamic> json, {
    ValueSerializer? serializer,
  }) {
    serializer ??= driftRuntimeOptions.defaultSerializer;
    return LinkRow(
      id: serializer.fromJson<String>(json['id']),
      kind: serializer.fromJson<String>(json['kind']),
      sourceTable: serializer.fromJson<String>(json['sourceTable']),
      sourceId: serializer.fromJson<String>(json['sourceId']),
      targetTable: serializer.fromJson<String>(json['targetTable']),
      targetId: serializer.fromJson<String>(json['targetId']),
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
      'kind': serializer.toJson<String>(kind),
      'sourceTable': serializer.toJson<String>(sourceTable),
      'sourceId': serializer.toJson<String>(sourceId),
      'targetTable': serializer.toJson<String>(targetTable),
      'targetId': serializer.toJson<String>(targetId),
      'createdAt': serializer.toJson<String>(createdAt),
      'updatedAt': serializer.toJson<String>(updatedAt),
      'deletedAt': serializer.toJson<String?>(deletedAt),
    };
  }

  LinkRow copyWith({
    String? id,
    String? kind,
    String? sourceTable,
    String? sourceId,
    String? targetTable,
    String? targetId,
    String? createdAt,
    String? updatedAt,
    Value<String?> deletedAt = const Value.absent(),
  }) => LinkRow(
    id: id ?? this.id,
    kind: kind ?? this.kind,
    sourceTable: sourceTable ?? this.sourceTable,
    sourceId: sourceId ?? this.sourceId,
    targetTable: targetTable ?? this.targetTable,
    targetId: targetId ?? this.targetId,
    createdAt: createdAt ?? this.createdAt,
    updatedAt: updatedAt ?? this.updatedAt,
    deletedAt: deletedAt.present ? deletedAt.value : this.deletedAt,
  );
  LinkRow copyWithCompanion(LinksCompanion data) {
    return LinkRow(
      id: data.id.present ? data.id.value : this.id,
      kind: data.kind.present ? data.kind.value : this.kind,
      sourceTable: data.sourceTable.present
          ? data.sourceTable.value
          : this.sourceTable,
      sourceId: data.sourceId.present ? data.sourceId.value : this.sourceId,
      targetTable: data.targetTable.present
          ? data.targetTable.value
          : this.targetTable,
      targetId: data.targetId.present ? data.targetId.value : this.targetId,
      createdAt: data.createdAt.present ? data.createdAt.value : this.createdAt,
      updatedAt: data.updatedAt.present ? data.updatedAt.value : this.updatedAt,
      deletedAt: data.deletedAt.present ? data.deletedAt.value : this.deletedAt,
    );
  }

  @override
  String toString() {
    return (StringBuffer('LinkRow(')
          ..write('id: $id, ')
          ..write('kind: $kind, ')
          ..write('sourceTable: $sourceTable, ')
          ..write('sourceId: $sourceId, ')
          ..write('targetTable: $targetTable, ')
          ..write('targetId: $targetId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt')
          ..write(')'))
        .toString();
  }

  @override
  int get hashCode => Object.hash(
    id,
    kind,
    sourceTable,
    sourceId,
    targetTable,
    targetId,
    createdAt,
    updatedAt,
    deletedAt,
  );
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (other is LinkRow &&
          other.id == this.id &&
          other.kind == this.kind &&
          other.sourceTable == this.sourceTable &&
          other.sourceId == this.sourceId &&
          other.targetTable == this.targetTable &&
          other.targetId == this.targetId &&
          other.createdAt == this.createdAt &&
          other.updatedAt == this.updatedAt &&
          other.deletedAt == this.deletedAt);
}

class LinksCompanion extends UpdateCompanion<LinkRow> {
  final Value<String> id;
  final Value<String> kind;
  final Value<String> sourceTable;
  final Value<String> sourceId;
  final Value<String> targetTable;
  final Value<String> targetId;
  final Value<String> createdAt;
  final Value<String> updatedAt;
  final Value<String?> deletedAt;
  final Value<int> rowid;
  const LinksCompanion({
    this.id = const Value.absent(),
    this.kind = const Value.absent(),
    this.sourceTable = const Value.absent(),
    this.sourceId = const Value.absent(),
    this.targetTable = const Value.absent(),
    this.targetId = const Value.absent(),
    this.createdAt = const Value.absent(),
    this.updatedAt = const Value.absent(),
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  });
  LinksCompanion.insert({
    required String id,
    required String kind,
    required String sourceTable,
    required String sourceId,
    required String targetTable,
    required String targetId,
    required String createdAt,
    required String updatedAt,
    this.deletedAt = const Value.absent(),
    this.rowid = const Value.absent(),
  }) : id = Value(id),
       kind = Value(kind),
       sourceTable = Value(sourceTable),
       sourceId = Value(sourceId),
       targetTable = Value(targetTable),
       targetId = Value(targetId),
       createdAt = Value(createdAt),
       updatedAt = Value(updatedAt);
  static Insertable<LinkRow> custom({
    Expression<String>? id,
    Expression<String>? kind,
    Expression<String>? sourceTable,
    Expression<String>? sourceId,
    Expression<String>? targetTable,
    Expression<String>? targetId,
    Expression<String>? createdAt,
    Expression<String>? updatedAt,
    Expression<String>? deletedAt,
    Expression<int>? rowid,
  }) {
    return RawValuesInsertable({
      if (id != null) 'id': id,
      if (kind != null) 'kind': kind,
      if (sourceTable != null) 'source_table': sourceTable,
      if (sourceId != null) 'source_id': sourceId,
      if (targetTable != null) 'target_table': targetTable,
      if (targetId != null) 'target_id': targetId,
      if (createdAt != null) 'created_at': createdAt,
      if (updatedAt != null) 'updated_at': updatedAt,
      if (deletedAt != null) 'deleted_at': deletedAt,
      if (rowid != null) 'rowid': rowid,
    });
  }

  LinksCompanion copyWith({
    Value<String>? id,
    Value<String>? kind,
    Value<String>? sourceTable,
    Value<String>? sourceId,
    Value<String>? targetTable,
    Value<String>? targetId,
    Value<String>? createdAt,
    Value<String>? updatedAt,
    Value<String?>? deletedAt,
    Value<int>? rowid,
  }) {
    return LinksCompanion(
      id: id ?? this.id,
      kind: kind ?? this.kind,
      sourceTable: sourceTable ?? this.sourceTable,
      sourceId: sourceId ?? this.sourceId,
      targetTable: targetTable ?? this.targetTable,
      targetId: targetId ?? this.targetId,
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
    if (kind.present) {
      map['kind'] = Variable<String>(kind.value);
    }
    if (sourceTable.present) {
      map['source_table'] = Variable<String>(sourceTable.value);
    }
    if (sourceId.present) {
      map['source_id'] = Variable<String>(sourceId.value);
    }
    if (targetTable.present) {
      map['target_table'] = Variable<String>(targetTable.value);
    }
    if (targetId.present) {
      map['target_id'] = Variable<String>(targetId.value);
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
    return (StringBuffer('LinksCompanion(')
          ..write('id: $id, ')
          ..write('kind: $kind, ')
          ..write('sourceTable: $sourceTable, ')
          ..write('sourceId: $sourceId, ')
          ..write('targetTable: $targetTable, ')
          ..write('targetId: $targetId, ')
          ..write('createdAt: $createdAt, ')
          ..write('updatedAt: $updatedAt, ')
          ..write('deletedAt: $deletedAt, ')
          ..write('rowid: $rowid')
          ..write(')'))
        .toString();
  }
}

abstract class _$AppDatabase extends GeneratedDatabase {
  _$AppDatabase(QueryExecutor e) : super(e);
  late final $AppMetaTable appMeta = $AppMetaTable(this);
  late final $SyncOutboxTable syncOutbox = $SyncOutboxTable(this);
  late final $ActionReceiptsTable actionReceipts = $ActionReceiptsTable(this);
  late final $SettingsTable settings = $SettingsTable(this);
  late final $TagsTable tags = $TagsTable(this);
  late final $MaterialsTable materials = $MaterialsTable(this);
  late final $MaterialPagesTable materialPages = $MaterialPagesTable(this);
  late final $QuestionsTable questions = $QuestionsTable(this);
  late final $AttemptsTable attempts = $AttemptsTable(this);
  late final $ConversationsTable conversations = $ConversationsTable(this);
  late final $MessagesTable messages = $MessagesTable(this);
  late final $PlanItemsTable planItems = $PlanItemsTable(this);
  late final $MemoriesTable memories = $MemoriesTable(this);
  late final $LinksTable links = $LinksTable(this);
  late final Index idxMaterialSourceFileHash = Index(
    'idx_material_source_file_hash',
    'CREATE INDEX idx_material_source_file_hash ON material (source_file_hash)',
  );
  late final Index idxMaterialPageMaterial = Index(
    'idx_material_page_material',
    'CREATE INDEX idx_material_page_material ON material_page (material_id, page_no)',
  );
  late final Index idxConversationUpdated = Index(
    'idx_conversation_updated',
    'CREATE INDEX idx_conversation_updated ON conversation (updated_at)',
  );
  late final Index idxConversationAttempt = Index(
    'idx_conversation_attempt',
    'CREATE INDEX idx_conversation_attempt ON conversation (attempt_id)',
  );
  late final Index idxQuestionReview = Index(
    'idx_question_review',
    'CREATE INDEX idx_question_review ON question (next_review_at, mastery, deleted_at)',
  );
  late final Index idxAttemptQuestion = Index(
    'idx_attempt_question',
    'CREATE INDEX idx_attempt_question ON attempt (question_id, submitted_at)',
  );
  late final Index idxMessageConversation = Index(
    'idx_message_conversation',
    'CREATE INDEX idx_message_conversation ON message (conversation_id, created_at)',
  );
  late final Index idxPlanItemStatusStart = Index(
    'idx_plan_item_status_start',
    'CREATE INDEX idx_plan_item_status_start ON plan_item (status, start_at)',
  );
  late final Index idxMemoryActive = Index(
    'idx_memory_active',
    'CREATE INDEX idx_memory_active ON memory (deleted_at, is_pinned, valid_until)',
  );
  late final Index idxLinkSource = Index(
    'idx_link_source',
    'CREATE INDEX idx_link_source ON link (source_table, source_id, kind, deleted_at)',
  );
  late final Index idxLinkTarget = Index(
    'idx_link_target',
    'CREATE INDEX idx_link_target ON link (target_table, target_id, kind, deleted_at)',
  );
  late final Index idxActionReceiptCreated = Index(
    'idx_action_receipt_created',
    'CREATE INDEX idx_action_receipt_created ON action_receipt (created_at)',
  );
  Selectable<AppMetaRow> syncDraftsSince(String cutoff) {
    return customSelect(
      'SELECT a."key" AS draft_key, a.value AS draft_json, a.updated_at AS saved_at FROM app_meta AS a WHERE a."key" GLOB \'sync_draft_*\' AND a.updated_at > ?1 ORDER BY a.updated_at DESC',
      variables: [Variable<String>(cutoff)],
      readsFrom: {this.appMeta},
    ).asyncMap(
      (QueryRow row) async => this.appMeta.mapFromRowWithAlias(row, const {
        'draft_key': 'key',
        'draft_json': 'value',
        'saved_at': 'updated_at',
      }),
    );
  }

  Future<int> pruneSyncDrafts(String cutoff) {
    return customUpdate(
      'DELETE FROM app_meta WHERE ("key" GLOB \'sync_draft_*\' OR "key" GLOB \'sync_edit_*\') AND updated_at <= ?1',
      variables: [Variable<String>(cutoff)],
      updates: {this.appMeta},
      updateKind: UpdateKind.delete,
    );
  }

  Selectable<String> appMetaValue(String metaKey) {
    return customSelect(
      'SELECT a.value AS meta_value FROM app_meta AS a WHERE a."key" = ?1 LIMIT 1',
      variables: [Variable<String>(metaKey)],
      readsFrom: {this.appMeta},
    ).map((QueryRow row) => row.read<String>('meta_value'));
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

  Future<List<String>> allocateWriteClock(String wallMs, String stamp) {
    return customWriteReturning(
      'INSERT INTO app_meta ("key", value, updated_at) VALUES (\'hlc_last_ms\', ?1, ?2) ON CONFLICT ("key") DO UPDATE SET value = max(CAST(app_meta.value AS INTEGER) + 1, CAST(excluded.value AS INTEGER)), updated_at = excluded.updated_at RETURNING value',
      variables: [Variable<String>(wallMs), Variable<String>(stamp)],
      updates: {this.appMeta},
    ).then(
      (rows) => rows.map((QueryRow row) => row.read<String>('value')).toList(),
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
    String createdAt,
    String expiresAt,
  ) {
    return customInsert(
      'INSERT INTO action_receipt (id, action_kind, summary, undo_payload_json, reverted_at, created_at, expires_at) VALUES (?1, ?2, ?3, ?4, NULL, ?5, ?6)',
      variables: [
        Variable<String>(id),
        Variable<String>(actionKind),
        Variable<String>(summary),
        Variable<String>(undoPayloadJson),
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

  Selectable<ActionReceiptStatesResult> actionReceiptStates(String ids) {
    return customSelect(
      'SELECT id, reverted_at, expires_at FROM action_receipt WHERE id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.actionReceipts},
    ).map(
      (QueryRow row) => ActionReceiptStatesResult(
        id: row.read<String>('id'),
        revertedAt: row.readNullable<String>('reverted_at'),
        expiresAt: row.read<String>('expires_at'),
      ),
    );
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

  Selectable<String> activeSettingValue(String id, String settingKey) {
    return customSelect(
      'SELECT value_json FROM setting WHERE id = ?1 AND "key" = ?2 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id), Variable<String>(settingKey)],
      readsFrom: {this.settings},
    ).map((QueryRow row) => row.read<String>('value_json'));
  }

  Selectable<SettingValuesByPrefixResult> settingValuesByPrefix(
    String pattern,
  ) {
    return customSelect(
      'SELECT "key", value_json FROM setting WHERE deleted_at IS NULL AND "key" LIKE ?1 ESCAPE \'\\\' ORDER BY "key"',
      variables: [Variable<String>(pattern)],
      readsFrom: {this.settings},
    ).map(
      (QueryRow row) => SettingValuesByPrefixResult(
        key: row.read<String>('key'),
        valueJson: row.read<String>('value_json'),
      ),
    );
  }

  Future<int> saveAccountSetting(
    String id,
    String settingKey,
    String valueJson,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO setting (id, "key", value_json, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?4, NULL) ON CONFLICT (id) DO UPDATE SET "key" = excluded."key", value_json = excluded.value_json, updated_at = excluded.updated_at, deleted_at = NULL',
      variables: [
        Variable<String>(id),
        Variable<String>(settingKey),
        Variable<String>(valueJson),
        Variable<String>(stamp),
      ],
      updates: {this.settings},
    );
  }

  Future<int> deleteAccountSetting(String? stamp, String id) {
    return customUpdate(
      'UPDATE setting SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.settings},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<ReceiptCandidatesResult> receiptCandidates(String pattern) {
    return customSelect(
      'SELECT id, undo_payload_json FROM action_receipt WHERE undo_payload_json LIKE ?1',
      variables: [Variable<String>(pattern)],
      readsFrom: {this.actionReceipts},
    ).map(
      (QueryRow row) => ReceiptCandidatesResult(
        id: row.read<String>('id'),
        undoPayloadJson: row.read<String>('undo_payload_json'),
      ),
    );
  }

  Future<int> deleteReceipt(String id) {
    return customUpdate(
      'DELETE FROM action_receipt WHERE id = ?1',
      variables: [Variable<String>(id)],
      updates: {this.actionReceipts},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> deleteMetadata(String metaKey) {
    return customUpdate(
      'DELETE FROM app_meta WHERE "key" = ?1',
      variables: [Variable<String>(metaKey)],
      updates: {this.appMeta},
      updateKind: UpdateKind.delete,
    );
  }

  Selectable<PendingSyncKeysResult> pendingSyncKeys(String pairs) {
    return customSelect(
      'SELECT o.table_name, o.row_id FROM sync_outbox AS o JOIN json_each(?1) AS pair ON o.table_name = json_extract(pair.value, \'\$[0]\') AND o.row_id = json_extract(pair.value, \'\$[1]\')',
      variables: [Variable<String>(pairs)],
      readsFrom: {this.syncOutbox},
    ).map(
      (QueryRow row) => PendingSyncKeysResult(
        tableName: row.read<String>('table_name'),
        rowId: row.read<String>('row_id'),
      ),
    );
  }

  Future<int> removeSyncKeys(String targetTable, String ids) {
    return customUpdate(
      'DELETE FROM sync_outbox WHERE table_name = ?1 AND row_id IN (SELECT value FROM json_each(?2))',
      variables: [Variable<String>(targetTable), Variable<String>(ids)],
      updates: {this.syncOutbox},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> queueSyncAssets(String stamp, String hashes) {
    return customInsert(
      'INSERT INTO app_meta ("key", value, updated_at) SELECT \'sync_asset_\' || files.value, files.value, ?1 FROM json_each(?2) AS files WHERE TRUE ON CONFLICT ("key") DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at',
      variables: [Variable<String>(stamp), Variable<String>(hashes)],
      updates: {this.appMeta},
    );
  }

  Selectable<String> pendingSyncAssets() {
    return customSelect(
      'SELECT value FROM app_meta WHERE "key" GLOB \'sync_asset_*\' ORDER BY updated_at, "key"',
      variables: [],
      readsFrom: {this.appMeta},
    ).map((QueryRow row) => row.read<String>('value'));
  }

  Future<int> clearSyncAssets() {
    return customUpdate(
      'DELETE FROM app_meta WHERE "key" GLOB \'sync_asset_*\'',
      variables: [],
      updates: {this.appMeta},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> clearReceipts() {
    return customUpdate(
      'DELETE FROM action_receipt',
      variables: [],
      updates: {this.actionReceipts},
      updateKind: UpdateKind.delete,
    );
  }

  Selectable<int> pendingOutboxEntry(String targetTable, String rowId) {
    return customSelect(
      'SELECT 1 AS _c0 FROM sync_outbox WHERE table_name = ?1 AND row_id = ?2 LIMIT 1',
      variables: [Variable<String>(targetTable), Variable<String>(rowId)],
      readsFrom: {this.syncOutbox},
    ).map((QueryRow row) => row.read<int>('_c0'));
  }

  Future<int> setSyncClock(String latestMs, String stamp) {
    return customInsert(
      'INSERT INTO app_meta ("key", value, updated_at) VALUES (\'hlc_last_ms\', ?1, ?2) ON CONFLICT ("key") DO UPDATE SET value = max(CAST(app_meta.value AS INTEGER), CAST(excluded.value AS INTEGER)), updated_at = excluded.updated_at',
      variables: [Variable<String>(latestMs), Variable<String>(stamp)],
      updates: {this.appMeta},
    );
  }

  Selectable<int> anyPendingOutbox() {
    return customSelect(
      'SELECT 1 AS _c0 FROM sync_outbox LIMIT 1',
      variables: [],
      readsFrom: {this.syncOutbox},
    ).map((QueryRow row) => row.read<int>('_c0'));
  }

  Selectable<QuestionRow> questionById(String id) {
    return customSelect(
      'SELECT * FROM question WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<QuestionDuplicateKeysResult> questionDuplicateKeys() {
    return customSelect(
      'SELECT id, stem, image_hashes_json FROM question WHERE deleted_at IS NULL ORDER BY updated_at DESC, id DESC',
      variables: [],
      readsFrom: {this.questions},
    ).map(
      (QueryRow row) => QuestionDuplicateKeysResult(
        id: row.read<String>('id'),
        stem: row.read<String>('stem'),
        imageHashesJson: row.read<String>('image_hashes_json'),
      ),
    );
  }

  Selectable<QuestionRow> questionsByCandidateIds(String ids) {
    return customSelect(
      'SELECT q.* FROM json_each(?1) AS candidate JOIN question AS q ON q.id = candidate.value WHERE q.deleted_at IS NULL ORDER BY candidate."key"',
      variables: [Variable<String>(ids)],
      readsFrom: {this.questions},
    ).asyncMap(this.questions.mapFromRow);
  }

  Selectable<QuestionRow> questionsOfConversation(String conversationId) {
    return customSelect(
      'SELECT q.* FROM question AS q WHERE deleted_at IS NULL AND (EXISTS (SELECT 1 AS _c0 FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) AND COALESCE(msg.conversation_id, l.target_id) = ?1) OR id IN (SELECT a.question_id FROM attempt AS a JOIN conversation AS c ON c.attempt_id = a.id WHERE c.id = ?1)) ORDER BY created_at ASC, id ASC',
      variables: [Variable<String>(conversationId)],
      readsFrom: {
        this.questions,
        this.links,
        this.messages,
        this.attempts,
        this.conversations,
      },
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

  Selectable<QuestionMasteryByTagResult> questionMasteryByTag() {
    return customSelect(
      'SELECT t.id AS tag_id, q.mastery, COUNT(DISTINCT q.id) AS total FROM tag AS t JOIN link AS l ON l.target_table = \'tag\' AND l.target_id = t.id JOIN question AS q ON l.source_table = \'question\' AND l.source_id = q.id WHERE l.kind = \'tag\' AND l.deleted_at IS NULL AND q.deleted_at IS NULL AND t.deleted_at IS NULL GROUP BY t.id, q.mastery',
      variables: [],
      readsFrom: {this.tags, this.questions, this.links},
    ).map(
      (QueryRow row) => QuestionMasteryByTagResult(
        tagId: row.read<String>('tag_id'),
        mastery: row.read<String>('mastery'),
        total: row.read<int>('total'),
      ),
    );
  }

  Selectable<QuestionRow> questionsList(
    String? reviewFrom,
    String? reviewBefore,
    String? dueBy,
    bool undated,
    String? goalId,
    String? materialId,
    String? masteryFilter,
    String? tagName,
    int? rowLimit,
  ) {
    return customSelect(
      'SELECT q.* FROM question AS q WHERE q.deleted_at IS NULL AND (?1 IS NULL OR q.next_review_at >= ?1) AND (?2 IS NULL OR q.next_review_at < ?2) AND (?3 IS NULL OR (q.mastery != \'mastered\' AND q.next_review_at <= ?3)) AND (NOT ?4 OR q.next_review_at IS NULL) AND (?5 IS NULL OR EXISTS (SELECT 1 AS _c0 FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 AND t.id = ?5)) AND (?6 IS NULL OR EXISTS (SELECT 1 AS _c1 FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) AND COALESCE(p.material_id, l.target_id) = ?6)) AND (?7 IS NULL OR q.mastery = ?7) AND (?8 IS NULL OR EXISTS (SELECT 1 AS _c2 FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.kind = \'tag\' AND l.target_table = \'tag\' AND l.deleted_at IS NULL AND t.deleted_at IS NULL AND t.name = ?8)) ORDER BY q.updated_at DESC, q.id DESC LIMIT COALESCE(?9, -1)',
      variables: [
        Variable<String>(reviewFrom),
        Variable<String>(reviewBefore),
        Variable<String>(dueBy),
        Variable<bool>(undated),
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(masteryFilter),
        Variable<String>(tagName),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.questions, this.links, this.tags, this.materialPages},
    ).asyncMap(this.questions.mapFromRow);
  }

  Future<int> insertQuestion(
    String id,
    String stem,
    String imageHashesJson,
    String referenceSolution,
    String mastery,
    int intervalDays,
    String? nextReviewAt,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO question (id, stem, image_hashes_json, reference_solution, mastery, interval_days, next_review_at, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(stem),
        Variable<String>(imageHashesJson),
        Variable<String>(referenceSolution),
        Variable<String>(mastery),
        Variable<int>(intervalDays),
        Variable<String>(nextReviewAt),
        Variable<String>(stamp),
      ],
      updates: {this.questions},
    );
  }

  Future<int> updateQuestionContent(
    String stem,
    String imageHashesJson,
    String referenceSolution,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE question SET stem = ?1, image_hashes_json = ?2, reference_solution = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<String>(stem),
        Variable<String>(imageHashesJson),
        Variable<String>(referenceSolution),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> touchQuestion(String stamp, String id) {
    return customUpdate(
      'UPDATE question SET updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<EvidenceQuestionSourcesResult> evidenceQuestionSources() {
    return customSelect(
      'SELECT q.id, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS page_no, q.stem, q.reference_solution, q.updated_at FROM question AS q WHERE q.deleted_at IS NULL ORDER BY q.updated_at DESC, q.id DESC',
      variables: [],
      readsFrom: {
        this.questions,
        this.tags,
        this.links,
        this.messages,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceQuestionSourcesResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        originLink: row.readNullable<String>('origin_link'),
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
      'SELECT q.id, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS page_no, q.stem, q.reference_solution, q.updated_at FROM question AS q WHERE q.id = ?1 AND q.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {
        this.questions,
        this.tags,
        this.links,
        this.messages,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceQuestionSourceByIdResult(
        id: row.read<String>('id'),
        goalId: row.readNullable<String>('goal_id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
        stem: row.read<String>('stem'),
        referenceSolution: row.read<String>('reference_solution'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<EvidenceQuestionsCurrentResult> evidenceQuestionsCurrent(
    String questionIds,
  ) {
    return customSelect(
      'SELECT q.*, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS page_no FROM question AS q WHERE q.deleted_at IS NULL AND q.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(questionIds)],
      readsFrom: {
        this.tags,
        this.links,
        this.questions,
        this.messages,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceQuestionsCurrentResult(
        id: row.read<String>('id'),
        stem: row.read<String>('stem'),
        imageHashesJson: row.read<String>('image_hashes_json'),
        referenceSolution: row.read<String>('reference_solution'),
        mastery: row.read<String>('mastery'),
        intervalDays: row.read<int>('interval_days'),
        nextReviewAt: row.readNullable<String>('next_review_at'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        goalId: row.readNullable<String>('goal_id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
      ),
    );
  }

  Selectable<QuestionMaterialSourcesResult> questionMaterialSources(
    String questionId,
  ) {
    return customSelect(
      'SELECT l.id AS link_id, l.updated_at AS link_updated_at, m.id AS material_id, m.title, m.source_kind, p.id AS page_id, p.page_no, p.label, m.deleted_at AS material_deleted_at, p.deleted_at AS page_deleted_at FROM link AS l JOIN question AS q ON q.id = l.source_id AND q.deleted_at IS NULL LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id LEFT JOIN material AS m ON (l.target_table = \'material\' OR p.id IS NOT NULL) AND m.id = COALESCE(p.material_id, l.target_id) WHERE l.kind = \'about\' AND l.source_table = \'question\' AND l.source_id = ?1 AND l.deleted_at IS NULL AND l.target_table IN (\'material\', \'material_page\') ORDER BY l.created_at DESC, l.id',
      variables: [Variable<String>(questionId)],
      readsFrom: {
        this.links,
        this.materials,
        this.materialPages,
        this.questions,
      },
    ).map(
      (QueryRow row) => QuestionMaterialSourcesResult(
        linkId: row.read<String>('link_id'),
        linkUpdatedAt: row.read<String>('link_updated_at'),
        materialId: row.readNullable<String>('material_id'),
        title: row.readNullable<String>('title'),
        sourceKind: row.readNullable<String>('source_kind'),
        pageId: row.readNullable<String>('page_id'),
        pageNo: row.readNullable<int>('page_no'),
        label: row.readNullable<String>('label'),
        materialDeletedAt: row.readNullable<String>('material_deleted_at'),
        pageDeletedAt: row.readNullable<String>('page_deleted_at'),
      ),
    );
  }

  Selectable<QuestionRow> questionsForMaterialPage(String pageId) {
    return customSelect(
      'SELECT q.* FROM link AS l JOIN material_page AS p ON p.id = l.target_id AND p.deleted_at IS NULL JOIN material AS m ON m.id = p.material_id AND m.deleted_at IS NULL JOIN question AS q ON q.id = l.source_id AND q.deleted_at IS NULL WHERE l.kind = \'about\' AND l.source_table = \'question\' AND l.target_table = \'material_page\' AND l.target_id = ?1 AND l.deleted_at IS NULL ORDER BY q.updated_at DESC, q.id DESC',
      variables: [Variable<String>(pageId)],
      readsFrom: {
        this.links,
        this.materialPages,
        this.materials,
        this.questions,
      },
    ).asyncMap(this.questions.mapFromRow);
  }

  Future<int> scheduleQuestion(
    String mastery,
    int intervalDays,
    String? nextReviewAt,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE question SET mastery = COALESCE(NULLIF(?1, \'\'), mastery), interval_days = ?2, next_review_at = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<String>(mastery),
        Variable<int>(intervalDays),
        Variable<String>(nextReviewAt),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<String> openItemIdsForQuestion(String questionId) {
    return customSelect(
      'SELECT DISTINCT i.id FROM link AS l JOIN plan_item AS i ON i.id = l.source_id WHERE l.source_table = \'plan_item\' AND l.kind = \'about\' AND l.target_table = \'question\' AND l.target_id = ?1 AND l.deleted_at IS NULL AND i.deleted_at IS NULL AND i.status = \'todo\' ORDER BY i.id',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.planItems, this.links},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<PlanTargetsResult> planTargets(String itemIds) {
    return customSelect(
      'SELECT l.source_id, q.id AS question_id, m.id AS material_id, p.page_no AS page_no, substr(q.stem, 1, 240) AS question_text, m.title AS material_title, m.source_kind AS material_kind FROM link AS l LEFT JOIN question AS q ON l.target_table = \'question\' AND q.id = l.target_id AND q.deleted_at IS NULL LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL LEFT JOIN material AS m ON (l.target_table = \'material\' OR p.id IS NOT NULL) AND m.id = COALESCE(p.material_id, l.target_id) AND m.deleted_at IS NULL WHERE l.source_table = \'plan_item\' AND l.kind = \'about\' AND l.deleted_at IS NULL AND l.source_id IN (SELECT value FROM json_each(?1)) ORDER BY l.created_at DESC, l.id',
      variables: [Variable<String>(itemIds)],
      readsFrom: {
        this.links,
        this.questions,
        this.materials,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => PlanTargetsResult(
        sourceId: row.read<String>('source_id'),
        questionId: row.readNullable<String>('question_id'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
        questionText: row.readNullable<String>('question_text'),
        materialTitle: row.readNullable<String>('material_title'),
        materialKind: row.readNullable<String>('material_kind'),
      ),
    );
  }

  Selectable<PlanItemRow> itemById(String id) {
    return customSelect(
      'SELECT * FROM plan_item WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Selectable<bool> hasCompletedItems() {
    return customSelect(
      'SELECT EXISTS (SELECT 1 AS _c0 FROM plan_item WHERE status = \'done\' AND deleted_at IS NULL) AS present',
      variables: [],
      readsFrom: {this.planItems},
    ).map((QueryRow row) => row.read<bool>('present'));
  }

  Selectable<PlanItemRow> completedItems(int rowLimit) {
    return customSelect(
      'SELECT * FROM plan_item WHERE status = \'done\' AND deleted_at IS NULL ORDER BY updated_at DESC, id DESC LIMIT ?1',
      variables: [Variable<int>(rowLimit)],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Selectable<PlanItemRow> openItemsForAnswer(String ids) {
    return customSelect(
      'SELECT * FROM plan_item WHERE deleted_at IS NULL AND status = \'todo\' AND id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Selectable<PlanItemRow> items(
    String? statusFilter,
    int includeDone,
    String? startFrom,
    String? startTo,
  ) {
    return customSelect(
      'SELECT * FROM plan_item WHERE deleted_at IS NULL AND (?1 IS NULL OR status = ?1) AND (?2 = 1 OR status != \'done\') AND (?3 IS NULL OR (start_at IS NOT NULL AND start_at >= ?3)) AND (?4 IS NULL OR (start_at IS NOT NULL AND start_at < ?4)) ORDER BY CASE status WHEN \'todo\' THEN 0 ELSE 1 END, start_at IS NULL, start_at ASC, updated_at DESC, id DESC',
      variables: [
        Variable<String>(statusFilter),
        Variable<int>(includeDone),
        Variable<String>(startFrom),
        Variable<String>(startTo),
      ],
      readsFrom: {this.planItems},
    ).asyncMap(this.planItems.mapFromRow);
  }

  Future<int> insertPlanItem(
    String id,
    String title,
    String status,
    String? startAt,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO plan_item (id, title, status, start_at, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(title),
        Variable<String>(status),
        Variable<String>(startAt),
        Variable<String>(stamp),
      ],
      updates: {this.planItems},
    );
  }

  Future<int> updatePlanItem(
    String title,
    String? startAt,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE plan_item SET title = ?1, start_at = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(title),
        Variable<String>(startAt),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setPlanItemStatus(String status, String stamp, String id) {
    return customUpdate(
      'UPDATE plan_item SET status = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(status),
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

  Future<int> touchPlanItem(String stamp, String id) {
    return customUpdate(
      'UPDATE plan_item SET updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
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

  Selectable<MessageRow> firstUserMessageOfConversation(String conversationId) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL AND role = \'user\' ORDER BY created_at ASC, id ASC LIMIT 1',
      variables: [Variable<String>(conversationId)],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<MessageRow> lastUserMessageOfConversation(String conversationId) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL AND role = \'user\' ORDER BY created_at DESC, id DESC LIMIT 1',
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
    String? beforeId,
    int rowLimit,
  ) {
    return customSelect(
      'SELECT * FROM message WHERE conversation_id = ?1 AND deleted_at IS NULL AND (?2 IS NULL OR (created_at, id) < (SELECT anchor.created_at, anchor.id FROM message AS anchor WHERE anchor.id = ?2 AND anchor.conversation_id = ?1)) ORDER BY created_at DESC, id DESC LIMIT ?3',
      variables: [
        Variable<String>(conversationId),
        Variable<String>(beforeId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {this.messages},
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<int> messageDepth(String conversationId, String messageId) {
    return customSelect(
      'SELECT COUNT(*) AS depth FROM message AS anchor JOIN message AS newer ON newer.conversation_id = anchor.conversation_id AND (newer.created_at, newer.id) >= (anchor.created_at, anchor.id) WHERE anchor.conversation_id = ?1 AND anchor.id = ?2 AND anchor.deleted_at IS NULL AND newer.deleted_at IS NULL',
      variables: [
        Variable<String>(conversationId),
        Variable<String>(messageId),
      ],
      readsFrom: {this.messages},
    ).map((QueryRow row) => row.read<int>('depth'));
  }

  Selectable<MessageRow> messagesForQuestionHelpThreads(String questionId) {
    return customSelect(
      'SELECT m.* FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id JOIN attempt AS a ON a.id = c.attempt_id JOIN question AS q ON q.id = a.question_id WHERE a.question_id = ?1 AND q.deleted_at IS NULL AND a.deleted_at IS NULL AND c.deleted_at IS NULL AND m.deleted_at IS NULL ORDER BY m.created_at ASC, m.id ASC',
      variables: [Variable<String>(questionId)],
      readsFrom: {
        this.messages,
        this.conversations,
        this.attempts,
        this.questions,
      },
    ).asyncMap(this.messages.mapFromRow);
  }

  Selectable<HelpMessagesForAttemptsResult> helpMessagesForAttempts(
    String attemptIds,
  ) {
    return customSelect(
      'SELECT c.attempt_id AS attempt_id, m.id, m.help_kind, m.created_at FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id JOIN attempt AS a ON a.id = c.attempt_id JOIN question AS q ON q.id = a.question_id WHERE c.attempt_id IN (SELECT value FROM json_each(?1)) AND q.deleted_at IS NULL AND a.deleted_at IS NULL AND c.deleted_at IS NULL AND m.deleted_at IS NULL AND m.help_kind IS NOT NULL ORDER BY m.created_at ASC, m.id ASC',
      variables: [Variable<String>(attemptIds)],
      readsFrom: {
        this.conversations,
        this.messages,
        this.attempts,
        this.questions,
      },
    ).map(
      (QueryRow row) => HelpMessagesForAttemptsResult(
        attemptId: row.readNullable<String>('attempt_id'),
        id: row.read<String>('id'),
        helpKind: row.readNullable<String>('help_kind'),
        createdAt: row.read<String>('created_at'),
      ),
    );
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
    String role,
    String? helpKind,
    String content,
    String imageHashesJson,
    String? structuredJson,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO message (id, conversation_id, role, help_kind, content, image_hashes_json, structured_json, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(conversationId),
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

  Future<int> softDeleteMessage(String? stamp, String messageId) {
    return customUpdate(
      'UPDATE message SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(messageId)],
      updates: {this.messages},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<EvidenceMessageSourcesResult> evidenceMessageSources() {
    return customSelect(
      'SELECT m.id, m.conversation_id, m.content, m.created_at, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.deleted_at IS NULL AND c.deleted_at IS NULL AND m.content <> \'\' ORDER BY m.created_at DESC, m.id DESC',
      variables: [],
      readsFrom: {
        this.messages,
        this.tags,
        this.links,
        this.conversations,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceMessageSourcesResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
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
      'SELECT m.id, m.conversation_id, m.content, m.created_at, m.updated_at, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.id = ?1 AND m.deleted_at IS NULL AND c.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(messageId)],
      readsFrom: {
        this.messages,
        this.tags,
        this.links,
        this.conversations,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceMessageSourceByIdResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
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
      'SELECT m.id, m.role, m.content, m.created_at, c.id AS conversation_id, c.title, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.deleted_at IS NULL AND c.deleted_at IS NULL AND m.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(messageIds)],
      readsFrom: {
        this.messages,
        this.conversations,
        this.tags,
        this.links,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceMessagesCurrentResult(
        id: row.read<String>('id'),
        role: row.read<String>('role'),
        content: row.read<String>('content'),
        createdAt: row.read<String>('created_at'),
        conversationId: row.read<String>('conversation_id'),
        title: row.read<String>('title'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<int> restorableMessages(String conversationId, String? deletedAt) {
    return customSelect(
      'SELECT 1 AS _c0 FROM message WHERE conversation_id = ?1 AND deleted_at = ?2 AND (trim(content) != \'\' OR image_hashes_json NOT IN (\'\', \'[]\')) LIMIT 1',
      variables: [
        Variable<String>(conversationId),
        Variable<String>(deletedAt),
      ],
      readsFrom: {this.messages},
    ).map((QueryRow row) => row.read<int>('_c0'));
  }

  Selectable<MemoryRow> listMemories(int includeDeleted) {
    return customSelect(
      'SELECT * FROM memory WHERE (?1 = 1 OR deleted_at IS NULL) ORDER BY CASE WHEN deleted_at IS NULL THEN 0 ELSE 1 END, is_pinned DESC, updated_at DESC, id DESC',
      variables: [Variable<int>(includeDeleted)],
      readsFrom: {this.memories},
    ).asyncMap(this.memories.mapFromRow);
  }

  Selectable<MemoryRow> memoryById(String id) {
    return customSelect(
      'SELECT * FROM memory WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.memories},
    ).asyncMap(this.memories.mapFromRow);
  }

  Selectable<MemoryOriginsResult> memoryOrigins(String memoryIds) {
    return customSelect(
      'SELECT l.id AS link_id, l.source_id, l.target_table, l.target_id, c.id AS conversation_id, c.title AS conversation_title, msg.role AS message_role, msg.created_at AS message_created_at, CASE WHEN c.id IS NOT NULL THEN substr(msg.content, 1, 120) END AS message_excerpt, q.id AS question_id, q.stem AS question_stem, a.submitted_at AS submitted_at, m.id AS material_id, m.title AS material_title, p.page_no AS page_no FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL AND msg.role IN (\'user\', \'assistant\') LEFT JOIN conversation AS c ON c.id = CASE WHEN l.target_table = \'conversation\' THEN l.target_id WHEN l.target_table = \'message\' THEN msg.conversation_id END AND c.deleted_at IS NULL LEFT JOIN attempt AS a ON l.target_table = \'attempt\' AND a.id = l.target_id AND a.deleted_at IS NULL LEFT JOIN question AS q ON q.id = CASE WHEN l.target_table = \'question\' THEN l.target_id WHEN l.target_table = \'attempt\' THEN a.question_id END AND q.deleted_at IS NULL LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL LEFT JOIN material AS m ON m.id = CASE WHEN l.target_table = \'material\' THEN l.target_id WHEN l.target_table = \'material_page\' THEN p.material_id END AND m.deleted_at IS NULL WHERE l.source_table = \'memory\' AND l.kind = \'origin\' AND l.deleted_at IS NULL AND l.source_id IN (SELECT value FROM json_each(?1)) ORDER BY l.created_at, l.id',
      variables: [Variable<String>(memoryIds)],
      readsFrom: {
        this.links,
        this.conversations,
        this.messages,
        this.questions,
        this.attempts,
        this.materials,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => MemoryOriginsResult(
        linkId: row.read<String>('link_id'),
        sourceId: row.read<String>('source_id'),
        targetTable: row.read<String>('target_table'),
        targetId: row.read<String>('target_id'),
        conversationId: row.readNullable<String>('conversation_id'),
        conversationTitle: row.readNullable<String>('conversation_title'),
        messageRole: row.readNullable<String>('message_role'),
        messageCreatedAt: row.readNullable<String>('message_created_at'),
        messageExcerpt: row.readNullable<String>('message_excerpt'),
        questionId: row.readNullable<String>('question_id'),
        questionStem: row.readNullable<String>('question_stem'),
        submittedAt: row.readNullable<String>('submitted_at'),
        materialId: row.readNullable<String>('material_id'),
        materialTitle: row.readNullable<String>('material_title'),
        pageNo: row.readNullable<int>('page_no'),
      ),
    );
  }

  Selectable<MemoryRow> memoriesForContext(String nowUtcIso, int? rowLimit) {
    return customSelect(
      'SELECT * FROM memory WHERE deleted_at IS NULL AND (valid_until IS NULL OR valid_until > ?1) ORDER BY is_pinned DESC, updated_at DESC, id DESC LIMIT COALESCE(?2, -1)',
      variables: [Variable<String>(nowUtcIso), Variable<int>(rowLimit)],
      readsFrom: {this.memories},
    ).asyncMap(this.memories.mapFromRow);
  }

  Future<int> insertMemory(
    String id,
    String content,
    bool isPinned,
    String? validUntil,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO memory (id, content, is_pinned, valid_until, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(content),
        Variable<bool>(isPinned),
        Variable<String>(validUntil),
        Variable<String>(stamp),
      ],
      updates: {this.memories},
    );
  }

  Future<int> updateMemoryContent(
    String content,
    bool isPinned,
    String? validUntil,
    String stamp,
    String memoryId,
  ) {
    return customUpdate(
      'UPDATE memory SET content = ?1, is_pinned = ?2, valid_until = ?3, updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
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

  Selectable<MemoryRow> memoriesForAnswer(String ids) {
    return customSelect(
      'SELECT * FROM memory WHERE deleted_at IS NULL AND id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.memories},
    ).asyncMap(this.memories.mapFromRow);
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
      'SELECT m.*, (SELECT MAX(page_no) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS total_pages, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'material\' AND l.source_id = m.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COUNT(*) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS page_count FROM material AS m WHERE m.id = ?1 AND m.deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.materialPages, this.materials, this.tags, this.links},
    ).map(
      (QueryRow row) => MaterialByIdResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        sourceKind: row.read<String>('source_kind'),
        sourceFileName: row.readNullable<String>('source_file_name'),
        sourceFileHash: row.readNullable<String>('source_file_hash'),
        lastReadPage: row.read<int>('last_read_page'),
        outlineJson: row.readNullable<String>('outline_json'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        totalPages: row.readNullable<int>('total_pages'),
        goalId: row.readNullable<String>('goal_id'),
        pageCount: row.read<int>('page_count'),
      ),
    );
  }

  Selectable<MaterialListResult> materialList(String? goalId) {
    return customSelect(
      'SELECT m.*, (SELECT MAX(page_no) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS total_pages, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'material\' AND l.source_id = m.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COUNT(*) FROM material_page AS p WHERE p.material_id = m.id AND p.deleted_at IS NULL) AS page_count FROM material AS m WHERE m.deleted_at IS NULL AND (?1 IS NULL OR EXISTS (SELECT 1 AS _c0 FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'material\' AND l.source_id = m.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 AND t.id = ?1) OR (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'material\' AND l.source_id = m.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) IS NULL) ORDER BY m.updated_at DESC, m.id DESC',
      variables: [Variable<String>(goalId)],
      readsFrom: {this.materialPages, this.materials, this.tags, this.links},
    ).map(
      (QueryRow row) => MaterialListResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        sourceKind: row.read<String>('source_kind'),
        sourceFileName: row.readNullable<String>('source_file_name'),
        sourceFileHash: row.readNullable<String>('source_file_hash'),
        lastReadPage: row.read<int>('last_read_page'),
        outlineJson: row.readNullable<String>('outline_json'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        totalPages: row.readNullable<int>('total_pages'),
        goalId: row.readNullable<String>('goal_id'),
        pageCount: row.read<int>('page_count'),
      ),
    );
  }

  Future<int> insertMaterial(
    String id,
    String title,
    String sourceKind,
    String? fileName,
    String? fileHash,
    int lastReadPage,
    String? outlineJson,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO material (id, title, source_kind, source_file_name, source_file_hash, last_read_page, outline_json, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(title),
        Variable<String>(sourceKind),
        Variable<String>(fileName),
        Variable<String>(fileHash),
        Variable<int>(lastReadPage),
        Variable<String>(outlineJson),
        Variable<String>(stamp),
      ],
      updates: {this.materials},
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

  Future<int> touchMaterial(String stamp, String materialId) {
    return customUpdate(
      'UPDATE material SET updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(materialId)],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<bool> proposalSourceExists(String materialId, int? pageNo) {
    return customSelect(
      'SELECT EXISTS (SELECT 1 AS _c0 FROM material AS m WHERE m.id = ?1 AND m.deleted_at IS NULL AND (?2 IS NULL OR EXISTS (SELECT 1 AS _c1 FROM material_page AS p WHERE p.material_id = m.id AND p.page_no = ?2 AND p.deleted_at IS NULL))) AS present',
      variables: [Variable<String>(materialId), Variable<int>(pageNo)],
      readsFrom: {this.materials, this.materialPages},
    ).map((QueryRow row) => row.read<bool>('present'));
  }

  Selectable<MaterialsForAnswerResult> materialsForAnswer(String ids) {
    return customSelect(
      'SELECT id, title FROM material WHERE deleted_at IS NULL AND id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.materials},
    ).map(
      (QueryRow row) => MaterialsForAnswerResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
      ),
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

  Future<List<String>> insertMaterialPage(
    String id,
    String materialId,
    int pageNo,
    String label,
    String content,
    String imageHashesJson,
    String stamp,
  ) {
    return customWriteReturning(
      'INSERT INTO material_page (id, material_id, page_no, label, content, image_hashes_json, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7, NULL) ON CONFLICT (id) DO UPDATE SET material_id = excluded.material_id, page_no = excluded.page_no, label = excluded.label, content = excluded.content, image_hashes_json = excluded.image_hashes_json, deleted_at = NULL, updated_at = excluded.updated_at WHERE material_page.deleted_at IS NOT NULL RETURNING id',
      variables: [
        Variable<String>(id),
        Variable<String>(materialId),
        Variable<int>(pageNo),
        Variable<String>(label),
        Variable<String>(content),
        Variable<String>(imageHashesJson),
        Variable<String>(stamp),
      ],
      updates: {this.materialPages},
    ).then(
      (rows) => rows.map((QueryRow row) => row.read<String>('id')).toList(),
    );
  }

  Future<int> updateMaterialPage(
    String content,
    String label,
    String stamp,
    String pageId,
  ) {
    return customUpdate(
      'UPDATE material_page SET content = ?1, label = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(content),
        Variable<String>(label),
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
    String pageIds,
  ) {
    return customSelect(
      'SELECT mp.id, mp.material_id, mp.page_no, mp.content, mp.label, mp.updated_at, m.title, m.source_file_name FROM material_page AS mp JOIN material AS m ON m.id = mp.material_id WHERE mp.deleted_at IS NULL AND m.deleted_at IS NULL AND mp.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(pageIds)],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => EvidenceMaterialPagesCurrentResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        label: row.read<String>('label'),
        updatedAt: row.read<String>('updated_at'),
        title: row.read<String>('title'),
        sourceFileName: row.readNullable<String>('source_file_name'),
      ),
    );
  }

  Selectable<EvidenceMaterialPageSourcesResult> evidenceMaterialPageSources() {
    return customSelect(
      'SELECT mp.id, mp.material_id, mp.page_no, mp.content, mp.updated_at FROM material_page AS mp JOIN material AS m ON m.id = mp.material_id WHERE mp.deleted_at IS NULL AND m.deleted_at IS NULL AND trim(mp.content, char(9, 10, 11, 12, 13, 32)) <> \'\' ORDER BY mp.updated_at DESC, mp.material_id, mp.page_no',
      variables: [],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => EvidenceMaterialPageSourcesResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<EvidenceMaterialPageSourceResult> evidenceMaterialPageSource(
    String pageId,
  ) {
    return customSelect(
      'SELECT id, material_id, page_no, content, updated_at FROM material_page WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(pageId)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => EvidenceMaterialPageSourceResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<EvidenceMaterialPageSourceByIdResult>
  evidenceMaterialPageSourceById(String pageId) {
    return customSelect(
      'SELECT material_id, page_no, content, updated_at FROM material_page WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(pageId)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => EvidenceMaterialPageSourceByIdResult(
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        content: row.read<String>('content'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<String> activePageId(String materialId, int pageNo) {
    return customSelect(
      'SELECT p.id FROM material_page AS p JOIN material AS m ON m.id = p.material_id WHERE p.material_id = ?1 AND p.page_no = ?2 AND p.deleted_at IS NULL AND m.deleted_at IS NULL',
      variables: [Variable<String>(materialId), Variable<int>(pageNo)],
      readsFrom: {this.materialPages, this.materials},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<PageCoordinatesResult> pageCoordinates(String pageIds) {
    return customSelect(
      'SELECT id, material_id, page_no FROM material_page WHERE id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(pageIds)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => PageCoordinatesResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
      ),
    );
  }

  Future<int> replacePageContent(
    String content,
    String? label,
    String? images,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE material_page SET content = ?1, label = COALESCE(?2, label), image_hashes_json = COALESCE(?3, image_hashes_json), updated_at = ?4 WHERE id = ?5 AND deleted_at IS NULL',
      variables: [
        Variable<String>(content),
        Variable<String>(label),
        Variable<String>(images),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.materialPages},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setPageImages(String images, String stamp, String id) {
    return customUpdate(
      'UPDATE material_page SET image_hashes_json = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<String>(images),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.materialPages},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<TagRow> activeGoals() {
    return customSelect(
      'SELECT * FROM tag WHERE deleted_at IS NULL AND is_pinned = 1 ORDER BY target_date IS NULL, target_date, id DESC',
      variables: [],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Selectable<TagRow> goalById(String id) {
    return customSelect(
      'SELECT * FROM tag WHERE id = ?1 AND deleted_at IS NULL LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Selectable<TagRow> tagsForAnswer(String ids) {
    return customSelect(
      'SELECT * FROM tag WHERE deleted_at IS NULL AND id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Future<int> insertLearningGoal(
    String id,
    String title,
    String? targetDate,
    bool pinned,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO tag (id, name, target_date, is_pinned, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?5, ?5, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(title),
        Variable<String>(targetDate),
        Variable<bool>(pinned),
        Variable<String>(stamp),
      ],
      updates: {this.tags},
    );
  }

  Future<int> updateLearningGoal(
    String title,
    String? targetDate,
    String stamp,
    String goalId,
  ) {
    return customUpdate(
      'UPDATE tag SET name = ?1, target_date = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(title),
        Variable<String>(targetDate),
        Variable<String>(stamp),
        Variable<String>(goalId),
      ],
      updates: {this.tags},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> softDeleteLearningGoal(String? stamp, String goalId) {
    return customUpdate(
      'UPDATE tag SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(goalId)],
      updates: {this.tags},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> restoreLearningGoal(String stamp, String goalId) {
    return customUpdate(
      'UPDATE tag SET deleted_at = NULL, updated_at = ?1 WHERE id = ?2',
      variables: [Variable<String>(stamp), Variable<String>(goalId)],
      updates: {this.tags},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<TagRow> goals() {
    return customSelect(
      'SELECT * FROM tag WHERE deleted_at IS NULL AND is_pinned = 1 ORDER BY target_date IS NULL, target_date, id DESC',
      variables: [],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Selectable<TagRow> allActiveTags() {
    return customSelect(
      'SELECT * FROM tag WHERE deleted_at IS NULL ORDER BY is_pinned DESC, name COLLATE NOCASE, id',
      variables: [],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Selectable<String> unusedTagIds() {
    return customSelect(
      'SELECT t.id FROM tag AS t WHERE t.deleted_at IS NULL AND NOT EXISTS (SELECT 1 AS _c0 FROM link AS l WHERE l.kind = \'tag\' AND l.target_table = \'tag\' AND l.target_id = t.id AND l.deleted_at IS NULL)',
      variables: [],
      readsFrom: {this.tags, this.links},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<TagRow> recentTags(int maxRows) {
    return customSelect(
      'SELECT * FROM tag WHERE deleted_at IS NULL ORDER BY updated_at DESC, id DESC LIMIT ?1',
      variables: [Variable<int>(maxRows)],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Selectable<String> activeTagId(String id) {
    return customSelect(
      'SELECT id FROM tag WHERE id = ?1 AND deleted_at IS NULL',
      variables: [Variable<String>(id)],
      readsFrom: {this.tags},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<TagRow> tagCandidates(String id) {
    return customSelect(
      'SELECT * FROM tag WHERE deleted_at IS NULL OR id = ?1 ORDER BY id',
      variables: [Variable<String>(id)],
      readsFrom: {this.tags},
    ).asyncMap(this.tags.mapFromRow);
  }

  Future<int> setTagPinned(bool pinned, String stamp, String id) {
    return customUpdate(
      'UPDATE tag SET is_pinned = ?1, updated_at = ?2 WHERE id = ?3 AND deleted_at IS NULL',
      variables: [
        Variable<bool>(pinned),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.tags},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> mergeTagAttributes(
    bool pinned,
    String? targetDate,
    String stamp,
    String id,
  ) {
    return customUpdate(
      'UPDATE tag SET is_pinned = is_pinned OR ?1, target_date = COALESCE(?2, target_date), updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<bool>(pinned),
        Variable<String>(targetDate),
        Variable<String>(stamp),
        Variable<String>(id),
      ],
      updates: {this.tags},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<ConversationsByIdsResult> conversationsByIds(String ids) {
    return customSelect(
      'SELECT c.*, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT title FROM material WHERE id = (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AND deleted_at IS NULL) AS material_title, (SELECT COUNT(*) FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL) AS message_count, (SELECT COUNT(*) FROM question AS q WHERE q.deleted_at IS NULL AND (EXISTS (SELECT 1 FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) AND COALESCE(msg.conversation_id, l.target_id) = c.id) OR q.id = (SELECT a.question_id FROM attempt AS a WHERE a.id = c.attempt_id))) AS question_count, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL AND m.role = \'user\' ORDER BY m.created_at, m.id LIMIT 1) AS first_user_message FROM conversation AS c WHERE c.id IN (SELECT value FROM json_each(?1)) AND c.deleted_at IS NULL',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.tags,
        this.links,
        this.conversations,
        this.materialPages,
        this.materials,
        this.messages,
        this.questions,
        this.attempts,
      },
    ).map(
      (QueryRow row) => ConversationsByIdsResult(
        id: row.read<String>('id'),
        attemptId: row.readNullable<String>('attempt_id'),
        title: row.read<String>('title'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        materialTitle: row.readNullable<String>('material_title'),
        messageCount: row.read<int>('message_count'),
        questionCount: row.read<int>('question_count'),
        firstUserMessage: row.readNullable<String>('first_user_message'),
      ),
    );
  }

  Selectable<EvidenceDiscussionTitlesResult> evidenceDiscussionTitles(
    String pattern,
    EvidenceDiscussionTitles$inScope inScope,
    int rowLimit,
  ) {
    var $arrayStartIndex = 3;
    final generatedinScope = $write(
      inScope(alias(this.conversations, 'c'), alias(this.messages, 'm')),
      hasMultipleTables: true,
      startIndex: $arrayStartIndex,
    );
    $arrayStartIndex += generatedinScope.amountOfVariables;
    return customSelect(
      'SELECT c.id, c.title, c.updated_at FROM conversation AS c WHERE (lower(c.title) GLOB lower(?1) OR lower(c.title) GLOB (lower(?1) || \'[^0-9A-Za-z_]*\')) AND EXISTS (SELECT 1 AS _c0 FROM message AS m WHERE m.conversation_id = c.id AND m.role IN (\'user\', \'assistant\') AND ${generatedinScope.sql}) ORDER BY c.updated_at DESC, c.id DESC LIMIT ?2',
      variables: [
        Variable<String>(pattern),
        Variable<int>(rowLimit),
        ...generatedinScope.introducedVariables,
      ],
      readsFrom: {
        this.conversations,
        this.messages,
        ...generatedinScope.watchedTables,
      },
    ).map(
      (QueryRow row) => EvidenceDiscussionTitlesResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        updatedAt: row.read<String>('updated_at'),
      ),
    );
  }

  Selectable<ConversationRecordsResult> conversationRecords(
    String? goalId,
    String? materialId,
    String? beforeUpdatedAt,
    String? beforeId,
    int? rowLimit,
  ) {
    return customSelect(
      'SELECT c.*, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT title FROM material WHERE id = (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AND deleted_at IS NULL) AS material_title, (SELECT COUNT(*) FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL) AS message_count, (SELECT COUNT(*) FROM question AS q WHERE q.deleted_at IS NULL AND (EXISTS (SELECT 1 FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) AND COALESCE(msg.conversation_id, l.target_id) = c.id) OR q.id = (SELECT a.question_id FROM attempt AS a WHERE a.id = c.attempt_id))) AS question_count, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS preview, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL AND m.role = \'user\' ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_user_message, (SELECT m.created_at FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_message_at FROM conversation AS c WHERE c.deleted_at IS NULL AND c.attempt_id IS NULL AND (?1 IS NULL OR EXISTS (SELECT 1 AS _c0 FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 AND t.id = ?1)) AND (?2 IS NULL OR EXISTS (SELECT 1 AS _c1 FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) AND COALESCE(p.material_id, l.target_id) = ?2)) AND (?3 IS NULL OR c.updated_at < ?3 OR (c.updated_at = ?3 AND c.id < ?4)) ORDER BY c.updated_at DESC, c.id DESC LIMIT COALESCE(?5, -1)',
      variables: [
        Variable<String>(goalId),
        Variable<String>(materialId),
        Variable<String>(beforeUpdatedAt),
        Variable<String>(beforeId),
        Variable<int>(rowLimit),
      ],
      readsFrom: {
        this.tags,
        this.links,
        this.conversations,
        this.materialPages,
        this.materials,
        this.messages,
        this.questions,
        this.attempts,
      },
    ).map(
      (QueryRow row) => ConversationRecordsResult(
        id: row.read<String>('id'),
        attemptId: row.readNullable<String>('attempt_id'),
        title: row.read<String>('title'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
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
      'SELECT c.*, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS goal_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT title FROM material WHERE id = (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AND deleted_at IS NULL) AS material_title, (SELECT COUNT(*) FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL) AS message_count, (SELECT COUNT(*) FROM question AS q WHERE q.deleted_at IS NULL AND (EXISTS (SELECT 1 FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) AND COALESCE(msg.conversation_id, l.target_id) = c.id) OR q.id = (SELECT a.question_id FROM attempt AS a WHERE a.id = c.attempt_id))) AS question_count, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS preview, (SELECT m.content FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL AND m.role = \'user\' ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_user_message, (SELECT m.created_at FROM message AS m WHERE m.conversation_id = c.id AND m.deleted_at IS NULL ORDER BY m.created_at DESC, m.id DESC LIMIT 1) AS last_message_at FROM conversation AS c WHERE c.deleted_at IS NULL AND c.attempt_id IS NULL ORDER BY COALESCE(last_message_at, c.updated_at) DESC, c.id DESC LIMIT COALESCE(?1, -1)',
      variables: [Variable<int>(limit)],
      readsFrom: {
        this.tags,
        this.links,
        this.conversations,
        this.materialPages,
        this.materials,
        this.messages,
        this.questions,
        this.attempts,
      },
    ).map(
      (QueryRow row) => RecentlyActiveRecordsResult(
        id: row.read<String>('id'),
        attemptId: row.readNullable<String>('attempt_id'),
        title: row.read<String>('title'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        goalId: row.readNullable<String>('goal_id'),
        materialId: row.readNullable<String>('material_id'),
        materialTitle: row.readNullable<String>('material_title'),
        messageCount: row.read<int>('message_count'),
        questionCount: row.read<int>('question_count'),
        preview: row.readNullable<String>('preview'),
        lastUserMessage: row.readNullable<String>('last_user_message'),
        lastMessageAt: row.readNullable<String>('last_message_at'),
      ),
    );
  }

  Selectable<ConversationRow> conversationForAttempt(String? attemptId) {
    return customSelect(
      'SELECT * FROM conversation WHERE attempt_id = ?1 AND deleted_at IS NULL ORDER BY created_at, id LIMIT 1',
      variables: [Variable<String>(attemptId)],
      readsFrom: {this.conversations},
    ).asyncMap(this.conversations.mapFromRow);
  }

  Future<int> insertConversationRecord(
    String id,
    String? attemptId,
    String title,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO conversation (id, attempt_id, title, created_at, updated_at, deleted_at) VALUES (?1, ?2, ?3, ?4, ?4, NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(attemptId),
        Variable<String>(title),
        Variable<String>(stamp),
      ],
      updates: {this.conversations},
    );
  }

  Future<int> touchConversation(String stamp, String conversationId) {
    return customUpdate(
      'UPDATE conversation SET updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(conversationId)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<ConversationForRestoreResult> conversationForRestore(String id) {
    return customSelect(
      'SELECT title, attempt_id, deleted_at FROM conversation WHERE id = ?1',
      variables: [Variable<String>(id)],
      readsFrom: {this.conversations},
    ).map(
      (QueryRow row) => ConversationForRestoreResult(
        title: row.read<String>('title'),
        attemptId: row.readNullable<String>('attempt_id'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<AttemptsForConversationsResult> attemptsForConversations(
    String ids,
  ) {
    return customSelect(
      'SELECT id, attempt_id FROM conversation WHERE attempt_id IS NOT NULL AND id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.conversations},
    ).map(
      (QueryRow row) => AttemptsForConversationsResult(
        id: row.read<String>('id'),
        attemptId: row.readNullable<String>('attempt_id'),
      ),
    );
  }

  Selectable<String> helpThreadQuestionId(String conversationId) {
    return customSelect(
      'SELECT a.question_id FROM conversation AS c JOIN attempt AS a ON a.id = c.attempt_id WHERE c.id = ?1 LIMIT 1',
      variables: [Variable<String>(conversationId)],
      readsFrom: {this.attempts, this.conversations},
    ).map((QueryRow row) => row.read<String>('question_id'));
  }

  Selectable<bool> libraryIsEmpty() {
    return customSelect(
      'SELECT NOT (EXISTS (SELECT 1 AS _c0 FROM question WHERE deleted_at IS NULL) OR EXISTS (SELECT 1 AS _c1 FROM material WHERE deleted_at IS NULL) OR EXISTS (SELECT 1 AS _c2 FROM conversation WHERE deleted_at IS NULL) OR EXISTS (SELECT 1 AS _c3 FROM plan_item WHERE deleted_at IS NULL) OR EXISTS (SELECT 1 AS _c4 FROM tag WHERE deleted_at IS NULL AND is_pinned = 1)) AS empty',
      variables: [],
      readsFrom: {
        this.questions,
        this.materials,
        this.conversations,
        this.planItems,
        this.tags,
      },
    ).map((QueryRow row) => row.read<bool>('empty'));
  }

  Selectable<String> followupImageHashes(
    String conversationId,
    String currentId,
    String sourceId,
  ) {
    return customSelect(
      'SELECT src.image_hashes_json FROM message AS src JOIN conversation AS c ON c.id = src.conversation_id JOIN message AS current_msg ON current_msg.conversation_id = c.id WHERE c.id = ?1 AND c.deleted_at IS NULL AND current_msg.id = ?2 AND current_msg.role = \'user\' AND current_msg.deleted_at IS NULL AND src.id = ?3 AND src.deleted_at IS NULL AND src.id = (SELECT prior.id FROM message AS prior WHERE prior.conversation_id = c.id AND prior.role = \'user\' AND (prior.created_at, prior.id) < (current_msg.created_at, current_msg.id) ORDER BY prior.created_at DESC, prior.id DESC LIMIT 1)',
      variables: [
        Variable<String>(conversationId),
        Variable<String>(currentId),
        Variable<String>(sourceId),
      ],
      readsFrom: {this.messages, this.conversations},
    ).map((QueryRow row) => row.read<String>('image_hashes_json'));
  }

  Selectable<TrashedTagsResult> trashedTags() {
    return customSelect(
      'SELECT id, name, deleted_at FROM tag WHERE deleted_at IS NOT NULL AND name != \'\'',
      variables: [],
      readsFrom: {this.tags},
    ).map(
      (QueryRow row) => TrashedTagsResult(
        id: row.read<String>('id'),
        name: row.read<String>('name'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<TrashedItemsResult> trashedItems() {
    return customSelect(
      'SELECT id, title, deleted_at FROM plan_item WHERE deleted_at IS NOT NULL AND title != \'\'',
      variables: [],
      readsFrom: {this.planItems},
    ).map(
      (QueryRow row) => TrashedItemsResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<TrashedMemoriesResult> trashedMemories() {
    return customSelect(
      'SELECT id, content, deleted_at FROM memory WHERE deleted_at IS NOT NULL AND content != \'\'',
      variables: [],
      readsFrom: {this.memories},
    ).map(
      (QueryRow row) => TrashedMemoriesResult(
        id: row.read<String>('id'),
        content: row.read<String>('content'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<TrashedQuestionsResult> trashedQuestions() {
    return customSelect(
      'SELECT id, stem, image_hashes_json, deleted_at FROM question WHERE deleted_at IS NOT NULL',
      variables: [],
      readsFrom: {this.questions},
    ).map(
      (QueryRow row) => TrashedQuestionsResult(
        id: row.read<String>('id'),
        stem: row.read<String>('stem'),
        imageHashesJson: row.read<String>('image_hashes_json'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<TrashQuestionImagesResult> trashQuestionImages(String ids) {
    return customSelect(
      'SELECT a.question_id, a.image_hashes_json FROM attempt AS a JOIN question AS q ON q.id = a.question_id AND q.deleted_at = a.deleted_at WHERE a.question_id IN (SELECT value FROM json_each(?1)) AND a.image_hashes_json NOT IN (\'\', \'[]\') UNION ALL SELECT a.question_id, m.image_hashes_json FROM attempt AS a JOIN question AS q ON q.id = a.question_id AND q.deleted_at = a.deleted_at JOIN conversation AS c ON c.attempt_id = a.id AND c.deleted_at = q.deleted_at JOIN message AS m ON m.conversation_id = c.id AND m.deleted_at = q.deleted_at WHERE a.question_id IN (SELECT value FROM json_each(?1)) AND m.image_hashes_json NOT IN (\'\', \'[]\')',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.attempts,
        this.questions,
        this.messages,
        this.conversations,
      },
    ).map(
      (QueryRow row) => TrashQuestionImagesResult(
        questionId: row.read<String>('question_id'),
        imageHashesJson: row.read<String>('image_hashes_json'),
      ),
    );
  }

  Selectable<TrashedMaterialsResult> trashedMaterials() {
    return customSelect(
      'SELECT id, title, source_file_hash, deleted_at FROM material WHERE deleted_at IS NOT NULL AND title != \'\'',
      variables: [],
      readsFrom: {this.materials},
    ).map(
      (QueryRow row) => TrashedMaterialsResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        sourceFileHash: row.readNullable<String>('source_file_hash'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<TrashPagesResult> trashPages(String ids) {
    return customSelect(
      'SELECT material_id, image_hashes_json FROM material_page WHERE material_id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => TrashPagesResult(
        materialId: row.read<String>('material_id'),
        imageHashesJson: row.read<String>('image_hashes_json'),
      ),
    );
  }

  Selectable<TrashedConversationsResult> trashedConversations() {
    return customSelect(
      'SELECT id, title, attempt_id, deleted_at FROM conversation WHERE deleted_at IS NOT NULL AND attempt_id IS NULL',
      variables: [],
      readsFrom: {this.conversations},
    ).map(
      (QueryRow row) => TrashedConversationsResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        attemptId: row.readNullable<String>('attempt_id'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<TrashMessagesResult> trashMessages(String ids) {
    return customSelect(
      'SELECT conversation_id, image_hashes_json, deleted_at FROM message WHERE conversation_id IN (SELECT value FROM json_each(?1)) AND deleted_at IS NOT NULL',
      variables: [Variable<String>(ids)],
      readsFrom: {this.messages},
    ).map(
      (QueryRow row) => TrashMessagesResult(
        conversationId: row.read<String>('conversation_id'),
        imageHashesJson: row.read<String>('image_hashes_json'),
        deletedAt: row.readNullable<String>('deleted_at'),
      ),
    );
  }

  Selectable<String> pagesOf(String materialId) {
    return customSelect(
      'SELECT id FROM material_page WHERE material_id = ?1',
      variables: [Variable<String>(materialId)],
      readsFrom: {this.materialPages},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<String> attemptsOf(String questionId) {
    return customSelect(
      'SELECT id FROM attempt WHERE question_id = ?1',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.attempts},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<String> messagesOf(String ids) {
    return customSelect(
      'SELECT id FROM message WHERE conversation_id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.messages},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<String> discussionsOf(String ids) {
    return customSelect(
      'SELECT id FROM conversation WHERE attempt_id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.conversations},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<int> pendingDeletes(String targets) {
    return customSelect(
      'SELECT 1 AS _c0 FROM sync_outbox AS o JOIN json_each(?1) AS t ON o.table_name = json_extract(t.value, \'\$[0]\') AND o.row_id = json_extract(t.value, \'\$[1]\') LIMIT 1',
      variables: [Variable<String>(targets)],
      readsFrom: {this.syncOutbox},
    ).map((QueryRow row) => row.read<int>('_c0'));
  }

  Selectable<String> activeLinkIds(String targets) {
    return customSelect(
      'WITH targets (tbl, key_id) AS (SELECT CAST(json_extract(value, \'\$[0]\') AS TEXT), CAST(json_extract(value, \'\$[1]\') AS TEXT) FROM json_each(?1)) SELECT id FROM link WHERE deleted_at IS NULL AND ((source_table, source_id) IN (SELECT tbl, key_id FROM targets) OR (target_table, target_id) IN (SELECT tbl, key_id FROM targets))',
      variables: [Variable<String>(targets)],
      readsFrom: {this.links},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Future<int> purgeAttempt(String id) {
    return customUpdate(
      'DELETE FROM attempt WHERE id = ?1',
      variables: [Variable<String>(id)],
      updates: {this.attempts},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> purgeConversation(String id) {
    return customUpdate(
      'DELETE FROM conversation WHERE id = ?1',
      variables: [Variable<String>(id)],
      updates: {this.conversations},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> purgeMessage(String id) {
    return customUpdate(
      'DELETE FROM message WHERE id = ?1',
      variables: [Variable<String>(id)],
      updates: {this.messages},
      updateKind: UpdateKind.delete,
    );
  }

  Future<int> purgeMaterialPage(String id) {
    return customUpdate(
      'DELETE FROM material_page WHERE id = ?1',
      variables: [Variable<String>(id)],
      updates: {this.materialPages},
      updateKind: UpdateKind.delete,
    );
  }

  Selectable<String?> trashDeletion(String tbl, String id) {
    return customSelect(
      'SELECT deleted_at FROM tag WHERE ?1 = \'tag\' AND id = ?2 AND name != \'\' UNION ALL SELECT deleted_at FROM plan_item WHERE ?1 = \'plan_item\' AND id = ?2 AND title != \'\' UNION ALL SELECT deleted_at FROM memory WHERE ?1 = \'memory\' AND id = ?2 AND content != \'\' UNION ALL SELECT deleted_at FROM question WHERE ?1 = \'question\' AND id = ?2 AND (trim(stem) != \'\' OR image_hashes_json NOT IN (\'\', \'[]\')) UNION ALL SELECT deleted_at FROM material WHERE ?1 = \'material\' AND id = ?2 AND title != \'\' UNION ALL SELECT deleted_at FROM conversation WHERE ?1 = \'conversation\' AND id = ?2 AND attempt_id IS NULL AND (trim(title) != \'\' OR EXISTS (SELECT 1 FROM message WHERE conversation_id = ?2 AND deleted_at IS NOT NULL))',
      variables: [Variable<String>(tbl), Variable<String>(id)],
      readsFrom: {
        this.tags,
        this.planItems,
        this.memories,
        this.questions,
        this.materials,
        this.conversations,
        this.messages,
      },
    ).map((QueryRow row) => row.readNullable<String>('deleted_at'));
  }

  Future<int> clearDeletedTag(String stamp, String id) {
    return customUpdate(
      'UPDATE tag SET name = \'\', target_date = NULL, is_pinned = 0, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NOT NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.tags},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> clearDeletedMaterial(String stamp, String id) {
    return customUpdate(
      'UPDATE material SET title = \'\', source_file_name = NULL, source_file_hash = NULL, last_read_page = 1, outline_json = NULL, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NOT NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.materials},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> clearDeletedQuestion(String stamp, String id) {
    return customUpdate(
      'UPDATE question SET stem = \'\', image_hashes_json = \'[]\', reference_solution = \'\', mastery = \'unmastered\', interval_days = 0, next_review_at = NULL, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NOT NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.questions},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> clearDeletedItem(String stamp, String id) {
    return customUpdate(
      'UPDATE plan_item SET title = \'\', status = \'todo\', start_at = NULL, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NOT NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.planItems},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> clearDeletedMemory(String stamp, String id) {
    return customUpdate(
      'UPDATE memory SET content = \'\', is_pinned = 0, valid_until = NULL, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NOT NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.memories},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> clearDeletedConversation(String stamp, String id) {
    return customUpdate(
      'UPDATE conversation SET attempt_id = NULL, title = \'\', updated_at = ?1 WHERE id = ?2 AND deleted_at IS NOT NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.conversations},
      updateKind: UpdateKind.update,
    );
  }

  Selectable<IndexPagesResult> indexPages() {
    return customSelect(
      'SELECT mp.id, mp.material_id, mp.page_no, mp.updated_at, length(mp.content) AS content_length, length(CAST(mp.content AS BLOB)) AS content_bytes FROM material_page AS mp JOIN material AS m ON m.id = mp.material_id WHERE mp.deleted_at IS NULL AND m.deleted_at IS NULL AND trim(mp.content, char(9, 10, 11, 12, 13, 32)) <> \'\' ORDER BY mp.updated_at DESC, mp.material_id, mp.page_no',
      variables: [],
      readsFrom: {this.materialPages, this.materials},
    ).map(
      (QueryRow row) => IndexPagesResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
        updatedAt: row.read<String>('updated_at'),
        contentLength: row.read<int>('content_length'),
        contentBytes: row.read<int>('content_bytes'),
      ),
    );
  }

  Selectable<IndexQuestionsResult> indexQuestions() {
    return customSelect(
      'SELECT q.id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS page_no, q.updated_at, length(q.stem) AS stem_length, length(q.reference_solution) AS solution_length, length(CAST(q.stem AS BLOB)) AS stem_bytes, length(CAST(q.reference_solution AS BLOB)) AS solution_bytes FROM question AS q WHERE q.deleted_at IS NULL AND (trim(coalesce(q.stem, \'\'), char(9, 10, 11, 12, 13, 32)) <> \'\' OR trim(coalesce(q.reference_solution, \'\'), char(9, 10, 11, 12, 13, 32)) <> \'\') ORDER BY q.updated_at DESC, q.id DESC',
      variables: [],
      readsFrom: {
        this.questions,
        this.messages,
        this.links,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => IndexQuestionsResult(
        id: row.read<String>('id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
        updatedAt: row.read<String>('updated_at'),
        stemLength: row.read<int>('stem_length'),
        solutionLength: row.read<int>('solution_length'),
        stemBytes: row.read<int>('stem_bytes'),
        solutionBytes: row.read<int>('solution_bytes'),
      ),
    );
  }

  Selectable<IndexMessagesResult> indexMessages() {
    return customSelect(
      'SELECT m.id, m.conversation_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, m.created_at, m.updated_at, length(m.content) AS content_length, length(CAST(m.content AS BLOB)) AS content_bytes FROM message AS m JOIN conversation AS c ON c.id = m.conversation_id WHERE m.deleted_at IS NULL AND c.deleted_at IS NULL AND m.content <> \'\' ORDER BY m.created_at DESC, m.id DESC',
      variables: [],
      readsFrom: {
        this.messages,
        this.materialPages,
        this.links,
        this.conversations,
      },
    ).map(
      (QueryRow row) => IndexMessagesResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        contentLength: row.read<int>('content_length'),
        contentBytes: row.read<int>('content_bytes'),
      ),
    );
  }

  Selectable<IndexAnswersResult> indexAnswers() {
    return customSelect(
      'SELECT a.id, a.question_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, a.submitted_at, a.updated_at, length(a.answer_text) AS answer_length, length(a.approach) AS solution_length, length(a.feedback) AS feedback_length, length(CAST(a.answer_text AS BLOB)) AS answer_bytes, length(CAST(a.approach AS BLOB)) AS solution_bytes, length(CAST(a.feedback AS BLOB)) AS feedback_bytes FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL AND (trim(coalesce(a.answer_text, \'\'), char(9, 10, 11, 12, 13, 32)) <> \'\' OR trim(coalesce(a.approach, \'\'), char(9, 10, 11, 12, 13, 32)) <> \'\' OR trim(coalesce(a.feedback, \'\'), char(9, 10, 11, 12, 13, 32)) <> \'\') ORDER BY a.submitted_at DESC, a.id DESC',
      variables: [],
      readsFrom: {
        this.attempts,
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => IndexAnswersResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
        submittedAt: row.readNullable<String>('submitted_at'),
        updatedAt: row.read<String>('updated_at'),
        answerLength: row.read<int>('answer_length'),
        solutionLength: row.read<int>('solution_length'),
        feedbackLength: row.read<int>('feedback_length'),
        answerBytes: row.read<int>('answer_bytes'),
        solutionBytes: row.read<int>('solution_bytes'),
        feedbackBytes: row.read<int>('feedback_bytes'),
      ),
    );
  }

  Selectable<IndexQuestionRefsResult> indexQuestionRefs(String ids) {
    return customSelect(
      'SELECT q.id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS page_no FROM question AS q WHERE q.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.questions,
        this.messages,
        this.links,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => IndexQuestionRefsResult(
        id: row.read<String>('id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
        pageNo: row.readNullable<int>('page_no'),
      ),
    );
  }

  Selectable<IndexAttemptsByQuestionResult> indexAttemptsByQuestion(
    String ids,
  ) {
    return customSelect(
      'SELECT a.id, a.question_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.question_id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.attempts,
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => IndexAttemptsByQuestionResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<IndexMessageRefsResult> indexMessageRefs(String ids) {
    return customSelect(
      'SELECT m.id, m.conversation_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM message AS m LEFT JOIN conversation AS c ON c.id = m.conversation_id WHERE m.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.messages,
        this.materialPages,
        this.links,
        this.conversations,
      },
    ).map(
      (QueryRow row) => IndexMessageRefsResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<IndexAttemptRefsResult> indexAttemptRefs(String ids) {
    return customSelect(
      'SELECT a.id, a.question_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM attempt AS a LEFT JOIN question AS q ON q.id = a.question_id WHERE a.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.attempts,
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => IndexAttemptRefsResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<String> indexedMaterialIds(String ids) {
    return customSelect(
      'SELECT id FROM material WHERE id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.materials},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<IndexPagesByMaterialResult> indexPagesByMaterial(String ids) {
    return customSelect(
      'SELECT id, material_id, page_no FROM material_page WHERE material_id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.materialPages},
    ).map(
      (QueryRow row) => IndexPagesByMaterialResult(
        id: row.read<String>('id'),
        materialId: row.read<String>('material_id'),
        pageNo: row.read<int>('page_no'),
      ),
    );
  }

  Selectable<String> indexedConversationIds(String ids) {
    return customSelect(
      'SELECT id FROM conversation WHERE id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.conversations},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<IndexMessagesByConversationResult> indexMessagesByConversation(
    String ids,
  ) {
    return customSelect(
      'SELECT m.id, m.conversation_id, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'conversation\' AND l.source_id = c.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM message AS m LEFT JOIN conversation AS c ON c.id = m.conversation_id WHERE m.conversation_id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {
        this.messages,
        this.materialPages,
        this.links,
        this.conversations,
      },
    ).map(
      (QueryRow row) => IndexMessagesByConversationResult(
        id: row.read<String>('id'),
        conversationId: row.read<String>('conversation_id'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<ReplacementLinksResult> replacementLinks(
    String sourceTable,
    String sourceId,
    String kind,
    bool? pinned,
  ) {
    return customSelect(
      'SELECT l.id, l.target_table, l.target_id FROM link AS l WHERE l.source_table = ?1 AND l.source_id = ?2 AND l.kind = ?3 AND l.deleted_at IS NULL AND (?4 IS NULL OR EXISTS (SELECT 1 AS _c0 FROM tag AS t WHERE t.id = l.target_id AND t.is_pinned = ?4 AND t.deleted_at IS NULL))',
      variables: [
        Variable<String>(sourceTable),
        Variable<String>(sourceId),
        Variable<String>(kind),
        Variable<bool>(pinned),
      ],
      readsFrom: {this.links, this.tags},
    ).map(
      (QueryRow row) => ReplacementLinksResult(
        id: row.read<String>('id'),
        targetTable: row.read<String>('target_table'),
        targetId: row.read<String>('target_id'),
      ),
    );
  }

  Selectable<String> regularTagIds(String sourceTable, String sourceId) {
    return customSelect(
      'SELECT l.target_id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = ?1 AND l.source_id = ?2 AND l.kind = \'tag\' AND l.target_table = \'tag\' AND l.deleted_at IS NULL AND t.deleted_at IS NULL AND t.is_pinned = 0',
      variables: [Variable<String>(sourceTable), Variable<String>(sourceId)],
      readsFrom: {this.links, this.tags},
    ).map((QueryRow row) => row.read<String>('target_id'));
  }

  Selectable<RelationsForIdsResult> relationsForIds(
    String sourceTable,
    String sourceIds,
  ) {
    return customSelect(
      'SELECT l.source_id, l.kind, l.target_id, l.target_table, t.name AS tag_name, t.is_pinned AS tag_pinned, t.target_date AS tag_target_date, t.created_at AS tag_created_at, p.page_no AS page_no, p.material_id AS page_material_id, m.id AS material_id, msg.conversation_id AS message_conversation_id, q.id AS question_id FROM link AS l LEFT JOIN tag AS t ON l.target_table = \'tag\' AND t.id = l.target_id AND t.deleted_at IS NULL LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL LEFT JOIN material AS m ON (l.target_table = \'material\' OR p.id IS NOT NULL) AND m.id = COALESCE(p.material_id, l.target_id) AND m.deleted_at IS NULL LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL LEFT JOIN question AS q ON l.target_table = \'question\' AND q.id = l.target_id AND q.deleted_at IS NULL WHERE l.source_table = ?1 AND l.deleted_at IS NULL AND l.source_id IN (SELECT value FROM json_each(?2)) ORDER BY l.created_at DESC, l.id',
      variables: [Variable<String>(sourceTable), Variable<String>(sourceIds)],
      readsFrom: {
        this.links,
        this.tags,
        this.materialPages,
        this.materials,
        this.messages,
        this.questions,
      },
    ).map(
      (QueryRow row) => RelationsForIdsResult(
        sourceId: row.read<String>('source_id'),
        kind: row.read<String>('kind'),
        targetId: row.read<String>('target_id'),
        targetTable: row.read<String>('target_table'),
        tagName: row.readNullable<String>('tag_name'),
        tagPinned: row.readNullable<bool>('tag_pinned'),
        tagTargetDate: row.readNullable<String>('tag_target_date'),
        tagCreatedAt: row.readNullable<String>('tag_created_at'),
        pageNo: row.readNullable<int>('page_no'),
        pageMaterialId: row.readNullable<String>('page_material_id'),
        materialId: row.readNullable<String>('material_id'),
        messageConversationId: row.readNullable<String>(
          'message_conversation_id',
        ),
        questionId: row.readNullable<String>('question_id'),
      ),
    );
  }

  Selectable<DiscussionsForPageResult> discussionsForPage(String pageId) {
    return customSelect(
      'SELECT c.id, c.title, msg.id AS message_id, msg.created_at, substr(msg.content, 1, 120) AS excerpt FROM link AS l JOIN material_page AS p ON p.id = l.target_id AND p.deleted_at IS NULL JOIN material AS m ON m.id = p.material_id AND m.deleted_at IS NULL JOIN conversation AS c ON c.id = l.source_id AND c.deleted_at IS NULL JOIN message AS msg ON msg.id = (SELECT u.id FROM message AS u WHERE u.conversation_id = c.id AND u.role = \'user\' AND u.deleted_at IS NULL ORDER BY u.created_at, u.id LIMIT 1) WHERE l.target_table = \'material_page\' AND l.target_id = ?1 AND l.kind = \'about\' AND l.source_table = \'conversation\' AND l.deleted_at IS NULL AND (c.attempt_id IS NULL OR EXISTS (SELECT 1 AS _c0 FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.id = c.attempt_id AND a.deleted_at IS NULL AND q.deleted_at IS NULL)) ORDER BY c.updated_at DESC, c.id DESC',
      variables: [Variable<String>(pageId)],
      readsFrom: {
        this.conversations,
        this.messages,
        this.links,
        this.materialPages,
        this.materials,
        this.attempts,
        this.questions,
      },
    ).map(
      (QueryRow row) => DiscussionsForPageResult(
        id: row.read<String>('id'),
        title: row.read<String>('title'),
        messageId: row.read<String>('message_id'),
        createdAt: row.read<String>('created_at'),
        excerpt: row.read<String>('excerpt'),
      ),
    );
  }

  Selectable<SavedMessageNotesResult> savedMessageNotes(String targets) {
    return customSelect(
      'SELECT l.target_id AS message_id, m.id AS material_id, m.title, l.updated_at, a.expires_at FROM json_each(?1) AS t JOIN link AS l ON l.target_table = \'message\' AND l.target_id = t."key" AND l.kind = \'origin\' AND l.deleted_at IS NULL AND l.source_table = \'material\' AND l.source_id = json_extract(t.value, \'\$[0]\') JOIN material AS m ON m.id = l.source_id AND m.source_kind = \'note\' AND m.deleted_at IS NULL LEFT JOIN action_receipt AS a ON a.id = json_extract(t.value, \'\$[1]\')',
      variables: [Variable<String>(targets)],
      readsFrom: {this.links, this.materials, this.actionReceipts},
    ).map(
      (QueryRow row) => SavedMessageNotesResult(
        messageId: row.read<String>('message_id'),
        materialId: row.read<String>('material_id'),
        title: row.read<String>('title'),
        updatedAt: row.read<String>('updated_at'),
        expiresAt: row.readNullable<String>('expires_at'),
      ),
    );
  }

  Selectable<String> deletedNoteLinkIds(String noteId, String? deletionTime) {
    return customSelect(
      'SELECT l.id FROM link AS l JOIN material AS m ON m.id = l.source_id WHERE l.source_table = \'material\' AND l.source_id = ?1 AND l.kind IN (\'origin\', \'tag\') AND l.deleted_at = ?2 AND m.source_kind = \'note\'',
      variables: [Variable<String>(noteId), Variable<String>(deletionTime)],
      readsFrom: {this.links, this.materials},
    ).map((QueryRow row) => row.read<String>('id'));
  }

  Selectable<NoteOriginsResult> noteOrigins(String materialId) {
    return customSelect(
      'SELECT l.target_table, l.target_id, msg.conversation_id AS message_conversation_id, msg.role AS message_role, msg.created_at AS message_created_at, CASE WHEN msg.deleted_at IS NULL AND c.id IS NOT NULL AND c.deleted_at IS NULL THEN substr(msg.content, 1, 120) END AS message_excerpt, CASE WHEN msg.role = \'assistant\' AND msg.deleted_at IS NULL AND c.id IS NOT NULL AND c.deleted_at IS NULL AND json_valid(msg.structured_json) THEN CAST(json_object(\'citations\', json_extract(msg.structured_json, \'\$.citations\')) AS TEXT) END AS message_citations, msg.deleted_at AS message_deleted_at, c.title AS message_conversation_title, c.deleted_at AS message_conversation_deleted_at, q.stem AS question_stem, q.deleted_at AS question_deleted_at, p.page_no AS page_no, p.deleted_at AS page_deleted_at, p.material_id AS page_material_id, pm.title AS page_material_title, pm.deleted_at AS page_material_deleted_at, cv.title AS conversation_title, cv.deleted_at AS conversation_deleted_at FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id LEFT JOIN conversation AS c ON c.id = msg.conversation_id LEFT JOIN question AS q ON l.target_table = \'question\' AND q.id = l.target_id LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id LEFT JOIN material AS pm ON pm.id = p.material_id LEFT JOIN conversation AS cv ON l.target_table = \'conversation\' AND cv.id = l.target_id WHERE l.source_table = \'material\' AND l.source_id = ?1 AND l.kind = \'origin\' AND l.deleted_at IS NULL ORDER BY l.created_at ASC, l.id',
      variables: [Variable<String>(materialId)],
      readsFrom: {
        this.links,
        this.messages,
        this.conversations,
        this.questions,
        this.materialPages,
        this.materials,
      },
    ).map(
      (QueryRow row) => NoteOriginsResult(
        targetTable: row.read<String>('target_table'),
        targetId: row.read<String>('target_id'),
        messageConversationId: row.readNullable<String>(
          'message_conversation_id',
        ),
        messageRole: row.readNullable<String>('message_role'),
        messageCreatedAt: row.readNullable<String>('message_created_at'),
        messageExcerpt: row.readNullable<String>('message_excerpt'),
        messageCitations: row.readNullable<String>('message_citations'),
        messageDeletedAt: row.readNullable<String>('message_deleted_at'),
        messageConversationTitle: row.readNullable<String>(
          'message_conversation_title',
        ),
        messageConversationDeletedAt: row.readNullable<String>(
          'message_conversation_deleted_at',
        ),
        questionStem: row.readNullable<String>('question_stem'),
        questionDeletedAt: row.readNullable<String>('question_deleted_at'),
        pageNo: row.readNullable<int>('page_no'),
        pageDeletedAt: row.readNullable<String>('page_deleted_at'),
        pageMaterialId: row.readNullable<String>('page_material_id'),
        pageMaterialTitle: row.readNullable<String>('page_material_title'),
        pageMaterialDeletedAt: row.readNullable<String>(
          'page_material_deleted_at',
        ),
        conversationTitle: row.readNullable<String>('conversation_title'),
        conversationDeletedAt: row.readNullable<String>(
          'conversation_deleted_at',
        ),
      ),
    );
  }

  Selectable<LiveLinkEndpointsResult> liveLinkEndpoints() {
    return customSelect(
      'SELECT id, source_table, source_id, target_table, target_id FROM link WHERE deleted_at IS NULL',
      variables: [],
      readsFrom: {this.links},
    ).map(
      (QueryRow row) => LiveLinkEndpointsResult(
        id: row.read<String>('id'),
        sourceTable: row.read<String>('source_table'),
        sourceId: row.read<String>('source_id'),
        targetTable: row.read<String>('target_table'),
        targetId: row.read<String>('target_id'),
      ),
    );
  }

  Future<int> softDeleteLink(String? stamp, String id) {
    return customUpdate(
      'UPDATE link SET deleted_at = ?1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.links},
      updateKind: UpdateKind.update,
    );
  }

  Future<List<String>> putLink(
    String id,
    String kind,
    String sourceTable,
    String sourceId,
    String targetTable,
    String targetId,
    String stamp,
  ) {
    return customWriteReturning(
      'INSERT INTO link (id, kind, source_table, source_id, target_table, target_id, created_at, updated_at) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?7) ON CONFLICT (id) DO UPDATE SET deleted_at = NULL, updated_at = excluded.updated_at WHERE link.deleted_at IS NOT NULL RETURNING id',
      variables: [
        Variable<String>(id),
        Variable<String>(kind),
        Variable<String>(sourceTable),
        Variable<String>(sourceId),
        Variable<String>(targetTable),
        Variable<String>(targetId),
        Variable<String>(stamp),
      ],
      updates: {this.links},
    ).then(
      (rows) => rows.map((QueryRow row) => row.read<String>('id')).toList(),
    );
  }

  Selectable<AttemptRow> attemptById(String id) {
    return customSelect(
      'SELECT * FROM attempt WHERE id = ?1 AND deleted_at IS NULL AND EXISTS (SELECT 1 AS _c0 FROM question AS q WHERE q.id = attempt.question_id AND q.deleted_at IS NULL) LIMIT 1',
      variables: [Variable<String>(id)],
      readsFrom: {this.attempts, this.questions},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> attemptsForAnswer(String ids) {
    return customSelect(
      'SELECT a.* FROM attempt AS a JOIN question AS q ON a.question_id = q.id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(ids)],
      readsFrom: {this.attempts, this.questions},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Selectable<AttemptRow> attemptsForQuestion(String questionId) {
    return customSelect(
      'SELECT * FROM attempt WHERE question_id = ?1 AND deleted_at IS NULL AND EXISTS (SELECT 1 AS _c0 FROM question AS q WHERE q.id = ?1 AND q.deleted_at IS NULL) ORDER BY COALESCE(submitted_at, updated_at) DESC, id DESC',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.attempts, this.questions},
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
      'SELECT * FROM attempt WHERE question_id = ?1 AND deleted_at IS NULL AND submitted_at IS NULL AND EXISTS (SELECT 1 AS _c0 FROM question AS q WHERE q.id = ?1 AND q.deleted_at IS NULL) ORDER BY updated_at DESC, id DESC LIMIT 1',
      variables: [Variable<String>(questionId)],
      readsFrom: {this.attempts, this.questions},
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
      'SELECT * FROM attempt AS a WHERE a.deleted_at IS NULL AND a.submitted_at IS NULL AND EXISTS (SELECT 1 AS _c0 FROM question AS q WHERE q.id = a.question_id AND q.deleted_at IS NULL) AND a.question_id IN (SELECT value FROM json_each(?1)) AND a.id = (SELECT b.id FROM attempt AS b WHERE b.question_id = a.question_id AND b.deleted_at IS NULL AND b.submitted_at IS NULL ORDER BY b.updated_at DESC, b.id DESC LIMIT 1)',
      variables: [Variable<String>(questionIds)],
      readsFrom: {this.attempts, this.questions},
    ).asyncMap(this.attempts.mapFromRow);
  }

  Future<int> insertOpenAttempt(
    String id,
    String questionId,
    String answerText,
    String imageHashesJson,
    String approach,
    String stamp,
  ) {
    return customInsert(
      'INSERT INTO attempt (id, question_id, answer_text, image_hashes_json, approach, is_correct, used_hint, feedback, grading_json, submitted_at, created_at, updated_at, deleted_at) SELECT ?1, ?2, ?3, ?4, ?5, NULL, 0, \'\', NULL, NULL, ?6, ?6, NULL WHERE EXISTS (SELECT 1 FROM question AS q WHERE q.id = ?2 AND q.deleted_at IS NULL) AND NOT EXISTS (SELECT 1 FROM attempt WHERE question_id = ?2 AND deleted_at IS NULL AND submitted_at IS NULL)',
      variables: [
        Variable<String>(id),
        Variable<String>(questionId),
        Variable<String>(answerText),
        Variable<String>(imageHashesJson),
        Variable<String>(approach),
        Variable<String>(stamp),
      ],
      updates: {this.attempts},
    );
  }

  Future<int> saveOpenAttemptDraft(
    String answerText,
    String imageHashesJson,
    String approach,
    String? gradingJson,
    String feedback,
    String stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET answer_text = ?1, image_hashes_json = ?2, approach = ?3, grading_json = ?4, feedback = ?5, updated_at = ?6 WHERE id = ?7 AND deleted_at IS NULL AND submitted_at IS NULL',
      variables: [
        Variable<String>(answerText),
        Variable<String>(imageHashesJson),
        Variable<String>(approach),
        Variable<String>(gradingJson),
        Variable<String>(feedback),
        Variable<String>(stamp),
        Variable<String>(attemptId),
      ],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> markAttemptUsedHint(String stamp, String attemptId) {
    return customUpdate(
      'UPDATE attempt SET used_hint = 1, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(attemptId)],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  Future<int> setAttemptModelAssessment(
    String? gradingJson,
    String feedback,
    String stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET grading_json = ?1, feedback = ?2, updated_at = ?3 WHERE id = ?4 AND deleted_at IS NULL',
      variables: [
        Variable<String>(gradingJson),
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
    String imageHashesJson,
    String approach,
    String? gradingJson,
    String feedback,
    bool? isCorrect,
    String? stamp,
    String attemptId,
  ) {
    return customUpdate(
      'UPDATE attempt SET answer_text = ?1, image_hashes_json = ?2, approach = ?3, grading_json = ?4, feedback = ?5, is_correct = ?6, submitted_at = ?7, updated_at = ?7 WHERE id = ?8 AND deleted_at IS NULL AND submitted_at IS NULL',
      variables: [
        Variable<String>(answerText),
        Variable<String>(imageHashesJson),
        Variable<String>(approach),
        Variable<String>(gradingJson),
        Variable<String>(feedback),
        Variable<bool>(isCorrect),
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
      'SELECT a.id, a.question_id, a.answer_text, a.approach, a.feedback, a.submitted_at, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL ORDER BY a.submitted_at DESC, a.id DESC',
      variables: [],
      readsFrom: {
        this.attempts,
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceAnswerSourcesResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        answerText: row.read<String>('answer_text'),
        approach: row.read<String>('approach'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<EvidenceAnswerSourceResult> evidenceAnswerSource(
    String attemptId,
  ) {
    return customSelect(
      'SELECT a.answer_text, a.approach, a.feedback, a.submitted_at FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.id = ?1 AND a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL LIMIT 1',
      variables: [Variable<String>(attemptId)],
      readsFrom: {this.attempts, this.questions},
    ).map(
      (QueryRow row) => EvidenceAnswerSourceResult(
        answerText: row.read<String>('answer_text'),
        approach: row.read<String>('approach'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
      ),
    );
  }

  Selectable<EvidenceAttemptSourceByIdResult> evidenceAttemptSourceById(
    String attemptId,
  ) {
    return customSelect(
      'SELECT a.answer_text, a.approach, a.feedback, a.submitted_at, a.question_id, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.id = ?1 AND a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL LIMIT 1',
      variables: [Variable<String>(attemptId)],
      readsFrom: {
        this.attempts,
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceAttemptSourceByIdResult(
        answerText: row.read<String>('answer_text'),
        approach: row.read<String>('approach'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        questionId: row.read<String>('question_id'),
        originLink: row.readNullable<String>('origin_link'),
        materialId: row.readNullable<String>('material_id'),
      ),
    );
  }

  Selectable<EvidenceAnswersCurrentResult> evidenceAnswersCurrent(
    String attemptIds,
  ) {
    return customSelect(
      'SELECT a.id, a.question_id, a.answer_text, a.approach, a.feedback, a.submitted_at, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS page_no, q.stem FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL AND a.id IN (SELECT value FROM json_each(?1))',
      variables: [Variable<String>(attemptIds)],
      readsFrom: {
        this.attempts,
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
      },
    ).map(
      (QueryRow row) => EvidenceAnswersCurrentResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        answerText: row.read<String>('answer_text'),
        approach: row.read<String>('approach'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        originLink: row.readNullable<String>('origin_link'),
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
      'SELECT a.*, (SELECT \'zhixin://conversation/\' || COALESCE(msg.conversation_id || \'#\' || msg.id, l.target_id) FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS thread_origin_link, (SELECT COALESCE(p.material_id, l.target_id) FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS thread_material_id, (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) AS thread_page_no, (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) AS thread_goal_id, q.stem AS thread_stem FROM attempt AS a JOIN question AS q ON q.id = a.question_id WHERE a.deleted_at IS NULL AND q.deleted_at IS NULL AND a.submitted_at IS NOT NULL AND (?1 IS NULL OR q.id = ?1) AND (?2 IS NULL OR EXISTS (SELECT 1 AS _c0 FROM link AS l LEFT JOIN message AS msg ON l.target_table = \'message\' AND msg.id = l.target_id AND msg.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'origin\' AND (l.target_table = \'conversation\' OR msg.id IS NOT NULL) AND COALESCE(msg.conversation_id, l.target_id) = ?2) OR q.id IN (SELECT a2.question_id FROM attempt AS a2 JOIN conversation AS c ON c.attempt_id = a2.id WHERE c.id = ?2)) AND (?3 IS NULL OR q.stem = ?3) AND (?4 IS NULL OR (EXISTS (SELECT 1 AS _c1 FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) AND COALESCE(p.material_id, l.target_id) = ?4) AND (?5 IS NULL OR (SELECT p.page_no FROM link AS l LEFT JOIN material_page AS p ON l.target_table = \'material_page\' AND p.id = l.target_id AND p.deleted_at IS NULL WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'about\' AND (l.target_table = \'material\' OR p.id IS NOT NULL) ORDER BY l.created_at DESC, l.id LIMIT 1) = ?5))) AND (?6 IS NULL OR EXISTS (SELECT 1 AS _c2 FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 AND t.id = ?6) OR (?7 = 1 AND (SELECT t.id FROM link AS l JOIN tag AS t ON t.id = l.target_id WHERE l.source_table = \'question\' AND l.source_id = q.id AND l.deleted_at IS NULL AND l.kind = \'tag\' AND l.target_table = \'tag\' AND t.deleted_at IS NULL AND t.is_pinned = 1 ORDER BY l.created_at DESC, l.id LIMIT 1) IS NULL)) AND (?8 IS NULL OR a.submitted_at >= ?8) AND (?9 IS NULL OR a.submitted_at < ?9) ORDER BY a.submitted_at DESC, a.id DESC LIMIT ?10',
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
      readsFrom: {
        this.messages,
        this.links,
        this.questions,
        this.materialPages,
        this.tags,
        this.attempts,
        this.conversations,
      },
    ).map(
      (QueryRow row) => EvidenceThreadAttemptsResult(
        id: row.read<String>('id'),
        questionId: row.read<String>('question_id'),
        answerText: row.read<String>('answer_text'),
        imageHashesJson: row.read<String>('image_hashes_json'),
        gradingJson: row.readNullable<String>('grading_json'),
        approach: row.read<String>('approach'),
        isCorrect: row.readNullable<bool>('is_correct'),
        usedHint: row.read<bool>('used_hint'),
        feedback: row.read<String>('feedback'),
        submittedAt: row.readNullable<String>('submitted_at'),
        createdAt: row.read<String>('created_at'),
        updatedAt: row.read<String>('updated_at'),
        deletedAt: row.readNullable<String>('deleted_at'),
        threadOriginLink: row.readNullable<String>('thread_origin_link'),
        threadMaterialId: row.readNullable<String>('thread_material_id'),
        threadPageNo: row.readNullable<int>('thread_page_no'),
        threadGoalId: row.readNullable<String>('thread_goal_id'),
        threadStem: row.read<String>('thread_stem'),
      ),
    );
  }

  Future<int> resetOpenAttempt(String stamp, String id) {
    return customUpdate(
      'UPDATE attempt SET answer_text = \'\', image_hashes_json = \'[]\', approach = \'\', is_correct = NULL, used_hint = 0, feedback = \'\', grading_json = NULL, submitted_at = NULL, updated_at = ?1 WHERE id = ?2 AND deleted_at IS NULL',
      variables: [Variable<String>(stamp), Variable<String>(id)],
      updates: {this.attempts},
      updateKind: UpdateKind.update,
    );
  }

  @override
  Iterable<TableInfo<Table, Object?>> get allTables =>
      allSchemaEntities.whereType<TableInfo<Table, Object?>>();
  @override
  List<DatabaseSchemaEntity> get allSchemaEntities => [
    appMeta,
    syncOutbox,
    actionReceipts,
    settings,
    tags,
    materials,
    materialPages,
    questions,
    attempts,
    conversations,
    messages,
    planItems,
    memories,
    links,
    idxMaterialSourceFileHash,
    idxMaterialPageMaterial,
    idxConversationUpdated,
    idxConversationAttempt,
    idxQuestionReview,
    idxAttemptQuestion,
    idxMessageConversation,
    idxPlanItemStatusStart,
    idxMemoryActive,
    idxLinkSource,
    idxLinkTarget,
    idxActionReceiptCreated,
  ];
  @override
  StreamQueryUpdateRules get streamUpdateRules => const StreamQueryUpdateRules([
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'material',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('material_page', kind: UpdateKind.delete)],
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
      result: [TableUpdate('conversation', kind: UpdateKind.delete)],
    ),
    WritePropagation(
      on: TableUpdateQuery.onTableName(
        'conversation',
        limitUpdateKind: UpdateKind.delete,
      ),
      result: [TableUpdate('message', kind: UpdateKind.delete)],
    ),
  ]);
}

class ActionReceiptStatesResult {
  final String id;
  final String? revertedAt;
  final String expiresAt;
  ActionReceiptStatesResult({
    required this.id,
    this.revertedAt,
    required this.expiresAt,
  });
}

class SettingValuesByPrefixResult {
  final String key;
  final String valueJson;
  SettingValuesByPrefixResult({required this.key, required this.valueJson});
}

class ReceiptCandidatesResult {
  final String id;
  final String undoPayloadJson;
  ReceiptCandidatesResult({required this.id, required this.undoPayloadJson});
}

class PendingSyncKeysResult {
  final String tableName;
  final String rowId;
  PendingSyncKeysResult({required this.tableName, required this.rowId});
}

class QuestionDuplicateKeysResult {
  final String id;
  final String stem;
  final String imageHashesJson;
  QuestionDuplicateKeysResult({
    required this.id,
    required this.stem,
    required this.imageHashesJson,
  });
}

class QuestionMasteryByTagResult {
  final String tagId;
  final String mastery;
  final int total;
  QuestionMasteryByTagResult({
    required this.tagId,
    required this.mastery,
    required this.total,
  });
}

class EvidenceQuestionSourcesResult {
  final String id;
  final String? goalId;
  final String? originLink;
  final String? materialId;
  final int? pageNo;
  final String stem;
  final String referenceSolution;
  final String updatedAt;
  EvidenceQuestionSourcesResult({
    required this.id,
    this.goalId,
    this.originLink,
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
  final String? originLink;
  final String? materialId;
  final int? pageNo;
  final String stem;
  final String referenceSolution;
  final String updatedAt;
  EvidenceQuestionSourceByIdResult({
    required this.id,
    this.goalId,
    this.originLink,
    this.materialId,
    this.pageNo,
    required this.stem,
    required this.referenceSolution,
    required this.updatedAt,
  });
}

class EvidenceQuestionsCurrentResult {
  final String id;
  final String stem;
  final String imageHashesJson;
  final String referenceSolution;
  final String mastery;
  final int intervalDays;
  final String? nextReviewAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? goalId;
  final String? originLink;
  final String? materialId;
  final int? pageNo;
  EvidenceQuestionsCurrentResult({
    required this.id,
    required this.stem,
    required this.imageHashesJson,
    required this.referenceSolution,
    required this.mastery,
    required this.intervalDays,
    this.nextReviewAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.goalId,
    this.originLink,
    this.materialId,
    this.pageNo,
  });
}

class QuestionMaterialSourcesResult {
  final String linkId;
  final String linkUpdatedAt;
  final String? materialId;
  final String? title;
  final String? sourceKind;
  final String? pageId;
  final int? pageNo;
  final String? label;
  final String? materialDeletedAt;
  final String? pageDeletedAt;
  QuestionMaterialSourcesResult({
    required this.linkId,
    required this.linkUpdatedAt,
    this.materialId,
    this.title,
    this.sourceKind,
    this.pageId,
    this.pageNo,
    this.label,
    this.materialDeletedAt,
    this.pageDeletedAt,
  });
}

class PlanTargetsResult {
  final String sourceId;
  final String? questionId;
  final String? materialId;
  final int? pageNo;
  final String? questionText;
  final String? materialTitle;
  final String? materialKind;
  PlanTargetsResult({
    required this.sourceId,
    this.questionId,
    this.materialId,
    this.pageNo,
    this.questionText,
    this.materialTitle,
    this.materialKind,
  });
}

class HelpMessagesForAttemptsResult {
  final String? attemptId;
  final String id;
  final String? helpKind;
  final String createdAt;
  HelpMessagesForAttemptsResult({
    this.attemptId,
    required this.id,
    this.helpKind,
    required this.createdAt,
  });
}

class EvidenceMessageSourcesResult {
  final String id;
  final String conversationId;
  final String content;
  final String createdAt;
  final String? goalId;
  final String? materialId;
  EvidenceMessageSourcesResult({
    required this.id,
    required this.conversationId,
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
  final String content;
  final String createdAt;
  final String updatedAt;
  final String? goalId;
  final String? materialId;
  EvidenceMessageSourceByIdResult({
    required this.id,
    required this.conversationId,
    required this.content,
    required this.createdAt,
    required this.updatedAt,
    this.goalId,
    this.materialId,
  });
}

class EvidenceMessagesCurrentResult {
  final String id;
  final String role;
  final String content;
  final String createdAt;
  final String conversationId;
  final String title;
  final String? goalId;
  final String? materialId;
  EvidenceMessagesCurrentResult({
    required this.id,
    required this.role,
    required this.content,
    required this.createdAt,
    required this.conversationId,
    required this.title,
    this.goalId,
    this.materialId,
  });
}

class MemoryOriginsResult {
  final String linkId;
  final String sourceId;
  final String targetTable;
  final String targetId;
  final String? conversationId;
  final String? conversationTitle;
  final String? messageRole;
  final String? messageCreatedAt;
  final String? messageExcerpt;
  final String? questionId;
  final String? questionStem;
  final String? submittedAt;
  final String? materialId;
  final String? materialTitle;
  final int? pageNo;
  MemoryOriginsResult({
    required this.linkId,
    required this.sourceId,
    required this.targetTable,
    required this.targetId,
    this.conversationId,
    this.conversationTitle,
    this.messageRole,
    this.messageCreatedAt,
    this.messageExcerpt,
    this.questionId,
    this.questionStem,
    this.submittedAt,
    this.materialId,
    this.materialTitle,
    this.pageNo,
  });
}

class MaterialByIdResult {
  final String id;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final String? outlineJson;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int? totalPages;
  final String? goalId;
  final int pageCount;
  MaterialByIdResult({
    required this.id,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    this.outlineJson,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.totalPages,
    this.goalId,
    required this.pageCount,
  });
}

class MaterialListResult {
  final String id;
  final String title;
  final String sourceKind;
  final String? sourceFileName;
  final String? sourceFileHash;
  final int lastReadPage;
  final String? outlineJson;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final int? totalPages;
  final String? goalId;
  final int pageCount;
  MaterialListResult({
    required this.id,
    required this.title,
    required this.sourceKind,
    this.sourceFileName,
    this.sourceFileHash,
    required this.lastReadPage,
    this.outlineJson,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.totalPages,
    this.goalId,
    required this.pageCount,
  });
}

class MaterialsForAnswerResult {
  final String id;
  final String title;
  MaterialsForAnswerResult({required this.id, required this.title});
}

class MaterialPageBoundsResult {
  final int? firstPage;
  final int? lastPage;
  MaterialPageBoundsResult({this.firstPage, this.lastPage});
}

class EvidenceMaterialPagesCurrentResult {
  final String id;
  final String materialId;
  final int pageNo;
  final String content;
  final String label;
  final String updatedAt;
  final String title;
  final String? sourceFileName;
  EvidenceMaterialPagesCurrentResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.content,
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
  final String updatedAt;
  EvidenceMaterialPageSourcesResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.content,
    required this.updatedAt,
  });
}

class EvidenceMaterialPageSourceResult {
  final String id;
  final String materialId;
  final int pageNo;
  final String content;
  final String updatedAt;
  EvidenceMaterialPageSourceResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.content,
    required this.updatedAt,
  });
}

class EvidenceMaterialPageSourceByIdResult {
  final String materialId;
  final int pageNo;
  final String content;
  final String updatedAt;
  EvidenceMaterialPageSourceByIdResult({
    required this.materialId,
    required this.pageNo,
    required this.content,
    required this.updatedAt,
  });
}

class PageCoordinatesResult {
  final String id;
  final String materialId;
  final int pageNo;
  PageCoordinatesResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
  });
}

class ConversationsByIdsResult {
  final String id;
  final String? attemptId;
  final String title;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? goalId;
  final String? materialId;
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? firstUserMessage;
  ConversationsByIdsResult({
    required this.id,
    this.attemptId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.goalId,
    this.materialId,
    this.materialTitle,
    required this.messageCount,
    required this.questionCount,
    this.firstUserMessage,
  });
}

class EvidenceDiscussionTitlesResult {
  final String id;
  final String title;
  final String updatedAt;
  EvidenceDiscussionTitlesResult({
    required this.id,
    required this.title,
    required this.updatedAt,
  });
}

typedef EvidenceDiscussionTitles$inScope = Expression<bool> Function(
  $ConversationsTable c,
  $MessagesTable m,
);

class ConversationRecordsResult {
  final String id;
  final String? attemptId;
  final String title;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? goalId;
  final String? materialId;
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? preview;
  final String? lastUserMessage;
  final String? lastMessageAt;
  ConversationRecordsResult({
    required this.id,
    this.attemptId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.goalId,
    this.materialId,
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
  final String? attemptId;
  final String title;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? goalId;
  final String? materialId;
  final String? materialTitle;
  final int messageCount;
  final int questionCount;
  final String? preview;
  final String? lastUserMessage;
  final String? lastMessageAt;
  RecentlyActiveRecordsResult({
    required this.id,
    this.attemptId,
    required this.title,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.goalId,
    this.materialId,
    this.materialTitle,
    required this.messageCount,
    required this.questionCount,
    this.preview,
    this.lastUserMessage,
    this.lastMessageAt,
  });
}

class ConversationForRestoreResult {
  final String title;
  final String? attemptId;
  final String? deletedAt;
  ConversationForRestoreResult({
    required this.title,
    this.attemptId,
    this.deletedAt,
  });
}

class AttemptsForConversationsResult {
  final String id;
  final String? attemptId;
  AttemptsForConversationsResult({required this.id, this.attemptId});
}

class TrashedTagsResult {
  final String id;
  final String name;
  final String? deletedAt;
  TrashedTagsResult({required this.id, required this.name, this.deletedAt});
}

class TrashedItemsResult {
  final String id;
  final String title;
  final String? deletedAt;
  TrashedItemsResult({required this.id, required this.title, this.deletedAt});
}

class TrashedMemoriesResult {
  final String id;
  final String content;
  final String? deletedAt;
  TrashedMemoriesResult({
    required this.id,
    required this.content,
    this.deletedAt,
  });
}

class TrashedQuestionsResult {
  final String id;
  final String stem;
  final String imageHashesJson;
  final String? deletedAt;
  TrashedQuestionsResult({
    required this.id,
    required this.stem,
    required this.imageHashesJson,
    this.deletedAt,
  });
}

class TrashQuestionImagesResult {
  final String questionId;
  final String imageHashesJson;
  TrashQuestionImagesResult({
    required this.questionId,
    required this.imageHashesJson,
  });
}

class TrashedMaterialsResult {
  final String id;
  final String title;
  final String? sourceFileHash;
  final String? deletedAt;
  TrashedMaterialsResult({
    required this.id,
    required this.title,
    this.sourceFileHash,
    this.deletedAt,
  });
}

class TrashPagesResult {
  final String materialId;
  final String imageHashesJson;
  TrashPagesResult({required this.materialId, required this.imageHashesJson});
}

class TrashedConversationsResult {
  final String id;
  final String title;
  final String? attemptId;
  final String? deletedAt;
  TrashedConversationsResult({
    required this.id,
    required this.title,
    this.attemptId,
    this.deletedAt,
  });
}

class TrashMessagesResult {
  final String conversationId;
  final String imageHashesJson;
  final String? deletedAt;
  TrashMessagesResult({
    required this.conversationId,
    required this.imageHashesJson,
    this.deletedAt,
  });
}

class IndexPagesResult {
  final String id;
  final String materialId;
  final int pageNo;
  final String updatedAt;
  final int contentLength;
  final int contentBytes;
  IndexPagesResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
    required this.updatedAt,
    required this.contentLength,
    required this.contentBytes,
  });
}

class IndexQuestionsResult {
  final String id;
  final String? originLink;
  final String? materialId;
  final int? pageNo;
  final String updatedAt;
  final int stemLength;
  final int solutionLength;
  final int stemBytes;
  final int solutionBytes;
  IndexQuestionsResult({
    required this.id,
    this.originLink,
    this.materialId,
    this.pageNo,
    required this.updatedAt,
    required this.stemLength,
    required this.solutionLength,
    required this.stemBytes,
    required this.solutionBytes,
  });
}

class IndexMessagesResult {
  final String id;
  final String conversationId;
  final String? materialId;
  final String createdAt;
  final String updatedAt;
  final int contentLength;
  final int contentBytes;
  IndexMessagesResult({
    required this.id,
    required this.conversationId,
    this.materialId,
    required this.createdAt,
    required this.updatedAt,
    required this.contentLength,
    required this.contentBytes,
  });
}

class IndexAnswersResult {
  final String id;
  final String questionId;
  final String? originLink;
  final String? materialId;
  final String? submittedAt;
  final String updatedAt;
  final int answerLength;
  final int solutionLength;
  final int feedbackLength;
  final int answerBytes;
  final int solutionBytes;
  final int feedbackBytes;
  IndexAnswersResult({
    required this.id,
    required this.questionId,
    this.originLink,
    this.materialId,
    this.submittedAt,
    required this.updatedAt,
    required this.answerLength,
    required this.solutionLength,
    required this.feedbackLength,
    required this.answerBytes,
    required this.solutionBytes,
    required this.feedbackBytes,
  });
}

class IndexQuestionRefsResult {
  final String id;
  final String? originLink;
  final String? materialId;
  final int? pageNo;
  IndexQuestionRefsResult({
    required this.id,
    this.originLink,
    this.materialId,
    this.pageNo,
  });
}

class IndexAttemptsByQuestionResult {
  final String id;
  final String questionId;
  final String? originLink;
  final String? materialId;
  IndexAttemptsByQuestionResult({
    required this.id,
    required this.questionId,
    this.originLink,
    this.materialId,
  });
}

class IndexMessageRefsResult {
  final String id;
  final String conversationId;
  final String? materialId;
  IndexMessageRefsResult({
    required this.id,
    required this.conversationId,
    this.materialId,
  });
}

class IndexAttemptRefsResult {
  final String id;
  final String questionId;
  final String? originLink;
  final String? materialId;
  IndexAttemptRefsResult({
    required this.id,
    required this.questionId,
    this.originLink,
    this.materialId,
  });
}

class IndexPagesByMaterialResult {
  final String id;
  final String materialId;
  final int pageNo;
  IndexPagesByMaterialResult({
    required this.id,
    required this.materialId,
    required this.pageNo,
  });
}

class IndexMessagesByConversationResult {
  final String id;
  final String conversationId;
  final String? materialId;
  IndexMessagesByConversationResult({
    required this.id,
    required this.conversationId,
    this.materialId,
  });
}

class ReplacementLinksResult {
  final String id;
  final String targetTable;
  final String targetId;
  ReplacementLinksResult({
    required this.id,
    required this.targetTable,
    required this.targetId,
  });
}

class RelationsForIdsResult {
  final String sourceId;
  final String kind;
  final String targetId;
  final String targetTable;
  final String? tagName;
  final bool? tagPinned;
  final String? tagTargetDate;
  final String? tagCreatedAt;
  final int? pageNo;
  final String? pageMaterialId;
  final String? materialId;
  final String? messageConversationId;
  final String? questionId;
  RelationsForIdsResult({
    required this.sourceId,
    required this.kind,
    required this.targetId,
    required this.targetTable,
    this.tagName,
    this.tagPinned,
    this.tagTargetDate,
    this.tagCreatedAt,
    this.pageNo,
    this.pageMaterialId,
    this.materialId,
    this.messageConversationId,
    this.questionId,
  });
}

class DiscussionsForPageResult {
  final String id;
  final String title;
  final String messageId;
  final String createdAt;
  final String excerpt;
  DiscussionsForPageResult({
    required this.id,
    required this.title,
    required this.messageId,
    required this.createdAt,
    required this.excerpt,
  });
}

class SavedMessageNotesResult {
  final String messageId;
  final String materialId;
  final String title;
  final String updatedAt;
  final String? expiresAt;
  SavedMessageNotesResult({
    required this.messageId,
    required this.materialId,
    required this.title,
    required this.updatedAt,
    this.expiresAt,
  });
}

class NoteOriginsResult {
  final String targetTable;
  final String targetId;
  final String? messageConversationId;
  final String? messageRole;
  final String? messageCreatedAt;
  final String? messageExcerpt;
  final String? messageCitations;
  final String? messageDeletedAt;
  final String? messageConversationTitle;
  final String? messageConversationDeletedAt;
  final String? questionStem;
  final String? questionDeletedAt;
  final int? pageNo;
  final String? pageDeletedAt;
  final String? pageMaterialId;
  final String? pageMaterialTitle;
  final String? pageMaterialDeletedAt;
  final String? conversationTitle;
  final String? conversationDeletedAt;
  NoteOriginsResult({
    required this.targetTable,
    required this.targetId,
    this.messageConversationId,
    this.messageRole,
    this.messageCreatedAt,
    this.messageExcerpt,
    this.messageCitations,
    this.messageDeletedAt,
    this.messageConversationTitle,
    this.messageConversationDeletedAt,
    this.questionStem,
    this.questionDeletedAt,
    this.pageNo,
    this.pageDeletedAt,
    this.pageMaterialId,
    this.pageMaterialTitle,
    this.pageMaterialDeletedAt,
    this.conversationTitle,
    this.conversationDeletedAt,
  });
}

class LiveLinkEndpointsResult {
  final String id;
  final String sourceTable;
  final String sourceId;
  final String targetTable;
  final String targetId;
  LiveLinkEndpointsResult({
    required this.id,
    required this.sourceTable,
    required this.sourceId,
    required this.targetTable,
    required this.targetId,
  });
}

class EvidenceAnswerSourcesResult {
  final String id;
  final String questionId;
  final String answerText;
  final String approach;
  final String feedback;
  final String? submittedAt;
  final String? originLink;
  final String? materialId;
  EvidenceAnswerSourcesResult({
    required this.id,
    required this.questionId,
    required this.answerText,
    required this.approach,
    required this.feedback,
    this.submittedAt,
    this.originLink,
    this.materialId,
  });
}

class EvidenceAnswerSourceResult {
  final String answerText;
  final String approach;
  final String feedback;
  final String? submittedAt;
  EvidenceAnswerSourceResult({
    required this.answerText,
    required this.approach,
    required this.feedback,
    this.submittedAt,
  });
}

class EvidenceAttemptSourceByIdResult {
  final String answerText;
  final String approach;
  final String feedback;
  final String? submittedAt;
  final String questionId;
  final String? originLink;
  final String? materialId;
  EvidenceAttemptSourceByIdResult({
    required this.answerText,
    required this.approach,
    required this.feedback,
    this.submittedAt,
    required this.questionId,
    this.originLink,
    this.materialId,
  });
}

class EvidenceAnswersCurrentResult {
  final String id;
  final String questionId;
  final String answerText;
  final String approach;
  final String feedback;
  final String? submittedAt;
  final String? originLink;
  final String? materialId;
  final int? pageNo;
  final String stem;
  EvidenceAnswersCurrentResult({
    required this.id,
    required this.questionId,
    required this.answerText,
    required this.approach,
    required this.feedback,
    this.submittedAt,
    this.originLink,
    this.materialId,
    this.pageNo,
    required this.stem,
  });
}

class EvidenceThreadAttemptsResult {
  final String id;
  final String questionId;
  final String answerText;
  final String imageHashesJson;
  final String? gradingJson;
  final String approach;
  final bool? isCorrect;
  final bool usedHint;
  final String feedback;
  final String? submittedAt;
  final String createdAt;
  final String updatedAt;
  final String? deletedAt;
  final String? threadOriginLink;
  final String? threadMaterialId;
  final int? threadPageNo;
  final String? threadGoalId;
  final String threadStem;
  EvidenceThreadAttemptsResult({
    required this.id,
    required this.questionId,
    required this.answerText,
    required this.imageHashesJson,
    this.gradingJson,
    required this.approach,
    this.isCorrect,
    required this.usedHint,
    required this.feedback,
    this.submittedAt,
    required this.createdAt,
    required this.updatedAt,
    this.deletedAt,
    this.threadOriginLink,
    this.threadMaterialId,
    this.threadPageNo,
    this.threadGoalId,
    required this.threadStem,
  });
}
