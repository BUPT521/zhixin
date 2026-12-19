import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/data/asset_store.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/time_format.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/telemetry.dart';
import '../support/ui_harness.dart';

void main() {
  setUp(useFakeSecureStorage);

  Future<({AppComposition composition, Directory dir})> openComposition({
    required String prefix,
    required DateTime Function() clock,
  }) async {
    final dir = await Directory.systemTemp.createTemp(prefix);
    addTearDown(() async {
      if (await dir.exists()) await dir.delete(recursive: true);
    });
    await disableTelemetryForTests(dir.path);
    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final dataVersion = ValueNotifier(0);
    addTearDown(dataVersion.dispose);
    final composition = AppComposition(
      clock: clock,
      dataVersion: dataVersion,
      networkAllowedSource: () => false,
      spaces: spaces,
      spaceId: AppSpaces.local,
    );
    addTearDown(composition.close);
    await composition.initialize();
    return (composition: composition, dir: dir);
  }

  test('九个仓库复用绑定动态数据库的实例，换库后仍读写当前库且时间戳来自装配时钟', () async {
    var now = DateTime.utc(2026, 6, 1, 8);
    final opened = await openComposition(
      prefix: 'zhixin_rebind_',
      clock: () => now,
    );
    final composition = opened.composition;

    final conversations = composition.conversations;
    final questions = composition.questions;
    final tags = composition.tags;
    final attempts = composition.attempts;
    final tasks = composition.tasks;
    final memories = composition.memories;
    final materials = composition.materials;
    final studyLogs = composition.studyLogs;
    final receipts = composition.receipts;

    final oldConversation = await conversations.create(title: '换库前讨论');
    final oldQuestion = await questions.create(stem: '换库前题目');
    final oldTag = await tags.ensure('换库前标签');
    await tags.attach(oldQuestion, oldTag);
    final oldAttempt = await attempts.ensureOpen(oldQuestion);
    final oldGoal = await tasks.createGoal(title: '换库前目标');
    final oldMemory = await memories.create(content: '换库前记忆');
    final oldBytes = Uint8List.fromList([1, 2, 3, 4]);
    final oldHash = AssetStore.hashBytes(oldBytes);
    final oldMaterial = await materials.createWithPages(
      title: '换库前讲义',
      pages: [
        (
          pageNo: 1,
          content: '换库前正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: '旧讲义.txt', hash: oldHash, bytes: oldBytes),
    );
    expect(await materials.sourceFileBytes(oldMaterial), oldBytes);
    final oldLog = await studyLogs.insert(
      mode: StudyLogMode.manual,
      startedAt: now.subtract(const Duration(minutes: 10)),
      endedAt: now,
      durationSeconds: 600,
    );
    final oldReceipt = await receipts.create(
      actionKind: 'test',
      summary: '换库前回执',
      undoPayloadJson: '{}',
    );
    final oldAssetFile = await composition.assets.fileFor(
      composition.db,
      oldHash,
    );
    expect(await oldAssetFile.exists(), isTrue);

    await composition.resetAllData();
    now = DateTime.utc(2026, 6, 2, 9);

    // 换库后仍是同一批仓库实例：没有按新连接重新构造。
    expect(identical(composition.conversations, conversations), isTrue);
    expect(identical(composition.questions, questions), isTrue);
    expect(identical(composition.tags, tags), isTrue);
    expect(identical(composition.attempts, attempts), isTrue);
    expect(identical(composition.tasks, tasks), isTrue);
    expect(identical(composition.memories, memories), isTrue);
    expect(identical(composition.materials, materials), isTrue);
    expect(identical(composition.studyLogs, studyLogs), isTrue);
    expect(identical(composition.receipts, receipts), isTrue);

    // 旧库的九类行都读不到了，附件原件随旧数据目录一并清理。
    expect(await conversations.byId(oldConversation), isNull);
    expect(await questions.byId(oldQuestion), isNull);
    expect(await tags.byId(oldTag), isNull);
    expect(await attempts.byId(oldAttempt.id), isNull);
    expect(await tasks.goalById(oldGoal), isNull);
    expect(await memories.byId(oldMemory), isNull);
    expect(await materials.byId(oldMaterial), isNull);
    expect(await studyLogs.byId(oldLog), isNull);
    expect(await receipts.byId(oldReceipt), isNull);
    expect(await oldAssetFile.exists(), isFalse);

    // 用换库前捕获的仓库实例写入新行，读写落在新库上。
    final newConversation = await conversations.create(title: '换库后讨论');
    final newQuestion = await questions.create(stem: '换库后题目');
    final newTag = await tags.ensure('换库后标签');
    await tags.attach(newQuestion, newTag);
    final newAttempt = await attempts.ensureOpen(newQuestion);
    final newGoal = await tasks.createGoal(title: '换库后目标');
    final newMemory = await memories.create(content: '换库后记忆');
    final newBytes = Uint8List.fromList([5, 6, 7, 8]);
    final newHash = AssetStore.hashBytes(newBytes);
    final newMaterial = await materials.createWithPages(
      title: '换库后讲义',
      pages: [
        (
          pageNo: 1,
          content: '换库后正文',
          label: null,
          imageHash: null,
          semanticBlocks: null,
        ),
      ],
      sourceFile: (name: '新讲义.txt', hash: newHash, bytes: newBytes),
    );
    final newLog = await studyLogs.insert(
      mode: StudyLogMode.manual,
      startedAt: now.subtract(const Duration(minutes: 10)),
      endedAt: now,
      durationSeconds: 600,
    );
    final newReceipt = await receipts.create(
      actionKind: 'test',
      summary: '换库后回执',
      undoPayloadJson: '{}',
    );

    expect(await conversations.byId(newConversation), isNotNull);
    expect((await questions.byId(newQuestion))?.stem, '换库后题目');
    expect(await tags.byId(newTag), isNotNull);
    expect(await attempts.byId(newAttempt.id), isNotNull);
    expect((await tasks.goalById(newGoal))?.title, '换库后目标');
    expect(await memories.byId(newMemory), isNotNull);
    expect((await materials.byId(newMaterial))?.title, '换库后讲义');
    expect(await materials.sourceFileBytes(newMaterial), newBytes);
    expect(await studyLogs.byId(newLog), isNotNull);
    expect(await receipts.byId(newReceipt), isNotNull);

    final stamp = formatDateTime(now);
    for (final (table, id) in [
      ('conversation', newConversation),
      ('question', newQuestion),
      ('knowledge_tag', newTag),
      ('attempt', newAttempt.id),
      ('learning_goal', newGoal),
      ('memory', newMemory),
      ('material', newMaterial),
      ('study_log', newLog),
      ('action_receipt', newReceipt),
    ]) {
      final row = (await composition.db.rawQuery(
        'SELECT created_at FROM "$table" WHERE id = ?',
        [id],
      )).single;
      expect(row['created_at'], stamp, reason: '$table 的时间戳应来自装配注入的同一时钟');
    }
  });

  test('附件缓存重建与讨论清理按装配时钟判断回收站保留期', () async {
    final now = DateTime.utc(2020, 1, 10, 10);
    final opened = await openComposition(
      prefix: 'zhixin_attachment_clock_',
      clock: () => now,
    );
    final composition = opened.composition;

    // 1. 缓存重建：软删除但仍在保留期内的问题图片应从原件补回缓存。
    final retainedBytes = Uint8List.fromList([11, 12, 13]);
    final retainedHash = AssetStore.hashBytes(retainedBytes);
    await composition.assets.putBytes(
      composition.db,
      retainedHash,
      retainedBytes,
    );
    final deletedAt = formatDateTime(now.subtract(const Duration(days: 10)));
    await composition.db.execute(
      'INSERT INTO question '
      '(id, stem, image_hashes_json, created_at, updated_at, deleted_at) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        'q-retained',
        '保留期内删除的题目',
        jsonEncode([retainedHash]),
        deletedAt,
        deletedAt,
        deletedAt,
      ],
    );
    await composition.attachmentCache.markPendingRebuild();
    await composition.maintenance.maintainAttachments();
    final cacheFile = File(composition.attachmentCache.pathFor(retainedHash));
    expect(await cacheFile.exists(), isTrue, reason: '装配时钟下仍在保留期内的图片应补回缓存');
    expect(await cacheFile.readAsBytes(), retainedBytes);

    // 2. 讨论清理：保留期内删除的会话图片不应被当成无引用缓存清掉。
    final messageBytes = Uint8List.fromList([21, 22, 23]);
    final messageHash = AssetStore.hashBytes(messageBytes);
    final conversationId = await composition.conversations.create(
      title: '待清理讨论',
    );
    await composition.conversations.append(
      conversationId,
      role: MessageRole.user,
      content: '带图消息',
      imageHashes: [messageHash],
    );
    await composition.attachmentCache.write(messageHash, messageBytes);
    final messageCacheFile = File(
      composition.attachmentCache.pathFor(messageHash),
    );
    expect(await messageCacheFile.exists(), isTrue);

    await composition.services.chat.discussion.clear(conversationId);
    expect(
      await messageCacheFile.exists(),
      isTrue,
      reason: '装配时钟下仍在保留期内的消息图片不得被清理',
    );
  });
}
