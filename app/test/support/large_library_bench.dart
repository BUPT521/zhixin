import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/write_transactions.dart';
import 'package:zhixin/data/repository/attempt_repository.dart';
import 'package:zhixin/data/repository/conversation_repository.dart';
import 'package:zhixin/data/repository/knowledge_tag_repository.dart';
import 'package:zhixin/data/repository/material_repository.dart';
import 'package:zhixin/data/repository/memory_repository.dart';
import 'package:zhixin/data/repository/question_repository.dart';
import 'package:zhixin/data/repository/task_repository.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/material.dart';
import 'package:zhixin/domain/rules/attachments.dart';

/// 合成大库基准的固定规模与随机种子（环境变量由基准用例解析后传入）。
///
/// 所有内容都由 [seed] 决定：讲义正文、题目与回答、消息、记忆、附件字节都按
/// 固定种子生成，同一组参数在两次运行里得到相同的正文与附件哈希。记录主键与
/// 创建时间由应用生成器产生，不同运行之间主键不同，行数、正文总量与附件总量
/// 相同。
class LargeLibraryScale {
  const LargeLibraryScale({
    required this.seed,
    required this.goals,
    required this.questions,
    required this.conversations,
    required this.messagesPerConversation,
    required this.memories,
    required this.materials,
    required this.pagesPerMaterial,
    required this.pageChars,
    required this.attachmentMiB,
  });

  final int seed;
  final int goals;
  final int questions;
  final int conversations;
  final int messagesPerConversation;
  final int memories;
  final int materials;
  final int pagesPerMaterial;
  final int pageChars;
  final int attachmentMiB;

  int get attachmentBytes => attachmentMiB * 1024 * 1024;

  Map<String, Object> toJson() => {
    'seed': seed,
    'goals': goals,
    'questions': questions,
    'conversations': conversations,
    'messages_per_conversation': messagesPerConversation,
    'memories': memories,
    'materials': materials,
    'pages_per_material': pagesPerMaterial,
    'page_chars': pageChars,
    'attachment_mib_each': attachmentMiB,
    'attachment_bytes_each': attachmentBytes,
  };
}

/// 基准摘要要逐表报出的行数；空库也按这份表名补零。
const List<String> benchRowCountTables = [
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
  'asset_object',
  'sync_outbox',
];

/// 空库的行数摘要：每张表都是 0，字段与 [seedLargeLibrary] 的返回保持一致。
Map<String, Object?> emptyLargeLibrarySummary(int seed) => {
  'seed': seed,
  'row_counts': {for (final table in benchRowCountTables) table: 0},
  'page_chars': 0,
  'question_chars': 0,
  'message_chars': 0,
  'answer_chars': 0,
  'attachment_count': 0,
  'attachment_bytes': 0,
  'seed_ms': 0.0,
};

/// 生成一份合成大库并返回行数、正文字符数与附件总量。
///
/// 在独立 isolate 里运行：讲义的逐页正文、随机附件字节与事务里的临时列表都
/// 随这个 isolate 结束释放，不会算进后续测量阶段的常驻内存。附件字节每次只
/// 在生成一份材料时留在内存里，不把全部附件同时读进进程。
Future<Map<String, Object?>> seedLargeLibrary({
  required String filesDir,
  required String dbPath,
  required LargeLibraryScale scale,
  required DateTime seededAt,
}) async {
  final stopwatch = Stopwatch()..start();
  DateTime clock() => seededAt;
  final attachmentBytes = scale.attachmentBytes;
  await Directory(p.join(filesDir, assetsDirName)).create(recursive: true);
  await Directory(p.join(filesDir, questionImagesDirName))
      .create(recursive: true);
  final db = await openZhixinDatabase(path: dbPath, clock: clock);
  late Map<String, Object?> summary;
  try {
    final tasks = TaskRepository(db, clock: clock);
    final materials = MaterialRepository(
      db,
      clock: clock,
      assets: AssetStore(filesDir: filesDir, clock: clock),
    );
    final tags = KnowledgeTagRepository(db, clock: clock);
    final conversations = ConversationRepository(db, clock: clock);
    final questions = QuestionRepository(db, tags: tags, clock: clock);
    final attempts = AttemptRepository(db, clock: clock);
    final memories = MemoryRepository(db, clock: clock);
    final transactions = WriteTransactions(db, clock: clock);

    // 整库写入放在一个事务里：基准关心的是读路径与导出、预检、索引的开销，
    // 生成阶段只负责把数据写成应用可正常读取、可导出的形状。
    await transactions.run((txn) async {
      final goalIds = <String>[];
      for (var g = 0; g < scale.goals; g++) {
        goalIds.add(
          await tasks.createGoal(
            title: '目标 ${g + 1}：矩阵的秩与线性方程组',
            transaction: txn,
          ),
        );
      }

      final tagsByGoal = <String, List<String>>{};
      for (var g = 0; g < goalIds.length; g++) {
        final list = <String>[];
        for (var k = 0; k < 3; k++) {
          list.add(
            await tags.ensure(
              '知识点 ${g + 1}-${k + 1}',
              goalId: goalIds[g],
              transaction: txn,
            ),
          );
        }
        tagsByGoal[goalIds[g]] = list;
      }
      final unassignedTags = <String>[];
      for (var k = 0; k < 4; k++) {
        unassignedTags.add(
          await tags.ensure('通用知识点 ${k + 1}', transaction: txn),
        );
      }

      final materialIds = <String>[];
      for (var m = 0; m < scale.materials; m++) {
        final drafts = <MaterialPageDraft>[];
        for (var page = 1; page <= scale.pagesPerMaterial; page++) {
          drafts.add((
            pageNo: page,
            content: lecturePageText(
              seed: scale.seed,
              material: m,
              page: page,
              chars: scale.pageChars,
            ),
            label: '第 $page 页',
            imageHash: null,
            semanticBlocks: null,
          ));
        }
        final goalId = goalIds.isEmpty ? null : goalIds[m % goalIds.length];
        final sourceFile = attachmentBytes > 0
            ? () {
                final bytes = syntheticRandomBytes(
                  scale.seed + m * 7919,
                  attachmentBytes,
                );
                return (
                  name: 'lecture_${m + 1}.pdf',
                  hash: AssetStore.hashBytes(bytes),
                  bytes: bytes,
                );
              }()
            : null;
        materialIds.add(
          await materials.createWithPages(
            title: '合成讲义 ${m + 1}',
            pages: drafts,
            kind: MaterialSourceKind.pdf,
            goalId: goalId,
            sourceFile: sourceFile,
            transaction: txn,
          ),
        );
      }

      final conversationIds = <String>[];
      for (var c = 0; c < scale.conversations; c++) {
        final conversationId = await conversations.create(
          title: '第 ${c + 1} 次讨论',
          goalId: goalIds.isEmpty ? null : goalIds[c % goalIds.length],
          materialId: materialIds.isEmpty
              ? null
              : materialIds[c % materialIds.length],
          transaction: txn,
        );
        conversationIds.add(conversationId);
        for (var m = 0; m < scale.messagesPerConversation; m++) {
          final role = m.isEven ? MessageRole.user : MessageRole.assistant;
          await conversations.append(
            conversationId,
            role: role,
            content: discussionText(scale.seed, c, m, role: role),
            transaction: txn,
          );
        }
      }

      for (var i = 0; i < scale.questions; i++) {
        final goalId = goalIds.isEmpty
            ? null
            : (i % 10 == 9 ? null : goalIds[i % goalIds.length]);
        final materialId = materialIds.isEmpty
            ? null
            : materialIds[i % materialIds.length];
        final pageNo = scale.pagesPerMaterial > 0
            ? (i % scale.pagesPerMaterial) + 1
            : null;
        final questionId = await questions.create(
          goalId: goalId,
          conversationId: conversationIds.isEmpty
              ? null
              : conversationIds[i % conversationIds.length],
          materialId: materialId,
          pageNo: pageNo,
          stem: questionStem(scale.seed, i),
          referenceSolution: questionSolution(scale.seed, i),
          transaction: txn,
        );
        // 每道题都有一条已提交作答；每三题再留一份未提交的二次作答草稿，
        // 记录页一页里因此同时有最近作答与草稿两种关联数据。
        final attempt = await attempts.ensureOpen(questionId, transaction: txn);
        await attempts.submit(
          attempt.id,
          answerText: answerText(scale.seed, i),
          solutionNote: '按秩判断解的情况，再写通解。',
          isCorrect: i.isEven,
          transaction: txn,
        );
        if (i % 3 == 0) {
          await attempts.ensureOpen(
            questionId,
            redoOfAttemptId: attempt.id,
            draftText: '第二次作答还在整理步骤',
            transaction: txn,
          );
        }
        final pool = goalId != null ? tagsByGoal[goalId]! : unassignedTags;
        await tags.attach(questionId, pool[i % pool.length], transaction: txn);
        if (i % 4 == 0) {
          await tags.attach(
            questionId,
            pool[(i + 1) % pool.length],
            transaction: txn,
          );
        }
      }

      for (var i = 0; i < scale.memories; i++) {
        await memories.create(
          goalId: goalIds.isEmpty ? null : goalIds[i % goalIds.length],
          content: memoryText(scale.seed, i),
          isPinned: i % 10 == 0,
          transaction: txn,
        );
      }
    });

    final rowCounts = <String, int>{};
    for (final table in benchRowCountTables) {
      rowCounts[table] = await _countRows(db, table);
    }
    final attachmentCount = scale.materials > 0 && attachmentBytes > 0
        ? scale.materials
        : 0;
    summary = {
      'seed': scale.seed,
      'row_counts': rowCounts,
      'page_chars': await _sumChars(db, 'material_page', 'content', ''),
      'question_chars': await _sumChars(
        db,
        'question',
        'stem',
        'reference_solution',
      ),
      'message_chars': await _sumChars(db, 'message', 'content', ''),
      'answer_chars': await _sumChars(
        db,
        'attempt',
        'answer_text',
        'solution_note',
        where: 'submitted_at IS NOT NULL',
      ),
      'attachment_count': attachmentCount,
      'attachment_bytes': attachmentCount * attachmentBytes,
    };
  } finally {
    await db.close();
  }
  stopwatch.stop();
  return {...summary, 'seed_ms': _roundedMs(stopwatch.elapsedMicroseconds)};
}

Future<int> _countRows(RawDatabase db, String table) async {
  final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM "$table"');
  return (rows.first['c']! as num).toInt();
}

Future<int> _sumChars(
  RawDatabase db,
  String table,
  String column,
  String secondColumn, {
  String? where,
}) async {
  final extra = secondColumn.isEmpty
      ? ''
      : ' + COALESCE(LENGTH("$secondColumn"), 0)';
  final filter = where == null ? '' : ' WHERE $where';
  final rows = await db.rawQuery(
    'SELECT COALESCE(SUM(LENGTH("$column")$extra), 0) AS c FROM "$table"$filter',
  );
  return (rows.first['c']! as num).toInt();
}

double _roundedMs(int micros) => (micros / 100).round() / 10;

/// 生成一段固定种子、带有句号与换行的中文讲义正文，长度最多 [chars] 个码元。
///
/// 每页正文由固定的数学句子池按种子随机抽取；句子以句号、问号结尾，周期性
/// 补充页码段落与换行。切块器因此能在后半段找到正常边界，目录里的正文也不
/// 会是一整段没有标点的长串。全部字符都在 BMP 内，按码元截取不会拆开代理对。
String lecturePageText({
  required int seed,
  required int material,
  required int page,
  required int chars,
}) {
  if (chars <= 0) return '';
  final random = math.Random(
    seed ^ (material * 1009 + page * 7919) ^ 0x5F3759DF,
  );
  final buffer = StringBuffer();
  var sentenceIndex = 0;
  while (buffer.length < chars) {
    if (sentenceIndex % 9 == 0) {
      buffer.write(
        '第 ${material + 1} 份讲义第 $page 页第 ${sentenceIndex ~/ 9 + 1} 段讨论矩阵的秩与线性方程组的解。',
      );
    } else {
      buffer.write(_lectureSentences[random.nextInt(_lectureSentences.length)]);
    }
    if (sentenceIndex % 6 == 5) buffer.write('\n');
    sentenceIndex++;
  }
  final text = buffer.toString();
  return text.length <= chars ? text : text.substring(0, chars);
}

const List<String> _lectureSentences = [
  '矩阵 A 的秩等于其行阶梯形中非零行的个数。',
  '线性方程组有解的充分必要条件是系数矩阵的秩等于增广矩阵的秩。',
  '当系数矩阵的秩等于未知量个数时，方程组有唯一解。',
  '对增广矩阵作初等行变换，不改变方程组的解集与系数矩阵的秩。',
  '齐次线性方程组的基础解系所含向量个数等于未知量个数减系数矩阵的秩。',
  '若矩阵的秩为 r，则它的任意 r+1 阶子式都等于零。',
  '非齐次线性方程组的通解等于对应齐次方程组的通解加上一个特解。',
  '初等行变换对应左乘初等矩阵，因此不会改变矩阵的行秩。',
  '矩阵的行秩等于列秩，也等于其最高阶非零子式的阶数。',
  '设 A 是 m 行 n 列矩阵，则秩不超过 min(m, n)。',
  '当增广矩阵的秩大于系数矩阵的秩时，线性方程组无解。',
  '两个线性方程组同解当且仅当它们的增广矩阵行等价。',
  '向量组的极大线性无关组所含向量的个数称为这个向量组的秩。',
  '若一组向量线性无关，则它的任意非空子集也线性无关。',
  '解空间是齐次线性方程组全部解构成的向量空间，其维数为 n 减秩。',
  '矩阵的秩在初等变换下保持不变，这是用行阶梯形求秩的依据。',
  '把系数矩阵化为行最简形，可以直接读出主元变量与自由变量。',
  '若向量组的秩等于向量个数，则这组向量线性无关。',
  '克拉默法则要求系数行列式不为零，此时方程组的解唯一。',
  '对于方阵 A，A 可逆的充分必要条件是 A 的秩等于它的阶数。',
  '线性映射的核空间维数加上像空间维数等于定义域维数。',
  '分块矩阵的秩满足若干不等式，做行变换时要注意分块的结构。',
  '把线性方程组的解写成向量形式，有助于理解解空间的几何意义。',
  '复习时先看清未知量个数与方程个数，再比较系数矩阵与增广矩阵的秩。',
];

/// 固定种子的不可压缩字节序列，用来生成接近真实 PDF 体积的源文件。
///
/// 采用 32 位 xorshift，只求快速生成与跨运行可复现；输出字节在压缩包里不能
/// 被明显压小，这样导出、预检的耗时与磁盘占用才接近随机二进制附件的量级。
Uint8List syntheticRandomBytes(int seed, int length) {
  final out = Uint8List(length);
  var state = ((seed & 0xFFFFFFFF) * 2654435761 + 1) & 0xFFFFFFFF;
  if (state == 0) state = 0x9E3779B9;
  var i = 0;
  while (i + 4 <= length) {
    state ^= (state << 13) & 0xFFFFFFFF;
    state ^= state >> 17;
    state ^= (state << 5) & 0xFFFFFFFF;
    out[i++] = state & 0xFF;
    out[i++] = (state >> 8) & 0xFF;
    out[i++] = (state >> 16) & 0xFF;
    out[i++] = (state >> 24) & 0xFF;
  }
  while (i < length) {
    state ^= (state << 13) & 0xFFFFFFFF;
    state ^= state >> 17;
    state ^= (state << 5) & 0xFFFFFFFF;
    out[i++] = state & 0xFF;
  }
  return out;
}

String questionStem(int seed, int index) {
  final random = math.Random(seed ^ (index * 2654435761));
  final rank = index % 5 + 1;
  final unknown = rank + index % 3 + 1;
  final pick = _questionStems[random.nextInt(_questionStems.length)];
  return '第 ${index + 1} 题：$pick（已知秩为 $rank，未知量个数为 $unknown）';
}

String questionSolution(int seed, int index) {
  final random = math.Random(seed ^ (index * 40503));
  return _questionSolutions[random.nextInt(_questionSolutions.length)];
}

String answerText(int seed, int index) {
  final random = math.Random(seed ^ (index * 2246822519));
  final pick = _answerSentences[random.nextInt(_answerSentences.length)];
  return '我的作答：$pick 这道题里系数矩阵与增广矩阵的秩判断最关键。';
}

String discussionText(
  int seed,
  int conversation,
  int message, {
  required MessageRole role,
}) {
  final random = math.Random(seed ^ (conversation * 7919 + message * 104729));
  if (role == MessageRole.user) {
    final pick =
        _discussionQuestions[random.nextInt(_discussionQuestions.length)];
    return '第 ${conversation + 1} 次讨论：$pick';
  }
  final pick = _discussionAnswers[random.nextInt(_discussionAnswers.length)];
  return '可以这样理解：$pick 我们再结合讲义里的例题把步骤写一遍。';
}

String memoryText(int seed, int index) {
  final random = math.Random(seed ^ (index * 31337));
  final pick = _memorySentences[random.nextInt(_memorySentences.length)];
  return '记忆 ${index + 1}：$pick';
}

const List<String> _questionStems = [
  '求下列线性方程组的通解，并写出对应齐次方程组的基础解系',
  '判断矩阵的秩，并说明行秩与列秩为什么相等',
  '已知增广矩阵的行阶梯形，讨论方程组解的情况',
  '用初等行变换把矩阵化为行最简形，并读出主元变量',
  '证明一组向量线性无关，并求它的极大线性无关组',
  '求矩阵的秩，判断这个方阵是否可逆',
  '设齐次线性方程组的系数矩阵秩为 r，求其解空间的维数',
  '给出非齐次方程组的特解与导出组的通解',
  '判断向量组是否线性相关，并写出相关关系式',
  '用克拉默法则解方程组，并说明适用条件',
];

const List<String> _questionSolutions = [
  '先对增广矩阵作初等行变换化为行阶梯形，比较系数矩阵与增广矩阵的秩；有解时取自由变量写出通解。',
  '把矩阵化为行阶梯形数非零行的个数即得秩；再对转置矩阵做同样变换，行秩与列秩相等。',
  '当增广矩阵的秩大于系数矩阵的秩时无解；两者相等且等于未知量个数时唯一解；小于未知量个数时无穷多解。',
  '按主元所在列确定主元变量，其余为自由变量；把自由变量依次取单位向量即可写出基础解系。',
  '先设线性组合等于零向量，整理成齐次方程组；若系数矩阵满秩则线性无关，否则取非零解写出相关关系。',
  '初等变换不改变秩；方阵的秩等于阶数时它可逆，否则行列式为零。',
  '齐次方程组解空间的维数等于未知量个数减去系数矩阵的秩，基础解系恰好含这么多向量。',
  '非齐次方程组的通解由对应齐次方程组的通解加上任一特解得到，特解可由增广矩阵行变换读出一组。',
  '把向量按列排成矩阵，比较秩与向量个数；秩小于个数时线性相关，否则线性无关。',
  '先算系数矩阵行列式，非零时按克拉默法则写出各未知量；为零时法则不适用，要另行讨论。',
];

const List<String> _answerSentences = [
  '先把增广矩阵化成行阶梯形，再比较两个秩。',
  '我有一步行变换写错了，重新算了一遍之后秩对上了。',
  '自由变量取单位向量之后，基础解系直接写出来了。',
  '这题要看系数矩阵的列数，不能只看方程个数。',
  '特解可以取自由变量全为零，代回原方程得到。',
  '方阵的秩等于阶数，所以它可逆，解唯一。',
  '线性相关的组合系数还要代回检验一遍。',
  '通解写成齐次通解加特解的形式比较清楚。',
];

const List<String> _discussionQuestions = [
  '矩阵的秩和线性方程组解的情况到底怎么对应？',
  '为什么基础解系的个数是未知量个数减秩？',
  '行变换会不会改变方程组的解集？',
  '这一页的例题里特解是怎么取的？',
  '极大线性无关组是不是不唯一？',
  '行列式为零和矩阵不可逆是一回事吗？',
  '增广矩阵的秩和系数矩阵的秩要分别算吗？',
  '向量组线性相关与线性无关怎么快速判断？',
];

const List<String> _discussionAnswers = [
  '先把系数矩阵与增广矩阵分别化成行阶梯形，比较它们的秩就能判断无解、唯一解或无穷多解。',
  '初等行变换对应左乘可逆矩阵，不会改变方程组的解集，所以可以放心用行变换求解。',
  '固定主元变量和自由变量之后，自由变量每取一个单位向量都能得到基础解系里的一个向量。',
  '特解通常让自由变量全部取零，再回代主元变量；只要满足原方程即可，并不唯一。',
  '极大线性无关组可以不唯一，但所含向量的个数固定，就是向量组的秩。',
  '线性相关说明存在不全为零的组合系数使组合为零，可以先设系数再解齐次方程组。',
];

const List<String> _memorySentences = [
  '复习时先判断系数矩阵与增广矩阵的秩，再讨论线性方程组解的情况。',
  '矩阵的秩等于行阶梯形中非零行的个数，行变换不改变秩。',
  '基础解系所含向量个数等于未知量个数减去系数矩阵的秩。',
  '非齐次方程组的通解等于对应齐次方程组的通解加上一个特解。',
  '方阵可逆的充分必要条件是它的秩等于阶数。',
  '极大线性无关组所含向量的个数称为向量组的秩。',
  '齐次线性方程组的解空间是向量空间，其维数就是基础解系的大小。',
  '比较秩的大小时要同时看系数矩阵和增广矩阵，漏掉一个会判断错。',
];
