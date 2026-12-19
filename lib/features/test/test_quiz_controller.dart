import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../domain/study/spelling_judge.dart';
import '../../domain/study/test_quiz.dart';
import '../../domain/study/test_records.dart';
import 'test_models.dart';

enum TestPhase { loading, error, question, feedback, finished }

/// 0.14 测试局状态机：一题一词，只判对错。
///
/// 关键约束：本控制器**不调用** ReviewCommitter，不写 review_log、
/// 不改 word_item 的 SM-2 字段，也不往错词本写任何东西。
/// 结果页的「加入错词重练」是用户显式动作，由结果页单独调用仓储。
class TestQuizController extends ChangeNotifier {
  TestQuizController({
    required WidgetRef ref,
    required this.bookId,
    required this.requestedQuestions,
  }) : _ref = ref;

  final WidgetRef _ref;
  final String bookId;
  final int requestedQuestions;

  TestPhase phase = TestPhase.loading;
  String? errorMessage;
  String? actionError;
  String bookName = '';

  List<TestQuestion> questions = const [];
  int index = 0;

  bool? feedbackCorrect;
  String feedbackChosen = '';

  /// 偏好里没有可用题型时给用户的提示。
  String? notice;

  DateTime? _startedAt;
  DateTime? _finishedAt;
  final List<TestAnswerDraft> _drafts = [];

  bool _persisted = false;
  bool _saved = false;
  bool _advancing = false;
  String? _saveError;

  TestQuestion? get current =>
      index >= 0 && index < questions.length ? questions[index] : null;

  int get total => questions.length;
  int get answered => _drafts.length;
  int get progressIndex => total == 0 ? 1 : (index + 1).clamp(1, total).toInt();
  bool get isLast => index + 1 >= total;
  bool get canAnswer => phase == TestPhase.question;
  bool get showingFeedback => phase == TestPhase.feedback;

  bool get isCorrect => feedbackCorrect == true;

  Future<void> load() async {
    phase = TestPhase.loading;
    errorMessage = null;
    actionError = null;
    notice = null;
    _drafts.clear();
    questions = const [];
    index = 0;
    feedbackCorrect = null;
    feedbackChosen = '';
    _persisted = false;
    _saved = false;
    _saveError = null;
    notifyListeners();

    try {
      final now = _ref.read(clockProvider).now();
      final preferences = await _ref
          .read(learningPreferencesRepositoryProvider)
          .load();
      final overview = await _ref
          .read(studyOverviewRepositoryProvider)
          .bookOverview(bookId, now: now);
      if (overview == null) {
        _fail('这本词书不存在或已被删除。');
        return;
      }
      bookName = overview.book.name;
      if (overview.stats.total < 2) {
        _fail('这本词书至少要有 2 个单词才能出选择题。');
        return;
      }

      // 多抽一些词做干扰项：题量 × 3 足够覆盖选项。
      final sample = await _ref
          .read(wordItemRepositoryProvider)
          .sampleForTest(bookId, limit: requestedQuestions * 3);
      if (sample.length < 2) {
        _fail('这本词书没有可出题的单词（需要有释义）。先补几条释义再来。');
        return;
      }
      final built = buildTestQuestions(
        words: sample,
        count: requestedQuestions,
        preferences: preferences,
      );
      if (built.isEmpty) {
        _fail('暂时凑不出题目，请检查题型开关或词书释义。');
        return;
      }
      if (built.length < requestedQuestions) {
        notice = '这本书可用的题只凑出 ${built.length} 道（选择 $requestedQuestions 道）。';
      }
      if (!preferences.spell &&
          !preferences.listenSpell &&
          !preferences.def2en &&
          !preferences.en2def) {
        notice = '题型开关几乎都关着，测试局只出保底选择题。';
      }
      questions = built;
      _startedAt = now;
      phase = TestPhase.question;
      notifyListeners();
    } on Object catch (error) {
      _fail('测试题生成失败：$error');
    }
  }

  void answerChoice(String option) {
    if (!canAnswer) return;
    final question = current;
    if (question == null || question.isSpelling) return;
    _record(question, correct: option == question.correctText, chosen: option);
  }

  void submitSpelling(String input) {
    if (!canAnswer) return;
    final question = current;
    if (question == null || !question.isSpelling) return;
    final trimmed = input.trim();
    if (normalizeSpelling(trimmed).isEmpty) {
      actionError = '还没输入，先写一下再提交。';
      notifyListeners();
      return;
    }
    final correct = judgeSpelling(
      expected: question.item.word,
      input: trimmed,
    ).correct;
    _record(question, correct: correct, chosen: trimmed);
  }

  void _record(
    TestQuestion question, {
    required bool correct,
    required String chosen,
  }) {
    _drafts.add(
      TestAnswerDraft(
        wordItemId: question.item.id,
        word: question.item.word,
        questionType: question.questionType,
        correct: correct,
        chosen: chosen,
        correctText: question.correctText,
        source: question.item.primaryDefinition?.source.dbValue,
      ),
    );
    feedbackCorrect = correct;
    feedbackChosen = chosen;
    actionError = null;
    phase = TestPhase.feedback;
    notifyListeners();
  }

  Future<void> advance() async {
    if (phase != TestPhase.feedback || _advancing) return;
    if (!isLast) {
      index++;
      feedbackCorrect = null;
      feedbackChosen = '';
      phase = TestPhase.question;
      notifyListeners();
      return;
    }
    _advancing = true;
    // 最后一题：先落测试历史，再交给页面跳结果页。
    if (_persisted) {
      phase = TestPhase.finished;
      _advancing = false;
      notifyListeners();
      return;
    }
    _persisted = true;
    final now = _ref.read(clockProvider).now();
    _finishedAt = now;
    try {
      await _ref
          .read(testRecordRepositoryProvider)
          .saveSession(
            bookId: bookId,
            bookName: bookName,
            startedAt: _startedAt ?? now,
            finishedAt: now,
            answers: List.unmodifiable(_drafts),
          );
      _saved = true;
      _ref.invalidate(testHistoryProvider);
    } on Object catch (error) {
      _saveError = '$error';
    }
    phase = TestPhase.finished;
    _advancing = false;
    notifyListeners();
  }

  TestResult buildResult() {
    final entries = <TestResultEntry>[];
    for (var i = 0; i < _drafts.length && i < questions.length; i++) {
      final draft = _drafts[i];
      entries.add(
        TestResultEntry(
          wordItemId: draft.wordItemId,
          word: draft.word,
          correctText: draft.correctText,
          chosen: draft.chosen,
          correct: draft.correct,
          kind: questions[i].kind,
          source: questions[i].item.primaryDefinition?.source,
        ),
      );
    }
    final now = _ref.read(clockProvider).now();
    return TestResult(
      bookId: bookId,
      bookName: bookName,
      entries: List.unmodifiable(entries),
      requestedQuestions: requestedQuestions,
      startedAt: _startedAt ?? now,
      finishedAt: _finishedAt ?? now,
      saved: _saved,
      saveError: _saveError,
    );
  }

  void _fail(String message) {
    errorMessage = message;
    phase = TestPhase.error;
    notifyListeners();
  }
}
