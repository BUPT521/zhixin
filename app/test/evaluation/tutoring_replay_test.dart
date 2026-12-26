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
  setUp(sent.clear);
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
      configSource: () async =>
          const LlmConfig(endpoint: 'https://zhixin.test/v1/llm/responses'),
      httpClient: client,
    );
    addTearDown(service.dispose);
    addTearDown(client.close);
    return service;
  }

  test('从应用设置到实际发包，未设置、已自定义和主动停用的人格互不覆盖', () async {
    useFakeSecureStorage();
    final dir = await Directory.systemTemp.createTemp('zhixin_persona_');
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
