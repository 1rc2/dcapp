import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/study/question_policy.dart';
import '../../domain/study/study_session.dart';
import 'quiz_models.dart';

enum QuizPhase { loading, error, question, feedback, finished }

/// 单局刷题状态机：加载队列 → 出题 → 只判定一次 → 反馈 → 下一题。
class QuizController extends ChangeNotifier {
  QuizController({
    required WidgetRef ref,
    required this.bookId,
    required this.mode,
  }) : _ref = ref;

  final WidgetRef _ref;
  final String bookId;
  final QuizMode mode;

  QuizPhase phase = QuizPhase.loading;
  String? errorMessage;
  String? actionError;
  String bookName = '';
  String? speechNotice;

  StudySession? session;
  List<String> options = const [];
  String? correctOption;
  String? chosenOption;
  int? quality;
  int? nextIntervalDays;
  StudyAnswer? lastAnswer;
  bool speechAvailable = false;

  List<WordItem> _pool = const [];
  final Set<String> _newIds = {};
  final Map<String, String> _chosenByItem = {};
  DateTime? _startedAt;
  DateTime? _shownAt;
  Timer? _autoNext;
  bool _disposed = false;

  /// 提交中：防止同一次作答被连点两次，重复写 review_log 与重复推进 SM-2。
  bool _submitting = false;

  /// 下一题的防抖：快速连点不能跳过题目。
  DateTime? _lastAdvanceAt;

  bool get canAnswer => phase == QuizPhase.question && !_submitting;

  StudyCard? get card => session?.current;
  int get answered => session?.answeredCount ?? 0;
  int get total => session?.total ?? 0;
  int get progressIndex => (answered + (phase == QuizPhase.feedback ? 0 : 1))
      .clamp(1, total == 0 ? 1 : total)
      .toInt();
  bool get isListening => card?.type == QuestionType.listening;

  String get questionLabel => switch (card?.type) {
    QuestionType.wordToDefinition => '看词选义',
    QuestionType.definitionToWord => '看义选词',
    QuestionType.listening => '听音选词',
    _ => '选择题',
  };

  String get questionText {
    final current = card;
    if (current == null) return '';
    return switch (current.type) {
      QuestionType.wordToDefinition => current.item.word,
      QuestionType.definitionToWord =>
        current.item.primaryDefinition?.text ?? '',
      QuestionType.listening => '听发音，选出正确的单词',
      _ => current.item.word,
    };
  }

  Future<void> load() async {
    phase = QuizPhase.loading;
    errorMessage = null;
    _notify();
    try {
      final now = _ref.read(clockProvider).now();
      final overview = await _ref
          .read(studyOverviewRepositoryProvider)
          .bookOverview(bookId, now: now);
      if (overview == null) {
        _fail('这本词书不存在或已被删除。');
        return;
      }
      bookName = overview.book.name;
      _startedAt = now;
      if (overview.book.state == BookState.removed) {
        _fail('这本词书已移出计划。重新加入后才能继续学，进度不会丢。');
        return;
      }
      if (overview.stats.total == 0) {
        _fail('这本词书还没有单词。先导入一些单词再来吧。');
        return;
      }

      final repository = _ref.read(wordItemRepositoryProvider);
      final List<WordItem> source;
      if (mode == QuizMode.wrong) {
        source = await repository.wrongWords(bookId, limit: 30);
        if (source.isEmpty) {
          _fail('今天没有错词需要重练。');
          return;
        }
        _pool = _withDefinitions(source);
      } else {
        final due = await repository.dueQueue(bookId, now: now, limit: 40);
        final newWords = overview.newRemaining == 0
            ? const <WordItem>[]
            : await repository.newQueue(bookId, limit: overview.newRemaining);
        for (final item in newWords) {
          _newIds.add(item.id);
        }
        final merged = <String, WordItem>{};
        for (final item in [...due, ...newWords]) {
          merged.putIfAbsent(item.id, () => item);
        }
        _pool = _withDefinitions(merged.values.toList(growable: false));
        if (sourceIsEmpty(due, newWords)) {
          _fail('今天没有要背的词了。要么明天的任务还没到，要么词书里的词都学完了。');
          return;
        }
      }

      if (_pool.length < 4) {
        if (overview.missingDefinitionWords > 0 && _pool.isEmpty) {
          _fail('这本词书里的词还没有释义，没法出题。先补齐释义再开始。');
        } else {
          _fail('这本词书只有 ${_pool.length} 个有释义的词，凑不出 4 个选项。至少需要 4 个词才能出选择题。');
        }
        return;
      }

      await _probeSpeech();
      final cards = _buildCards(now);
      if (cards.length < 4) {
        _fail('可用单词不足 4 个，凑不出 4 个选项。');
        return;
      }
      session = StudySession(cards);
      _prepareQuestion();
      phase = QuizPhase.question;
      _notify();
      _speakIfNeeded();
    } on Object catch (error) {
      _fail('题目生成失败：$error');
    }
  }

  bool sourceIsEmpty(List<WordItem> due, List<WordItem> newWords) =>
      due.isEmpty && newWords.isEmpty;

  List<WordItem> _withDefinitions(List<WordItem> items) => items
      .where((item) {
        final primary = item.primaryDefinition;
        return primary != null && primary.text.trim().isNotEmpty;
      })
      .toList(growable: false);

  Future<void> _probeSpeech() async {
    try {
      final capability = await _ref
          .read(speechServiceProvider)
          .probe()
          .timeout(const Duration(seconds: 2));
      speechAvailable = capability.available;
      if (!speechAvailable) {
        speechNotice = '这台设备没有可用的语音，听音题已换成了看词选义。';
      }
    } on Object {
      speechAvailable = false;
      speechNotice = '这台设备没有可用的语音，听音题已换成了看词选义。';
    }
  }

  List<StudyCard> _buildCards(DateTime now) {
    final byId = {for (final item in _pool) item.id: item};
    final due = <StudyCard>[];
    final newCards = <StudyCard>[];
    for (final item in _pool) {
      final isNew = _newIds.contains(item.id);
      (isNew ? newCards : due).add(
        StudyCard(
          item: item,
          type: QuestionType.wordToDefinition,
          isNew: isNew,
        ),
      );
    }
    final selected = <StudyCard>[];
    // 03 文档 P11：单局最多 40 题，超过建议分两次。
    final limit = mode == QuizMode.wrong ? 30 : 40;
    if (mode == QuizMode.wrong) {
      for (final item in _pool.take(limit)) {
        selected.add(
          StudyCard(
            item: item,
            type: QuestionType.wordToDefinition,
            isNew: false,
          ),
        );
      }
    } else {
      // 今日任务：新词配额优先，剩余名额给到期复习。
      // 旧实现是「复习先占满 40」，一旦积压到 40 个以上，新词永远排不进来，
      // 计划页的「今日新词 0/20」就永久停在 0。现在给新词预留最多一半名额，
      // 两类再交叉排列，避免「先连背 40 个旧词、最后才学新词」。
      final newTake = newCards
          .take(math.min(newCards.length, limit ~/ 2))
          .toList(growable: false);
      final dueTake = due
          .take(math.max(0, limit - newTake.length))
          .toList(growable: false);
      selected.addAll(_interleave(dueTake, newTake));
    }

    for (var index = 0; index < selected.length; index++) {
      final card = selected[index];
      final type = switch (index % 3) {
        1 => QuestionType.definitionToWord,
        2 =>
          speechAvailable
              ? QuestionType.listening
              : QuestionType.wordToDefinition,
        _ => QuestionType.wordToDefinition,
      };
      selected[index] = StudyCard(
        item: card.item,
        type: type,
        isNew: card.isNew,
      );
    }
    // 只保留 pool 中仍存在的词（防御性）
    selected.removeWhere((card) => !byId.containsKey(card.item.id));
    return selected;
  }

  /// 复习与新词交叉：每 2 个复习词插 1 个新词。
  /// 新词集中出现在末尾时，用户往往在疲劳期学新词，记忆效果最差。
  static List<StudyCard> _interleave(
    List<StudyCard> due,
    List<StudyCard> fresh,
  ) {
    if (fresh.isEmpty) return due;
    if (due.isEmpty) return fresh;
    final result = <StudyCard>[];
    var dueIndex = 0;
    var freshIndex = 0;
    while (dueIndex < due.length || freshIndex < fresh.length) {
      for (var i = 0; i < 2 && dueIndex < due.length; i++) {
        result.add(due[dueIndex++]);
      }
      if (freshIndex < fresh.length) {
        result.add(fresh[freshIndex++]);
      }
    }
    return result;
  }

  void _prepareQuestion() {
    final current = card;
    if (current == null) return;
    final correct = _answerText(current);
    final candidates = <String>{};
    for (final item in _pool) {
      if (item.id == current.item.id) continue;
      final text = switch (current.type) {
        QuestionType.definitionToWord || QuestionType.listening => item.word,
        _ => item.primaryDefinition?.text ?? '',
      };
      if (text.isNotEmpty && text != correct) candidates.add(text);
    }
    final list = candidates.toList(growable: true);
    list.shuffle(math.Random(current.item.id.hashCode));
    options = [correct, ...list.take(3)];
    options.shuffle(math.Random(current.type.index + current.item.id.hashCode));
    correctOption = correct;
    chosenOption = null;
    quality = null;
    nextIntervalDays = null;
    lastAnswer = null;
    actionError = null;
    _shownAt = _ref.read(clockProvider).now();
  }

  String _answerText(StudyCard current) => switch (current.type) {
    QuestionType.wordToDefinition => current.item.primaryDefinition?.text ?? '',
    _ => current.item.word,
  };

  Future<void> answer(String option) async {
    if (!canAnswer) return;
    final current = card;
    if (current == null) return;
    _submitting = true;
    _notify();
    final now = _ref.read(clockProvider).now();
    final elapsed = _shownAt == null
        ? Duration.zero
        : now.difference(_shownAt!);
    final correct = option == correctOption;
    try {
      final outcome = await _ref
          .read(reviewCommitServiceProvider)
          .commitAnswer(
            card: current,
            correct: correct,
            elapsed: elapsed,
            reviewedAt: now,
            isNew: current.isNew,
          );
      final answer = session!.submit(
        correct: correct,
        elapsed: elapsed,
        reviewedAt: now,
      );
      _chosenByItem[current.item.id] = option;
      chosenOption = option;
      quality = answer.quality;
      lastAnswer = answer;
      nextIntervalDays = outcome.state.intervalDays;
      phase = QuizPhase.feedback;
      _notify();
      if (correct) {
        _autoNext = Timer(const Duration(milliseconds: 800), advance);
      }
    } on Object catch (error) {
      actionError = '提交失败，请再试一次。$error';
      _notify();
    } finally {
      _submitting = false;
      _notify();
    }
  }

  void advance() {
    // 用注入的时钟，测试与线上同一套时间口径（便于固定时间回归）。
    final now = _ref.read(clockProvider).now();
    if (_lastAdvanceAt != null &&
        now.difference(_lastAdvanceAt!).inMilliseconds < 250) {
      return;
    }
    _lastAdvanceAt = now;
    _autoNext?.cancel();
    if (phase == QuizPhase.finished) return;
    final current = session;
    if (current == null) return;
    if (current.isFinished) {
      phase = QuizPhase.finished;
      _notify();
      return;
    }
    _prepareQuestion();
    phase = QuizPhase.question;
    _notify();
    _speakIfNeeded();
  }

  void _speakIfNeeded() {
    final current = card;
    if (current == null ||
        current.type != QuestionType.listening ||
        !speechAvailable) {
      return;
    }
    unawaited(_ref.read(speechServiceProvider).speak(current.item.word));
  }

  Future<void> replay() async {
    final current = card;
    if (current == null) return;
    await _ref.read(speechServiceProvider).speak(current.item.word);
  }

  QuizResult buildResult() {
    final answers = session?.answers ?? const <StudyAnswer>[];
    final wrong = <QuizWrongEntry>[];
    for (final answer in answers.where((answer) => !answer.correct)) {
      wrong.add(
        QuizWrongEntry(
          word: answer.card.item.word,
          correctText: answer.card.item.primaryDefinition?.text ?? '',
          chosen: _chosenByItem[answer.card.item.id] ?? '（未记录）',
          source: answer.card.item.primaryDefinition?.source,
        ),
      );
    }
    final now = _ref.read(clockProvider).now();
    return QuizResult(
      bookId: bookId,
      bookName: bookName,
      answers: answers,
      wrongEntries: wrong,
      startedAt: _startedAt ?? now,
      finishedAt: now,
    );
  }

  void _fail(String message) {
    errorMessage = message;
    phase = QuizPhase.error;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _autoNext?.cancel();
    super.dispose();
  }
}
