part of 'data_version_page.dart';

String _timeText(DateTime? time) => time == null ? '时间未知' : shortTime(time);

String _actorLabel(String actor) => switch (actor) {
  'ai' => buddyName,
  'system' => '系统',
  _ => '你',
};

String _opLabel(ChangeOp op) => op.label;

/// 撤销链的层数：普通提交是 0，撤销是 1，重做是 2，再撤销是 3，依此类推。
///
/// 链上更早的提交可能已经不在这一页的列表里，走到看不见的父提交就停下，
/// 按已经确定的层数显示；滚动读取更早的提交之后会重新算对。
int _undoDepth(RevisionCommit commit, Map<int, RevisionCommit> byId) {
  var depth = 0;
  var current = commit;
  final seen = <int>{};
  while (current.kind == RevisionKind.undo &&
      current.revertedCommitId != null &&
      seen.add(current.id)) {
    depth++;
    final parent = byId[current.revertedCommitId];
    if (parent == null) break;
    current = parent;
  }
  return depth;
}

/// 提交类型的中文标签：撤销提交按层数显示“撤销”或“重做”，其余按类型。
String _kindLabel(RevisionCommit commit, int undoDepth) {
  if (undoDepth == 0) return commit.kind.label;
  return undoDepth.isEven ? '重做' : '撤销';
}

/// 菜单里的动作名：撤销普通提交是撤销；撤销一条撤销提交是重做它撤销掉的
/// 操作；撤销一条重做提交又回到撤销。
String _undoActionLabel(int undoDepth) {
  if (undoDepth == 0) return '撤销这次操作';
  return undoDepth.isOdd ? '重做这次撤销' : '撤销这次重做';
}

/// 提交类型对应的图标；类型由写入路径记录，不从动作文案推断（ADR-0039）。
///
/// 撤销提交按回指链的层数区分图标：奇数是撤销，偶数是重做。来源是另一台
/// 设备时统一用云下载图标，类型仍由后面的标题说明（审查 S23）。
IconData _kindIcon(
  RevisionKind kind, {
  int undoDepth = 0,
  bool isRemote = false,
}) => isRemote
    ? FLucideIcons.cloudDownload
    : switch (kind) {
        RevisionKind.baseline => FLucideIcons.flag,
        RevisionKind.write => FLucideIcons.pencil,
        RevisionKind.undo =>
          undoDepth > 0 && undoDepth.isEven
              ? FLucideIcons.redo2
              : FLucideIcons.undo2,
        RevisionKind.restore => FLucideIcons.rotateCcw,
        RevisionKind.import => FLucideIcons.upload,
        RevisionKind.maintenance => FLucideIcons.wrench,
      };

/// 冲突涉及的内容名：不认识的表不显示英文表名，退成“内容”。
String _conflictTableLabel(String table) {
  final label = tableLabel(table);
  return label == table ? '内容' : label;
}

/// 冲突涉及的字段名：整行冲突（新增撞上同一主键）时列成“整行”，唯一键撞车
/// 时说明是页码这一类的值被占着（审查 S18）。
String _conflictFieldLabel(RevisionConflict conflict) {
  if (conflict.reason == RevisionConflict.uniqueKeyTaken) return '页码或序号';
  final column = conflict.column;
  if (column == null) return '整行';
  return _fieldLabels[column] ?? '内容';
}

/// 每行的“本机原来的值 → 现在的值”；字段名一律走 [_fieldLabels]，不显示列名。
List<String> _conflictLines(RevisionConflict conflict) {
  if (conflict.reason == RevisionConflict.uniqueKeyTaken) {
    return const ['远端这一行与本机另一条记录用了同一个唯一值，这一行没有写入；改掉本机那一行的页码或序号之后可以重新同步'];
  }
  final column = conflict.column;
  if (column != null) {
    final label = _fieldLabels[column] ?? '内容';
    final before = _conflictValueText(conflict, column, local: true);
    final after = _conflictValueText(conflict, column, local: false);
    return ['$label：本机原来的值 $before，现在的值 $after'];
  }
  // 整行冲突：只列映射得到中文名的字段，映射不到的内部字段不显示。
  final keys = <String>{
    ...conflict.local.keys,
    ...conflict.remoteAfter.keys,
  }.where(_fieldLabels.containsKey).toList()..sort();
  if (keys.isEmpty) return const ['整行内容与现在不同'];
  return [
    for (final key in keys)
      '${_fieldLabels[key]}：本机原来的值 '
          '${_conflictValueText(conflict, key, local: true)}，现在的值 '
          '${_conflictValueText(conflict, key, local: false)}',
  ];
}

/// 冲突记录里一侧的值；本机已删或远端已删时写明“已经删除”，其余缺失按“空”。
String _conflictValueText(
  RevisionConflict conflict,
  String column, {
  required bool local,
}) {
  if (local && conflict.reason == RevisionConflict.deletedLocally) {
    return '已经删除';
  }
  if (!local && conflict.reason == RevisionConflict.deletedRemotelyModified) {
    return '已经删除';
  }
  final row = local ? conflict.local : conflict.remoteAfter;
  final value = row[column];
  if (value != null) return _fieldText(conflict.table, column, value);
  return _fieldText(conflict.table, column, null);
}

/// 明细里显示的字段名；不在这张表里的内部字段不显示。
const Map<String, String> _fieldLabels = {
  'parent_id': '上一提交',
  'generation': '数据代次',
  'actor': '执行者',
  'action': '动作',
  'restored_commit_id': '恢复来源提交',
  'reverted_commit_id': '撤销的提交',
  'name': '名称',
  'note': '备注',
  'key': '设置项',
  'value': '值',
  'day_cutoff_hour': '每日截止小时',
  'title': '标题',
  'scope_text': '范围说明',
  'due_date': '截止日期',
  'due_at': '截止时间',
  'status': '状态',
  'goal_id': '目标',
  'material_id': '材料',
  'conversation_id': '讨论',
  'message_id': '消息',
  'page_no': '页码',
  'page_from': '起始页',
  'page_to': '结束页',
  'content': '内容',
  'source_ref': '出处',
  'source_file_name': '来源文件',
  'source_file_hash': '来源文件校验',
  'kind': '类型',
  'entry_kind': '记录类型',
  'seq': '序号',
  'role': '角色',
  'weekday': '星期',
  'start_time': '开始时间',
  'end_time': '结束时间',
  'location': '地点',
  'start_at': '开始时间',
  'end_at': '结束时间',
  'ended_at': '结束时间',
  'locked': '已固定',
  'source': '来源',
  'plan_item_id': '学习事项',
  'study_plan_id': '学习计划',
  'material_page_id': '材料页',
  'session_id': '学习场次',
  'redo_of_attempt_id': '复查自',
  'user_answer': '作答',
  'solution': '解法',
  'is_correct': '是否正确',
  'independent': '独立完成',
  'delayed': '延后',
  'feedback': '反馈',
  'submitted_at': '提交时间',
  'attempt_id': '作答',
  'result': '结果',
  'basis': '依据',
  'source_kind': '来源',
  'source_id': '来源编号',
  'valid_until': '有效期',
  'search_terms': '检索线索',
  'reviewed_at': '确认保留时间',
  'server_seq': '云端序号',
  'table_digests': '分表摘要',
  'head_commit_id': '当前提交',
};

const Set<String> _booleanFields = {
  'locked',
  'independent',
  'delayed',
  'is_correct',
  'suppress',
};

const Set<String> _dateFields = {'due_date', 'valid_until'};

/// 明细值：状态、类型与来源换成中文，时间按界面习惯显示，其余原样。
String _fieldText(String table, String key, RevisionValue? value) {
  if (value == null || value.isNull) return '空';
  if (value.type == RevisionValueType.blob) return '二进制内容';
  final raw = '${value.value}';
  if (key == 'op') return _opLabel(ChangeOp.fromValue(raw));
  if (_booleanFields.contains(key)) {
    return raw == '1'
        ? '是'
        : raw == '0'
        ? '否'
        : raw;
  }
  final enumText = _enumText(table, key, raw);
  if (enumText != null) return enumText;
  if (_dateFields.contains(key)) {
    final time = DateTime.tryParse(raw);
    if (time != null) return '${time.month}月${time.day}日';
  }
  if (key.endsWith('_at')) {
    final time = DateTime.tryParse(raw);
    if (time != null) return shortTime(time.toLocal());
  }
  return raw;
}

/// 状态、类型与来源这类取值只在表与列对得上时翻译，其余保留原值。
///
/// 键里的表名是提交与冲突记录的 `table_name`，即建表的 SQL 名称；写成表类的
/// 实体名（`Memories`）时翻译不生效、明细退回原样。
String? _enumText(String table, String key, String value) {
  final labels = switch ('$table.$key') {
    'learning_goal.status' || 'study_plan.status' => const {
      'active': '进行中',
      'paused': '已暂停',
      'done': '已完成',
    },
    'conversation.entry_kind' => const {
      'text': '文字',
      'photo': '拍照',
      'text_photo': '文字与照片',
    },
    'plan_item.status' => const {
      'todo': '待开始',
      'doing': '进行中',
      'done': '已完成',
      'deferred': '已暂缓',
    },
    'study_session.outcome' => const {
      'done': '完成',
      'partial': '部分完成',
      'not_done': '没有完成',
    },
    'assessment.kind' => const {'model': '模型判断', 'user': '自评'},
    'memory.kind' => const {
      'episodic': '情景',
      'semantic': '语义',
      'procedural': '程序',
    },
    'memory.status' => const {'active': '有效', 'deleted': '已删除'},
    'memory.source_kind' => const {
      'user': '你说的',
      'message': '讨论里',
      'attempt': '作答',
      'session': '学习场次',
    },
    'material.kind' => const {
      'text': '文字',
      'slides': '课件',
      'book': '书',
      'other': '其他',
    },
    'message.role' => const {
      'user': '你',
      'assistant': buddyName,
      'system': '系统',
    },
    'plan_item.source' || 'revision_commit.actor' => const {
      'user': '你',
      'ai': buddyName,
      'system': '系统',
    },
    'revision_commit.kind' => const {
      'baseline': '基线',
      'write': '写入',
      'undo': '撤销',
      'restore': '恢复',
      'import': '导入',
      'maintenance': '维护',
    },
    'revision_change.op' => const {
      'insert': '新增',
      'update': '修改',
      'delete': '删除',
    },
    'revision_checkpoint.kind' => const {
      'initial': '初始',
      'periodic': '周期',
      'trimmed': '裁剪后',
      'named': '命名版本',
    },
    'revision_asset_ref.owner_kind' => const {
      'change': '提交',
      'checkpoint': '检查点',
    },
    'revision_conflict.reason' => const {
      'concurrent_update': '两边各改了一列',
      'deleted_locally': '本机已删除',
      'insert_collision': '新增撞上同一编号',
      'deleted_remotely_modified': '云端删除、本机改过',
      'unique_key_taken': '唯一键已被占用',
    },
    'revision_ref.sync_state' => const {'clean': '已同步', 'dirty': '待同步'},
    _ => null,
  };
  return labels?[value];
}
