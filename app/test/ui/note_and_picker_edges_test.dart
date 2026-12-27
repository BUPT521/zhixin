// 题目存为笔记与选原题面板的边界分支：空题干日期兜底、无作答与草稿正文、
// 读写失败与无回执提示；题库读取失败、空题库提示、搜索无结果清除与缩略图预览。

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:forui/forui.dart' as forui;
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:zhixin/app_services.dart';
import 'package:zhixin/application/learning_service.dart';
import 'package:zhixin/application/material_service.dart';
import 'package:zhixin/domain/models/question.dart';
import 'package:zhixin/ui/design/theme.dart';
import 'package:zhixin/ui/design/zhixin_bottom_bar.dart';
import 'package:zhixin/ui/features/note_actions.dart';
import 'package:zhixin/ui/features/question_picker.dart';
import 'package:zhixin/ui/shared/image_preview.dart';

import '../support/app_settle.dart';
import 'workspace_support.dart';

class _EdgeLearning extends LearningService {
  _EdgeLearning(LearningService inner)
    : super(
        questions: inner.questions,
        attempts: inner.attempts,
        conversations: inner.conversations,
        memories: inner.memories,
        receipts: inner.receipts,
        tasks: inner.tasks,
        ai: inner.ai,
        context: inner.context,
        runtime: inner.runtime,
        transactions: inner.transactions,
      );

  bool failLoadQuestion = false;
  bool failListQuestions = false;
  bool returnEmptyQuestions = false;

  @override
  Future<QuestionView> loadQuestion(String id) async {
    if (failLoadQuestion) throw StateError('测试注入：读取题目失败');
    return super.loadQuestion(id);
  }

  @override
  Future<List<Question>> listQuestions({
    String? goalId,
    String? materialId,
    QuestionMastery? mastery,
    String? tagName,
    int? limit,
  }) async {
    if (failListQuestions) throw StateError('测试注入：读取题库失败');
    if (returnEmptyQuestions) return const [];
    return super.listQuestions(
      goalId: goalId,
      materialId: materialId,
      mastery: mastery,
      tagName: tagName,
      limit: limit,
    );
  }
}

class _EdgeMaterial extends MaterialService {
  _EdgeMaterial(MaterialService inner)
    : super(
        materials: inner.materials,
        transactions: inner.transactions,
        runtime: inner.runtime,
        receipts: inner.receipts,
        account: inner.account,
        assets: inner.assets,
      );

  bool failWriteNote = false;
  bool omitReceipt = false;

  @override
  Future<NoteWriteResult> writeNote({
    required String title,
    required String content,
    List<String> imageHashes = const [],
    String? goalId,
    String? originTable,
    String? originId,
    String? summary,
  }) async {
    if (failWriteNote) throw StateError('测试注入：写笔记失败');
    final result = await super.writeNote(
      title: title,
      content: content,
      imageHashes: imageHashes,
      goalId: goalId,
      originTable: originTable,
      originId: originId,
      summary: summary,
    );
    if (!omitReceipt) return result;
    return NoteWriteResult(
      materialId: result.materialId,
      title: result.title,
      created: result.created,
      receiptId: null,
    );
  }
}

void main() {
  registerWorkspaceTests();

  void replaceServices({
    required _EdgeLearning learning,
    required _EdgeMaterial material,
  }) {
    final current = scope!.services;
    scope!.testing.replaceServices(
      AppServices(
        chat: ChatServices(
          discussion: current.chat.discussion,
          learning: learning,
          context: current.chat.context,
        ),
        study: current.study,
        library: LibraryServices(
          material: material,
          search: current.library.search,
          searchIndexFactory: current.library.searchIndexFactory,
        ),
        memory: current.memory,
        settings: current.settings,
        data: current.data,
        account: current.account,
      ),
    );
  }

  test('纯图片题标题按日期兜底，无作答与仅图草稿正文各给准确说明', () {
    final dated = Question(
      id: 'q1',
      stem: '   \n\n  ',
      updatedAt: DateTime(2026, 12, 5),
    );
    expect(questionNoteTitle(dated), '题目笔记 2026-12-05');
    expect(questionNoteTitle(const Question(id: 'q2', stem: '')), '题目笔记');
    expect(questionNoteContent(dated, null), '题干\n（见附图）');
    const draft = Attempt(
      id: 'a1',
      questionId: 'q1',
      answerText: '  ',
      approach: '先画图',
      imageHashes: ['img-1'],
    );
    expect(
      questionNoteContent(dated, draft),
      '题干\n（见附图）\n\n我的作答（草稿）\n（见附图）\n先画图',
    );
    final judged = Attempt(
      id: 'a2',
      questionId: 'q1',
      answerText: '',
      isCorrect: true,
      submittedAt: DateTime(2026, 12, 5),
    );
    expect(questionNoteContent(dated, judged), isNot(contains('我的作答')));
    expect(questionNoteContent(dated, judged), contains('判定：'));
    final ungraded = draft.copyWith(submittedAt: DateTime(2026, 12, 5));
    expect(
      questionNoteContent(dated, ungraded),
      '题干\n（见附图）\n\n我的作答\n（见附图）\n先画图',
    );
  });

  testWidgets('存为笔记覆盖读取失败、写入失败、无回执提示与草稿优先', (tester) async {
    await openApp(tester);
    final learning = _EdgeLearning(scope!.chat.learning);
    final material = _EdgeMaterial(scope!.library.material);
    replaceServices(learning: learning, material: material);

    final questionId = (await tester.runAsync(() async {
      final id = await scope!.testing.questions.create(stem: '求二阶导数');
      final draft = await scope!.testing.attempts.ensureOpen(id);
      await scope!.testing.attempts.saveDraft(
        draft.id,
        draftText: '草稿答案 2x',
        approach: '求导两次',
      );
      return id;
    }))!;
    final context = tester.element(find.byType(ZhixinBottomBar));

    // 读取抛普通异常：说明读取没有完成，不写笔记。
    learning.failLoadQuestion = true;
    await openSaveQuestionAsNote(context, questionId);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('读取这道题没有完成'), findsOneWidget);
    await clearToasts(tester);

    // 写入失败：说明存为笔记没有完成，原题与材料不动。
    learning.failLoadQuestion = false;
    material.failWriteNote = true;
    unawaited(openSaveQuestionAsNote(context, questionId));
    await settleFrames(tester, scope, rounds: 10);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('存为笔记没有完成'), findsOneWidget);
    await clearToasts(tester);

    // 没有回执编号时只给短提示不显示撤销，正文优先取有内容的作答草稿。
    material
      ..failWriteNote = false
      ..omitReceipt = true;
    unawaited(openSaveQuestionAsNote(context, questionId));
    await settleFrames(tester, scope, rounds: 12);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('已存为笔记'), findsOneWidget);
    expect(
      find.descendant(of: find.byType(forui.FToast), matching: find.text('撤销')),
      findsNothing,
    );
    final saved = (await tester.runAsync(() async {
      final list = await scope!.testing.materials.list();
      return scope!.testing.materials.page(list.single.id, 1);
    }))!;
    expect(saved.content, contains('我的作答'));
    expect(saved.content, contains('草稿答案 2x'));
    await clearToasts(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选原题入口覆盖读取失败与空题库提示，搜索无结果可清除并预览题图', (tester) async {
    await openApp(tester, size: const Size(390, 1000));
    final learning = _EdgeLearning(scope!.chat.learning);
    final material = _EdgeMaterial(scope!.library.material);
    replaceServices(learning: learning, material: material);

    final context = tester.element(find.byType(ZhixinBottomBar));

    learning.failListQuestions = true;
    expect(await showQuestionPicker(context, proposalStem: '题干'), isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.textContaining('读取题库没有完成'), findsOneWidget);
    await clearToasts(tester);

    learning
      ..failListQuestions = false
      ..returnEmptyQuestions = true;
    expect(await showQuestionPicker(context, proposalStem: '题干'), isNull);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('还没有可选的题目，请先保存为新题'), findsOneWidget);
    await clearToasts(tester);

    // 写入一张真实小图，核对题图缩略图渲染与点按预览，以及无结果后“清除查询”。
    const hash = 'm-picker-thumb';
    await tester.runAsync(() async {
      final file = File(p.join(scope!.paths.imagesDir, hash));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(img.encodePng(img.Image(width: 12, height: 12)));
    });
    final navigator = tester.state<NavigatorState>(
      find.byType(Navigator).first,
    );
    navigator.push(
      MaterialPageRoute<void>(
        builder: (_) => forui.FTheme(
          data: zhixinForuiTheme,
          child: const Scaffold(
            body: QuestionPicker(
              questions: [
                Question(id: 'q-img', stem: '几何证明题', imageHashes: [hash]),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('question-picker-q-img')), findsOneWidget);

    await tester.enterText(
      find.descendant(
        of: find.byKey(const ValueKey('question-picker-search')),
        matching: find.byType(EditableText),
      ),
      '不存在的关键词' * 100,
    );
    await tester.pumpAndSettle();
    expect(find.text('没有找到匹配的题目'), findsOneWidget);

    await tester.tap(find.text('清除查询'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('question-picker-q-img')), findsOneWidget);

    await tester.tap(find.byType(ImageThumbnail));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
