import datetime
import random
import sqlite3
import sys

random.seed(20261207)
DB = sys.argv[1] if len(sys.argv) > 1 else 'zx-local.db'
c = sqlite3.connect(DB)
c.execute('PRAGMA foreign_keys=ON')

REQUIRED_TABLES = [
    'learning_goal', 'material', 'material_page', 'knowledge_tag',
    'conversation', 'question', 'question_tag', 'attempt', 'message',
    'plan_item', 'study_log', 'memory', 'app_meta', 'asset_object',
    'sync_outbox', 'action_receipt', 'memory_usage',
]
existing = {row[0] for row in c.execute("SELECT name FROM sqlite_master WHERE type='table'")}
missing = [table for table in REQUIRED_TABLES if table not in existing]
if missing:
    raise SystemExit('目标库不是 schema 37 空库，缺少表：' + '、'.join(missing))
version_row = c.execute("SELECT value FROM app_meta WHERE key = 'schema_version'").fetchone()
if version_row is not None and version_row[0] != '37':
    raise SystemExit('目标库的 schema_version 是 %s，不是 37' % version_row[0])
for table in REQUIRED_TABLES:
    if table == 'app_meta':
        continue
    if c.execute('SELECT count(*) FROM "%s"' % table).fetchone()[0] > 0:
        raise SystemExit('目标库的 %s 表已有数据；seed.py 只能在空库上运行' % table)

def ts(dt):
    return dt.strftime('%Y-%m-%dT%H:%M:%S.000Z')

def insert(table, row):
    columns = ', '.join('"%s"' % key for key in row)
    marks = ', '.join('?' for _ in row)
    c.execute('INSERT INTO "%s" (%s) VALUES (%s)' % (table, columns, marks), tuple(row.values()))

def uid(seq):
    # UUIDv7 形态，同一前缀内按 seq 递增，保证按 id 排序与写入顺序一致。
    return f'{0x01a25100 + seq:08x}-0000-7000-8000-{seq:012x}'

base = datetime.datetime(2026, 12, 7, 9, 0, 0)
now = datetime.datetime(2026, 12, 16, 9, 0, 0)
seq = 1

goal_ids = []
for i in range(4):
    gid = uid(seq); seq += 1
    goal_ids.append(gid)
    created = base + datetime.timedelta(days=i, hours=i)
    insert('learning_goal', {
        'id': gid,
        'title': ['线性代数期末复习', '概率论与数理统计', '英语六级阅读', '数据结构与算法'][i],
        'description': ['教材第 1-6 章', '教材第 1-4 章', '真题阅读部分', '树与图'][i],
        'status': 'active' if i < 3 else 'paused',
        'target_date': (base + datetime.timedelta(days=30 + i)).strftime('%Y-%m-%d') if i < 2 else None,
        'created_at': ts(created),
        'updated_at': ts(created),
        'deleted_at': None,
    })

kNouns = ['特征值', '二次型', '条件概率', '随机变量', '背包问题', '最短路径', '阅读理解', '长难句']
material_ids = []
material_pages = []
for i in range(12):
    mid = uid(seq); seq += 1
    material_ids.append(mid)
    created = base + datetime.timedelta(days=i, hours=2)
    pages = 64 if i == 0 else 3 + (i % 3)
    material_pages.append(pages)
    insert('material', {
        'id': mid,
        'title': f'{kNouns[i % len(kNouns)]} · 第 {i + 1} 份材料',
        'goal_id': goal_ids[i % len(goal_ids)],
        'source_kind': 'pdf' if i % 2 == 0 else 'text',
        'source_file_name': None,
        'source_file_hash': None,
        'last_read_page': 1,
        'total_pages': pages,
        'outline_json': None,
        'parse_status': 'ready',
        'created_at': ts(created),
        'updated_at': ts(created),
        'deleted_at': None,
    })
    for p in range(1, pages + 1):
        pid = uid(seq); seq += 1
        body = (f'第 {p} 页 · {kNouns[i % len(kNouns)]}的推导与例题。' +
                '设矩阵 A 的特征值为 λ，则对应的特征向量满足 Ax=λx。' * 6 +
                '\n' + '把定义展开之后可以得到行列式方程，解出全部根即为特征值。' * 6)
        insert('material_page', {
            'id': pid,
            'material_id': mid,
            'page_no': p,
            'label': f'第 {p} 页',
            'content': body,
            'image_hash': None,
            'created_at': ts(created),
            'updated_at': ts(created),
            'deleted_at': None,
        })

tag_ids = []
for i, name in enumerate(kNouns):
    tid = uid(seq); seq += 1
    tag_ids.append(tid)
    created = base + datetime.timedelta(days=i, hours=3)
    insert('knowledge_tag', {
        'id': tid,
        'goal_id': goal_ids[i % len(goal_ids)],
        'name': name,
        'normalized_name': name,
        'created_at': ts(created),
        'updated_at': ts(created),
        'deleted_at': None,
    })

questions = [
    '这道题为什么要先求特征值再判断相似？',
    '背包问题里状态转移方程怎么推出来？',
    '条件概率和贝叶斯公式的区别是什么？',
    '阅读理解里长难句应该先抓哪部分？',
    '二次型化标准形的步骤能再讲一遍吗？',
    '为什么这个极限不能用洛必达法则？',
    '图的最短路径算法怎么选？',
    '英语作文的开头有哪些写法？',
]
answers = [
    '## 先看相似的定义\n\n两个矩阵相似，指的是存在可逆矩阵 P，使得 B = P⁻¹AP。\n\n### 为什么先求特征值\n\n相似变换保持特征多项式不变，所以特征值是相似不变量：\n\n1. 特征值相同是相似的必要条件；\n2. 特征向量在变换下按 P⁻¹ 映射；\n3. 若特征值不同，两个矩阵一定不相似。\n\n```dart\nfinal det = matrix.determinant();\n```\n\n所以先求特征值，是为了用必要条件快速排除，而不是直接证明相似。',
    '## 状态与转移\n\n设 `dp[i][w]` 表示前 i 件物品、容量 w 时的最大价值，转移有两种选择：\n\n- 不选第 i 件：`dp[i-1][w]`\n- 选第 i 件：`dp[i-1][w-weight[i]] + value[i]`\n\n> 两者取较大值，注意容量不足时只能不选。\n\n滚动数组可以把空间压到一维，但内层循环必须倒序。',
]
conv_ids = []
question_ids = []
masteries = ['unmastered', 'vague', 'basic', 'mastered']
results = ['correct', 'partial', 'wrong', 'uncertain']
for i in range(18):
    cid = uid(seq); seq += 1
    qid = uid(seq); seq += 1
    uid_qmsg = uid(seq); seq += 1
    attempt_id = uid(seq); seq += 1
    conv_ids.append(cid)
    question_ids.append(qid)
    created = datetime.datetime(2026, 12, 8, 8, 0, 0) + datetime.timedelta(hours=i * 7)
    question = questions[i % len(questions)] + (f'（第 {i + 1} 次问）' if i >= len(questions) else '')
    mastery = masteries[i % len(masteries)]
    insert('conversation', {
        'id': cid,
        'title': question[:24],
        'goal_id': goal_ids[i % len(goal_ids)],
        'material_id': material_ids[i % len(material_ids)],
        'ended_at': None,
        'created_at': ts(created),
        'updated_at': ts(created + datetime.timedelta(minutes=4)),
        'deleted_at': None,
    })
    next_review = None if mastery == 'mastered' else ts(now + datetime.timedelta(days=1 + (i % 5)))
    insert('question', {
        'id': qid,
        'goal_id': goal_ids[i % len(goal_ids)],
        'conversation_id': cid,
        'origin_message_id': uid_qmsg,
        'material_id': material_ids[i % len(material_ids)],
        'page_no': 1,
        'stem': question,
        'image_hashes_json': '[]',
        'reference_solution': answers[i % len(answers)],
        'mastery': mastery,
        'hint_level': i % 4,
        'interval_days': [1, 3, 7, 30][i % 4],
        'review_count': i % 5,
        'next_review_at': next_review,
        'last_attempted_at': ts(created + datetime.timedelta(minutes=3)),
        'created_at': ts(created),
        'updated_at': ts(created + datetime.timedelta(minutes=4)),
        'deleted_at': None,
    })
    insert('attempt', {
        'id': attempt_id,
        'question_id': qid,
        'source_message_id': uid_qmsg,
        'answer_text': f'这是第 {i + 1} 次作答的关键步骤：先写出定义，再代入条件。',
        'draft_text': '',
        'solution_note': '',
        'is_correct': 1 if i % 3 == 0 else 0,
        'max_hint_level': i % 3,
        'feedback': '',
        'model_result': results[i % len(results)],
        'model_basis': '按题干条件与关键步骤核对。',
        'user_basis': None,
        'redo_of_attempt_id': None,
        'submitted_at': ts(created + datetime.timedelta(minutes=2)),
        'created_at': ts(created),
        'updated_at': ts(created + datetime.timedelta(minutes=4)),
        'deleted_at': None,
    })
    insert('message', {
        'id': uid_qmsg,
        'conversation_id': cid,
        'question_id': qid,
        'attempt_id': None,
        'role': 'user',
        'help_kind': None,
        'content': question,
        'image_hashes_json': '[]',
        'structured_json': None,
        'created_at': ts(created),
        'updated_at': ts(created),
        'deleted_at': None,
    })
    for k in range(4):
        mid_msg = uid(seq); seq += 1
        answer = answers[(i + k) % len(answers)]
        if k == 3:
            answer = answer + '\n\n' + '再补一句：把上面的推导自己写一遍，比看第二遍更有效。' * 4
        insert('message', {
            'id': mid_msg,
            'conversation_id': cid,
            'question_id': qid,
            'attempt_id': None,
            'role': 'assistant',
            'help_kind': None,
            'content': answer,
            'image_hashes_json': '[]',
            'structured_json': None,
            'created_at': ts(created + datetime.timedelta(minutes=k + 1)),
            'updated_at': ts(created + datetime.timedelta(minutes=k + 1)),
            'deleted_at': None,
        })
    for tag_index in (i % len(tag_ids), (i + 1) % len(tag_ids)):
        link_id = uid(seq); seq += 1
        insert('question_tag', {
            'id': link_id,
            'question_id': qid,
            'tag_id': tag_ids[tag_index],
            'created_at': ts(created),
            'updated_at': ts(created),
            'deleted_at': None,
        })

statuses = ['todo', 'todo', 'todo', 'doing', 'done', 'done', 'deferred']
for i in range(28):
    iid = uid(seq); seq += 1
    created = datetime.datetime(2026, 12, 9, 10, 0, 0) + datetime.timedelta(hours=i)
    status = statuses[i % len(statuses)]
    due = datetime.datetime(2026, 12, 17 + (i % 5), 20, 0, 0)
    insert('plan_item', {
        'id': iid,
        'goal_id': goal_ids[i % len(goal_ids)],
        'conversation_id': conv_ids[i % len(conv_ids)],
        'question_id': question_ids[i % len(question_ids)],
        'material_id': material_ids[i % len(material_ids)],
        'page_no': 1,
        'title': f'{kNouns[i % len(kNouns)]} 第 {i + 1} 组练习',
        'note': '做完对答案，把错的题目标出来。' if i % 2 else '',
        'status': status,
        'priority': i % 3,
        'estimated_minutes': 30 + (i % 4) * 15,
        'due_at': ts(due),
        'completed_at': ts(due - datetime.timedelta(days=1)) if status == 'done' else None,
        'created_at': ts(created),
        'updated_at': ts(created),
        'deleted_at': None,
    })

memory_ids = []
for i in range(24):
    mid = uid(seq); seq += 1
    memory_ids.append(mid)
    created = datetime.datetime(2026, 12, 10, 9, 0, 0) + datetime.timedelta(hours=i * 3)
    insert('memory', {
        'id': mid,
        'goal_id': goal_ids[i % len(goal_ids)] if i % 3 else None,
        'material_id': material_ids[i % len(material_ids)] if i % 4 == 0 else None,
        'content': f'{kNouns[i % len(kNouns)]}这一块容易卡住，先复习定义再看例题，最后自己推一遍。' * (1 + i % 3),
        'is_pinned': 1 if i % 6 == 0 else 0,
        'valid_until': ts(now + datetime.timedelta(days=180 + i)) if i % 5 == 0 else None,
        'source_kind': ['user', 'conversation', 'question', 'attempt', 'manual'][i % 5],
        'source_id': question_ids[i % len(question_ids)] if i % 2 else None,
        'created_at': ts(created),
        'updated_at': ts(created),
        'deleted_at': None,
    })
    insert('memory_usage', {
        'memory_id': mid,
        'recall_count': i % 5,
        'search_count': i % 3,
        'last_used_at': ts(created + datetime.timedelta(hours=i)),
    })

for key, value in (('schema_version', '37'), ('sync_protocol_version', '2')):
    c.execute('INSERT OR REPLACE INTO app_meta ("key", value, updated_at) VALUES (?, ?, ?)', (key, value, ts(now)))

c.commit()
print('counts:', {
    table: c.execute('SELECT count(*) FROM "%s"' % table).fetchone()[0]
    for table in ('learning_goal', 'material', 'material_page', 'conversation', 'question',
                  'attempt', 'message', 'plan_item', 'memory')
})
c.execute('PRAGMA wal_checkpoint(TRUNCATE)')
c.close()
