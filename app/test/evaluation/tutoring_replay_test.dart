import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:zhixin/ai/ai_chat_service.dart';
import 'package:zhixin/ai/buddy_prompt.dart';
import 'package:zhixin/ai/llm_client.dart';
import 'package:zhixin/ai/llm_config.dart';
import 'package:zhixin/app_composition.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/fake_server.dart' show MemorySecretStore;
import '../support/telemetry.dart';
import '../support/ui_harness.dart' show useFakeSecureStorage;
import 'answer_quality_cases.dart';

/// 使用实际模型请求格式和固定响应，只核对发出的依据与回放后的状态。
/// 回答本身是否符合意图需要另行评测，模拟响应不能代表模型质量。
void main() {
  final now = DateTime.utc(2026, 12, 3);
  late LlmImage picture;

  setUpAll(() {
    final page = img.Image(width: 660, height: 156);
    img.fill(page, color: img.ColorRgb8(255, 255, 255));
    for (final (i, line) in sharedDerivation.indexed) {
      img.drawString(
        page,
        line,
        font: img.arial24,
        x: 12,
        y: 8 + i * 36,
        color: img.ColorRgb8(0, 0, 0),
      );
    }
    picture = LlmImage(bytes: img.encodePng(page), mimeType: 'image/png');
  });

  final sent = <Map<String, dynamic>>[];
  var checkedRequests = 0;
  var allowImages = true;
  var configured = true;
  setUp(() {
    sent.clear();
    checkedRequests = 0;
    allowImages = true;
    configured = true;
  });
  AiChatService playback(
    String response, {
    List<Map<String, Object?>> calls = const [],
  }) {
    final client = MockClient((request) async {
      sent.add(
        jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
      );
      return http.Response(
        jsonEncode({
          'object': 'response',
          'status': 'completed',
          'output': [
            {
              'type': 'message',
              'role': 'assistant',
              'content': [
                {'type': 'output_text', 'text': response, 'annotations': []},
              ],
            },
            ...calls,
          ],
        }),
        200,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    });
    final service = AiChatService(
      store: LlmConfigStore(MemorySecretStore()),
      configSource: () async => configured
          ? LlmConfig(
              endpoint: 'https://zhixin.test/v1/llm/responses',
              allowImages: allowImages,
            )
          : null,
      httpClient: client,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    return service;
  }

  Future<AppComposition> openApp() async {
    useFakeSecureStorage();
    final dir = await Directory.systemTemp.createTemp('zhixin_tutoring_');
    addTearDown(() => dir.delete(recursive: true));
    await disableTelemetryForTests(dir.path);
    final spaces = AppSpaces(
      AppPaths(dir.path, cacheDir: p.join(dir.path, 'cache')),
    );
    await spaces.open(AppSpaces.local);
    final version = ValueNotifier(0);
    addTearDown(version.dispose);
    final app = AppComposition(
      ai: playback('两边乘以同一个非零数，等式仍然成立。'),
      clock: () => now,
      dataVersion: version,
      networkAllowedSource: () => false,
      spaces: spaces,
    );
    addTearDown(app.close);
    await app.initialize();
    return app;
  }

  test('从应用设置到实际发包，未设置、已自定义和主动停用的人格互不覆盖', () async {
    final app = await openApp();
    final personas = app.services.settings.personas;
    final discussion = app.services.chat.discussion;
    const request = '这一步为什么成立？';
    Future<String> instructions() async {
      final before = sent.length;
      await discussion.reply(text: request);
      expect(sent.length, before + 1);
      final message = (sent.last['input'] as List).last as Map;
      expect(message['content'], endsWith('本轮用户请求\n$request'));
      return sent.last['instructions'] as String;
    }

    final initial = await instructions();
    expect(initial, contains(calmTeacherPersona.text));
    expect(initial, contains('问为什么就解释依据'));
    expect(initial, isNot(contains('用户说懂了再继续')));
    const custom = Persona(
      id: 'synthetic-tutor',
      name: '简明讲解',
      description: '用简短段落解释',
      author: '本地测试',
      text: '称呼我为同学。回答时少用小标题，直接解释推理过程。',
    );
    await personas.save(custom);
    await personas.setActive(custom.id);
    await app.memories.create(content: '称呼我为小安', isPinned: true);
    final active = await instructions();
    expect(active, contains(custom.text));
    expect(active, isNot(contains(calmTeacherPersona.text)));
    expect(active, contains('用户本轮明确要求 > 当前启用人格 > 记忆里的讲解偏好'));
    expect((sent.last['input'] as List).last['content'], contains('称呼我为小安'));
    await personas.setActive(null);
    final disabled = await instructions();
    expect(disabled, isNot(contains('当前启用的人格：')));
    expect(disabled, isNot(contains(calmTeacherPersona.text)));
    expect(disabled, isNot(contains(custom.text)));
    await personas.load();
    expect(personas.active, isNull);
    expect(
      personas.items.singleWhere((p) => p.id == custom.id).text,
      custom.text,
    );
  });

  Future<String> writeImage(AppComposition app, LlmImage image) async {
    final file = File(p.join(app.paths.filesDir, '${image.id}.png'));
    await file.writeAsBytes(image.bytes);
    return file.path;
  }

  void expectAttachments([LlmImage? expected]) {
    expect(sent.length, greaterThan(checkedRequests));
    checkedRequests = sent.length;
    final messages = (sent.last['input'] as List).cast<Map>();
    final images = [
      for (final message in messages)
        if (message['content'] case final List blocks)
          for (final block in blocks.cast<Map>())
            if (block['type'] == 'input_image') block['image_url'],
    ];
    if (expected == null) {
      expect(images, isEmpty);
    } else {
      expect(images.single, endsWith(base64Encode(expected.bytes)));
    }
  }

  test('只在紧邻的文字追问和该追问的重答中沿用题图，新图优先', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final path = await writeImage(app, picture);
    final first = await discussion.reply(text: '看一下这张图', imagePaths: [path]);
    final id = first.userMessage.conversationId;
    expectAttachments(picture);
    final followup = await discussion.reply(conversationId: id, text: '这一步呢？');
    expectAttachments(picture);
    expect(followup.userMessage.imageHashes, isEmpty);
    expect(
      followup.assistantMessage.payload?.followupImageSourceId,
      first.userMessage.id,
    );
    expect(sent.last['input'].toString(), contains('图片来自先前的消息'));
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments(picture);
    await discussion.reply(conversationId: id, text: '还有一个问题');
    expectAttachments();
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments();

    final another = LlmImage(
      bytes: img.encodePng(img.Image(width: 24, height: 24)),
      mimeType: 'image/png',
    );
    final anotherPath = await writeImage(app, another);
    await discussion.reply(conversationId: id, imagePaths: [path]);
    await discussion.reply(conversationId: id, imagePaths: [anotherPath]);
    expectAttachments(another);
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments(another);
  });

  test('删掉原消息不向前找其他图，旧回答没有来源时不补发图片', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final path = await writeImage(app, picture);
    final first = await discussion.reply(imagePaths: [path]);
    final id = first.userMessage.conversationId;
    final removed = await discussion.reply(
      conversationId: id,
      text: '准备删除的题图',
      imagePaths: [path],
    );
    await discussion.reply(conversationId: id, text: '再看一步');
    expectAttachments(picture);
    await app.conversations.deleteMessage(removed.userMessage.id);
    expect(
      await File(app.attachmentCache.pathFor(picture.id)).exists(),
      isTrue,
    );
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments();
    expect(sent.last['input'].toString(), isNot(contains('准备删除的题图')));

    await discussion.reply(conversationId: id, imagePaths: [path]);
    await app.conversations.append(
      id,
      role: MessageRole.user,
      content: '纯文字的旧问题',
    );
    await app.conversations.append(
      id,
      role: MessageRole.assistant,
      content: '旧回答',
    );
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments();
  });

  test('回答里的图片来源不能跨讨论或越过已删除的用户消息', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final original = await discussion.reply(
      imagePaths: [await writeImage(app, picture)],
    );
    final id = original.userMessage.conversationId;
    final gap = await app.conversations.append(
      id,
      role: MessageRole.user,
      content: '已经换过问题',
    );
    await app.conversations.deleteMessage(gap.id);

    for (final thread in [id, await app.conversations.create(title: '其他讨论')]) {
      await app.conversations.append(
        thread,
        role: MessageRole.assistant,
        content: '这一轮的回答',
        payload: ChatMessagePayload(
          followupImageSourceId: original.userMessage.id,
        ),
      );
      await discussion.reply(conversationId: thread, text: '请讲原因');
      expectAttachments();
    }
  });

  test('一条消息的图片没有发全时，追问不补发遗漏的图片', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final first = await discussion.reply(
      text: '请说明这几张图',
      imagePaths: [
        await writeImage(app, picture),
        for (final width in [12, 24])
          await writeImage(
            app,
            LlmImage(bytes: img.encodePng(img.Image(width: width, height: 12))),
          ),
      ],
    );
    expect(first.outcome.omittedImages, hasLength(1));
    expect(first.assistantMessage.payload?.followupImageSourceId, isNull);
    await discussion.reply(
      conversationId: first.userMessage.conversationId,
      text: '为什么？',
    );
    expectAttachments();
  });

  test('图片上传关闭或原图缺失时照常问文字，重答不能补发未发送的附件', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final path = await writeImage(app, picture);
    final first = await discussion.reply(imagePaths: [path]);
    final id = first.userMessage.conversationId;
    allowImages = false;
    final disabled = await discussion.reply(conversationId: id, text: '解释一下');
    expectAttachments();
    expect(disabled.assistantMessage.payload?.followupImageSourceId, isNull);
    allowImages = true;
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments();
    await discussion.reply(conversationId: id, imagePaths: [path]);
    final cache = File(app.attachmentCache.pathFor(picture.id));
    await cache.delete();
    final missing = await discussion.reply(conversationId: id, text: '再看这里');
    expectAttachments();
    expect(missing.assistantMessage.payload?.followupImageSourceId, isNull);
    await cache.writeAsBytes(picture.bytes);
    await discussion.reply(conversationId: id, repeatLast: true);
    expectAttachments();
  });

  test('普通讨论只发送选中记录的摘要，区分用户作答、思路、搭子反馈和题目原文', () async {
    final app = await openApp();
    final question = await app.questions.create(
      title: '分式化简',
      stem: '写出约分条件',
      referenceSolution: '分母不为零',
    );
    final attempt = await app.attempts.ensureOpen(question);
    await app.attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      feedback: '要说明非零条件。${'补充' * 100}摘要外的反馈',
    );
    await app.attempts.submit(
      attempt.id,
      answerText: '我先约掉公因式。',
      approach: '再检查符号。',
    );
    final other = await app.attempts.ensureOpen(question);
    await app.attempts.submit(other.id, answerText: '另一次未选的作答');
    final source = EvidenceId.attempt(attempt.id).value;
    await app.services.chat.discussion.reply(
      text: '我当时怎么写的？',
      broughtIdentities: {source, EvidenceId.question(question).value},
    );
    final input = sent.single['input'].toString();
    expect(
      input,
      allOf([
        contains(source),
        contains('【用户作答】我先约掉公因式。'),
        contains('【用户思路】再检查符号。'),
        contains('【搭子反馈】要说明非零条件。'),
        contains('【题名】分式化简'),
        contains('【题干】写出约分条件'),
        contains('【参考解法】分母不为零'),
        isNot(contains('摘要外的反馈')),
        isNot(contains('另一次未选的作答')),
      ]),
    );
  });

  test('本地空间只发送本轮附件命中的第三页，追问、未发送的重试均不恢复整份文件授权', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final id = await app.materials.create(title: '选中的讲义');
    final other = await app.materials.create(title: '未选的讲义');
    for (final (i, text) in ['扉页原文', '目录原文', '条件概率附录原文'].indexed) {
      await app.materials.addPage(materialId: id, pageNo: i + 1, content: text);
    }
    await app.materials.addPage(
      materialId: other,
      pageNo: 1,
      content: '条件概率其他原文',
    );
    final first = await discussion.reply(
      text: '条件概率',
      attachedMaterialIds: {id},
    );
    expect(sent, hasLength(1));
    expect(
      jsonEncode(sent.single),
      allOf(
        contains('选中的讲义'),
        contains('附录原文'),
        isNot(contains('扉页原文')),
        isNot(contains('目录原文')),
        isNot(contains('其他原文')),
      ),
    );
    await discussion.reply(
      conversationId: first.userMessage.conversationId,
      text: '条件概率',
    );
    expect(sent, hasLength(2));
    expect(jsonEncode(sent.last), isNot(contains('附录原文')));

    configured = false;
    final failed = await discussion.reply(
      text: '条件概率',
      attachedMaterialIds: {id},
    );
    expect(failed.outcome.modelFailed, isTrue);
    expect(sent, hasLength(2));
    configured = true;
    await discussion.reply(
      conversationId: failed.userMessage.conversationId,
      repeatLast: true,
      attachedMaterialIds: {other},
    );
    expect(sent, hasLength(3));
    expect(
      jsonEncode(sent.last),
      allOf(
        isNot(contains('附录原文')),
        isNot(contains('其他原文')),
        isNot(contains('选中的讲义')),
      ),
    );
  });

  test('重答可以核对当时用过的页，不能恢复整份文件，删除后也不再发送旧页', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final id = await app.materials.create(title: '待核对的讲义');
    await app.materials.addPage(materialId: id, pageNo: 1, content: '无关页原文');
    await app.materials.addPage(
      materialId: id,
      pageNo: 3,
      content: '条件概率待核对原文',
    );
    final first = await discussion.reply(
      text: '条件概率',
      attachedMaterialIds: {id},
    );
    final thread = first.userMessage.conversationId;
    expect(jsonEncode(sent.single), contains('本轮附入的文件'));
    expect(first.assistantMessage.payload?.usedPages.single.pageNo, 3);
    await discussion.reply(conversationId: thread, repeatLast: true);
    expect(
      jsonEncode(sent.last),
      allOf(
        contains('待核对原文'),
        isNot(contains('本轮附入的文件')),
        isNot(contains('无关页原文')),
      ),
    );
    await app.materials.delete(id);
    await discussion.reply(conversationId: thread, repeatLast: true);
    expect(sent, hasLength(3));
    expect(jsonEncode(sent.last), isNot(contains('待核对原文')));
  });

  test('显式带入记录、切换题目或材料后，追问与重答都不带上一次的图', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final path = await writeImage(app, picture);
    final question = await app.questions.create(stem: '另一道题');
    final material = await app.materials.create(title: '另一份材料');
    for (final origin in ['record', 'question', 'material', 'document']) {
      final first = await discussion.reply(imagePaths: [path]);
      final id = first.userMessage.conversationId;
      if (origin == 'material') {
        await discussion.setMaterial(id, materialId: material);
      }
      await discussion.reply(
        conversationId: id,
        text: '这一步呢？',
        questionId: origin == 'question' ? question : null,
        broughtIdentities: {if (origin == 'record') 'question/$question'},
        attachedMaterialIds: {if (origin == 'document') material},
      );
      expectAttachments();
      await discussion.reply(conversationId: id, repeatLast: true);
      expectAttachments();
    }
  });

  test('同一张带推导的题图只改变求助意图，保留用户原话并复用相同指令', () async {
    final context = BuddyContext(
      now: now,
      persona: BuddyPersona(
        name: calmTeacherPersona.name,
        text: calmTeacherPersona.text,
      ),
      currentTurnImageHashes: [picture.id],
    );
    for (final item in tutoringComparisons) {
      final result = await playback(item.reply).ask(
        context: context,
        history: const [],
        text: item.request,
        images: [picture],
      );
      final body = sent.last;
      expect(body['instructions'], sent.first['instructions']);
      expect(body['instructions'], contains(item.rule), reason: item.request);
      expect(body['instructions'], isNot(contains('不要主动给出最终答案')));
      expect(body['instructions'], isNot(contains('用户说懂了再继续')));
      final message = (body['input'] as List).single as Map;
      expect(message['role'], 'user');
      final content = (message['content'] as List).cast<Map>();
      expect(content, hasLength(2));
      expect(
        content.first['text'],
        endsWith(item.request.isEmpty ? '[我发了一张图片]' : item.request),
      );
      expect(content.last['image_url'], endsWith(base64Encode(picture.bytes)));
      final tools = (body['tools'] as List).cast<Map>().map(
        (tool) => tool['name'],
      );
      expect(tools, isNot(contains(gradeAttemptTool)));
      expect(result.text, item.reply);
      expect(result.gradeResult, isNull);
      expect(result.memories, isEmpty);
      expect(result.questionProposals, isEmpty);
    }
    expect(sent, hasLength(tutoringComparisons.length));
  });

  test('中途切换求助方式时，题目页只提供当轮模式所需的工具', () async {
    for (final mode in [BuddyMode.hint, BuddyMode.explain, BuddyMode.grade]) {
      await playback('已收到本轮请求。').ask(
        context: BuddyContext(
          now: now,
          mode: mode,
          question: Question(id: 'q', imageHashes: [picture.id]),
          attempt: const Attempt(id: 'a', questionId: 'q'),
        ),
        history: const [],
        text: modePrompt(mode),
        images: [picture],
      );
      final body = sent.last;
      expect(body['instructions'], isNot(contains('普通求解直接给出答案')));
      final message = (body['input'] as List).single as Map;
      final text =
          ((message['content'] as List).first as Map)['text'] as String;
      expect(text, endsWith(modePrompt(mode)));
      expect(text, contains(PromptText.instance['mode.${mode.value}']));
      final names = (body['tools'] as List).cast<Map>().map(
        (tool) => tool['name'],
      );
      expect(names.contains(gradeAttemptTool), mode == BuddyMode.grade);
      expect(names, isNot(contains(proposeQuestionsTool)));
    }
  });

  test('带图提案按实际上传顺序绑定，首图缺失不误用本机未发出的原件', () async {
    final service = playback(
      '已提取一道题，请核对。',
      calls: [
        {
          'type': 'function_call',
          'call_id': 'proposal',
          'name': proposeQuestionsTool,
          'arguments': jsonEncode({
            'items': [
              {
                'stem': sharedDerivation.first,
                'image_indices': [0],
              },
              {
                'stem': '不存在的另一张图',
                'image_indices': [1],
              },
            ],
          }),
        },
      ],
    );
    final result = await service.ask(
      context: BuddyContext(
        now: now,
        currentTurnImageHashes: ['not-sent', picture.id],
      ),
      history: const [],
      text: '收下发得出去的题。',
      images: [picture, picture],
    );
    final message = (sent.single['input'] as List).single as Map;
    final text = ((message['content'] as List).first as Map)['text'];
    expect(text, contains('附带 1 张图片'));
    expect(text, contains('有图片未能发送'));
    expect(result.questionProposals.single.imageHashes, [picture.id]);
  });

  test('重发的旧图能帮助理解追问，但不能作为本轮提题的附件', () async {
    final result =
        await playback(
          '请核对文字题。',
          calls: [
            {
              'type': 'function_call',
              'call_id': 'followup',
              'name': proposeQuestionsTool,
              'arguments': jsonEncode({
                'items': [
                  {'stem': '文字题'},
                  {
                    'stem': '引用旧图的题',
                    'image_indices': [0],
                  },
                ],
              }),
            },
          ],
        ).ask(
          context: BuddyContext(now: now),
          history: const [],
          text: '请记下文字题。',
          images: [picture],
        );
    expectAttachments(picture);
    expect(result.questionProposals.single.stem, '文字题');
    expect(result.questionProposals.single.imageHashes, isEmpty);
  });

  test('明确拒绝记忆时不擅自更改旧偏好，过期、删除的记忆和消息不参与本轮', () async {
    const request = '这次从原理推导，不要提备考，也别记住这次要求。';
    final result = await playback('先从条件事件的定义说起。').ask(
      context: BuddyContext(
        now: now,
        persona: BuddyPersona(
          name: briefCoachPersona.name,
          text: briefCoachPersona.text,
        ),
        memories: [
          const Memory(id: 'valid', content: '备考时概率题先给结论', isPinned: true),
          Memory(id: 'expired', content: '过期的偏好', validUntil: now),
          Memory(id: 'removed', content: '删除的偏好', deletedAt: now),
        ],
      ),
      history: [
        ChatMessage(
          id: 'removed',
          conversationId: 'c',
          role: MessageRole.user,
          content: '删除的原话',
          deletedAt: now,
        ),
      ],
      text: request,
    );
    final body = sent.single;
    final text = ((body['input'] as List).single as Map)['content'] as String;
    expect(text, contains('备考时概率题先给结论'));
    expect(text, endsWith('本轮用户请求\n$request'));
    for (final removed in ['删除的原话', '删除的偏好', '过期的偏好']) {
      expect(text, isNot(contains(removed)));
    }
    expect(body['instructions'], contains('用户本轮明确要求 > 当前启用人格 > 记忆里的讲解偏好'));
    expect(result.memories, isEmpty);
  });
}
