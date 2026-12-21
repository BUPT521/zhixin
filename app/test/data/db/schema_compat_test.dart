import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/repository/sync_repository.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/server_models.dart';
import 'package:zhixin/domain/rules/notices.dart';

import '../../support/test_db.dart';

/// 冻结之后的跨版本兼容（清单第 7 节第 3 条与 A3）。
///
/// 43 及之后只允许加表、加可空列与给 JSON 对象加键，因此旧客户端必须做到：
///
/// - 拉到本机不认识的表、列或 JSON 键时继续落库，不整页失败；
/// - 读到新版写的行、改过再写回时，新列与新 JSON 键不能丢。
void main() {
  late RawDatabase raw;
  late SyncRepository repo;
  const time = '2026-12-22T00:00:00.000Z';
  const later = '2026-12-22T00:01:00.000Z';
  void check() {}

  setUp(() async {
    raw = await openTestDb();
    repo = SyncRepository(raw);
  });

  tearDown(() async {
    await raw.close();
  });

  SyncRowData row(
    int seq,
    String table,
    String id,
    Map<String, Object?> payload, {
    String updatedAt = time,
  }) => SyncRowData(
    tableName: table,
    rowId: id,
    updatedAt: updatedAt,
    serverSeq: seq,
    payload: payload,
  );

  Future<int> apply(List<SyncRowData> rows, {int after = 0}) => repo.applyPage(
    ServerSyncPullResult(
      head: rows.last.serverSeq,
      generation: 1,
      hasMore: false,
      resetRequired: false,
      rows: rows,
    ),
    after: after,
    generation: 1,
    checkIdentity: check,
  );

  Future<Map<String, Object?>?> selectOne(String table, String id) async {
    final rows = await raw.rawQuery('SELECT * FROM "$table" WHERE id = ?', [
      id,
    ]);
    return rows.isEmpty ? null : rows.single;
  }

  Map<String, Object?> conversationPayload(
    String id, {
    String updatedAt = time,
    Map<String, Object?> extra = const {},
  }) => {
    'id': id,
    'attempt_id': null,
    'title': '新版讨论',
    'created_at': time,
    'updated_at': updatedAt,
    'deleted_at': null,
    ...extra,
  };

  Map<String, Object?> messagePayload(
    String id,
    String conversationId, {
    required String content,
    String? structured,
    String updatedAt = time,
    Map<String, Object?> extra = const {},
  }) => {
    'id': id,
    'conversation_id': conversationId,
    'role': 'assistant',
    'help_kind': 'hint',
    'content': content,
    'image_hashes_json': '[]',
    'structured_json': structured,
    'created_at': time,
    'updated_at': updatedAt,
    'deleted_at': null,
    ...extra,
  };

  test('旧版读取器读新版行：跳过未知表，忽略未知列，原样保留未知 JSON 键', () async {
    // 新版写的结构化补充里带一个本版不认识的键，模拟 44 给消息载荷加键。
    const unknownJsonKey = 'future_review_state';
    final structured = jsonEncode({
      'help_kind': 'hint',
      'citations': <Object?>[],
      unknownJsonKey: {'level': 2, 'note': '新键'},
    });

    final applied = await apply([
      // 本机没有这张表：整行跳过，游标照常前进。
      row(1, 'future_table', 'future-1', {
        'id': 'future-1',
        'created_at': time,
        'updated_at': time,
        'deleted_at': null,
      }),
      // 本机认识这张表，但行里带本版没有的列：忽略未知列，其余照常写入。
      row(
        2,
        'conversation',
        'c1',
        conversationPayload('c1', extra: {'future_pinned': true}),
      ),
      row(
        3,
        'message',
        'm1',
        messagePayload(
          'm1',
          'c1',
          content: '新版写的内容',
          structured: structured,
          extra: {
            'future_meta': {'kind': 'x'},
          },
        ),
      ),
    ]);

    expect(applied, 3, reason: '未知表整行跳过但游标仍推进到页尾');
    final tables = {
      for (final row in await raw.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' "
        "AND name NOT LIKE 'sqlite_%'",
      ))
        row['name'] as String,
    };
    expect(tables, isNot(contains('future_table')), reason: '未知表不建表、不写行');

    final message = (await selectOne('message', 'm1'))!;
    expect(message['content'], '新版写的内容');
    final stored = jsonDecode(
      message['structured_json']! as String,
    ) as Map<String, Object?>;
    expect(stored['help_kind'], 'hint');
    expect(stored[unknownJsonKey], {
      'level': 2,
      'note': '新键',
    }, reason: '整列写入，未知 JSON 键原样保留');

    // 未知列只忽略，不因为本机没有这一列就整页失败，也不写进本机表。
    final conversationColumns = await raw.rawQuery(
      'PRAGMA table_info("conversation")',
    );
    expect(
      conversationColumns.map((row) => row['name']),
      isNot(contains('future_pinned')),
    );
    final messageColumns = await raw.rawQuery('PRAGMA table_info("message")');
    expect(
      messageColumns.map((row) => row['name']),
      isNot(contains('future_meta')),
    );
    expect((await selectOne('conversation', 'c1'))!['title'], '新版讨论');
  });

  test('旧版读→改→写后新列仍在：新版加的可空列不被旧版清掉', () async {
    // 模拟 44 给 message 加了一个可空列；一个新版客户端已经把这行写进本机。
    await raw.execute('ALTER TABLE message ADD COLUMN future_flag TEXT');
    await raw.execute(
      'INSERT INTO conversation (id, attempt_id, title, created_at, updated_at, '
      'deleted_at) VALUES (?, NULL, ?, ?, ?, NULL)',
      ['c1', '旧版讨论', time, time],
    );
    await raw.execute(
      'INSERT INTO message (id, conversation_id, role, help_kind, content, '
      'image_hashes_json, structured_json, created_at, updated_at, deleted_at, '
      'future_flag) VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?, NULL, ?)',
      ['m1', 'c1', 'assistant', 'hint', '新版写的', '[]', time, time, 'keep-me'],
    );

    // 旧版拉取同一主键的新行：载荷里没有 future_flag，改的是认识的列。
    await apply([
      row(
        1,
        'message',
        'm1',
        messagePayload('m1', 'c1', content: '旧版改写后的内容', updatedAt: later),
      ),
    ]);

    final message = (await selectOne('message', 'm1'))!;
    expect(message['content'], '旧版改写后的内容', reason: '认识的列按新行覆盖');
    expect(
      message['future_flag'],
      'keep-me',
      reason: '载荷不含新列时，旧版写回不能把本机已有的新列清空',
    );
    final count = await raw.rawQuery('SELECT count(*) AS c FROM message');
    expect(count.single['c'], 1, reason: '同一主键按主键更新，不新增行');
  });

  test('旧模型读→改→写后未知 JSON 键仍在（A3）', () {
    const unknownKey = 'future_score';
    final payload = ChatMessagePayload.decode(
      jsonEncode({
        'help_kind': 'hint',
        'proposals': <Object?>[],
        'citations': <Object?>[],
        unknownKey: {'value': 87, 'from': '新版模型'},
      }),
    )!;
    expect(payload.extras[unknownKey], {'value': 87, 'from': '新版模型'});

    // 旧版只改它认识的字段：记下一条提示，再把整列写回。
    final written = payload.withNotice(Notice.modelCallFailed).encode()!;
    final decoded = jsonDecode(written) as Map<String, Object?>;
    // help_kind 与 message 列重复，43 起读取端容忍、写入端不再输出（A3）。
    expect(decoded, isNot(contains('help_kind')));
    expect(decoded['notices'], contains('model_call_failed'));
    expect(decoded[unknownKey], {
      'value': 87,
      'from': '新版模型',
    }, reason: '写回时合并 extras，未知键不能丢');

    final grading = AttemptGrading.decode(
      jsonEncode({
        'result': 'partial',
        'basis': '旧版认识的依据',
        unknownKey: {'value': 87},
      }),
    )!;
    final merged = grading.merge(const AttemptGrading(basis: '改判后的依据'));
    expect(merged.toJson()['basis'], '改判后的依据');
    expect(merged.toJson()[unknownKey], {'value': 87});
  });
}
