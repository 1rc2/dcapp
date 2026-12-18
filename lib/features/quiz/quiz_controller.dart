import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../core/study_day.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/srs/sm2.dart';
import '../../domain/study/question_policy.dart';
import '../../domain/study/repetition_session.dart';
import '../../domain/study/spelling_judge.dart';
import '../../domain/study/study_session.dart';
import '../../platform/tts/speech_service.dart';
import 'quiz_models.dart';

enum QuizPhase { loading, error, question, feedback, finished }

/// 单局刷题状态机：加载队列 → 出题 → 只判定一次 → 反馈（三档自评）→ 下一题。
///
/// 0.6 起 q 只由用户的三档选择决定（10 文档 §2）：
///   * 答错 → 自动「忘记」q=2，不出现档位按钮；
///   * 答对 → 预选【认识】/【模糊】（只看作答时长），用户可改选一次；
///   * 同一词多次出现取最差档，结算时只写一次调度。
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

  /// 本局题量被 400 题硬上限截断时的提示（AC-832）。
  String? truncationNotice;

  LearningPreferences preferences = LearningPreferences.defaults;
  RepetitionSession? session;
  List<String> options = const [];
  String? correctOption;
  String? chosenOption;

  /// 判断题选了「配对 / 不配对」，反馈时用来标红。
  bool? judgeChosen;

  /// 当前反馈里的自评档位（答对时由预选+用户改选决定；答错固定忘记）。
  AnswerRating? selectedRating;

  /// 用户已经改选过一次：AC-2307 只记第一次，之后锁定。
  bool ratingLocked = false;

  /// 最近一次真正提交的判定质量；中途出现（不结算）时为 null。
  int? quality;

  /// 结算后的下次复习间隔；中途出现不显示（AC-827）。
  int? nextIntervalDays;
  StudyAnswer? lastAnswer;

  /// 刚提交的这一次是否就是该词的结算（用于反馈文案）。
  bool settledThisAnswer = false;

  bool speechAvailable = false;

  List<WordItem> _pool = const [];
  List<WordItem> _newItems = const [];
  List<WordItem> _dueItems = const [];

  /// 本局可用复习名额。
  int _dueBudget = 0;
  int _deferredWords = 0;

  /// 一局的答案流水（按答题次数；结算时才写 review_log）。
  final List<StudyAnswer> _answers = [];

  /// 每个词在本局里累计用时（结算时写一次 duration_ms）。
  final Map<String, Duration> _elapsedByItem = {};

  /// 答错时用户选了什么：同一个词只留第一次，错词清单按词去重（AC-1001）。
  final Map<String, String> _chosenByItem = {};

  /// 本局用过拼写提示的词（结算时 used_hint 写一次）。
  final Set<String> _hintUsedItems = {};

  String _sessionId = '';
  DateTime? _startedAt;
  DateTime? _shownAt;
  bool _disposed = false;

  /// 提交中：防止同一次作答被连点两次。
  bool _submitting = false;

  /// 结算失败的待提交参数：保留下来重试，避免这次调度白丢。
  _CommitPayload? _failedCommit;

  bool get hasFailedCommit => _failedCommit != null;

  /// 下一题的防抖：快速连点不能跳过题目。
  DateTime? _lastAdvanceAt;

  // ---- 答对后待提交的作答（等用户选档位再落库） ----
  StudyCard? _pendingCard;
  bool _pendingCorrect = false;
  String _pendingChosen = '';
  Duration _pendingElapsed = Duration.zero;
  DateTime? _pendingReviewedAt;
  bool _pendingUsedHint = false;
  bool _pendingSettles = false;

  bool get canAnswer => phase == QuizPhase.question && !_submitting;

  StudyCard? get card => session?.current;

  /// 反馈阶段继续用「已作答的那张卡」渲染题面（0.4.3 修复）。
  StudyCard? get displayCard =>
      phase == QuizPhase.feedback ? (lastAnswer?.card ?? _pendingCard ?? card) : card;

  /// 进度按「题」：已提交题数 + 当前正在作答/反馈的这一题。
  int get answered => session?.answeredQuestions ?? 0;
  int get total => session?.totalQuestions ?? 0;
  int get totalWords => session?.totalWords ?? 0;
  int get settledWords => session?.settledWords ?? 0;
  int get progressIndex {
    final inFlight = (_pendingCard != null || phase == QuizPhase.question) ? 1 : 0;
    return (answered + inFlight).clamp(1, total == 0 ? 1 : total).toInt();
  }

  /// 题量 ≥ 20 时才显示 `x/y 词` 副信息，小局不挤（AC-828）。
  bool get showWordProgress => total >= 20;

  bool get isListenChoice => displayCard?.type == QuestionType.listenToDefinition;

  /// 所有需要输入拼写的题型（单词拼写 / 听音拼写）。
  bool get isSpelling =>
      displayCard?.type == QuestionType.spelling ||
      displayCard?.type == QuestionType.listenSpelling;

  bool get isAudioSpelling =>
      displayCard?.type == QuestionType.listenSpelling;

  bool get isJudge => displayCard?.type == QuestionType.judge;

  /// 拼写题是否展示了提示（展示即算用过，那次最高按模糊计）。
  bool get spellingHintShown => preferences.spellHint && isSpelling;

  /// 答对后是否显示三档按钮（答错只显示「继续」）。
  bool get showRatingChoices =>
      phase == QuizPhase.feedback && _pendingCard != null && _pendingCorrect;

  /// 用了拼写提示的那次「认识」置灰，最高只能记「模糊」（10 §2.1）。
  bool get knownRatingDisabled => _pendingCard != null && _pendingUsedHint;

  /// 反馈是否是「结算那次」：决定要不要显示「下次 X 天后」。
  bool get willSettle =>
      _pendingCard != null ? _pendingSettles : settledThisAnswer;

  /// 结算那次的间隔预览（用户改选档位会即时变化）。
  int? get intervalPreview {
    if (_pendingCard == null) return nextIntervalDays;
    if (!_pendingSettles) return null;
    final rating = selectedRating;
    if (rating == null) return null;
    final state = const Sm2Scheduler().review(
      state: _pendingCard!.item.scheduling,
      quality: rating.quality,
      reviewedAt: _pendingReviewedAt ?? DateTime.now(),
    );
    return state.intervalDays;
  }

  String get questionLabel => switch (displayCard?.type) {
    QuestionType.wordToDefinition => '看词选义',
    QuestionType.definitionToWord => '看义选词',
    QuestionType.listenToDefinition => '听音选义',
    QuestionType.spelling => '拼写',
    QuestionType.listenSpelling => '听音拼写',
    QuestionType.judge => '判断配对',
    QuestionType.listening => '听音选词',
    _ => '选择题',
  };

  String get questionText {
    final current = displayCard;
    if (current == null) return '';
    return switch (current.type) {
      QuestionType.wordToDefinition => current.item.word,
      QuestionType.definitionToWord ||
      QuestionType.spelling => current.item.primaryDefinition?.text ?? '',
      QuestionType.listenToDefinition ||
      QuestionType.listenSpelling ||
      QuestionType.listening => '听发音，选出正确的释义',
      QuestionType.judge => current.item.word,
      _ => current.item.word,
    };
  }

  Future<void> load() async {
    phase = QuizPhase.loading;
    errorMessage = null;
    _notify();
    try {
      final now = _ref.read(clockProvider).now();
      preferences = await _ref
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
      _startedAt = now;
      _sessionId = _ref.read(idGeneratorProvider).next();
      if (overview.book.state == BookState.removed) {
        _fail('这本词书已移出计划。重新加入后才能继续学，进度不会丢。');
        return;
      }
      if (overview.stats.total == 0) {
        _fail('这本词书还没有单词。先导入一些单词再来吧。');
        return;
      }

      final repository = _ref.read(wordItemRepositoryProvider);
      if (mode == QuizMode.wrong) {
        final source = await repository.wrongWords(bookId, limit: 30);
        if (source.isEmpty) {
          _fail('今天没有错词需要重练。');
          return;
        }
        _dueItems = _uniqueWords(_withDefinitions(source));
        _newItems = const [];
      } else {
        // 每日复习上限：到量后当天不再推复习，剩下的名额才给新词。
        final reviewBudget = math.max(
          0,
          overview.book.dailyReviewLimit - overview.reviewedToday,
        );
        _dueBudget = reviewBudget;
        // 「今天只复习」：只影响今日新词配额，次日自动恢复（10 §6.1）。
        final todayOverride = preferences.activeNewOverride(studyDayKey(now));
        final newQuota = todayOverride ?? overview.newRemaining;
        final due = _dueBudget == 0
            ? const <WordItem>[]
            : await repository.dueQueue(
                bookId,
                now: now,
                limit: _dueBudget,
              );
        final newWords = newQuota <= 0
            ? const <WordItem>[]
            : await repository.newQueue(bookId, limit: newQuota);
        _dueItems = _uniqueWords(_withDefinitions(due));
        _newItems = _uniqueWords(_withDefinitions(newWords));
        if (_dueItems.isEmpty && _newItems.isEmpty) {
          _fail(
            _emptyQueueMessage(
              dueToday: overview.stats.dueToday,
              reviewLimit: overview.book.dailyReviewLimit,
            ),
          );
          return;
        }
      }

      // 按 word_key 去重：防御导入历史残留让同一个词在一局里出两次。
      final merged = <String, WordItem>{};
      for (final item in [..._dueItems, ..._newItems]) {
        final key = item.wordKey.isNotEmpty ? item.wordKey : item.word.toLowerCase();
        merged.putIfAbsent(key, () => item);
      }
      _pool = List.unmodifiable(merged.values);
      if (_pool.isEmpty) {
        _fail(
          overview.missingDefinitionWords > 0
              ? '这本词书里的词还没有释义，没法出题。先补齐释义再开始。'
              : '这本词书里还没有可出题的词。',
        );
        return;
      }

      await _probeSpeech();
      final queue = buildRepetitionQueue(
        newWords: _newItems,
        dueWords: _dueItems,
        speechAvailable: speechAvailable,
        preferences: preferences,
      );
      if (queue.isEmpty) {
        _fail('可用单词不足，凑不出这一局。');
        return;
      }
      session = RepetitionSession(queue);
      _deferredWords = math.max(0, _pool.length - session!.totalWords);
      if (_deferredWords > 0) {
        truncationNotice =
            '本次只做前 ${session!.totalQuestions} 题，剩下的 $_deferredWords 个词下次继续。';
      }
      _prepareQuestion();
      phase = QuizPhase.question;
      _notify();
      _speakIfNeeded();
    } on Object catch (error) {
      _fail('题目生成失败：$error');
    }
  }

  /// 队列为空的两种原因分开说，否则用户以为「没词可背」，其实是上限拦住了。
  String _emptyQueueMessage({
    required int dueToday,
    required int reviewLimit,
  }) {
    if (_dueBudget == 0 && dueToday > 0) {
      return '今天的复习量已经到上限（$reviewLimit 个）了，明天再继续。'
          '想一次多背点，可以在计划页把复习上限调高。';
    }
    return '今天没有要背的词了。要么明天的任务还没到，要么词书里的词都学完了。';
  }

  List<WordItem> _uniqueWords(List<WordItem> items) {
    final seen = <String>{};
    final result = <WordItem>[];
    for (final item in items) {
      final key = item.wordKey.isNotEmpty ? item.wordKey : item.word.toLowerCase();
      if (seen.add(key)) result.add(item);
    }
    return List.unmodifiable(result);
  }

  List<WordItem> _withDefinitions(List<WordItem> items) => items
      .where((item) {
        final primary = item.primaryDefinition;
        return primary != null && primary.text.trim().isNotEmpty;
      })
      .toList(growable: false);

  /// 按学习偏好注入发音配置：口音 / 语速 / 听音总开关。
  Future<void> _probeSpeech() async {
    final service = _ref.read(speechServiceProvider);
    final enabled = preferences.audioQuestions;
    // 0.45 是本 App 的「标准语速」；偏好里的 1.0 / 0.75 作为倍率。
    final rate = (0.45 * preferences.speechRate).clamp(0.2, 0.9).toDouble();
    final locale = preferences.pronAccent.locale;
    try {
      await service.apply(
        SpeechConfig(enabled: enabled, rate: rate, locale: locale),
      );
      final capability = await service
          .probe()
          .timeout(const Duration(seconds: 2));
      speechAvailable = capability.available;
      if (!enabled) {
        speechNotice = '听音题已关闭，拼写和选义题不受影响。';
      } else if (!speechAvailable) {
        speechNotice = '这台设备没有可用的语音，听音题换成了看义选词。';
      } else if (preferences.pronAccent == PronAccent.uk &&
          capability.locale != 'en-GB') {
        speechNotice = '这台设备没有英式语音，已用美式代替。';
      }
    } on Object {
      speechAvailable = false;
      speechNotice = '这台设备没有可用的语音，听音题换成了看义选词。';
    }
  }

  void _prepareQuestion() {
    final current = card;
    options = const [];
    correctOption = null;
    chosenOption = null;
    judgeChosen = null;
    quality = null;
    nextIntervalDays = null;
    lastAnswer = null;
    settledThisAnswer = false;
    selectedRating = null;
    ratingLocked = false;
    actionError = null;
    _clearPending();
    _shownAt = _ref.read(clockProvider).now();
    if (current == null) return;
    // 拼写靠输入、判断靠对/错按钮，都不需要干扰项。
    if (current.type == QuestionType.spelling ||
        current.type == QuestionType.listenSpelling ||
        current.type == QuestionType.judge) {
      return;
    }
    final correct = _answerText(current);
    final candidates = <String>{};
    for (final item in _pool) {
      if (item.id == current.item.id) continue;
      final text = switch (current.type) {
        QuestionType.definitionToWord => item.word,
        _ => item.primaryDefinition?.text ?? '',
      };
      if (text.isNotEmpty && text != correct) candidates.add(text);
    }
    final list = candidates.toList(growable: true);
    list.shuffle(math.Random(current.item.id.hashCode));
    final optionCount = preferences.optionCount == 3 ? 3 : 4;
    options = [correct, ...list.take(optionCount - 1)];
    options.shuffle(math.Random(current.type.index + current.item.id.hashCode));
    correctOption = correct;
  }

  String _answerText(StudyCard current) => switch (current.type) {
    QuestionType.definitionToWord => current.item.word,
    _ => current.item.primaryDefinition?.text ?? '',
  };

  Future<void> answer(String option) async {
    if (!canAnswer) return;
    final current = card;
    if (current == null) return;
    if (current.type == QuestionType.spelling ||
        current.type == QuestionType.listenSpelling ||
        current.type == QuestionType.judge) {
      return;
    }
    await _beginAnswer(
      current: current,
      correct: option == correctOption,
      chosen: option,
      usedHint: false,
    );
  }

  /// 判断题：`paired` 表示用户认为「这个单词和这条释义是一对」。
  Future<void> submitJudge(bool paired) async {
    if (!canAnswer) return;
    final current = card;
    if (current == null || current.type != QuestionType.judge) return;
    judgeChosen = paired;
    await _beginAnswer(
      current: current,
      correct: paired == current.judgePairCorrect,
      chosen: paired ? '配对正确' : '不配对',
      usedHint: false,
    );
  }

  /// 拼写判定：忽略大小写与首尾空格后完全一致才算对（10 §2.5，不做模糊判分）。
  Future<void> submitSpelling(String input) async {
    if (!canAnswer) return;
    final current = card;
    if (current == null || !isSpelling) return;
    final trimmed = input.trim();
    if (normalizeSpelling(trimmed).isEmpty) {
      actionError = '还没输入，先写一下再提交。';
      _notify();
      return;
    }
    final correct =
        normalizeSpelling(trimmed) == normalizeSpelling(current.item.word);
    await _beginAnswer(
      current: current,
      correct: correct,
      chosen: trimmed,
      usedHint: spellingHintShown,
    );
  }

  /// 用户改选档位：一题最多改一次，之后锁定（AC-2302 / AC-2307）。
  void chooseRating(AnswerRating rating) {
    if (!showRatingChoices || ratingLocked) return;
    selectedRating =
        _pendingUsedHint && rating == AnswerRating.known ? AnswerRating.fuzzy : rating;
    ratingLocked = true;
    _notify();
  }

  Future<void> _beginAnswer({
    required StudyCard current,
    required bool correct,
    required String chosen,
    required bool usedHint,
  }) async {
    if (_submitting) return;
    final now = _ref.read(clockProvider).now();
    final elapsed = _shownAt == null ? Duration.zero : now.difference(_shownAt!);
    _pendingCard = current;
    _pendingCorrect = correct;
    _pendingChosen = chosen;
    _pendingElapsed = elapsed;
    _pendingReviewedAt = now;
    _pendingUsedHint = usedHint;
    _pendingSettles = !session!.hasRemainingSlotsAfterCurrent(current.item.id);
    chosenOption = chosen;

    if (correct) {
      // 预选只看时长：≤ 阈值【认识】，> 阈值【模糊】；用了提示只能【模糊】。
      final hesitant = elapsed > current.timing.threshold;
      selectedRating =
          (usedHint || hesitant) ? AnswerRating.fuzzy : AnswerRating.known;
      ratingLocked = usedHint;
      phase = QuizPhase.feedback;
      _notify();
      return;
    }

    selectedRating = AnswerRating.forgot;
    phase = QuizPhase.feedback;
    await _submitPending();
  }

  Future<void> _submitPending() async {
    final current = _pendingCard;
    final rating = selectedRating;
    if (current == null || rating == null) return;
    final usedHint = _pendingUsedHint;
    final elapsed = _pendingElapsed;
    final reviewedAt = _pendingReviewedAt ?? _ref.read(clockProvider).now();
    final result = session?.submit(rating: rating, usedHint: usedHint);
    if (result == null) {
      _clearPending();
      return;
    }
    final attempt = StudyAnswer(
      card: current,
      correct: result.correct,
      quality: rating.quality,
      elapsed: elapsed,
      timing: current.timing,
      reviewedAt: reviewedAt,
      rating: rating,
      usedHint: usedHint,
    );
    _answers.add(attempt);
    _elapsedByItem.update(
      current.item.id,
      (value) => value + elapsed,
      ifAbsent: () => elapsed,
    );
    if (usedHint) _hintUsedItems.add(current.item.id);
    if (!result.correct) {
      _chosenByItem.putIfAbsent(current.item.id, () => _pendingChosen);
    }
    lastAnswer = attempt;
    settledThisAnswer = result.settled;
    quality = result.settled ? result.quality : null;
    nextIntervalDays = null;
    _clearPending();

    if (result.settled) {
      // 只有该词最后一次出现才写调度；中途出现不碰 SM-2（AC-825）。
      // 参数先存下来：写库失败时留着重试，不能把这一次结算丢掉。
      _failedCommit = _CommitPayload(
        card: current,
        correct: result.worstRating != AnswerRating.forgot,
        elapsed: _elapsedByItem[current.item.id] ?? elapsed,
        reviewedAt: reviewedAt,
        isNew: current.isNew,
        qualityOverride: result.quality,
        sessionId: _sessionId,
        rating: result.worstRating.dbValue,
        qValue: result.quality,
        usedHint: _hintUsedItems.contains(current.item.id),
        ladderIndex: current.occurrence + 1,
      );
      await _flushCommit();
      return;
    }
    _notify();
  }

  /// 把待提交的结算写进本地库。失败时保留 payload，重试不会重复计
  /// （session_word_result 唯一键兜底）。
  Future<bool> _flushCommit() async {
    final payload = _failedCommit;
    if (payload == null) return true;
    if (_submitting) return false;
    _submitting = true;
    try {
      final outcome = await _ref
          .read(reviewCommitServiceProvider)
          .commitAnswer(
            card: payload.card,
            correct: payload.correct,
            elapsed: payload.elapsed,
            reviewedAt: payload.reviewedAt,
            isNew: payload.isNew,
            qualityOverride: payload.qualityOverride,
            sessionId: payload.sessionId,
            rating: payload.rating,
            qValue: payload.qValue,
            usedHint: payload.usedHint,
            ladderIndex: payload.ladderIndex,
          );
      nextIntervalDays = outcome.state.intervalDays;
      actionError = null;
      _failedCommit = null;
      return true;
    } on Object catch (error) {
      actionError = '这次结算没写进本地库，点「重试提交」再写一次（不会重复计）。$error';
      return false;
    } finally {
      _submitting = false;
      _notify();
    }
  }

  /// 用户点「重试提交」，或在离开本局前兜底重试。
  Future<void> retryCommit() async {
    if (_failedCommit == null) return;
    await _flushCommit();
  }

  void _clearPending() {
    _pendingCard = null;
    _pendingCorrect = false;
    _pendingChosen = '';
    _pendingElapsed = Duration.zero;
    _pendingReviewedAt = null;
    _pendingUsedHint = false;
    _pendingSettles = false;
  }

  Future<void> advance() async {
    final now = _ref.read(clockProvider).now();
    if (_lastAdvanceAt != null &&
        now.difference(_lastAdvanceAt!).inMilliseconds < 250) {
      return;
    }
    _lastAdvanceAt = now;
    if (phase == QuizPhase.finished) return;
    if (phase == QuizPhase.feedback && _pendingCard != null) {
      await _submitPending();
    }
    // 上一次结算没写成功：先补写，写不进去就停在反馈页等用户重试，
    // 绝不带着「已答复但没落库」继续往下走。
    if (_failedCommit != null) {
      final ok = await _flushCommit();
      if (!ok) return;
    }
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

  /// 自动发音：听音题必播一次（不二次播放）；其它题型按「自动发音」偏好。
  void _speakIfNeeded() {
    final current = card;
    if (current == null || !speechAvailable) return;
    final isListen = current.type == QuestionType.listenToDefinition ||
        current.type == QuestionType.listenSpelling;
    if (!isListen) {
      final auto = preferences.autoPron;
      final shouldSpeak =
          auto == AutoPron.all || (auto == AutoPron.newWords && current.isNew);
      if (!shouldSpeak) return;
    }
    unawaited(_speak(current.item.word));
  }

  /// 发音失败（引擎被回收、语音包缺失）只影响听音，不能影响答题流程。
  Future<void> _speak(String word) async {
    try {
      await _ref.read(speechServiceProvider).speak(word);
    } on Object {
      // 静默降级：题面本身仍可见，用户可以用「再听一次」重试。
    }
  }

  Future<void> replay() async {
    final current = displayCard ?? card;
    if (current == null) return;
    await _speak(current.item.word);
  }

  QuizResult buildResult() {
    final wrong = <QuizWrongEntry>[];
    final seen = <String>{};
    for (final answer in _answers.where((answer) => !answer.correct)) {
      final item = answer.card.item;
      if (!seen.add(item.id)) continue;
      wrong.add(
        QuizWrongEntry(
          word: item.word,
          correctText: item.primaryDefinition?.text ?? '',
          chosen: _chosenByItem[item.id] ?? '（未记录）',
          source: item.primaryDefinition?.source,
          // 本次答错后 lapses 会 +1，所以用快照 +1 判断是否已是顽固词。
          isStubborn: item.scheduling.lapses + 1 >= 4,
        ),
      );
    }
    final now = _ref.read(clockProvider).now();
    return QuizResult(
      bookId: bookId,
      bookName: bookName,
      answers: List.unmodifiable(_answers),
      wrongEntries: wrong,
      startedAt: _startedAt ?? now,
      finishedAt: now,
      totalWords: totalWords,
      settledWords: settledWords,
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
    super.dispose();
  }
}

/// 一次结算的完整参数快照，用于失败重试。
class _CommitPayload {
  const _CommitPayload({
    required this.card,
    required this.correct,
    required this.elapsed,
    required this.reviewedAt,
    required this.isNew,
    required this.qualityOverride,
    required this.sessionId,
    required this.rating,
    required this.qValue,
    required this.usedHint,
    required this.ladderIndex,
  });

  final StudyCard card;
  final bool correct;
  final Duration elapsed;
  final DateTime reviewedAt;
  final bool isNew;
  final int? qualityOverride;
  final String? sessionId;
  final String? rating;
  final int? qValue;
  final bool usedHint;
  final int? ladderIndex;
}
