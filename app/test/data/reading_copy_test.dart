import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/data/backup/data_package_service.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/raw_executor.dart';
import 'package:zhixin/data/db/sql.dart';
import 'package:zhixin/domain/models/backup_error.dart';
import 'package:zhixin/domain/rules/attachments.dart';
import 'package:zhixin/domain/rules/package_budget.dart';
import 'package:zhixin/domain/rules/schema_version.dart';

void main() {
  late Directory dir;
  late String dbPath;
  late RawDatabase db;
  late File copy;
  const now = '2026-12-10T08:26:00.000Z';
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('zhixin_reading_');
    dbPath = p.join(dir.path, 'zhixin.db');
    db = await openZhixinDatabase(path: dbPath);
    copy = File(p.join(dir.path, 'zhixin-backup.zhixin.zip'));
  });
  tearDown(() async {
    await db.close();
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  DataPackageService service({PackageBudget budget = const PackageBudget()}) =>
      DataPackageService(
        filesDir: dir.path,
        dbPath: dbPath,
        appVersion: 'test',
        schemaVersion: zhixinSchemaVersion,
        budget: budget,
        clock: () => DateTime.parse(now),
      );
  Future<void> add(String table, String id, Map<String, Object?> fields) async {
    await insertRow(db, table, {
      'id': id,
      'created_at': now,
      'updated_at': now,
      ...fields,
    });
  }

  Future<String> asset(Uint8List bytes) async {
    final hash = AssetStore.hashBytes(bytes);
    await AssetStore(filesDir: dir.path).putBytes(db, hash, bytes);
    return hash;
  }

  Future<Archive> archive() async =>
      ZipDecoder().decodeBytes(await copy.readAsBytes());
  String html(Archive contents) =>
      utf8.decode(contents.findFile('index.html')!.readBytes()!);
  Future<void> pictureQuestion(String hash) async {
    await add('question', 'p', {
      'stem': '条件概率',
      'image_hashes_json': jsonEncode([hash]),
      'mastery': 'unrated',
    });
  }

  test('可直接打开分享的 GIF 与 BMP 图片，不明类型仍作为原始附件保存', () async {
    final gif = base64Decode(
      'R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAUwAOw==',
    );
    final gif87 = Uint8List.fromList(gif)..[4] = 55;
    final bmp = Uint8List.fromList([
      66,
      77,
      58,
      0,
      0,
      0,
      ...List.filled(52, 0),
    ]);
    final binary = Uint8List.fromList([1, 3, 4, 6]);
    await add('question', 'q', {
      'stem': '题图',
      'image_hashes_json': jsonEncode([
        for (final data in [gif, gif87, bmp, binary]) await asset(data),
      ]),
    });
    await service().exportPackageTo(copy.path);
    final contents = await archive();
    final page = html(contents);
    for (final (data, ext) in [
      (gif, 'gif'),
      (gif87, 'gif'),
      (bmp, 'bmp'),
      (binary, 'bin'),
    ]) {
      final path = '${assetZipPath(AssetStore.hashBytes(data))}.$ext';
      expect(contents.findFile(path)?.readBytes(), data);
      expect(page, contains('href="$path"'));
    }
    expect('alt="原图"'.allMatches(page), hasLength(3));
    expect('另存原始附件'.allMatches(page), hasLength(1));
  });

  test('保留手填出处与非连续页码，原件只显示文件名', () async {
    await add('material', 'book', {
      'title': '节选',
      'source_kind': 'text',
      'source_file_name': '概率论教材 <修订版> 第 8 章',
    });
    for (final n in [67, 83]) {
      await add('material_page', 'book-$n', {
        'material_id': 'book',
        'page_no': n,
        'content': '原文$n',
      });
    }
    await add('material', 'missing', {
      'title': '附录',
      'source_kind': 'pdf',
      'source_file_name': r'C:\私有目录\附表.pdf',
      'source_file_hash': await asset(utf8.encode('%PDF-1.7')),
    });
    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    expect(page, contains('概率论教材 &lt;修订版&gt; 第 8 章'));
    expect(page, contains('第 67 页'));
    expect(page, contains('第 83 页'));
    expect(page, contains('.pdf">查看原件'));
    expect(page, contains('附表.pdf'));
    expect(page, isNot(contains('私有目录')));
  });

  test('离线网页区分原话、讲解、作答与反馈，来源可回到原文，原件逐字节不变', () async {
    final original = Uint8List.fromList(
      utf8.encode('\uFEFF# 事件的关系\r\n## 两个条件\r\n正文\r\n'),
    );
    final originalHash = await asset(original);
    final picture = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jR3sAAAAASUVORK5CYII=',
    );
    final imageHash = await asset(picture);
    await add('material', 'handout', {
      'title': '概率论讲义',
      'source_kind': 'markdown',
      'source_file_hash': originalHash,
      'source_file_name': '/private/原讲义.md',
    });
    await add('material_page', 'page', {
      'material_id': 'handout',
      'page_no': 1,
      'label': '两个条件',
      'content': '独立时，知道其中一个事件发生不会改变另一个事件发生的概率。',
    });
    await add('conversation', 'talk', {'title': '互斥与独立'});
    await add('message', 'first', {
      'conversation_id': 'talk',
      'role': 'user',
      'content': '我当时把“没有交集”理解成了“没有影响”。',
      'image_hashes_json': jsonEncode([imageHash]),
    });
    await add('message', 'second', {
      'conversation_id': 'talk',
      'role': 'assistant',
      'content': '如果两个事件的概率都大于零，互斥时就不可能独立。',
      'structured_json': jsonEncode({
        'internal': '隐藏的提案字段',
        'citations': [
          {
            'ref': 'material_page/page',
            'quote': '不会改变另一个事件发生的概率',
            'verified': true,
          },
        ],
      }),
    });
    await add('question', 'q', {
      'stem': '# 题名：定义的适用条件\n\n怎样判断两个事件是否独立？',
      'mastery': 'unrated',
      'reference_solution': '核对乘法公式。',
      'image_hashes_json': jsonEncode([imageHash]),
    });
    await add('attempt', 'answer', {
      'question_id': 'q',
      'answer_text': '不能只看交集。',
      'approach': '先算联合概率。',
      'feedback': '还要和两个概率的乘积比较。',
      'submitted_at': now,
    });
    await add('attempt', 'draft', {
      'question_id': 'q',
      'answer_text': '下一次核对条件',
    });
    await add('conversation', 'thread', {
      'attempt_id': 'answer',
      'title': '回到这份作答',
    });
    await add('message', 'reply', {
      'conversation_id': 'thread',
      'role': 'assistant',
      'content': '对照原题中的条件。',
    });
    await add('material', 'note', {'title': '我的笔记', 'source_kind': 'note'});
    await add('material_page', 'npage', {
      'material_id': 'note',
      'page_no': 1,
      'content': '当时的理解还需要补充。',
    });
    await add('link', 'from', {
      'source_table': 'material',
      'source_id': 'note',
      'kind': 'origin',
      'target_table': 'message',
      'target_id': 'first',
    });
    await add('link', 'answer-origin', {
      'source_table': 'material',
      'source_id': 'note',
      'kind': 'origin',
      'target_table': 'message',
      'target_id': 'second',
    });
    await add('link', 'material', {
      'source_table': 'question',
      'source_id': 'q',
      'kind': 'origin',
      'target_table': 'material_page',
      'target_id': 'page',
    });
    await add('memory', 'private', {'content': '长期记忆不应出现'});
    await add('plan_item', 'task', {'title': '私人安排不应出现', 'status': 'pending'});
    await add('message', 'removed', {
      'conversation_id': 'talk',
      'role': 'user',
      'content': '撤回的句子',
      'deleted_at': now,
    });
    await service().exportPackageTo(copy.path);
    final contents = await archive();
    expect(
      contents.files.map((f) => f.name),
      unorderedEquals([
        'index.html',
        manifestEntryName,
        dbEntryName,
        '${assetZipPath(imageHash)}.png',
        '${assetZipPath(originalHash)}.md',
      ]),
    );
    expect(
      contents.findFile('${assetZipPath(imageHash)}.png')!.readBytes(),
      picture,
    );
    expect(
      contents.findFile('${assetZipPath(originalHash)}.md')!.readBytes(),
      original,
    );
    final page = html(contents);
    for (final value in [
      '原讲义.md',
      '互斥与独立',
      '你 <time>',
      '概率论讲义 · 第 1 页',
      '搭子 <time>',
      '没有交集',
      '互斥时就',
      '定义的适用条件',
      '核对乘法公式',
      '不能只看交集',
      '先算联合概率',
      '搭子的反馈',
      '还要和两个概率',
      '作答 · 未判定',
      '作答草稿',
      '下一次核对条件',
      '我的笔记',
      '你的原话',
      '搭子的回答',
      '材料原文',
      '回到求助讨论',
      '相关作答',
    ]) {
      expect(page, contains(value), reason: value);
    }
    for (final value in [
      '私人安排',
      '长期记忆',
      '撤回的句子',
      '隐藏的提案字段',
      '/private/',
      '未掌握',
      '已掌握',
      'zhixin.db',
      'grading_json',
    ]) {
      expect(page, isNot(contains(value)), reason: value);
    }
    for (final link in RegExp(r'(?:href|src)="([^"]+)"').allMatches(page)) {
      final target = link.group(1)!;
      if (target.startsWith('#')) {
        expect(
          'id="${target.substring(1)}"'.allMatches(page).length,
          1,
          reason: target,
        );
      } else {
        expect(contents.findFile(target), isNotNull);
      }
    }
    final preview = Platform.environment['ZHIXIN_UI_PREVIEW_DIR'];
    if (preview != null) {
      final out = Directory(p.join(preview, 'reading'));
      await out.create(recursive: true);
      await copy.copy(p.join(out.path, 'zhixin-backup.zhixin.zip'));
      for (final item in contents.files) {
        final file = File(p.join(out.path, item.name));
        await file.parent.create(recursive: true);
        await file.writeAsBytes(item.readBytes()!);
      }
    }
  });
  test('核对引文与应用一致，分页断行或空格不改变原文', () async {
    await add('material', 'text', {'title': '原书', 'source_kind': 'text'});
    await add('material_page', 'p1', {
      'material_id': 'text',
      'page_no': 5,
      'content': '发生的概\n率 不变',
    });
    await add('conversation', 'topic', {'title': '核对原文'});
    await add('message', 'answer', {
      'conversation_id': 'topic',
      'role': 'assistant',
      'content': '换行前后的意思相同。',
      'structured_json': jsonEncode({
        'citations': [
          {'ref': 'material_page/p1', 'quote': '发生的概率不变', 'verified': true},
        ],
      }),
    });
    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    expect(page, contains('原书 · 第 5 页'));
    expect(page, isNot(contains('待核实')));
  });

  test('只打开过的作答不算草稿，单有求助时能双向查看原题和讨论', () async {
    await add('question', 'q', {'stem': '原题正文'});
    for (final id in ['empty', 'help']) {
      await add('attempt', id, {'question_id': 'q'});
    }
    await add('conversation', 'talk', {'title': '只问了条件', 'attempt_id': 'help'});
    await add('message', 'm', {
      'conversation_id': 'talk',
      'role': 'user',
      'content': '缺少条件吗？',
    });
    await add('attempt', 'words', {'question_id': 'q', 'approach': '先考虑特殊情况'});
    await add('attempt', 'judged', {
      'question_id': 'q',
      'is_correct': 1,
      'submitted_at': now,
    });
    await add('attempt', 'picture', {
      'question_id': 'q',
      'image_hashes_json': jsonEncode([
        await asset(Uint8List.fromList([255, 216, 255])),
      ]),
    });
    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    expect('作答草稿'.allMatches(page), hasLength(2));
    expect(page, contains('先考虑特殊情况'));
    expect(page, contains('我的判定 · 正确'));
    expect(page, contains('.jpg" alt="原图"'));
    expect(page, contains('回到求助讨论'));
    expect(page, contains('href="#question-'));
    expect(page, isNot(contains('相关作答')));
  });

  test('回答引文按导出时的原页核对，只链接仍存在的来源', () async {
    await add('material', 'current', {
      'title': '讲义 <新版>',
      'source_kind': 'pdf',
    });
    await add('material', 'gone', {
      'title': '已删除的讲义',
      'source_kind': 'pdf',
      'deleted_at': now,
    });
    for (final id in ['current', 'gone']) {
      await add('material_page', 'page-$id', {
        'material_id': id,
        'page_no': 5,
        'content': '修订后的原文',
      });
    }
    await add('conversation', 'c', {'title': '查阅依据'});
    await add('message', 'reply', {
      'conversation_id': 'c',
      'role': 'assistant',
      'content': '按当时的条件成立',
      'structured_json': jsonEncode({
        'citations': [
          for (final id in ['current', 'current', 'gone', 'missing'])
            {
              'ref': 'material_page/page-$id',
              'quote': '不再出现的原文',
              'verified': true,
              'material_title': '旧标题',
              'page_no': 3,
            },
          {'ref': 'message/reply', 'quote': '不应伪装成材料', 'verified': true},
        ],
      }),
    });
    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    const label = '讲义 &lt;新版&gt; · 第 5 页 · 待核实';
    expect(label.allMatches(page), hasLength(1));
    expect(page, isNot(contains('已删除的讲义')));
    expect(page, isNot(contains('不再出现的原文')));
    expect(page, isNot(contains('旧标题')));
    expect(page, isNot(contains('不应伪装成材料')));
    expect(page, isNot(contains('第 3 页')));
  });

  test('重试后的完整回答和未完成的原文分开标注，其他结构化字段不外带', () async {
    await add('conversation', 'talk', {'title': '讨论'});
    final messages = [
      ('user', '请解释', '{"stopped":true}', '你'),
      (
        'assistant',
        '先看定义',
        '{"stopped":true,"interrupted":true}',
        '搭子 · 已停止生成',
      ),
      ('assistant', '当条件成立', '{"interrupted":true}', '搭子 · 生成中断'),
      (
        'assistant',
        '设 x < 2',
        '{"notices":["answer_truncated"],"internal":"私有内容"}',
        '搭子 · 回答被截断',
      ),
      (
        'assistant',
        '',
        '{"model_failed":true,"model_failure":"私有内容"}',
        '搭子 · 未生成回答',
      ),
      ('assistant', '重新回答的完整解释', '{"model":true}', '搭子'),
      ('assistant', '仍能阅读的旧消息', '{"stopped":', '搭子'),
    ];
    for (final (index, message) in messages.indexed) {
      await add('message', 'm$index', {
        'conversation_id': 'talk',
        'role': message.$1,
        'content': message.$2,
        'structured_json': message.$3,
      });
    }

    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    final sections = RegExp(
      '<section [^>]*>.*?</section>',
      dotAll: true,
    ).allMatches(page).toList();
    expect(sections, hasLength(messages.length));
    for (final (index, message) in messages.indexed) {
      final section = sections[index].group(0)!;
      expect(section, contains('<h4>${message.$4} <time>'));
      expect(section, contains(const HtmlEscape().convert(message.$2)));
    }
    expect(page, isNot(contains('私有内容')));
    expect(page, isNot(contains('answer_truncated')));
  });

  test('用户改判后仍保留搭子当时的批改和错行，未确认建议与内部字段不进入网页', () async {
    await add('question', 'q', {'stem': '比较两式的大小', 'mastery': 'unrated'});
    await add('attempt', 'graded', {
      'question_id': 'q',
      'answer_text': '先移项\nx < 0',
      'submitted_at': now,
      'is_correct': 1,
      'feedback': '',
      'grading_json': jsonEncode({
        'result': 'wrong',
        'basis': '两边除以负数 & 需要改变方向',
        'first_error_point': '<b>第二步漏改符号',
        'error_line': 2,
        'suggested_mastery': 'mastered',
        'suggested_tags': ['未确认的标签'],
        'model': '内部模型名',
        'private_note': '内部批改字段',
      }),
    });
    await add('attempt', 'removed', {
      'question_id': 'q',
      'grading_json': jsonEncode({'basis': '已删除作答的依据'}),
      'submitted_at': now,
      'deleted_at': now,
    });

    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    for (final value in [
      '我的判定 · 正确',
      '搭子的批改 · 有误',
      '首个错点 · 第 2 行',
      '&lt;b&gt;第二步漏改符号',
      '批改依据',
      '两边除以负数 &amp; 需要改变方向',
    ]) {
      expect(value.allMatches(page), hasLength(1), reason: value);
    }
    for (final value in [
      '<b>第二步',
      '已掌握',
      'mastered',
      '未确认的标签',
      '内部模型名',
      '内部批改字段',
      '已删除作答的依据',
      '搭子的反馈',
    ]) {
      expect(page, isNot(contains(value)), reason: value);
    }
  });

  test('草稿批改不算用户判定，重复文字、越界行号和异常旧字段不误导阅读', () async {
    await add('question', 'q', {'stem': '求数列的通项'});
    await add('attempt', 'draft', {
      'question_id': 'q',
      'answer_text': '先列式\n使用递推',
      'approach': '使用递推',
      'feedback': '代入初值核对',
      'grading_json': jsonEncode({
        'result': 'partial',
        'first_error_point': '代入初值核对',
        'basis': '代入初值核对',
        'error_line': 3,
      }),
    });
    await add('attempt', 'old', {
      'question_id': 'q',
      'submitted_at': now,
      'grading_json': '{"result":"wrong",',
      'feedback': '旧记录仍有反馈',
    });
    await add('attempt', 'unknown', {
      'question_id': 'q',
      'submitted_at': now,
      'grading_json': jsonEncode({
        'result': 'future_result',
        'basis': '另一份依据',
        'first_error_point': 42,
        'error_line': -1,
      }),
    });

    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    expect(page, contains('作答草稿'));
    expect(page, contains('搭子的批改 · 部分正确'));
    expect(page, contains('旧记录仍有反馈'));
    expect(page, contains('另一份依据'));
    expect('使用递推'.allMatches(page), hasLength(1));
    expect('代入初值核对'.allMatches(page), hasLength(1));
    for (final value in ['我的判定', '第 3 行', '第 -1 行', 'future_result', 'wrong']) {
      expect(page, isNot(contains(value)), reason: value);
    }
  });

  test('回收中的上级内容及其关联不进入网页，正文保留纯文字', () async {
    await add('question', 'hidden', {'stem': '已删除的题干', 'deleted_at': now});
    await add('attempt', 'attempt', {
      'question_id': 'hidden',
      'answer_text': '相关作答不应出现',
      'grading_json': jsonEncode({'basis': '已删除题目的批改依据'}),
    });
    await add('conversation', 'ghost', {
      'title': '已隐藏的讨论',
      'attempt_id': 'attempt',
    });
    await add('message', 'hidden-message', {
      'conversation_id': 'ghost',
      'role': 'user',
      'content': '相关消息不应出现',
    });
    await add('material', 'hidden-source', {
      'title': '隐藏的材料',
      'source_kind': 'text',
      'deleted_at': now,
    });
    await add('material_page', 'hidden-page', {
      'material_id': 'hidden-source',
      'page_no': 1,
      'content': '未单独删除的页',
    });
    await add('material', 'active', {
      'title': '<b>标题</b>',
      'source_kind': 'note',
    });
    await add('material_page', 'visible', {
      'material_id': 'active',
      'page_no': 1,
      'content': '公式 a < b && c > d\n保留换行',
    });
    await add('link', 'ghost-origin', {
      'source_table': 'material',
      'source_id': 'active',
      'kind': 'origin',
      'target_table': 'message',
      'target_id': 'hidden-message',
    });
    await add('question', 'future', {
      'stem': '未知值仍可阅读',
      'mastery': 'future_value',
    });
    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    for (final value in [
      '<b>',
      '已删除的题干',
      '相关作答不应出现',
      '已删除题目的批改依据',
      '已隐藏的讨论',
      '相关消息不应出现',
      '未单独删除的页',
      '隐藏的材料',
      '原话</a>',
      '未掌握',
      'future_value',
    ]) {
      expect(page, isNot(contains(value)));
    }
    expect(page, contains('&lt;b&gt;标题'));
    expect(page, contains('a &lt; b &amp;&amp; c &gt; d\n保留换行'));
    expect(page, contains('未知值仍可阅读'));
  });
  test('同一份本地备份能离线阅读和恢复整库，网页不参与恢复', () async {
    final bytes = Uint8List.fromList([255, 216, 255]);
    final hash = await asset(bytes);
    await pictureQuestion(hash);
    await add('memory', 'm', {'content': '只在数据库中保留'});
    await service().exportPackageTo(copy.path);
    final page = html(await archive());
    expect(page, contains('条件概率'));
    expect(page, isNot(contains('只在数据库中保留')));
    expect(page, contains('原始 .zhixin.zip'));
    await db.execute("UPDATE question SET stem='导出之后的修改'");
    await db.execute("DELETE FROM memory");
    final original = File(
      p.join(dir.path, assetsDirName, assetRelativePath(hash)),
    );
    await original.delete();
    final inspection = await service().inspectPackageFile(copy.path);
    expect(
      File(p.join(inspection.stagingDirectory, 'index.html')).existsSync(),
      isFalse,
    );
    db = await service().restorePackage(
      inspection,
      currentDb: db,
      openDb: () => openZhixinDatabase(path: dbPath),
    );
    expect(
      (await db.rawQuery('SELECT stem FROM question')).single['stem'],
      '条件概率',
    );
    expect(
      (await db.rawQuery('SELECT content FROM memory')).single['content'],
      '只在数据库中保留',
    );
    expect(await original.readAsBytes(), bytes);
    expect(File(p.join(dir.path, 'index.html')).existsSync(), isFalse);
  });

  test('空库可导出，阅读页计入预算，不带网页的备份也可正常预检', () async {
    await service().exportPackageTo(copy.path);
    expect(html(await archive()), contains('没有可在此阅读'));
    final constrained = service(budget: const PackageBudget(maxEntries: 2));
    await expectLater(
      constrained.exportPackageTo(copy.path),
      throwsA(isA<BackupException>()),
    );
    await expectLater(
      constrained.inspectPackageFile(copy.path),
      throwsA(isA<BackupException>()),
    );
    await constrained.exportPackageTo(copy.path, includeReadingPage: false);
    expect((await archive()).findFile('index.html'), isNull);
    final checked = await constrained.inspectPackageFile(copy.path);
    await checked.dispose();
  });

  test('本机缺件时拒绝导出，同一份原件只计一次', () async {
    final hash = 'a' * 64;
    await pictureQuestion(hash);
    await add('attempt', 'a', {
      'question_id': 'p',
      'image_hashes_json': jsonEncode([hash]),
      'answer_text': '只有这段文字已同步',
    });
    final target = File(p.join(dir.path, 'all.zhixin.zip'));
    await expectLater(
      service().exportPackageTo(target.path),
      throwsA(
        isA<BackupException>().having(
          (e) => e.message,
          '缺失提示',
          contains('本机缺少 1 个附件'),
        ),
      ),
    );
    expect(target.existsSync(), isFalse);
  });
  test('损坏或超出预算时保留原有目标文件', () async {
    await copy.writeAsString('已有文件');
    final hash = await asset(Uint8List.fromList([1, 2, 3]));
    await pictureQuestion(hash);
    await expectLater(
      service(budget: const PackageBudget(maxAttachmentBytes: 1))
          .exportPackageTo(copy.path),
      throwsA(isA<BackupException>()),
    );
    await expectLater(
      service(budget: const PackageBudget(maxEntries: 1))
          .exportPackageTo(copy.path),
      throwsA(isA<BackupException>()),
    );
    await expectLater(
      service(budget: const PackageBudget(maxPackageBytes: 30))
          .exportPackageTo(copy.path),
      throwsA(isA<BackupException>()),
    );
    await File(p.join(dir.path, assetsDirName, assetRelativePath(hash)))
        .writeAsBytes([1, 2, 4]);
    await expectLater(
      service().exportPackageTo(copy.path),
      throwsA(
        isA<BackupException>().having(
          (e) => e.message,
          '拒绝损坏的原件',
          contains('校验'),
        ),
      ),
    );
    expect(await copy.readAsString(), '已有文件');
    expect(
      dir.listSync().where(
        (f) => p.basename(f.path).startsWith('.zhixin_export_'),
      ),
      isEmpty,
    );
  });
}
