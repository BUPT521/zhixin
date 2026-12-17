import 'dart:async';

import 'package:forui/forui.dart' as forui;
import 'package:material_ui/material_ui.dart';

import '../../app_scope.dart';
import '../../application/user_failure.dart';
import '../../domain/models/question.dart' show QuestionMastery;
import '../design/theme.dart';
import '../shared/workspace_widgets.dart';
import '../design/zhixin_header.dart';
import '../design/zhixin_toast.dart';

class StudyStatsPage extends StatefulWidget {
  const StudyStatsPage({super.key});

  @override
  State<StudyStatsPage> createState() => _StudyStatsPageState();
}

class _StudyStatsPageState extends State<StudyStatsPage> {
  final TextEditingController _minutes = TextEditingController();
  bool _started = false;
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _undoReceiptId;
  int _todaySeconds = 0;
  int _focusSeconds = 0;
  int _activeSeconds = 0;
  int _manualSeconds = 0;
  int _weekSeconds = 0;
  Map<QuestionMastery, int> _mastery = const {};
  int _answeredToday = 0;
  int _correctToday = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    unawaited(_load());
  }

  @override
  void dispose() {
    _minutes.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final scope = AppScope.of(context);
    try {
      final now = scope.clock();
      final today = await scope.study.studyLogs.summaryForDay(now);
      final activity = await scope.chat.context.loadActivity();
      final questions = await scope.chat.learning.listQuestions();
      final learning = scope.chat.learning;
      final range = learning.runtime.policy.attributionDayRange(now);
      final attempts = await learning.attempts.submittedBetween(
        range.start,
        range.endExclusive,
      );
      final counts = <QuestionMastery, int>{};
      for (final question in questions) {
        counts[question.mastery] = (counts[question.mastery] ?? 0) + 1;
      }
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = null;
        _todaySeconds = today.totalSeconds;
        _focusSeconds = today.focusSeconds;
        _activeSeconds = today.activeSeconds;
        _manualSeconds = today.manualSeconds;
        _weekSeconds = activity.weekStudySeconds;
        _mastery = counts;
        _answeredToday = attempts.length;
        _correctToday = attempts.where((it) => it.isCorrect == true).length;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '统计暂时读不出来，可以再试一次';
      });
    }
  }

  Future<void> _submit() async {
    final minutes = int.tryParse(_minutes.text.trim());
    if (minutes == null || minutes < 1) {
      showToast(context, '补录时长写 1 到 720 的整数分钟');
      return;
    }
    if (minutes > 720) {
      showToast(context, '一次最多 12 小时，更长的时间请分成几笔');
      return;
    }
    final scope = AppScope.of(context);
    setState(() => _saving = true);
    try {
      final now = scope.clock();
      final result = await scope.study.studyLogs.addManualLog(
        startedAt: now.subtract(Duration(minutes: minutes)),
        durationMinutes: minutes,
        note: '手动补录',
      );
      if (!mounted) return;
      setState(() {
        _saving = false;
        _undoReceiptId = result.receiptId;
        _minutes.clear();
      });
      showToast(context, '已补录 $minutes 分钟');
      await _load();
    } on UserFailure catch (failure) {
      if (!mounted) return;
      setState(() => _saving = false);
      showToast(context, failure.message);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      showToast(context, '补录没有写进本机，可以再试一次');
    }
  }

  Future<void> _undo() async {
    final receiptId = _undoReceiptId;
    if (receiptId == null) return;
    final scope = AppScope.of(context);
    try {
      await scope.data.undo.undoReceipt(receiptId);
      if (!mounted) return;
      setState(() => _undoReceiptId = null);
      showToast(context, '已撤销这笔补录');
      await _load();
    } catch (_) {
      if (!mounted) return;
      showToast(context, '撤销没有完成，可以再试一次');
    }
  }

  static String _duration(int seconds) {
    if (seconds <= 0) return '还没有记录';
    final minutes = (seconds / 60).ceil();
    if (minutes < 60) return '$minutes 分钟';
    final hours = minutes ~/ 60;
    final rest = minutes % 60;
    return rest == 0 ? '$hours 小时' : '$hours 小时 $rest 分钟';
  }

  @override
  Widget build(BuildContext context) {
    final theme = context.zhixin;
    return DetailScaffold(
      header: const ZhixinHeader(title: Text('学习统计'), showBack: true),
      child: ListView(
        padding: theme.space.scrollInsets(context, top: theme.space.xl),
        children: [
          if (_loading)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: PageLoading(),
            ),
          if (!_loading && _error != null) ...[
            SectionHeading(title: '学习统计', subtitle: _error!, first: true),
            GroupCard(
              children: [
                GroupRow(title: '重新读取', onPress: () => unawaited(_load())),
              ],
            ),
          ],
          if (!_loading && _error == null) ...[
            const SectionHeading(title: '累计时长', first: true),
            GroupCard(
              children: [
                GroupRow(
                  title: '今日累计',
                  trailingText: _duration(_todaySeconds),
                  onPress: null,
                  chevron: false,
                ),
                GroupRow(
                  title: '本周累计',
                  trailingText: _duration(_weekSeconds),
                  onPress: null,
                  chevron: false,
                ),
              ],
            ),
            const SectionHeading(title: '今日分模式'),
            GroupCard(
              children: [
                GroupRow(
                  title: '专注计时',
                  trailingText: _duration(_focusSeconds),
                  onPress: null,
                  chevron: false,
                ),
                GroupRow(
                  title: '活跃学习',
                  trailingText: _duration(_activeSeconds),
                  onPress: null,
                  chevron: false,
                ),
                GroupRow(
                  title: '手动补录',
                  trailingText: _duration(_manualSeconds),
                  onPress: null,
                  chevron: false,
                ),
              ],
            ),
            const SectionHeading(title: '今日做题'),
            GroupCard(
              children: [
                GroupRow(
                  title: '已提交',
                  trailingText: _answeredToday == 0
                      ? '还没有提交'
                      : '$_answeredToday 道',
                  onPress: null,
                  chevron: false,
                ),
                GroupRow(
                  title: '正确率',
                  trailingText: _answeredToday == 0
                      ? '还没有提交'
                      : '${(_correctToday * 100 / _answeredToday).round()}%',
                  onPress: null,
                  chevron: false,
                ),
              ],
            ),
            const SectionHeading(title: '题目掌握度'),
            GroupCard(
              children: [
                for (final entry in const [
                  (QuestionMastery.unmastered, '未掌握'),
                  (QuestionMastery.vague, '模糊'),
                  (QuestionMastery.basic, '基本掌握'),
                  (QuestionMastery.mastered, '已掌握'),
                ])
                  GroupRow(
                    title: entry.$2,
                    trailingText: '${_mastery[entry.$1] ?? 0} 道',
                    onPress: null,
                    chevron: false,
                  ),
              ],
            ),
            const SectionHeading(
              title: '手动补录',
              subtitle: '离线纸质学习结束后记一笔，时长按每日截止小时计入归属日。',
            ),
            forui.FCard(
              child: Padding(
                padding: EdgeInsets.all(theme.space.lg),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    forui.FTextField(
                      control: .managed(controller: _minutes),
                      enabled: !_saving,
                      keyboardType: TextInputType.number,
                      label: const Text('时长（分钟）'),
                      description: const Text('每次 1 至 720 的整数分钟；补录会生成可撤销回执。'),
                    ),
                    SizedBox(height: theme.space.sm),
                    forui.FButton(
                      onPress: _saving ? null : () => unawaited(_submit()),
                      child: Text(_saving ? '正在补录…' : '补录'),
                    ),
                    if (_undoReceiptId != null) ...[
                      SizedBox(height: theme.space.md),
                      forui.FButton(
                        variant: forui.FButtonVariant.outline,
                        onPress: () => unawaited(_undo()),
                        child: const Text('撤销这笔补录'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SizedBox(height: theme.space.xl),
          ],
        ],
      ),
    );
  }
}
