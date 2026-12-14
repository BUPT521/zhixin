import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/application/docx_import.dart';
import 'package:zhixin/platform/share_intake_channel.dart';
import 'package:zhixin/plugins/persona/persona_catalog.dart';
import 'package:zhixin/plugins/runtime/plugin_access.dart';
import 'package:zhixin/plugins/runtime/plugin_manifest.dart';
import 'package:zhixin/plugins/runtime/plugin_runtime.dart';
import 'package:zhixin/plugins/share/share_intake_plugin.dart';

import '../support/docx_fixture.dart';
import '../support/plugin_memory_store.dart';

class _RecordingDraftBackend implements PluginDraftSubmitBackend {
  String? lastWriteType;
  Map<String, Object?>? lastDraft;

  @override
  Future<String> submit({
    required String writeType,
    required Map<String, Object?> draft,
  }) async {
    lastWriteType = writeType;
    lastDraft = Map.of(draft);
    return 'mat-001';
  }
}

void main() {
  test('分享到知新清单合法，声明了提交材料草稿权限', () {
    expect(shareIntakeManifest.validate(), isEmpty);
    expect(shareIntakeManifest.kind, PluginKind.capability);
    expect(
      shareIntakeManifest.permissions.allows(PluginPermission.submitDraft),
      isTrue,
    );
    expect(shareIntakeManifest.permissions.writeTypes, [
      shareMaterialDraftWriteType,
    ]);
  });

  test('分享插件启动前拒绝提交，启动后通过草稿门面写入材料', () async {
    final plugin = ShareIntakePlugin();
    await expectLater(
      () => plugin.importAsMaterial(title: '笔记', content: '正文'),
      throwsA(isA<StateError>()),
    );

    final store = MemoryPluginMetadataStore();
    final backend = _RecordingDraftBackend();
    final runtime = PluginRuntime(
      store: store,
      personas: PersonaCatalog(store: store),
      plugins: [plugin],
      draftSubmit: backend,
    );
    await runtime.load();

    expect(runtime.isEnabled('share-intake'), isTrue);
    final materialId = await plugin.importAsMaterial(
      title: '微分定义',
      content: '线性主部与无穷小高阶项',
      sourceRef: '系统分享',
    );
    expect(materialId, 'mat-001');
    expect(backend.lastWriteType, shareMaterialDraftWriteType);
    expect(backend.lastDraft, {
      'title': '微分定义',
      'content': '线性主部与无穷小高阶项',
      'sourceRef': '系统分享',
    });
  });

  test('分享插件导入多页文本与 Word 文档都经由草稿门面提交', () async {
    final plugin = ShareIntakePlugin();
    final store = MemoryPluginMetadataStore();
    final backend = _RecordingDraftBackend();
    final runtime = PluginRuntime(
      store: store,
      personas: PersonaCatalog(store: store),
      plugins: [plugin],
      draftSubmit: backend,
    );
    await runtime.load();

    await plugin.importPagesAsMaterial(
      title: '讲义笔记',
      pages: const [
        (pageNo: 1, content: '第一段', label: '引言'),
        (pageNo: 2, content: '第二段', label: '定理'),
      ],
      sourceRef: 'notes.md',
      goalId: 'goal-1',
      expectedEpoch: 3,
    );
    expect(backend.lastWriteType, shareMaterialDraftWriteType);
    expect(backend.lastDraft?['title'], '讲义笔记');
    expect(backend.lastDraft?['sourceRef'], 'notes.md');
    expect(backend.lastDraft?['goalId'], 'goal-1');
    expect(backend.lastDraft?['expectedEpoch'], 3);
    expect(backend.lastDraft?['pages'], hasLength(2));

    final docx = await DocxImport.read(
      '概率讲义.docx',
      Stream.value(Uint8List.fromList(docxFixture())),
    );
    await plugin.importDocxAsMaterial(
      title: '概率讲义',
      document: docx,
      goalId: 'goal-2',
      expectedEpoch: 5,
    );
    expect(backend.lastWriteType, shareMaterialDraftWriteType);
    expect(backend.lastDraft?['docx'], same(docx));
    expect(backend.lastDraft?['title'], '概率讲义');
    expect(backend.lastDraft?['goalId'], 'goal-2');
    expect(backend.lastDraft?['expectedEpoch'], 5);
  });

  test('parseSharePayload 忽略空内容并保留有效文本与图片路径', () {
    expect(parseSharePayload(null), isNull);
    expect(
      parseSharePayload({
        'text': '   ',
        'imagePaths': [''],
      }),
      isNull,
    );

    final parsed = parseSharePayload({
      'text': '  定积分例题  ',
      'imagePaths': ['/tmp/a.jpg', '  ', 123],
      'droppedImageCount': 2,
      'deliveryId': 'del-1',
    });
    expect(parsed, isNotNull);
    expect(parsed!.trimmedText, '定积分例题');
    expect(parsed.imagePaths, ['/tmp/a.jpg']);
    expect(parsed.droppedImageCount, 2);
    expect(parsed.deliveryId, 'del-1');
    expect(parsed.source, ShareIntakeSource.share);
  });

  test('parseSharePayload 区分拖拽文档流与伴随文本，并解析原生失败说明', () {
    final docPayload = parseSharePayload({
      'source': 'drag',
      'deliveryId': 'drop-1',
      'text': '应当被文件流区分开的冗余标题',
      'file': {
        'path': '/tmp/notes.md',
        'name': 'notes.md',
        'mimeType': 'text/markdown',
      },
    });
    expect(docPayload, isNotNull);
    expect(docPayload!.isDrag, isTrue);
    expect(docPayload.hasFile, isTrue);
    expect(docPayload.hasText, isFalse, reason: '文件流与分享正文区分，不混成文本分享');
    expect(docPayload.file!.name, 'notes.md');
    expect(docPayload.file!.mimeType, 'text/markdown');

    final errorPayload = parseSharePayload({
      'source': 'drag',
      'error': {'code': 'file_too_large', 'message': 'Word 文件超过 16 MB 上限'},
    });
    expect(errorPayload, isNotNull);
    expect(errorPayload!.hasError, isTrue);
    expect(errorPayload.isEmpty, isFalse);
    expect(errorPayload.error!.code, 'file_too_large');
  });
}
