import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:image_picker/image_picker.dart' show ImageSource, XFile;
import 'package:zhixin/data/cloud/server_client.dart';
import 'package:zhixin/domain/models/buddy_protocol.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/features/learning_page.dart';

import '../support/fake_server.dart';
import '../support/ui_harness.dart' show waitFor;
import 'image_input_support.dart';
import 'learning_quiz_support.dart';
import 'workspace_support.dart';

void main() {
  registerWorkspaceTests();

  testWidgets('展开作答后照片在文字框之前，长短内容均能自动保存与重开', (tester) async {
    await openApp(tester);
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '选择结果并说明理由'),
    ))!;
    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(find.text('添加作答'), findsOneWidget);
    expect(find.text('我的草稿'), findsNothing);
    expect(find.byKey(const ValueKey('learning-notes-toggle')), findsNothing);
    expect(draftText(), findsNothing);
    await expandAnswer(tester);
    expect(find.text('收起作答'), findsOneWidget);
    expect(find.text('写下答案或解题过程'), findsOneWidget);
    final photos = find.byKey(const ValueKey('learning-draft-photos'));
    for (final label in ['拍照', '相册']) {
      expect(
        find.descendant(of: photos, matching: find.text(label)).hitTestable(),
        findsOneWidget,
      );
    }
    final answer = find.byKey(const ValueKey('learning-answer-draft'));
    expect(
      tester.getBottomRight(photos).dy,
      lessThan(tester.getTopLeft(answer).dy),
    );
    final shortHeight = tester.getSize(answer).height;
    await tester.enterText(draftField(), 'B');
    await tester.pump();
    expect(find.text('保存中…'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    expect(find.text('已自动保存'), findsOneWidget);
    final draft = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(draft.answerText, 'B');
    expect(draft.submitted, isFalse);
    final long = List.generate(15, (n) => '第 $n 步，代入验证').join('\n');
    await tester.enterText(draftField(), long);
    await tester.pump();
    expect(tester.getSize(answer).height, greaterThan(shortHeight));
    expect(find.byKey(const ValueKey('learning-solution-draft')), findsNothing);
    await tester.pump(const Duration(milliseconds: 700));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('zhixin-header-back')));
    await settle(tester);
    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(tester.widget<EditableText>(draftText()).controller.text, long);
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
    expect(draftText(), findsNothing);
    await expandAnswer(tester);
    expect(tester.widget<EditableText>(draftText()).controller.text, long);
    expect(tester.takeException(), isNull);
  });

  testWidgets('纸上作答拍照后可预览，旋转屏幕后只提交照片也能手动订正', (tester) async {
    await openApp(tester);
    final photo = File('${directory.path}/paper.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 24, height: 32)));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '将证明过程写在纸上'),
    ))!;
    final sources = <ImageSource>[];
    await pushLearning(
      tester,
      LearningPage(
        questionId: id,
        answerImagePicker: (_, source) async {
          sources.add(source);
          return XFile(photo.path);
        },
      ),
    );
    await expandAnswer(tester);
    await tester.tap(find.byKey(const ValueKey('learning-draft-take-photo')));
    final draftImage = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitForFinder(tester, draftImage);
    await settle(tester);
    expect(sources, [ImageSource.camera]);
    expect(
      tester.getBottomRight(draftImage).dy,
      lessThan(tester.getTopLeft(draftField()).dy),
    );
    await tester.tap(draftImage);
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsNothing);
    tester.view.physicalSize = const Size(844, 390);
    await settle(tester);
    expect(draftImage, findsOneWidget);
    tester.view.physicalSize = const Size(390, 844);
    await settle(tester);
    expect(draftImage, findsOneWidget);
    expect(tester.widget<EditableText>(draftText()).controller.text, isEmpty);
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(
      find.byKey(const ValueKey('learning-answer-image-0')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('learning-answer-line-1')), findsNothing);
    final confirm = find.byKey(const ValueKey('learning-confirm-button'));
    expect(
      find.descendant(of: confirm, matching: find.text('按未判定记录')),
      findsOneWidget,
    );
    await tapVisible(tester, find.text('做对了'));
    expect(
      find.descendant(of: confirm, matching: find.text('按正确记录')),
      findsOneWidget,
    );
    await tester.tap(confirm);
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final saved = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(saved.answerText, isEmpty);
    expect(saved.imageHashes, hasLength(1));
    expect(saved.isCorrect, isTrue);
    expect(saved.submitted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('草稿拍照加入作答图片，缩略图随草稿保存、可移除，提交后写进作答', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final first = File('${directory.path}/answer-1.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    final second = File('${directory.path}/answer-2.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 9, height: 9)));
    var picks = 0;
    final questionId = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '拍照写答案'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: questionId,
        answerImagePicker: (context, source) async {
          final file = picks++ == 0 ? first : second;
          return XFile(file.path);
        },
      ),
    );

    await expandAnswer(tester);
    expect(find.text('拍照'), findsOneWidget);
    expect(find.text('相册'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('learning-draft-take-photo')));
    await waitForFinder(tester, find.text('已自动保存'));
    await settle(tester);

    var attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.imageHashes, hasLength(1), reason: '图片随草稿一起保存');
    expect(
      find.byKey(const ValueKey('learning-draft-image-0')),
      findsOneWidget,
    );
    expect(find.text('已自动保存'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('learning-draft-pick-gallery')));
    final secondImage = find.byKey(const ValueKey('learning-draft-image-1'));
    await waitForFinder(tester, secondImage);
    await waitForFinder(tester, find.text('已自动保存'));
    await settle(tester);
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.imageHashes, hasLength(2));
    expect(secondImage, findsOneWidget);

    // 草稿里可以单独移除一张，剩余图片随草稿保存。
    await tester.tap(
      find.byKey(const ValueKey('learning-draft-image-remove-0')),
    );
    await settle(tester);
    attempt = (await tester.runAsync(
      () => scope!.chat.learning.loadQuestion(questionId),
    ))!.openAttempt!;
    expect(attempt.imageHashes, hasLength(1));
    expect(find.byKey(const ValueKey('learning-draft-image-1')), findsNothing);

    // 提交时把图片写进作答；撤销回到提交前，草稿里的图片还在。
    await tester.enterText(draftField(), '画在纸上再拍下来');
    await tester.pump();
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('learning-confirm-button')));
    await waitForFinder(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);

    final submitted = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attempt.id),
    ))!;
    expect(submitted.submitted, isTrue);
    expect(submitted.imageHashes, attempt.imageHashes);

    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    final undone = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attempt.id),
    ))!;
    expect(undone.submitted, isFalse);
    expect(undone.imageHashes, attempt.imageHashes, reason: '撤销只回退提交，草稿图片保留');
    expect(tester.takeException(), isNull);
  });

  Finder enabledWrong() => find
      .byWidgetPredicate(
        (widget) =>
            widget is forui.FButton &&
            widget.key == const ValueKey('learning-verdict-wrong') &&
            widget.onPress != null,
        description: '可以点击“做错了”',
      )
      .hitTestable();

  testWidgets('识别时收起图文作答，仍可跳过识别，迟到的内容不改写作答', (tester) async {
    await openApp(tester);
    final ocr = Completer<String>();
    useImageReader(ocr.future);
    final path = File('${directory.path}/pending-answer.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 14, height: 23)));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '核对作答图片'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: id,
        answerImagePicker: (_, _) async => XFile(path.path),
      ),
    );
    await expandAnswer(tester);
    await tester.enterText(draftField(), '自己写的最后一步');
    await tester.tap(find.byKey(const ValueKey('learning-draft-pick-gallery')));
    await waitFor(tester, find.text('正在识别…'));
    await tapVisible(tester, find.text('收起作答'));
    expect(draftText(), findsNothing);
    expect(find.text('展开作答'), findsOneWidget);
    expect(find.text('正在识别…'), findsOneWidget);
    expect(find.text('已自动保存'), findsNothing);
    expect(enabledWrong(), findsNothing);
    await preview(tester, 'collapsed-answer-reading');
    await tester.tap(find.text('跳过'));
    await waitFor(tester, enabledWrong());
    expect(find.text('正在识别…'), findsNothing);
    expect(find.text('已自动保存'), findsOneWidget);
    await tester.tap(enabledWrong());
    await waitFor(tester, find.byKey(const ValueKey('learning-receipt')));
    ocr.complete('不应写入这行');
    await settle(tester);
    final saved = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(saved.answerText, '自己写的最后一步');
    expect(saved.imageHashes, hasLength(1));
    expect(saved.submitted, isTrue);
    expect(saved.isCorrect, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图文作答收起后仍可直接判错，撤销后内容完整且模型没有收到照片', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    final ai = QuizTestAi((context, call) => const BuddyReply(text: '不应请求批改'));
    await openApp(
      tester,
      ai: ai,
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final photo = File('${directory.path}/self-rated.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 11)));
    final id = (await tester.runAsync(
      () => scope!.chat.learning.capture(stem: '核对自己写的证明'),
    ))!;
    await pushLearning(
      tester,
      LearningPage(
        questionId: id,
        answerImagePicker: (_, _) async => XFile(photo.path),
      ),
    );
    await expandAnswer(tester);
    await tester.tap(find.byKey(const ValueKey('learning-draft-pick-gallery')));
    final image = find.byKey(const ValueKey('learning-draft-image-0'));
    await waitFor(tester, image);
    await settle(tester);
    await tester.enterText(draftField(), '最后一步漏了负号');
    await tester.pump();
    await tapVisible(
      tester,
      find.byKey(const ValueKey('learning-answer-toggle')),
    );
    expect(draftText(), findsNothing);
    await waitFor(tester, find.text('请 AI 批改'));
    expect(find.text('请 AI 批改'), findsOneWidget);
    // 缩略图可见不代表保存与识别已结束。按用户能点的实际时机核对。
    final wrong = enabledWrong();
    await waitFor(tester, wrong);
    await tester.tap(wrong);
    await waitFor(tester, find.byKey(const ValueKey('learning-receipt')));
    await settle(tester);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(id),
    ))!.single;
    expect(attempt.submitted, isTrue);
    expect(attempt.isCorrect, isFalse);
    expect(attempt.answerText, '最后一步漏了负号');
    expect(attempt.imageHashes, hasLength(1));
    expect(attempt.modelResult, isNull);
    expect(ai.contexts, isEmpty);
    expect(ai.sentImages, isEmpty);
    await tester.tap(find.byKey(const ValueKey('learning-receipt-undo')));
    await waitFor(tester, find.byKey(const ValueKey('learning-answer-toggle')));
    await settle(tester);
    if (draftText().evaluate().isEmpty) await expandAnswer(tester);
    expect(
      tester.widget<EditableText>(draftText()).controller.text,
      attempt.answerText,
    );
    expect(image, findsOneWidget);
    final restored = (await tester.runAsync(
      () => scope!.testing.attempts.byId(attempt.id),
    ))!;
    expect(restored.submitted, isFalse);
    expect(restored.imageHashes, attempt.imageHashes);
    expect(ai.contexts, isEmpty);
  });

  testWidgets('历次作答显示作答图片缩略图，点按打开预览', (tester) async {
    await openApp(tester, size: const Size(390, 1400));
    final photo = File('${directory.path}/history.jpg')
      ..writeAsBytesSync(img.encodeJpg(img.Image(width: 8, height: 8)));
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      final id = await learning.capture(stem: '上一次作答也有图');
      final hashes = await learning.storeAnswerImages([photo.path]);
      final attempt = await learning.openAttempt(id);
      await learning.submit(
        attemptId: attempt.id,
        answerText: '上一次的答案',
        approach: '上一次先做变量替换',
        imageHashes: hashes,
        isCorrect: false,
      );
      await learning.openAttempt(id);
      return id;
    }))!;
    await pushLearning(tester, LearningPage(questionId: questionId));

    await expandAnswer(tester);
    await tester.enterText(draftField(), '这一次的答案');
    await tester.pump();
    await reviewAnswer(tester);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);

    await tapVisible(tester, find.text('历次作答'));
    expect(
      find.textContaining('上一次先做变量替换', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('思路'), findsNothing);
    final thumbnail = find.byKey(const ValueKey('learning-answer-image-0'));
    expect(thumbnail, findsOneWidget);
    await tester.tap(thumbnail);
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await settle(tester);
    expect(find.byType(InteractiveViewer), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('提示与批改完整发送两张题图和四张作答图', (tester) async {
    final ai = QuizTestAi((context, call) {
      if (context.mode == BuddyMode.grade) {
        return BuddyReply(
          text: '看到了题图和作答图片。',
          gradeResult: GradeAttemptDraft(
            attemptId: context.attempt!.id,
            modelResult: AttemptModelResult.correct,
          ),
        );
      }
      return const BuddyReply(text: '提示正文');
    });
    FlutterSecureStorage.setMockInitialValues({});
    final server = FakeServer();
    await openApp(
      tester,
      ai: ai,
      size: const Size(390, 1400),
      serverClientFactory: (base) =>
          ServerClient(baseUrl: base, httpClient: server.client),
    );
    await loginForModel(tester);
    final questionId = (await tester.runAsync(() async {
      final learning = scope!.chat.learning;
      String photo(int size) {
        final file = File('${directory.path}/image-$size.jpg')
          ..writeAsBytesSync(
            img.encodeJpg(img.Image(width: size, height: size)),
          );
        return file.path;
      }

      final id = await learning.capture(
        stem: '带图作答的题',
        imagePaths: [photo(8), photo(9)],
      );
      final attempt = await learning.openAttempt(id);
      final hashes = await learning.storeAnswerImages([
        photo(10),
        photo(11),
        photo(12),
        photo(13),
      ]);
      await learning.saveDraft(
        attemptId: attempt.id,
        draftText: '这一步写在纸上',
        imageHashes: hashes,
      );
      return id;
    }))!;

    await pushLearning(tester, LearningPage(questionId: questionId));
    expect(ai.contexts, isEmpty);
    await tester.tap(find.byKey(const ValueKey('learning-hint-button')));
    await waitForFinder(
      tester,
      find.textContaining('提示正文', findRichText: true),
    );
    await settle(tester);
    expect(ai.contexts.map((c) => c.mode), [BuddyMode.hint]);
    await reviewAnswer(tester, withModel: true);
    await waitForFinder(
      tester,
      find.byKey(const ValueKey('learning-confirm-button')),
    );
    await settle(tester);
    expect(ai.contexts.map((c) => c.mode), [BuddyMode.hint, BuddyMode.grade]);
    final attempt = (await tester.runAsync(
      () => scope!.testing.attempts.forQuestion(questionId),
    ))!.single;
    expect(attempt.usedHint, isTrue);
    expect(attempt.modelResult, AttemptModelResult.correct);
    expect(attempt.submitted, isFalse);
    expect(ai.sentImages, hasLength(2));
    expect(ai.sentImages[0], hasLength(6), reason: '题图与作答图片一起发送');
    expect(ai.sentImages[1], hasLength(6));
    expect(tester.takeException(), isNull);
  });
}
