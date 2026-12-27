import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../domain/models/backup_error.dart';
import '../../domain/models/chat_message.dart';
import '../../domain/models/chat_message_payload.dart';
import '../../domain/models/evidence_id.dart';
import '../../domain/models/material.dart';
import '../../domain/models/question.dart';
import '../../domain/rules/attachments.dart';
import '../../domain/rules/notices.dart';
import '../../domain/rules/package_budget.dart';
import '../../domain/rules/text.dart' show truncateCodePoints;
import '../db/sqlite_settings.dart';

/// 仅供本人离线阅读。按当前可见的正文逐条取数据，不复制整库或同步元数据。
/// 返回未能附上的原件数，用户可在选择保存位置前决定是否仍然保留这份副本。
Future<int> writeReadingCopy({
  required String dbPath,
  required String filesDir,
  required int schemaVersion,
  required String destination,
  required PackageBudget budget,
  required DateTime now,
}) => Isolate.run(() async {
  final target = File(destination);
  final temp = await target.parent.createTemp('reading-');
  try {
    final html = File(p.join(temp.path, 'index.html'));
    final partial = File(p.join(temp.path, 'reading.zip'));
    final files = _Files(filesDir, budget);
    final db = sqlite.sqlite3.open(dbPath, mode: sqlite.OpenMode.readOnly);
    try {
      db.execute('PRAGMA busy_timeout = $zhixinSqliteBusyTimeoutMillis');
      db.execute('BEGIN');
      if (db.userVersion != schemaVersion) {
        throw const BackupException('数据版本不一致，请先核对本机数据');
      }
      final out = html.openSync(mode: FileMode.write);
      try {
        _ReadingPage(db, out, files).write(now);
      } finally {
        out.closeSync();
      }
    } finally {
      db.close();
    }
    await files.save(html, partial);
    await partial.rename(target.path);
    return files.missing.length;
  } finally {
    await temp.delete(recursive: true);
  }
});

/// 目录和链接都用生成的相对路径。原文件名只作为经过转义的文字显示。
class _Files {
  _Files(this.root, this.budget);

  final String root;
  final PackageBudget budget;
  final _included = <String, ({File file, String path, int bytes})>{};
  final missing = <String>{};
  int _bytes = 0;
  static final _hash = RegExp(r'^[0-9a-f]{64}$');

  String? add(String hash, {String? extension}) {
    if (!_hash.hasMatch(hash)) {
      throw const BackupException('附件标识不完整，请先核对数据');
    }
    if (_included[hash] case final saved?) return saved.path;
    if (missing.contains(hash)) return null;
    final bucket = p.join(root, assetsDirName, hash.substring(0, 2));
    final file = File(p.join(root, assetsDirName, assetRelativePath(hash)));
    if (FileSystemEntity.isLinkSync(p.join(root, assetsDirName)) ||
        FileSystemEntity.isLinkSync(bucket) ||
        FileSystemEntity.typeSync(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      missing.add(hash);
      return null;
    }
    final size = file.lengthSync();
    if (size > budget.maxAttachmentBytes) {
      throw const BackupException('单个原件超过大小限制，未保存阅读副本');
    }
    if (_included.length + 2 > budget.maxEntries) {
      throw const BackupException('原件数量超过限制，未保存阅读副本');
    }
    _bytes += size;
    _checkSize(_bytes);
    final ext = extension ?? _pictureExtension(file);
    final path = 'files/${_included.length + 1}.$ext';
    _included[hash] = (file: file, path: path, bytes: size);
    return path;
  }

  String _pictureExtension(File file) {
    final input = file.openSync();
    try {
      final bytes = input.readSync(12);
      if (bytes.length >= 2 && bytes[0] == 255 && bytes[1] == 216) return 'jpg';
      if (bytes.length >= 4 &&
          bytes[0] == 137 &&
          bytes[1] == 80 &&
          bytes[2] == 78 &&
          bytes[3] == 71) {
        return 'png';
      }
      final header = ascii.decode(bytes, allowInvalid: true);
      if (header.startsWith('GIF87a') || header.startsWith('GIF89a')) {
        return 'gif';
      }
      if (header.startsWith('BM')) return 'bmp';
      if (header.startsWith('RIFF') &&
          header.endsWith('WEBP') &&
          header.length == 12) {
        return 'webp';
      }
      return 'bin';
    } finally {
      input.closeSync();
    }
  }

  void _checkSize(int count) {
    if (count > budget.maxPackageBytes || count > budget.maxUncompressedBytes) {
      throw const BackupException('内容超过大小限制，未保存阅读副本');
    }
  }

  Future<void> save(File html, File file) async {
    _checkSize(_bytes + html.lengthSync());
    final zip = ZipFileEncoder()
      ..create(file.path, level: ZipFileEncoder.store);
    try {
      zip.addFileSync(html, 'index.html');
      for (final entry in _included.entries) {
        final item = entry.value;
        final digest = await sha256.bind(item.file.openRead()).first;
        if (item.file.lengthSync() != item.bytes ||
            digest.toString() != entry.key) {
          throw const BackupException('有原件未通过校验，请重新下载后再试');
        }
        zip.addFileSync(item.file, item.path);
      }
    } finally {
      await zip.close();
    }
    _checkSize(file.lengthSync());
  }
}

// 求助线程只跟随仍然可见的作答和题目，不能从回收站或未同步齐的记录取出正文。
const _activeThread = '''
  c.deleted_at IS NULL AND (c.attempt_id IS NULL OR EXISTS (
    SELECT 1 FROM attempt a JOIN question q ON q.id = a.question_id
    WHERE a.id = c.attempt_id AND a.deleted_at IS NULL AND q.deleted_at IS NULL
  ))''';

class _ReadingPage {
  _ReadingPage(this.db, this.out, this.files);
  final sqlite.Database db;
  final RandomAccessFile out;
  final _Files files;

  // 大段正文逐条读取并写出，整个过程使用同一只读事务。
  Iterable<sqlite.Row> _rows(
    String query, [
    List<Object?> args = const [],
  ]) sync* {
    final statement = db.prepare(query);
    try {
      final result = statement.selectCursor(args);
      while (result.moveNext()) {
        yield result.current;
      }
    } finally {
      statement.close();
    }
  }

  void _write(String html) {
    out.writeStringSync(html);
    if (out.positionSync() > files.budget.maxDatabaseBytes) {
      throw const BackupException('正文超过大小限制，未保存阅读副本');
    }
  }

  // 用户、材料和模型提供的内容全部作为纯文字呈现，包括 Markdown 与 HTML。
  static String _text(Object? value) =>
      const HtmlEscape().convert(value?.toString() ?? '');

  static String _anchor(String table, Object id) =>
      '$table-${base64Url.encode(utf8.encode(id.toString())).replaceAll('=', '')}';

  static String _date(Object? stamp) {
    final value = DateTime.tryParse(stamp?.toString() ?? '')?.toLocal();
    if (value == null) return '';
    return value.toString().split('.').first;
  }

  void _body(Object? value) {
    if (value is String && value.trim().isNotEmpty) {
      _write('<div class="text">${_text(value)}</div>');
    }
  }

  void _images(sqlite.Row row) {
    final raw = row['image_hashes_json'] as String?;
    if (raw == null || raw.isEmpty || raw == '[]') return;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      throw const BackupException('图片列表不完整，请先核对数据');
    }
    if (decoded is! List || decoded.any((item) => item is! String)) {
      throw const BackupException('图片列表不完整，请先核对数据');
    }
    for (final hash in decoded.cast<String>()) {
      final path = files.add(hash);
      if (path == null) {
        _write('<p class="meta">本机缺少这张图片</p>');
      } else if (path.endsWith('.bin')) {
        _write('<a href="$path" download>另存原始附件</a>');
      } else {
        _write('<a href="$path"><img loading="lazy" src="$path" alt="原图"></a>');
      }
    }
  }

  void _article(String table, sqlite.Row row, String title) {
    _write(
      '<article id="${_anchor(table, row['id'])}"><h3>${_text(title)}</h3>',
    );
    _write('<div class="meta">${_date(row['created_at'])}</div>');
    _origins(table, row['id']);
  }

  void _end() => _write('<footer><a href="#start">返回目录</a></footer></article>');

  // 打开题目就可能生成空行。只有实际书写、附图或提交过的作答才有独立位置。
  static bool _hasWork(sqlite.Row attempt) {
    final images = (attempt['image_hashes_json'] as String? ?? '').trim();
    return attempt['submitted_at'] != null ||
        (attempt['answer_text'] as String).trim().isNotEmpty ||
        (attempt['approach'] as String).trim().isNotEmpty ||
        images.isNotEmpty && images != '[]';
  }

  void _attemptSource(String attemptId, String label) {
    final row = db.select(
      'SELECT a.question_id,a.submitted_at,a.answer_text,a.approach,a.image_hashes_json '
      'FROM attempt a JOIN question q ON q.id=a.question_id '
      'WHERE a.id=? AND a.deleted_at IS NULL AND q.deleted_at IS NULL',
      [attemptId],
    ).firstOrNull;
    if (row == null) return;
    final work = _hasWork(row);
    final anchor = work
        ? _anchor('attempt', attemptId)
        : _anchor('question', row['question_id']);
    _write('<a class="source" href="#$anchor">${work ? label : '原题'}</a>');
  }

  String _messageSource(sqlite.Row row) {
    final speaker = switch (MessageRole.fromValue(row['role'])) {
      MessageRole.user => '你的原话',
      MessageRole.assistant => '搭子的回答',
      MessageRole.unknown => '原消息',
    };
    final first = truncateCodePoints(
      (row['snippet'] as String).replaceAll(RegExp(r'\s+'), ' ').trim(),
      24,
    );
    return '$speaker · ${first.isEmpty ? _date(row['created_at']) : first}';
  }

  void _origins(String table, String id) {
    for (final row in _rows(
      "SELECT target_table, target_id FROM link WHERE source_table=? AND source_id=? "
      "AND kind IN ('origin','about') AND deleted_at IS NULL ORDER BY created_at, id",
      [table, id],
    )) {
      final String target = row['target_table'];
      final String ref = row['target_id'];
      if (target == 'attempt') {
        _attemptSource(ref, '原作答');
        continue;
      }
      final check = switch (target) {
        'message' => (
          '原消息',
          'SELECT m.role,substr(m.content,1,80) AS snippet,m.created_at FROM message m JOIN conversation c ON c.id=m.conversation_id '
              'WHERE m.id=? AND m.deleted_at IS NULL AND $_activeThread',
        ),
        'conversation' => (
          '原讨论',
          'SELECT 1 FROM conversation c WHERE c.id=? AND $_activeThread',
        ),
        'material_page' => (
          '材料原文',
          'SELECT 1 FROM material_page p JOIN material m ON m.id=p.material_id '
              'WHERE p.id=? AND p.deleted_at IS NULL AND m.deleted_at IS NULL',
        ),
        'material' => (
          '原材料',
          'SELECT 1 FROM material WHERE id=? AND deleted_at IS NULL',
        ),
        'question' => (
          '原题',
          'SELECT 1 FROM question WHERE id=? AND deleted_at IS NULL',
        ),
        _ => null,
      };
      if (check == null) continue;
      final source = db.select(check.$2, [ref]).firstOrNull;
      if (source == null) continue;
      final label = target == 'message' ? _messageSource(source) : check.$1;
      _write(
        '<a class="source" href="#${_anchor(target, ref)}">${_text(label)}</a>',
      );
    }
  }

  // 沿用讨论页的状态顺序，只标明未完成的回答，消息正文仍保留当时的文字。
  static String _speaker(
    MessageRole role,
    ChatMessagePayload? payload, {
    required bool empty,
  }) {
    final status = switch (payload) {
      ChatMessagePayload(stopped: true) => '已停止生成',
      ChatMessagePayload(interrupted: true) => '生成中断',
      ChatMessagePayload(:final notices)
          when notices.contains(Notice.answerTruncated) =>
        '回答被截断',
      ChatMessagePayload(modelFailed: true) when empty => '未生成回答',
      _ => null,
    };
    return status == null ? role.label : '${role.label} · $status';
  }

  // 只读取回答中明示的引文。按页编号定位当前来源，不复述已经删除或更正的旧内容。
  void _citations(List<Citation> citations) {
    final quotes = <String, Set<String>>{};
    for (final citation in citations) {
      final ref = citation.extras['ref'];
      if (ref is! String || citation.quote.isEmpty) continue;
      final id = EvidenceId.tryParse(ref)?.pageId;
      final normalized = normalizeCitationText(citation.quote);
      if (id != null && normalized.isNotEmpty) {
        (quotes[id] ??= {}).add(normalized);
      }
    }
    for (final entry in quotes.entries) {
      final page = db.select(
        'SELECT p.page_no,p.content,m.title FROM material_page p '
        'JOIN material m ON m.id=p.material_id '
        'WHERE p.id=? AND p.deleted_at IS NULL AND m.deleted_at IS NULL',
        [entry.key],
      ).firstOrNull;
      if (page == null) continue;
      final content = normalizeCitationText(page['content'] as String? ?? '');
      final title = (page['title'] as String).trim();
      final label = [
        title.isEmpty ? '材料' : title,
        materialPosition(page['page_no']),
        if (!entry.value.every(content.contains)) '待核实',
      ].join(' · ');
      _write(
        '<a class="source" href="#${_anchor('material_page', entry.key)}">${_text(label)}</a>',
      );
    }
  }

  void _discussions() {
    for (final row in _rows('''
      SELECT c.id, c.title, c.created_at, c.attempt_id FROM conversation c
      WHERE $_activeThread ORDER BY c.updated_at DESC, c.id DESC
    ''')) {
      final title = (row['title'] as String).trim();
      _article('conversation', row, title.isEmpty ? '讨论' : title);
      if (row['attempt_id'] case final String attempt) {
        _attemptSource(attempt, '相关作答');
      }
      for (final msg in _rows(
        '''
        SELECT id, role, content, created_at, image_hashes_json, structured_json FROM message
        WHERE conversation_id=? AND deleted_at IS NULL ORDER BY created_at, id
      ''',
        [row['id']],
      )) {
        final role = MessageRole.fromValue(msg['role']);
        ChatMessagePayload? payload;
        if (role == MessageRole.assistant) {
          try {
            payload = ChatMessagePayload.decode(msg['structured_json']);
          } on TypeError {
            // 旧记录的可选结构损坏时仍可阅读消息正文。
          }
        }
        _write(
          '<section id="${_anchor('message', msg['id'])}"><h4>'
          '${_text(_speaker(role, payload, empty: (msg['content'] as String).trim().isEmpty))} <time>${_date(msg['created_at'])}</time></h4>',
        );
        _body(msg['content']);
        _images(msg);
        if (payload != null && payload.citations.isNotEmpty) {
          _citations(payload.citations);
        }
        _write('</section>');
      }
      _end();
    }
  }

  void _materials() {
    for (final row in _rows('''
      SELECT id, title, source_kind, source_file_name, source_file_hash, created_at,
             EXISTS(SELECT 1 FROM material_page p WHERE p.material_id=m.id AND
               p.page_no<>1 AND p.deleted_at IS NULL) AS numbered
      FROM material m WHERE deleted_at IS NULL ORDER BY updated_at DESC, id DESC
    ''')) {
      final kind = MaterialSourceKind.fromValue(row['source_kind']);
      final title = (row['title'] as String).trim();
      _article('material', row, title.isEmpty ? kind.label : title);
      final sourceRef = (row['source_file_name'] as String? ?? '').trim();
      if (row['source_file_hash'] case final String hash when hash.isNotEmpty) {
        final extension = switch (kind) {
          MaterialSourceKind.pdf => 'pdf',
          MaterialSourceKind.pptx => 'pptx',
          MaterialSourceKind.docx => 'docx',
          MaterialSourceKind.markdown => 'md',
          MaterialSourceKind.text => 'txt',
          MaterialSourceKind.image => null,
          _ => 'bin',
        };
        final source = files.add(hash, extension: extension);
        final name = p.posix.basename(sourceRef.replaceAll('\\', '/'));
        _write(
          source == null
              ? '<p class="meta">本机缺少这份原件 ${_text(name)}</p>'
              : '<a class="source" href="$source">查看原件 ${_text(name)}</a>',
        );
      } else if (sourceRef.isNotEmpty) {
        // 粘贴原文可以只填出处。旧文件记录只显示名称，不显示设备路径。
        final path = sourceRef.replaceAll('\\', '/');
        final ref =
            p.posix.isAbsolute(path) ||
                p.windows.isAbsolute(sourceRef) ||
                path.startsWith('file:') ||
                path.startsWith('content:')
            ? p.posix.basename(path)
            : sourceRef;
        _write('<p class="meta">出处 · ${_text(ref)}</p>');
      }
      for (final page in _rows(
        '''
        SELECT id, page_no, label, content, image_hashes_json FROM material_page
        WHERE material_id=? AND deleted_at IS NULL ORDER BY page_no, id
      ''',
        [row['id']],
      )) {
        final label = (page['label'] as String? ?? '').trim();
        final pageNo = page['page_no'];
        final paged =
            row['numbered'] == 1 ||
            kind == MaterialSourceKind.pdf ||
            kind == MaterialSourceKind.pptx;
        final heading = [
          if (paged) materialPosition(pageNo),
          if (label.isNotEmpty) label,
        ].join(' · ');
        _write('<section id="${_anchor('material_page', page['id'])}">');
        if (heading.isNotEmpty) _write('<h4>${_text(heading)}</h4>');
        _body(page['content']);
        _images(page);
        _write('</section>');
      }
      _end();
    }
  }

  void _questions() {
    for (final row in _rows('''
      SELECT id, stem, created_at, mastery, image_hashes_json, reference_solution
      FROM question WHERE deleted_at IS NULL ORDER BY updated_at DESC, id DESC
    ''')) {
      final content = QuestionText.decode(row['stem']);
      _article('question', row, content.title.isEmpty ? '题目' : content.title);
      _body(content.stem);
      _images(row);
      final rating = QuestionMastery.fromValue(row['mastery']);
      if (rating.isRated) _write('<p class="meta">掌握度 · ${rating.label}</p>');
      if (row['reference_solution'] case final String solution
          when solution.trim().isNotEmpty) {
        _write('<h4>参考解法</h4>');
        _body(solution);
      }
      for (final a in _rows(
        '''
        SELECT id, answer_text, approach, is_correct, submitted_at, updated_at,
               image_hashes_json, feedback, grading_json
        FROM attempt WHERE question_id=? AND deleted_at IS NULL ORDER BY created_at, id
      ''',
        [row['id']],
      )) {
        final work = _hasWork(a);
        if (work) {
          final result = a['submitted_at'] == null
              ? '作答草稿'
              : switch (a['is_correct']) {
                  1 => '我的判定 · 正确',
                  0 => '我的判定 · 错误',
                  _ => '作答 · 未判定',
                };
          _write(
            '<section id="${_anchor('attempt', a['id'])}"><h4>$result '
            '<time>${_date(a['submitted_at'] ?? a['updated_at'])}</time></h4>',
          );
        }
        final attempt = Attempt(
          id: a['id'],
          questionId: row['id'],
          answerText: a['answer_text'],
          approach: a['approach'],
          feedback: a['feedback'],
          grading: AttemptGrading.decode(a['grading_json']),
        );
        _body(attempt.answerText);
        _images(a);
        if (attempt.fullAnswerText != attempt.answerText.trim()) {
          _write('<h5>当时的思路</h5>');
          _body(attempt.approach);
        }
        _grading(attempt);
        for (final thread in _rows(
          'SELECT id FROM conversation WHERE attempt_id=? AND deleted_at IS NULL ORDER BY created_at,id',
          [a['id']],
        )) {
          _write(
            '<a class="source" href="#${_anchor('conversation', thread['id'])}">回到求助讨论</a>',
          );
        }
        if (work) _write('</section>');
      }
      _end();
    }
  }

  /// 批改意见与用户提交时的判定分开。只列出可读字段，不带出模型配置和建议。
  void _grading(Attempt attempt) {
    final result = attempt.modelResult;
    final verdict = result == null || result == AttemptModelResult.unknown
        ? ''
        : ' · ${_text(result.label)}';
    final point = attempt.firstErrorPoint?.trim() ?? '';
    final basis = attempt.modelBasis?.trim() ?? '';
    final line = attempt.errorLine;
    final answer = attempt.fullAnswerText;
    final validLine =
        line != null &&
        answer.isNotEmpty &&
        line <= '\n'.allMatches(answer).length + 1;
    if (verdict.isNotEmpty ||
        point.isNotEmpty ||
        basis.isNotEmpty ||
        validLine) {
      _write('<h5>搭子的批改$verdict</h5>');
      if (point.isNotEmpty || validLine) {
        final position = validLine ? ' · 第 $line 行' : '';
        _write('<p class="meta">首个错点$position</p>');
        _body(point);
      }
      if (basis.isNotEmpty && basis != point) {
        _write('<p class="meta">批改依据</p>');
        _body(basis);
      }
    }
    final feedback = attempt.feedback.trim();
    if (feedback.isNotEmpty && feedback != basis && feedback != point) {
      _write('<h5>搭子的反馈</h5>');
      _body(feedback);
    }
  }

  void write(DateTime now) {
    final sections = [
      if (db
          .select('SELECT 1 FROM conversation c WHERE $_activeThread LIMIT 1')
          .isNotEmpty)
        ('discussions', '讨论', _discussions),
      if (db
          .select('SELECT 1 FROM material WHERE deleted_at IS NULL LIMIT 1')
          .isNotEmpty)
        ('materials', '材料与笔记', _materials),
      if (db
          .select('SELECT 1 FROM question WHERE deleted_at IS NULL LIMIT 1')
          .isNotEmpty)
        ('questions', '题目与作答', _questions),
    ];
    if (sections.isEmpty) throw const BackupException('当前空间还没有可另存的学习内容');
    _write(_head);
    _write(
      '<header id="start"><p>知新 · ${_date(now.toIso8601String())}</p>'
      '<h1>我的学习记录</h1><nav>',
    );
    for (final s in sections) {
      _write('<a href="#${s.$1}">${s.$2}</a>');
    }
    _write(
      '</nav><p class="meta">用浏览器的页内查找定位原话。请将网页与附件目录放在一起。'
      '本副本未加密，不能用于恢复数据。</p></header><main>',
    );
    for (final s in sections) {
      _write('<h2 id="${s.$1}">${s.$2}</h2>');
      s.$3();
    }
    _write('</main></body></html>');
  }
}

const _head = '''<!doctype html>
<html lang="zh-CN"><head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src 'self' file:; style-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>我的学习记录 · 知新</title>
<style>
:root{color-scheme:light dark;--ink:#19212e;--paper:#faf9f6;--rule:#d6dce6;--key:#2151a0;--dim:#505f72}
@media(prefers-color-scheme:dark){:root{--ink:#edf1f7;--paper:#191d23;--rule:#373f4b;--key:#9fc3ff;--dim:#b4c0cf}}
body{font:1.0625rem/1.8 system-ui,"PingFang SC","Microsoft YaHei",sans-serif;color:var(--ink);background:var(--paper);max-width:46rem;padding:clamp(1rem,4vw,3rem);margin:auto;overflow-wrap:anywhere}
header{padding:.4rem 0 .5rem}header p{margin:.4rem 0}header p,h4,time,.meta{color:var(--dim)}
h1{font-size:2rem;margin:.25em 0}h2{font-size:1.6rem;margin:1em 0 .4em}h3{font-size:1.35rem;margin:.2em 0}
h4,h5{font-size:1rem;margin:.9em 0 .4em}h5{color:var(--key)}
a{color:var(--key);text-underline-offset:.25em}nav a,.source{display:inline-block;margin:.3em 1.3em .3em 0}
time,.meta,footer,.source{font-size:.88rem;font-weight:400}time{display:inline-block;padding-left:.5rem}
article{padding:1.1em 0;border-top:1px solid var(--rule)}section{padding:.2em 0}
:target{scroll-margin-top:1.5em}section:target,article:target{box-shadow:-3px 0 var(--key);padding-left:.85em}
.text{white-space:pre-wrap;margin:.65em 0}footer{margin-top:1.3em}img{display:block;max-width:100%;height:auto;margin:1em 0}
</style></head><body>''';
