import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/data/backup/restore_journal.dart';
import 'package:zhixin/data/db/app_database.dart';
import 'package:zhixin/data/db/local_data_reset.dart';
import 'package:zhixin/data/db/sql.dart';

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('zhixin_reset_');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  Future<void> writeFile(String path) async {
    await File(path).parent.create(recursive: true);
    await File(path).writeAsBytes([1, 2, 3]);
  }

  /// 与生产实现一致地删除一条路径，只把“本来不存在”当作成功。
  Future<void> deleteEntity(String path, {required bool directory}) async {
    try {
      if (directory) {
        await Directory(path).delete(recursive: true);
      } else {
        await File(path).delete();
      }
    } on PathNotFoundException {
      // 本来就不存在。
    }
  }

  test('删除库、图片、语义索引与恢复点', () async {
    final dbPath = p.join(root.path, 'zhixin.db');
    await writeFile(dbPath);
    await writeFile('$dbPath-wal');
    await writeFile('$dbPath-shm');
    await writeFile('$dbPath.incoming');
    await writeFile(p.join(root.path, 'question_images', 'a.jpg'));
    await writeFile(
      p.join(root.path, 'vector_index', 'abc123', 'seg_0', 'data'),
    );
    await writeFile(p.join(root.path, 'vector_index', 'abc123.json'));
    await writeFile(p.join(root.path, 'data_versions', 'old.bin'));
    await writeFile(p.join(root.path, 'restore_points', 'point.bin'));
    await writeFile(p.join(root.path, '.restore-1700000000000', 'zhixin.db'));

    await deleteLocalStudyData(
      filesDir: root.path,
      dbPath: dbPath,
      vectorIndexPath: p.join(root.path, 'vector_index'),
    );

    expect(File(dbPath).existsSync(), isFalse);
    expect(File('$dbPath-wal').existsSync(), isFalse);
    expect(File('$dbPath-shm').existsSync(), isFalse);
    expect(File('$dbPath.incoming').existsSync(), isFalse);
    expect(
      Directory(p.join(root.path, 'question_images')).existsSync(),
      isFalse,
    );
    expect(Directory(p.join(root.path, 'vector_index')).existsSync(), isFalse);
    expect(Directory(p.join(root.path, 'data_versions')).existsSync(), isFalse);
    expect(
      Directory(p.join(root.path, 'restore_points')).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(root.path, '.restore-1700000000000')).existsSync(),
      isFalse,
    );
  });

  test('语义索引目录不在本机数据目录下时拒绝删除', () async {
    final dbPath = p.join(root.path, 'zhixin.db');
    await writeFile(dbPath);

    await expectLater(
      deleteLocalStudyData(
        filesDir: root.path,
        dbPath: dbPath,
        vectorIndexPath: p.join(root.parent.path, 'elsewhere', 'vector_index'),
      ),
      throwsArgumentError,
    );
    // 校验在删除之前完成，库文件仍然在。
    expect(File(dbPath).existsSync(), isTrue);
  });

  test('某一项删除失败时继续清理其余对象，并抛出可读的错误', () async {
    final dbPath = p.join(root.path, 'zhixin.db');
    await writeFile(dbPath);
    await writeFile('$dbPath-wal');
    await writeFile('$dbPath.incoming');
    await writeFile(p.join(root.path, 'question_images', 'a.jpg'));
    await writeFile(p.join(root.path, 'assets', 'ab', 'hash'));
    await writeFile(p.join(root.path, '.restore-1700000000000', 'zhixin.db'));

    await expectLater(
      deleteLocalStudyData(
        filesDir: root.path,
        dbPath: dbPath,
        vectorIndexPath: p.join(root.path, 'vector_index'),
        deletePath: (path, {required directory}) async {
          if (path == dbPath) {
            throw const FileSystemException('模拟主库被占用');
          }
          await deleteEntity(path, directory: directory);
        },
      ),
      throwsA(
        isA<LocalDataResetFailure>().having(
          (error) => error.toString(),
          'message',
          allOf(contains('本机数据没有全部清除'), contains('主库')),
        ),
      ),
    );

    expect(File(dbPath).existsSync(), isTrue, reason: '失败的那一项留在原处');
    expect(File('$dbPath-wal').existsSync(), isFalse);
    expect(File('$dbPath.incoming').existsSync(), isFalse);
    expect(
      Directory(p.join(root.path, 'question_images')).existsSync(),
      isFalse,
    );
    expect(Directory(p.join(root.path, 'assets')).existsSync(), isFalse);
    expect(
      Directory(p.join(root.path, '.restore-1700000000000')).existsSync(),
      isFalse,
    );
  });

  test('阶段记录损坏时也丢弃记录，不阻断清空', () async {
    final dbPath = p.join(root.path, 'zhixin.db');
    await writeFile(dbPath);
    await writeFile(p.join(root.path, '.restore-1700000000000', 'zhixin.db'));
    await File(p.join(root.path, RestoreJournal.fileName)).writeAsString('{');

    await deleteLocalStudyData(
      filesDir: root.path,
      dbPath: dbPath,
      vectorIndexPath: p.join(root.path, 'vector_index'),
    );

    expect(File(dbPath).existsSync(), isFalse);
    expect(
      File(p.join(root.path, RestoreJournal.fileName)).existsSync(),
      isFalse,
    );
    expect(
      Directory(p.join(root.path, '.restore-1700000000000')).existsSync(),
      isFalse,
    );
  });

  test('清理失败之后仍能打开空库并查询', () async {
    final dbPath = p.join(root.path, 'zhixin.db');
    DateTime clock() => DateTime.utc(2026, 12, 21, 4);
    final db = await openZhixinDatabase(path: dbPath, clock: clock);
    await insertRow(db, 'learning_goal', {
      'id': 'goal-before-reset',
      'title': '清空前的课程',
      'created_at': '2026-12-20T02:00:00.000Z',
      'updated_at': '2026-12-20T02:00:00.000Z',
    });
    await db.close();
    final assets = p.join(root.path, 'assets');
    await writeFile(p.join(assets, 'ab', 'hash'));

    Object? failure;
    try {
      await deleteLocalStudyData(
        filesDir: root.path,
        dbPath: dbPath,
        vectorIndexPath: p.join(root.path, 'vector_index'),
        deletePath: (path, {required directory}) async {
          if (path == assets) {
            throw const FileSystemException('模拟附件目录被占用');
          }
          await deleteEntity(path, directory: directory);
        },
      );
    } catch (error) {
      failure = error;
    }
    expect(failure, isA<LocalDataResetFailure>());
    expect(File(dbPath).existsSync(), isFalse, reason: '主库已经删除');
    expect(Directory(assets).existsSync(), isTrue, reason: '删除失败的那一项留在原处');

    // 装配在删除失败之后仍会重建空库：连接不能停在空，页面的查询必须能跑。
    await Directory(p.join(root.path, 'question_images'))
        .create(recursive: true);
    final reopened = await openZhixinDatabase(path: dbPath, clock: clock);
    addTearDown(reopened.close);
    expect(await selectRows(reopened, 'learning_goal'), isEmpty);
    final probe = await reopened.rawQuery('SELECT 1 AS n');
    expect(probe.first['n'], 1);
  });
}
