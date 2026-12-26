import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/domain/rules/content_identity.dart';
import 'package:zhixin/platform/share_intake_channel.dart';
import 'package:zhixin/ui/features/discussion_page.dart';
import 'package:zhixin/ui/features/now_page.dart';
import 'package:zhixin/ui/features/share_intake_sheet.dart';

import '../support/ui_harness.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  for (final discuss in [false, true]) {
    testWidgets('分享文本文件后${discuss ? '只带入讨论' : '取消'}，清除临时文件且不保留材料或原件', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.4;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await openApp(tester, size: const Size(360, 800));
      final original = utf8.encode('\uFEFF  我有个问题。\r\n先看定义。\r\n');
      final file = File(p.join(directory.path, 'shared.txt'));
      file.writeAsBytesSync(original);
      final result = Completer<bool>();
      final context = tester.element(find.byType(NowPage));
      await tester.runAsync(() async {
        unawaited(
          handleIncomingShare(
            context,
            SharePayload(
              source: ShareIntakeSource.share,
              deliveryId: 'text-preview',
              file: ShareDocument(path: file.path, name: '随笔.txt'),
            ),
          ).then(result.complete),
        );
      });
      await waitFor(tester, find.text('分享到知新'));
      await settle(tester);
      expect(find.textContaining('同步账号数据时一并上传'), findsOneWidget);
      expect(find.text('随笔.txt'), findsOneWidget);
      expect(find.textContaining(file.path, findRichText: true), findsNothing);
      expect(file.existsSync(), isFalse);
      expect(
        await tester.runAsync(() => scope!.library.material.list()),
        isEmpty,
      );
      if (discuss) {
        final go = find.text('带入新讨论');
        await tester.ensureVisible(go);
        await settle(tester);
        await preview(tester, 'original-text-share');
        await tester.tap(go);
        await waitFor(tester, find.byType(DiscussionPage));
        await settle(tester);
        final field = find.descendant(
          of: find.byType(DiscussionPage),
          matching: find.byType(EditableText),
        );
        expect(
          tester.widget<EditableText>(field).controller.text,
          '我有个问题。\n先看定义。',
        );
      } else {
        await tester.binding.handlePopRoute();
        await settle(tester);
      }
      expect(result.isCompleted, isTrue);
      expect(await result.future, discuss);
      expect(
        await tester.runAsync(() => scope!.chat.discussion.records()),
        isEmpty,
      );
      expect(
        await tester.runAsync(() => scope!.library.material.list()),
        isEmpty,
      );
      final saved = await tester.runAsync(() async {
        final asset = await scope!.testing.materials.fileForHash(
          contentHash(original),
        );
        return asset.exists();
      });
      expect(saved, isFalse);
      expect(tester.takeException(), isNull);
    });
  }
}
