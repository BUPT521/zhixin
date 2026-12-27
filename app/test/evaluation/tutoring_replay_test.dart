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
import 'package:zhixin/application/context_service.dart';
import 'package:zhixin/application/user_failure.dart';
import 'package:zhixin/domain/models/chat_message.dart';
import 'package:zhixin/domain/models/chat_message_payload.dart';
import 'package:zhixin/domain/models/evidence.dart';
import 'package:zhixin/domain/models/evidence_id.dart';
import 'package:zhixin/domain/models/memory.dart';
import 'package:zhixin/domain/models/persona.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/domain/models/source_excerpt.dart';
import 'package:zhixin/domain/models/study.dart';
import 'package:zhixin/domain/rules/builtin_personas.dart';
import 'package:zhixin/domain/rules/question_search.dart';
import 'package:zhixin/platform/app_paths.dart';

import '../support/fake_server.dart' show MemorySecretStore;
import '../support/telemetry.dart';
import '../support/ui_harness.dart' show useFakeSecureStorage;
import 'answer_quality_cases.dart';

/// 使用实际模型请求格式和固定响应，只核对发出的依据与回放后的状态。
/// 回答本身是否符合意图需要另行评测，模拟响应不能代表模型质量。
void main() {
  late DateTime now;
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
  final credentials = <String?>[];
  int? identityEpoch;
  var credential = '';
  var checkedRequests = 0;
  var allowImages = true;
  var configured = true;
  Future<http.Response?> Function()? onRequest;
  setUp(() {
    now = DateTime.utc(2026, 12, 3);
    onRequest = null;
    sent.clear();
    credentials.clear();
    identityEpoch = null;
    credential = '';
    checkedRequests = 0;
    allowImages = true;
    configured = true;
  });
  AiChatService playback(
    String response, {
    List<Map<String, Object?>> calls = const [],
  }) {
    final client = MockClient((request) async {
      credentials.add(request.headers['Authorization']);
      sent.add(
        jsonDecode(utf8.decode(request.bodyBytes)) as Map<String, dynamic>,
      );
      if (await onRequest?.call() case final response?) return response;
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
              identityEpoch: identityEpoch,
              apiKey: credential,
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

  http.Response continueWithTool({
    String name = searchMemoriesTool,
    Map<String, Object> arguments = const {'query': '常用符号'},
  }) => http.Response(
    jsonEncode({
      'object': 'response',
      'status': 'completed',
      'output': [
        {
          'type': 'function_call',
          'call_id': 'read-${sent.length}',
          'name': name,
          'arguments': jsonEncode(arguments),
        },
      ],
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  final stopped = throwsA(
    isA<UserFailure>().having((e) => e.message, '原因', contains('未保存回答')),
  );

  for (final streaming in [true, false]) {
    test('同一登录身份刷新后${streaming ? "流式" : "普通"}续问使用新凭证，凭证不进入正文', () async {
      final app = await openApp();
      identityEpoch = 1;
      credential = 'test-before-refresh';
      onRequest = () async {
        if (sent.length > 1) return null;
        credential = 'test-after-refresh';
        return continueWithTool();
      };
      final result = await app.services.chat.discussion.reply(
        text: '如何约分？',
        onPartial: streaming ? (_) {} : null,
      );
      expect(result.assistantMessage.content, contains('等式仍然成立'));
      expect(credentials, [
        'Bearer test-before-refresh',
        'Bearer test-after-refresh',
      ]);
      expect(sent.toString(), isNot(contains('test-before-refresh')));
      expect(sent.toString(), isNot(contains('test-after-refresh')));
      expect(sent.toString(), isNot(contains('identityEpoch')));
    });
  }

  for (final action in ['切换登录身份', '匿名配置换凭证']) {
    test('$action 后不能沿原地址重发旧问题', () async {
      final app = await openApp();
      if (action == '切换登录身份') identityEpoch = 1;
      onRequest = () async {
        if (identityEpoch != null) {
          identityEpoch = 2;
        } else {
          credential = 'new-test-credential';
        }
        return continueWithTool();
      };
      await expectLater(
        app.services.chat.discussion.reply(text: '怎么约分？'),
        stopped,
      );
      expect(sent, hasLength(1));
    });
  }

  test('普通题目不读待办，明确问安排时只发送请求范围内的标题和开始时间', () async {
    now = DateTime(2026, 12, 3, 0, 15);
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final personalId = await app.tasks.createItem(
      title: '给家人取包裹',
      startAt: DateTime(2026, 12, 3, 19),
    );
    for (final (title, start) in [
      ('复习英语听力', DateTime(2026, 12, 3, 20)),
      ('复习数学错题', DateTime(2026, 12, 3, 21)),
      ('复习英语写作', DateTime(2026, 12, 4, 8)),
      ('复习英语语法', DateTime(2026, 12, 3, 8)),
      ('复习英语阅读', DateTime(2026, 12, 3, 17, 30)),
    ]) {
      await app.tasks.createItem(title: title, startAt: start);
    }
    await app.tasks.createItem(title: '取眼镜');
    await app.tasks.createItem(title: '旧事项', status: PlanItemStatus.done);

    Future<String> ask(String question) async {
      await discussion.reply(text: question);
      final body = sent.last.toString();
      expect(body, isNot(contains(personalId)));
      expect(body, isNot(contains('旧事项')));
      return body;
    }

    for (final text in ['请用5分钟解释运算顺序', '不要查看待办，帮我安排这周的复习', '计划']) {
      final body = await ask(text);
      expect(body, contains('当前时间：${now.toUtc().toIso8601String()}'));
      expect(body, isNot(contains('设备本地时间')));
      expect(body, isNot(contains('当前未完成的待办事项')));
      expect(body, isNot(contains('取包裹')));
      expect(body, isNot(contains('英语听力')));
    }
    final tonight = await ask('今晚还有哪些事情没做？');
    expect(tonight, contains('当前时间：2026-12-03 00:15（设备本地时间）'));
    expect(tonight, contains('设备本地时间 2026-12-03 18:00 至 2026-12-04 00:00'));
    expect(tonight, contains('用户另有时间约定时以其说明为准'));
    expect(tonight, contains('复习英语听力；开始时间：2026-12-03 20:00'));
    expect(tonight, contains('给家人取包裹'));
    expect(tonight, contains('复习英语听力'));
    expect(tonight, isNot(contains('取眼镜')));
    expect(tonight, isNot(contains('复习英语写作')));
    expect(tonight, isNot(contains('复习英语语法')));
    expect(tonight, isNot(contains('复习英语阅读')));
    final earlier = await ask('今晚17:00到20:00有哪些待办？');
    expect(earlier, contains('设备本地时间 2026-12-03 17:00 至 2026-12-03 20:00'));
    expect(earlier, contains('复习英语阅读'));
    expect(earlier, isNot(contains('复习英语听力')));
    expect(earlier, isNot(contains('复习英语写作')));
    expect(earlier, isNot(contains('复习英语语法')));
    final tomorrow = await ask('明天的安排');
    expect(tomorrow, contains('当前时间：2026-12-03 00:15（设备本地时间）'));
    expect(tomorrow, contains('设备本地时间 2026-12-04 00:00 至 2026-12-05 00:00'));
    expect(tomorrow, contains('复习英语写作；开始时间：2026-12-04 08:00'));
    expect(tomorrow, isNot(contains('复习英语语法')));
    expect(tomorrow, isNot(contains('给家人取包裹')));
    final study = await ask('今晚只有二十分钟，先复习什么');
    expect(study, contains('复习数学错题'));
    expect(study, contains('复习英语听力'));
    expect(study, isNot(contains('给家人取包裹')));
    expect(study, isNot(contains('复习英语写作')));
    final scoped = await ask('帮我安排今晚的英语复习');
    expect(scoped, contains('复习英语听力'));
    expect(scoped, isNot(contains('复习英语写作')));
    expect(scoped, isNot(contains('复习数学错题')));
    expect(scoped, isNot(contains('给家人取包裹')));
    expect(await ask('目前哪项最急'), contains('取眼镜'));
    final empty = await ask('我的物理待办有哪些？');
    expect(empty, contains('本轮未选到匹配的待办'));
    expect(empty, isNot(contains('给家人取包裹')));
  });

  test('询问先做哪道题只发送关联待办，原题删除后停止续发', () async {
    final app = await openApp();
    final id = await app.questions.create(stem: '不应发送的完整题干');
    await app.tasks.createItem(title: '看看第二部分', questionId: id);
    await app.tasks.createItem(title: '整理资料袋');
    onRequest = () async {
      await app.questions.delete(id);
      return continueWithTool();
    };
    await expectLater(
      app.services.chat.discussion.reply(text: '我先做哪道题？'),
      stopped,
    );
    final body = sent.single['input'].toString();
    expect(body, contains('看看第二部分'));
    expect(body, isNot(contains('整理资料袋')));
    expect(body, isNot(contains('不应发送的完整题干')));
  });

  for (final change in ['删除', '完成', '改名', '改期']) {
    test('已列出的待办$change后，不再重发原安排', () async {
      final app = await openApp();
      final id = await app.tasks.createItem(title: '整理实验报告');
      onRequest = () async {
        switch (change) {
          case '删除':
            await app.tasks.deleteItem(id);
          case '完成':
            await app.tasks.setItemStatus(id, PlanItemStatus.done);
          case '改名':
            await app.tasks.updateItem(id, title: '交实验报告');
          case '改期':
            await app.tasks.updateItem(id, title: '整理实验报告', startAt: now);
        }
        return change == '删除'
            ? http.Response('retry', 503)
            : continueWithTool();
      };
      await expectLater(
        app.services.chat.discussion.reply(text: '我的待办有哪些？'),
        stopped,
      );
      expect(sent.single['input'].toString(), contains('整理实验报告'));
    });
  }

  test('跨过设备本地零点后，不再按今晚的名义续发上一天的安排', () async {
    now = DateTime(2026, 12, 31, 23, 55);
    final app = await openApp();
    await app.tasks.createItem(title: '完成作业', startAt: now);
    onRequest = () async {
      now = DateTime(2027, 1, 1, 0, 1);
      return continueWithTool();
    };
    await expectLater(
      app.services.chat.discussion.reply(text: '今晚有哪些待办？'),
      stopped,
    );
    expect(sent.single['input'].toString(), contains('完成作业'));
  });

  test('先筛选再取八项，无关事项的变动不打断受限请求', () async {
    final app = await openApp();
    final unrelated = await app.tasks.createItem(title: '外出取件');
    for (var i = 0; i < 9; i++) {
      await app.tasks.createItem(title: '整理数学错题第$i页', startAt: now);
    }
    await app.tasks.createItem(title: '背英语单词');
    onRequest = () async {
      if (sent.length > 1) return null;
      await app.tasks.deleteItem(unrelated);
      return continueWithTool();
    };
    await app.services.chat.discussion.reply(text: '请查看我的英语待办');
    expect(sent, hasLength(2));
    for (final request in sent) {
      expect(request.toString(), contains('背英语单词'));
      expect(request.toString(), isNot(contains('数学错题')));
      expect(request.toString(), isNot(contains('外出取件')));
    }
  });

  Persona style({
    String id = 'local-persona',
    String name = '实验课风格',
    String text = '请用文字列出所依据的实验条件。',
    String description = '本地模拟',
  }) => Persona(
    id: id,
    name: name,
    text: text,
    description: description,
    author: '测试',
  );

  for (final change in ['停用', '改名', '修改正文', '删除']) {
    test('发出请求后$change当前人格，不向模型继续提交旧内容', () async {
      final app = await openApp();
      final personas = app.services.settings.personas;
      final active = style();
      await personas.save(active);
      await personas.setActive(active.id);
      onRequest = () async {
        switch (change) {
          case '停用':
            await personas.setActive(null);
          case '改名':
            await personas.save(style(name: '修改后的名称'));
          case '修改正文':
            await personas.save(style(text: '先列已知条件。'));
          case '删除':
            await personas.delete(active.id);
        }
        return continueWithTool();
      };
      await expectLater(
        app.services.chat.discussion.reply(text: '请解释这一步。'),
        stopped,
      );
      expect(sent.single['instructions'], contains(active.name));
      expect(sent.single['instructions'], contains(active.text));
    });
  }

  for (final change in ['改名', '修改截止日期', '删除']) {
    test('用户$change时不重发已失效的标签和日期', () async {
      final app = await openApp();
      final pinned = change == '修改截止日期';
      final id = await app.tasks.createGoal(
        title: '期末复习组',
        pinned: pinned,
        targetDate: '2027-01-19',
      );
      onRequest = () async {
        switch (change) {
          case '改名':
            await app.tasks.updateGoal(id, title: '新的名称');
          case '修改截止日期':
            await app.tasks.updateGoal(
              id,
              title: '期末复习组',
              targetDate: '2027-01-21',
            );
          case '删除':
            await app.tasks.deleteGoal(id);
        }
        return continueWithTool();
      };
      await expectLater(
        app.services.chat.discussion.reply(text: '请解释这一步。'),
        stopped,
      );
      expect(sent.single['instructions'], contains('期末复习组'));
      expect(
        sent.single['instructions'],
        pinned ? contains('2027-01-19') : isNot(contains('2027-01-19')),
      );
    });
  }

  for (final source in ['标签', '材料']) {
    test('讨论解除与$source的关联后，记录本身仍在也不能重发旧依据', () async {
      final app = await openApp();
      final discussion = app.services.chat.discussion;
      final tag = source == '标签';
      final goal = await app.tasks.createGoal(title: '期末小组', pinned: true);
      final file = await app.materials.create(title: '条件概率讲义');
      await app.materials.addPage(
        materialId: file,
        pageNo: 1,
        content: '第一节原文',
      );
      final id = await app.conversations.create(
        goalId: tag ? goal : null,
        materialId: tag ? null : file,
      );
      onRequest = () async {
        if (tag) {
          await discussion.setGoal(id, null);
        } else {
          await discussion.setMaterial(id, materialId: null);
        }
        return continueWithTool();
      };
      await expectLater(
        discussion.reply(
          conversationId: id,
          text: '解释一下',
          pageNo: tag ? null : 1,
        ),
        stopped,
      );
      expect(sent.single.toString(), contains(tag ? '本次标签：期末小组' : '第一节原文'));
      expect(await app.tasks.goalById(goal), isNotNull);
      expect((await app.materials.byId(file))!.deleted, isFalse);
    });
  }

  test('讨论改为关联同一讲义的另一页时，不再续发原页', () async {
    final app = await openApp();
    final file = await app.materials.create(title: '两节讲义');
    for (final page in [1, 2]) {
      await app.materials.addPage(
        materialId: file,
        pageNo: page,
        content: '原文第 $page 节',
      );
    }
    final id = await app.conversations.create(materialId: file, pageNo: 1);
    final discussion = app.services.chat.discussion;
    onRequest = () async {
      await discussion.setMaterial(id, materialId: file, pageNo: 2);
      return continueWithTool();
    };
    await expectLater(
      discussion.reply(conversationId: id, text: '说明这里的条件'),
      stopped,
    );
    expect(sent.single.toString(), contains('原文第 1 节'));
    expect(sent.single.toString(), isNot(contains('原文第 2 节')));
    expect((await app.conversations.byId(id))!.pageNo, 2);
  });

  test('题目解除与普通标签的关联，不再沿用原关联', () async {
    final app = await openApp();
    final id = await app.questions.create(stem: '三分之一加二分之一', tags: ['通分练习']);
    onRequest = () async {
      await app.questions.setTags(id, const []);
      return continueWithTool();
    };
    await expectLater(
      app.services.chat.learning.help(questionId: id, mode: BuddyMode.explain),
      stopped,
    );
    expect(sent.single['input'].toString(), contains('通分练习'));
  });

  test('未发出的普通标签日期、人格说明、其他人格和讨论新增普通标签均不干扰续问', () async {
    final app = await openApp();
    final id = await app.tasks.createGoal(
      title: '计算练习',
      pinned: false,
      targetDate: '2027-01-16',
    );
    final focus = await app.tasks.createGoal(title: '代数自习', pinned: true);
    final conversationId = await app.conversations.create(goalId: focus);
    final personas = app.services.settings.personas;
    final active = style();
    await personas.save(active);
    await personas.setActive(active.id);
    onRequest = () async {
      if (sent.length > 1) return null;
      await personas.save(style(description: '未发送的说明'));
      await personas.save(style(id: 'other-style', text: '未启用的风格'));
      await app.tasks.updateGoal(id, title: '计算练习', targetDate: '2027-01-17');
      final added = await app.tasks.createGoal(title: '刚刚新建的标签', pinned: false);
      await app.services.chat.discussion.addTag(
        conversationId,
        (await app.tasks.goalById(added))!,
      );
      return continueWithTool();
    };
    await app.services.chat.discussion.reply(
      conversationId: conversationId,
      text: '请解释这一步。',
    );
    expect(sent, hasLength(2));
    for (final request in sent) {
      expect(request['instructions'], contains('本次标签：代数自习'));
      expect(request['instructions'], contains('计算练习'));
      expect(request['instructions'], contains(active.text));
      for (final text in [
        '未启用的风格',
        '未发送的说明',
        '2027-01-16',
        '2027-01-17',
        '刚刚新建的标签',
      ]) {
        expect(request.toString(), isNot(contains(text)));
      }
    }
  });

  test('首包发出前删除了已选的记忆，不能再发送旧提示', () async {
    final app = await openApp();
    final id = await app.memories.create(content: '使用简短回答', isPinned: true);
    final context = await app.services.chat.context.load(
      const ContextRequest(query: '约分'),
    );
    expect(context.promptMemories.single.id, id);
    await app.memories.delete(id);
    await expectLater(
      playback('正文').ask(context: context, history: const [], text: '约分'),
      throwsA(isA<BuddySourcesChanged>()),
    );
    expect(sent, isEmpty);
  });

  for (final action in ['过期', '删除', '编辑']) {
    test('提示里用过的记忆在工具续问前$action，首包之后停止且只保留原问题', () async {
      final app = await openApp();
      final discussion = app.services.chat.discussion;
      final memory = await app.memories.create(
        content: '称呼我为小安',
        isPinned: true,
        validUntil: now.add(const Duration(minutes: 1)),
      );
      final id = await app.conversations.create(title: '模拟讨论');
      onRequest = () async {
        switch (action) {
          case '过期':
            now = now.add(const Duration(minutes: 1));
          case '删除':
            await app.memories.delete(memory);
          case '编辑':
            await app.memories.updateContent(memory, content: '称呼我为小文');
        }
        return continueWithTool();
      };
      await expectLater(
        discussion.reply(conversationId: id, text: '这一步怎么做？'),
        stopped,
      );
      expect(sent.single['input'].toString(), contains('称呼我为小安'));
      final history = await discussion.history(id);
      expect(history.single.content, '这一步怎么做？');
      expect(history.single.isUser, isTrue);
    });
  }

  test('工具补读到的记忆在第二次请求后撤回，不能出现在第三次请求', () async {
    final app = await openApp();
    final memory = await app.memories.create(content: '常用符号是圆圈');
    onRequest = () async {
      if (sent.length == 1) return continueWithTool();
      await app.memories.delete(memory);
      return continueWithTool(arguments: {'query': '复习日期'});
    };
    await expectLater(
      app.services.chat.discussion.reply(text: '这里怎么约分？'),
      stopped,
    );
    expect(sent, hasLength(2));
    expect(sent.first['input'].toString(), isNot(contains('常用符号是圆圈')));
    expect(sent.last['input'].toString(), contains('常用符号是圆圈'));
  });

  test('未引用的记忆和其他题目有变化时，纯文字请求可以正常续问', () async {
    final app = await openApp();
    final other = await app.memories.create(content: '预习外国文学');
    onRequest = () async {
      if (sent.length > 1) return null;
      allowImages = false;
      await app.memories.updateContent(other, content: '预习历史');
      await app.questions.create(stem: '另一道题');
      return continueWithTool();
    };
    final reply = await app.services.chat.discussion.reply(text: '这一步怎么约分？');
    expect(reply.assistantMessage.content, contains('等式仍然成立'));
    expect(sent, hasLength(2));
    expect(sent.toString(), isNot(contains('预习')));
  });

  for (final action in ['换库', '关闭旧空间', '退出账号']) {
    test('$action 后，旧讨论不能读取本机记录继续向模型请求', () async {
      final app = await openApp();
      onRequest = () async {
        switch (action) {
          case '换库':
            await app.resetAllData();
            await app.memories.create(content: '常用符号已改变');
          case '关闭旧空间':
            await app.close();
          case '退出账号':
            configured = false;
        }
        return continueWithTool();
      };
      await expectLater(
        app.services.chat.discussion.reply(text: '怎么约分？'),
        stopped,
      );
      expect(sent, hasLength(1));
      expect(sent.toString(), isNot(contains('常用符号已改变')));
    });
  }

  for (final streaming in [false, true]) {
    for (final status in [503, 200]) {
      final action = status == 503 ? '服务重试' : '模型协议回退';
      test('${streaming ? "流式" : "普通"}请求在$action前关闭图片上传，不重发首包图片', () async {
        final app = await openApp();
        onRequest = () async {
          allowImages = false;
          return http.Response('invalid', status);
        };
        await expectLater(
          app.services.chat.discussion.reply(
            text: '请看图',
            imagePaths: [await writeImage(app, picture)],
            onPartial: streaming ? (_) {} : null,
          ),
          stopped,
        );
        expect(sent, hasLength(1));
        expect(sent.single['stream'] == true, streaming);
        expectAttachments(picture);
      });
    }
  }

  for (final action in ['删原图', '删消息']) {
    test('相邻追问在首包送出后$action，不能继续重发旧图', () async {
      final app = await openApp();
      final discussion = app.services.chat.discussion;
      final first = await discussion.reply(
        imagePaths: [await writeImage(app, picture)],
      );
      onRequest = () async {
        if (action == '删消息') {
          await app.conversations.deleteMessage(first.userMessage.id);
        } else {
          await File(app.attachmentCache.pathFor(picture.id)).delete();
        }
        return continueWithTool();
      };
      await expectLater(
        discussion.reply(
          conversationId: first.userMessage.conversationId,
          text: '为什么？',
        ),
        stopped,
      );
      expect(sent, hasLength(2));
      expectAttachments(picture);
    });
  }

  test('同一张图兼作题图和作答图时，撤下作答图后不沿用旧身份继续批改', () async {
    final app = await openApp();
    await app.services.chat.discussion.reply(
      imagePaths: [await writeImage(app, picture)],
    );
    final question = await app.questions.create(
      stem: '检查分式',
      imageHashes: [picture.id],
    );
    final attempt = await app.attempts.ensureOpen(
      question,
      imageHashes: [picture.id],
    );
    onRequest = () async {
      await app.attempts.saveDraft(attempt.id, draftText: '');
      return continueWithTool();
    };
    await expectLater(
      app.services.chat.learning.help(
        questionId: question,
        mode: BuddyMode.grade,
      ),
      stopped,
    );
    expect(sent, hasLength(2));
    expectAttachments(picture);
    final updated = (await app.attempts.byId(attempt.id))!;
    expect(updated.grading, isNull);
    expect(updated.imageHashes, isEmpty);
    expect((await app.questions.load(question))!.imageHashes, [picture.id]);
  });

  test('补读材料后修改原页，即使后续工具再次读取也不能沿用旧摘录', () async {
    final app = await openApp();
    final file = await app.materials.create(title: '讲义');
    final page = await app.materials.addPage(
      materialId: file,
      pageNo: 1,
      content: '这段文字随后会更新',
    );
    onRequest = () async {
      if (sent.length == 2) {
        await app.materials.correctPage(pageId: page, content: '新正文');
      }
      return continueWithTool(
        name: readMaterialPageTool,
        arguments: {'material_id': file, 'page_no': 1},
      );
    };
    await expectLater(
      app.services.chat.discussion.reply(
        text: '请解释第一页',
        attachedMaterialIds: {file},
      ),
      stopped,
    );
    expect(sent, hasLength(2));
    expect(sent.first['input'].toString(), isNot(contains('这段文字随后会更新')));
    expect(sent.last['input'].toString(), contains('这段文字随后会更新'));
  });

  test('已补读作答随后删除，停止把旧答案发往模型', () async {
    final app = await openApp();
    final question = await app.questions.create(stem: '分式');
    final attempt = await app.attempts.ensureOpen(question);
    await app.attempts.submit(attempt.id, answerText: '先检查分母');
    onRequest = () async {
      if (sent.length == 1) {
        return continueWithTool(
          name: getAttemptsTool,
          arguments: {'question_id': question},
        );
      }
      await app.attempts.delete(attempt.id);
      return continueWithTool();
    };
    await expectLater(
      app.services.chat.discussion.reply(
        text: '请读这道题',
        selectedSources: {EvidenceId.question(question).value: null},
      ),
      stopped,
    );
    expect(sent, hasLength(2));
    expect(sent.first['input'].toString(), isNot(contains('先检查分母')));
    expect(sent.last['input'].toString(), contains('先检查分母'));
  });

  test('文件撤下后停止重发已读正文', () async {
    final app = await openApp();
    final file = await app.materials.create(title: '选定的讲义');
    await app.materials.addPage(materialId: file, pageNo: 1, content: '约分的前提');
    onRequest = () async {
      await app.materials.delete(file);
      return continueWithTool();
    };
    await expectLater(
      app.services.chat.discussion.reply(
        text: '约分',
        attachedMaterialIds: {file},
      ),
      stopped,
    );
    expect(sent.single['input'].toString(), contains('约分的前提'));
  });

  test('题目模式区分草稿、用户判定、搭子反馈，返回前撤回依据不计入提示', () async {
    final app = await openApp();
    final memory = await app.memories.create(content: '使用简洁说明', isPinned: true);
    final id = await app.questions.create(stem: '比较两个分数');
    final earlier = await app.attempts.ensureOpen(id);
    await app.attempts.submit(earlier.id, answerText: '旧答案', isCorrect: true);
    await app.attempts.setModelAssessment(
      earlier.id,
      result: AttemptModelResult.partial,
      feedback: '当时给出的建议',
    );
    final active = await app.attempts.ensureOpen(id);
    await app.attempts.saveDraft(active.id, draftText: '这一步我先通分');
    onRequest = () async {
      await app.memories.delete(memory);
      return null;
    };
    await expectLater(
      app.services.chat.learning.help(
        questionId: id,
        mode: BuddyMode.hint,
        draftInput: '这一步我先通分',
      ),
      stopped,
    );
    final input = sent.single['input'].toString();
    expect(input, contains('用户作答内容：这一步我先通分'));
    expect(input, contains('用户判定：答对'));
    expect(input, contains('当时的搭子批改反馈：当时给出的建议'));
    final after = (await app.attempts.byId(active.id))!;
    expect(after.usedHint, isFalse);
    expect(after.grading, isNull);
    expect(after.answerText, '这一步我先通分');
  });

  test('先求解再改正题设，长回答不能挤掉更正和这次想保留的推导', () async {
    final app = await openApp();
    final discussion = app.services.chat.discussion;
    final id = await app.conversations.create();
    const first = '解方程 (x²-1)/(x-1)=2，请完整写出解法。';
    const revised = '我抄错了，等号右边是 3。只对原式讨论，不把化简式看作新函数。';
    const previous = '原来讨论的是右边等于 2 的情形。';
    final long = '先检查原分母。${'📝' * 3750}原话中间的详细演算${'📝' * 3750}回到原式检验。';
    Future<ChatMessage> append(MessageRole role, String text) =>
        app.conversations.append(
          id,
          role: role,
          content: text,
          payload: role == MessageRole.assistant
              ? const ChatMessagePayload(fromModel: true)
              : null,
        );
    await append(MessageRole.user, first);
    await append(MessageRole.assistant, previous);
    final correction = await append(MessageRole.user, revised);
    final answer = await append(MessageRole.assistant, long);
    const followup = '这回我想自己算。只说第二行约分的依据，不要提备考。';
    await discussion.reply(conversationId: id, text: followup);
    final input = (sent.single['input'] as List).cast<Map>();
    expect(input.map((m) => m['role']), ['user', 'user', 'assistant', 'user']);
    expect(input.first['content'], first);
    expect(input[1]['content'], revised);
    expect(input.toString(), isNot(contains(previous)));
    final excerpt = input[2]['content'] as String;
    expect(excerpt, startsWith('先检查原分母。'));
    expect(excerpt, endsWith('回到原式检验。'));
    expect(excerpt, contains(PromptText.instance['system.reply_gap']));
    expect(excerpt, isNot(contains('原话中间的详细演算')));
    expect(excerpt, isNot(contains('\uFFFD')));
    expect(excerpt.length + revised.length, lessThan(buddyHistoryCharBudget));
    expect(input.last['content'], endsWith('本轮用户请求\n$followup'));
    expect((await app.conversations.messageById(answer.id))!.content, long);

    // 撤回此前更正后，已经组装的旧问题不能再随工具结果发往模型。
    onRequest = () async {
      await app.conversations.deleteMessage(correction.id);
      return continueWithTool();
    };
    await expectLater(
      discussion.reply(conversationId: id, repeatLast: true),
      stopped,
    );
    expect(sent, hasLength(2));
    expect(sent.last['input'].toString(), contains(revised));
  });

  test('首问和更正都超过历史预算，跨过一整页重答仍保留两段完整原话', () async {
    final app = await openApp();
    final id = await app.conversations.create();
    final first = '求解原题。原题全文：${'a' * buddyHistoryCharBudget}，最后一行 x > 0。';
    final change = '更正原题。重抄如下：${'b' * buddyHistoryCharBudget}，最后一行 x < 0。';
    for (final text in [first, change]) {
      await app.conversations.append(id, role: MessageRole.user, content: text);
    }
    for (var i = 0; i < 50; i++) {
      await app.conversations.append(
        id,
        role: MessageRole.assistant,
        content: '第 $i 次重答：${'演算' * 120}',
        payload: const ChatMessagePayload(fromModel: true),
      );
    }
    const request = '只要提示，先别给出结果。';
    await app.services.chat.discussion.reply(conversationId: id, text: request);
    final input = (sent.single['input'] as List).cast<Map>();
    expect(input.map((m) => m['role']), ['user', 'user', 'assistant', 'user']);
    expect(input[0]['content'], first);
    expect(input[1]['content'], change);
    expect(input[2]['content'], PromptText.instance['system.reply_gap']);
    expect(input[3]['content'], endsWith('本轮用户请求\n$request'));
  });

  test('同次作答再求提示，只带当前草稿和求助事实，按这次的求助方式回答', () async {
    final app = await openApp();
    final learning = app.services.chat.learning;
    final q = await app.questions.create(stem: '3x = 12');
    final first = await learning.help(questionId: q, mode: BuddyMode.hint);
    expect(first.usedHint, isTrue);
    final attempt = first.attempt.id;
    final withWork = PromptText.instance['system.hint_with_work'];
    final withoutWork = PromptText.instance['system.hint_no_work'];
    String turn() {
      final message = (sent.last['input'] as List).single;
      expect(message['role'], 'user');
      final text = message['content'] as String;
      expect(text, isNot(contains(first.text)));
      return text;
    }

    expect(turn(), isNot(contains(withoutWork)));
    await learning.help(questionId: q, mode: BuddyMode.hint);
    expect(turn(), contains(withoutWork));
    expect(turn(), isNot(contains(withWork)));

    const draft = '我想两边同时乘一个数';
    await app.attempts.saveDraft(attempt, draftText: draft);
    await learning.help(questionId: q, mode: BuddyMode.hint);
    expect(turn(), contains(draft));
    expect(turn(), contains(withWork));
    expect(turn(), isNot(contains(withoutWork)));
    expect(turn(), endsWith(modePrompt(BuddyMode.hint)));

    await learning.help(questionId: q, mode: BuddyMode.explain);
    expect(turn(), contains(draft));
    expect(turn(), isNot(contains(withWork)));
    expect(turn(), endsWith(modePrompt(BuddyMode.explain)));

    await app.attempts.submit(attempt, answerText: '4', isCorrect: true);
    final next = await learning.help(questionId: q, mode: BuddyMode.hint);
    expect(next.attempt.id, isNot(attempt));
    expect(turn(), isNot(contains(draft)));
    expect(turn(), isNot(contains(withoutWork)));
    expect(turn(), isNot(contains(withWork)));
  });

  test('同一份纯图片草稿再次求助，关闭图片上传后不再视作已收到作答', () async {
    final app = await openApp();
    await app.services.chat.discussion.reply(
      imagePaths: [await writeImage(app, picture)],
    );
    final q = await app.questions.create(stem: '解这个分式方程');
    final attempt = await app.attempts.ensureOpen(q, imageHashes: [picture.id]);
    final learning = app.services.chat.learning;
    final first = await learning.help(questionId: q, mode: BuddyMode.hint);
    expect(first.usedHint, isTrue);
    await learning.help(questionId: q, mode: BuddyMode.hint);
    expectAttachments(picture);
    expect(
      sent.last['input'].toString(),
      contains(PromptText.instance['system.hint_with_work']),
    );

    allowImages = false;
    await learning.help(questionId: q, mode: BuddyMode.hint);
    expectAttachments();
    final current = (sent.last['input'] as List).single['content'];
    expect(current, contains(PromptText.instance['system.hint_no_work']));
    expect(current, isNot(contains(first.text)));
    expect((await app.attempts.byId(attempt.id))!.imageHashes, [picture.id]);
  });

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

  test('按查找页的摘录发送消息末尾和材料末尾，不把开头的旧结论当成选中内容', () async {
    final app = await openApp();
    final id = await app.conversations.create(title: '课堂讨论');
    const query = '参考范围改变了';
    await app.conversations.append(
      id,
      role: MessageRole.user,
      content: '旧结论仍待核对。${'推导过程。' * 44}\n\n$query，应重新选取分母。',
    );
    final material = await app.materials.create(title: '本周讲义');
    await app.materials.addPage(
      materialId: material,
      pageNo: 1,
      content: '讲义导言。${'前一章节。' * 42}\n$query，先明确样本空间。',
    );
    final found = await app.services.library.search.evidence.userSearchWindow(
      query,
      includeIndex: false,
    );
    expect(found.hits, hasLength(2));
    await app.services.chat.discussion.reply(
      text: '请核对我选的这两句话',
      selectedSources: {
        for (final hit in found.hits) hit.identity: SourceExcerpt.capture(hit)!,
      },
    );
    final input = sent.single['input'].toString();
    expect(
      input,
      allOf([
        contains('应重新选取分母。'),
        contains('先明确样本空间。'),
        isNot(contains('旧结论仍待核对。')),
        isNot(contains('讲义导言。')),
      ]),
    );
  });

  test('无题名的长题只带入参考解法摘录，题干不随标题一起发出', () async {
    final app = await openApp();
    const selected = '先检查分母不为零';
    await app.questions.create(
      stem: '题干首行的限定。${'过程。' * 80}题干末行的限定。',
      referenceSolution: selected,
    );
    final result = await app.services.library.search.evidence.userSearchWindow(
      selected,
      includeIndex: false,
    );
    final match = questionMatches(result.hits, selected).single;
    expect(match.field, QuestionField.referenceSolution);
    await app.services.chat.discussion.reply(
      text: '解释我选的这一句',
      selectedSources: {
        match.hit.identity: SourceExcerpt.capture(
          match.hit,
          field: match.field,
          excerpt: match.excerpt,
        )!,
      },
    );
    expect(
      jsonEncode(sent.single),
      allOf(
        contains('【参考解法】$selected'),
        isNot(contains('题干首行的限定')),
        isNot(contains('题干末行的限定')),
      ),
    );
  });

  test('无标签讨论只带入一句题干，get_attempts 不能借此取回同题作答和反馈', () async {
    final app = await openApp();
    const selected = '比较两个分数的大小';
    final question = await app.questions.create(title: '分数练习', stem: selected);
    final attempt = await app.attempts.ensureOpen(question);
    await app.attempts.submit(attempt.id, answerText: '第一次的原始答案');
    await app.attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      feedback: '上次搭子给出的反馈',
    );
    final other = await app.attempts.ensureOpen(question);
    await app.attempts.submit(other.id, answerText: '第二次的原始答案');
    final result = await app.services.library.search.evidence.userSearchWindow(
      selected,
      includeIndex: false,
    );
    final match = questionMatches(result.hits, selected).single;
    expect(match.field, QuestionField.stem);
    onRequest = () async => sent.length == 1
        ? continueWithTool(
            name: getAttemptsTool,
            arguments: {'question_id': question},
          )
        : null;
    await app.services.chat.discussion.reply(
      text: '解释我选的这一句',
      selectedSources: {
        match.hit.identity: SourceExcerpt.capture(
          match.hit,
          field: match.field,
          excerpt: match.excerpt,
        )!,
      },
    );
    expect(sent, hasLength(2));
    expect(jsonEncode(sent.first), contains('【题干】$selected'));
    expect(
      jsonEncode(sent),
      allOf(
        isNot(contains('第一次的原始答案')),
        isNot(contains('第二次的原始答案')),
        isNot(contains('上次搭子给出的反馈')),
      ),
    );
  });

  const selectedLine = '核对最后一步的成立条件';
  const pageStarts = ['未选中的前页文字', '未选中的本页开头', '未选中的后页文字'];
  Future<({String file, String page, SelectedSources sources})> selectedPage(
    AppComposition app,
  ) async {
    final file = await app.materials.create(title: '推导笔记');
    for (final pageNo in [1, 3]) {
      await app.materials.addPage(
        materialId: file,
        pageNo: pageNo,
        content: pageStarts[pageNo - 1],
      );
    }
    final page = await app.materials.addPage(
      materialId: file,
      pageNo: 2,
      content: '${pageStarts[1]}。${'计算步骤。' * 40}$selectedLine。',
    );
    final result = await app.services.library.search.evidence.userSearchWindow(
      selectedLine,
      includeIndex: false,
    );
    final hit = result.hits.single;
    expect(hit.identity, EvidenceId.materialPage(file, 2).value);
    return (
      file: file,
      page: page,
      sources: {hit.identity: SourceExcerpt.capture(hit)!},
    );
  }

  for (final pageNo in [1, 2, 3]) {
    test('无标签讨论只带入第二页末句，补读第$pageNo页不能取得未选中的文字', () async {
      final app = await openApp();
      final picked = await selectedPage(app);
      onRequest = () async => sent.length == 1
          ? continueWithTool(
              name: readMaterialPageTool,
              arguments: {'material_id': picked.file, 'page_no': pageNo},
            )
          : null;
      await app.services.chat.discussion.reply(
        text: '帮我核对选中的这句话',
        selectedSources: picked.sources,
      );
      expect(sent, hasLength(2));
      expect(jsonEncode(sent.first), contains(selectedLine));
      for (final text in pageStarts) {
        expect(jsonEncode(sent), isNot(contains(text)));
      }
    });
  }

  for (final edited in [false, true]) {
    test('只选页末摘录，重答时不自动附上${edited ? "改过的页面" : "原页开头"}', () async {
      final app = await openApp();
      final picked = await selectedPage(app);
      final discussion = app.services.chat.discussion;
      final first = await discussion.reply(
        text: '帮我核对选中的这句话',
        selectedSources: picked.sources,
      );
      expect(jsonEncode(sent.single), contains(selectedLine));
      expect(jsonEncode(sent.single), isNot(contains(pageStarts[1])));
      const changed = '更正后未选中的新内容';
      if (edited) {
        await app.materials.replacePageContent(
          pageId: picked.page,
          content: changed,
        );
      }
      await discussion.reply(
        conversationId: first.userMessage.conversationId,
        repeatLast: true,
      );
      expect(sent, hasLength(2));
      expect(
        jsonEncode(sent.last),
        allOf(
          isNot(contains(pageStarts[1])),
          isNot(contains(changed)),
          isNot(contains(selectedLine)),
        ),
      );
    });
  }

  test('同一句话同时出现在作答和反馈时，第一次请求只注明选中的那一栏', () async {
    final app = await openApp();
    final question = await app.questions.create(stem: '整理推导中的条件');
    final attempt = await app.attempts.ensureOpen(question);
    const sentence = '先检查非零条件';
    await app.attempts.submit(attempt.id, answerText: '$sentence，然后直接约分。');
    await app.attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      feedback: '要补充推导步骤。${'复核。' * 70}$sentence，再确认符号。',
    );
    final result = await app.services.library.search.evidence.userSearchWindow(
      sentence,
      includeIndex: false,
    );
    final matches = questionMatches(result.hits, sentence);
    expect(matches.map((m) => m.field), [
      QuestionField.answer,
      QuestionField.feedback,
    ]);
    for (final picked in matches) {
      final anchor = SourceExcerpt.capture(
        picked.hit,
        field: picked.field,
        excerpt: picked.excerpt,
      )!;
      await app.services.chat.discussion.reply(
        text: '核对选中的原文',
        selectedSources: {picked.hit.identity: anchor},
      );
      final input = sent.last['input'].toString();
      if (picked.field == QuestionField.answer) {
        expect(input, contains('【用户作答】$sentence，然后直接约分。'));
        expect(input, isNot(contains('再确认符号。')));
      } else {
        expect(input, contains('【搭子反馈】'));
        expect(input, contains('$sentence，再确认符号。'));
        expect(input, isNot(contains('然后直接约分。')));
      }
    }
  });

  test('查找后到第一包之前原文已被改写，停止并提示重新选择', () async {
    final app = await openApp();
    final id = await app.materials.create(title: '校对中的讲义');
    final page = await app.materials.addPage(
      materialId: id,
      pageNo: 1,
      content: '待确认的断言',
    );
    final found = await app.services.library.search.evidence.userSearchWindow(
      '待确认的断言',
      includeIndex: false,
    );
    final hit = found.hits.single;
    final anchor = SourceExcerpt.capture(hit)!;
    await app.materials.replacePageContent(pageId: page, content: '另一份尚未选中的原稿');
    await expectLater(
      app.services.chat.discussion.reply(
        text: '这段话是否准确',
        selectedSources: {hit.identity: anchor},
      ),
      throwsA(
        isA<UserFailure>().having((e) => e.message, '说明', contains('重新选择')),
      ),
    );
    expect(sent, isEmpty);
  });

  test('普通讨论只发送选中记录的摘要，区分用户作答、思路、搭子反馈和题目原文', () async {
    final app = await openApp();
    final question = await app.questions.create(
      title: '分式化简',
      stem: '写出约分条件',
      referenceSolution: '分母不为零',
    );
    final attempt = await app.attempts.ensureOpen(question);
    await app.attempts.submit(
      attempt.id,
      answerText: '我先约掉公因式。',
      approach: '再检查符号。',
    );
    await app.attempts.setModelAssessment(
      attempt.id,
      result: AttemptModelResult.partial,
      feedback: '要说明非零条件。${'补充' * 100}摘要外的反馈',
    );
    final other = await app.attempts.ensureOpen(question);
    await app.attempts.submit(other.id, answerText: '另一次未选的作答');
    final source = EvidenceId.attempt(attempt.id).value;
    await app.services.chat.discussion.reply(
      text: '我当时怎么写的？',
      selectedSources: {
        source: null,
        EvidenceId.question(question).value: null,
      },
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
        selectedSources: {if (origin == 'record') 'question/$question': null},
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
      final grading = mode == BuddyMode.grade;
      final service = playback(
        grading ? '计算无误。' : '已收到本轮请求。',
        calls: [
          if (grading)
            {
              'type': 'function_call',
              'call_id': 'grade',
              'name': gradeAttemptTool,
              'arguments': jsonEncode({
                'model_result': 'correct',
                'model_basis': '计算无误',
              }),
            },
        ],
      );
      final result = await service.ask(
        context: BuddyContext(
          now: now,
          mode: mode,
          question: Question(id: 'q', imageHashes: [picture.id]),
          attempt: const Attempt(id: 'a', questionId: 'q', answerText: '1'),
        ),
        history: const [],
        text: modePrompt(mode),
        images: [picture],
      );
      expect(
        result.gradeResult?.modelResult,
        grading ? AttemptModelResult.correct : null,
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
