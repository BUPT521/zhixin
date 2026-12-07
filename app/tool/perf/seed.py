import sqlite3
import datetime
import random

random.seed(20261207)
DB = 'zx-local.db'
c = sqlite3.connect(DB)
c.execute('PRAGMA foreign_keys=ON')

# 触发器只在 capturing=1 时采集；批量灌数据期间关掉采集
cols = [r[1] for r in c.execute('pragma table_info(revision_state)')]
print('revision_state cols:', cols)
for stmt in ['UPDATE revision_state SET capturing=0', 'UPDATE revision_state SET suppress=1']:
    try:
        c.execute(stmt)
    except Exception as e:
        print('skip', stmt, e)
c.commit()


def uid(seq):
    # UUIDv7 形态，同一前缀内按 seq 递增，保证按 id 排序与写入顺序一致
    return f'{0x01a25100 + seq:08x}-0000-7000-8000-{seq:012x}'


base = datetime.datetime(2026, 11, 20, 9, 0, 0)


def ts(dt):
    return dt.strftime('%Y-%m-%d %H:%M:%S')


seq = 1
goal_ids = []
for i in range(4):
    gid = uid(seq); seq += 1
    goal_ids.append(gid)
    created = base + datetime.timedelta(days=i, hours=i)
    c.execute(
        'INSERT INTO learning_goal (id,title,scope_text,due_date,status,created_at,updated_at) VALUES (?,?,?,?,?,?,?)',
        (gid, ['线性代数期末复习', '概率论与数理统计', '英语六级阅读', '数据结构与算法'][i],
         ['教材第 1-6 章', '教材第 1-4 章', '真题阅读部分', '树与图'][i],
         ts(base + datetime.timedelta(days=40 + i)) if i < 2 else None,
         'active' if i < 3 else 'paused', ts(created), ts(created)))

kNouns = ['特征值', '二次型', '条件概率', '随机变量', '背包问题', '最短路径', '阅读理解', '长难句']
material_ids = []
for i in range(12):
    mid = uid(seq); seq += 1
    material_ids.append(mid)
    created = base + datetime.timedelta(days=i, hours=2)
    c.execute(
        'INSERT INTO material (id,title,kind,goal_id,created_at,updated_at) VALUES (?,?,?,?,?,?)',
        (mid, f'{kNouns[i % len(kNouns)]} · 第 {i + 1} 份材料', 'book', goal_ids[i % len(goal_ids)], ts(created), ts(created)))
    pages = 64 if i == 0 else 3 + (i % 3)
    for p in range(1, pages + 1):
        pid = uid(seq); seq += 1
        body = (f'第 {p} 页 · {kNouns[i % len(kNouns)]}的推导与例题。' +
                '设矩阵 A 的特征值为 λ，则对应的特征向量满足 Ax=λx。' * 6 +
                '\n' + '把定义展开之后可以得到行列式方程，解出全部根即为特征值。' * 6)
        c.execute(
            'INSERT INTO material_page (id,material_id,page_no,label,content,created_at,updated_at) VALUES (?,?,?,?,?,?,?)',
            (pid, mid, p, f'第 {p} 页', body, ts(created), ts(created)))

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
for i in range(18):
    cid = uid(seq); seq += 1
    conv_ids.append(cid)
    created = datetime.datetime(2026, 11, 21, 8, 0, 0) + datetime.timedelta(hours=i * 7)
    question = questions[i % len(questions)] + (f'（第 {i + 1} 次问）' if i >= len(questions) else '')
    qid = uid(seq); seq += 1
    c.execute(
        'INSERT INTO conversation (id,title,goal_id,material_id,question_message_id,entry_kind,created_at,updated_at) VALUES (?,?,?,?,?,?,?,?)',
        (cid, question[:24], goal_ids[i % len(goal_ids)], material_ids[i % len(material_ids)], None, 'text', ts(created), ts(created + datetime.timedelta(minutes=3))))
    c.execute(
        'INSERT INTO message (id,conversation_id,role,content,created_at) VALUES (?,?,?,?,?)',
        (qid, cid, 'user', question, ts(created)))
    c.execute('UPDATE conversation SET question_message_id=? WHERE id=?', (qid, cid))
    for k in range(4):
        mid_msg = uid(seq); seq += 1
        answer = answers[(i + k) % len(answers)]
        if k == 3:
            answer = answer + '\n\n' + '再补一句：把上面的推导自己写一遍，比看第二遍更有效。' * 4
        c.execute(
            'INSERT INTO message (id,conversation_id,role,content,created_at) VALUES (?,?,?,?,?)',
            (mid_msg, cid, 'assistant', answer, ts(created + datetime.timedelta(minutes=k + 1))))

statuses = ['todo', 'todo', 'todo', 'doing', 'done', 'done', 'deferred']
for i in range(28):
    iid = uid(seq); seq += 1
    created = datetime.datetime(2026, 11, 25, 10, 0, 0) + datetime.timedelta(hours=i)
    status = statuses[i % len(statuses)]
    due = datetime.datetime(2026, 12, 7 + (i % 5), 20, 0, 0)
    c.execute(
        'INSERT INTO plan_item (id,goal_id,conversation_id,seq,title,note,page_from,page_to,due_at,est_minutes,priority,status,source,completed_at,created_at,updated_at) '
        'VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
        (iid, goal_ids[i % len(goal_ids)], conv_ids[i % len(conv_ids)], i + 1,
         f'{kNouns[i % len(kNouns)]} 第 {i + 1} 组练习',
         '做完对答案，把错的题目标出来。' if i % 2 else None,
         1, 20, ts(due), 30 + (i % 4) * 15, i % 3, status, 'user',
         ts(due - datetime.timedelta(days=1)) if status == 'done' else None, ts(created), ts(created)))

for i in range(24):
    mid = uid(seq); seq += 1
    created = datetime.datetime(2026, 11, 26, 9, 0, 0) + datetime.timedelta(hours=i * 3)
    c.execute(
        'INSERT INTO memory (id,kind,content,scope,source_kind,status,created_at,updated_at) VALUES (?,?,?,?,?,?,?,?)',
        (mid, ['episodic', 'semantic', 'procedural'][i % 3],
         f'{kNouns[i % len(kNouns)]}这一块容易卡住，先复习定义再看例题，最后自己推一遍。' * (1 + i % 3),
         None, 'user', 'active', ts(created), ts(created)))

c.commit()
print('counts:', {t: c.execute(f'select count(*) from {t}').fetchone()[0] for t in ['conversation', 'message', 'material', 'material_page', 'plan_item', 'memory', 'learning_goal']})
c.execute('PRAGMA wal_checkpoint(TRUNCATE)')
c.close()
