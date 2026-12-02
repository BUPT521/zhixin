import 'package:flutter_test/flutter_test.dart';
import 'package:zhixin/platform/share_intake_channel.dart';
import 'package:zhixin/plugins/persona/persona_catalog.dart';
import 'package:zhixin/plugins/runtime/plugin_access.dart';
import 'package:zhixin/plugins/runtime/plugin_manifest.dart';
import 'package:zhixin/plugins/runtime/plugin_runtime.dart';
import 'package:zhixin/plugins/share/share_intake_plugin.dart';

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
    });
    expect(parsed, isNotNull);
    expect(parsed!.trimmedText, '定积分例题');
    expect(parsed.imagePaths, ['/tmp/a.jpg']);
  });
}
