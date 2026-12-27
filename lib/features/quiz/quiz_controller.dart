import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/ai_providers.dart';
import '../../app/di/feature_providers.dart';
import '../../app/di/providers.dart';
import '../../core/study_day.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/repositories/analysis_repositories.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/srs/sm2.dart';
import '../../domain/study/question_policy.dart';
import '../../domain/study/quiz_plan.dart';
import '../../domain/study/repetition_session.dart';
import '../../domain/study/review_source.dart';
import '../../domain/study/session_progress.dart';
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
    this.wrongBookIds = const [],
  }) : _ref = ref;

  final WidgetRef _ref;
  final String bookId;
  final QuizMode mode;

  /// 0.12 错词本「重练全部」：跨多本词书取错词；为空时只看 [bookId]。
  final List<String> wrongBookIds;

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

  /// 正在播放发音：UI 用它显示播放状态，重播期间不重复触发。
  bool speaking = false;

  /// 今日新词配额用完导致无法出题（错误页给「去计划页调整」入口）。
  bool limitReached = false;

  /// 0.12 斩词后的提示（本局当前词已不再出现）。
  String? cutNotice;

  /// 0.12 积压默认顺延新词时的提示（不静默改配额）。
  String? deferNotice;

  /// 0.15 冷启动恢复上一局未结算进度时的提示。
  String? resumeNotice;

  /// 0.15 AI 判分题是否真的可用（无配置时偏好里的两类题会被关掉）。
  bool aiReady = false;

  /// 0.15 造句 / 中译英正在等 AI 判分：期间不接受重复提交。
  bool aiJudging = false;

  /// 0.15 AI 判分给的一句话点评（反馈区展示）。
  String? aiJudgeReason;

  Map<String, String> _clozeSentences = const {};
  Map<String, String> _translationSentences = const {};

  /// 断点续做写库失败后不再每题重试，避免刷题被存储异常拖慢。
  bool _progressDisabled = false;

  /// 本局里被斩掉的词（用于隐藏重复的「斩掉」按钮）。
  final Set<String> _cutItems = {};

  bool get currentWordCut {
    final current = displayCard;
    return current != null && _cutItems.contains(current.item.id);
  }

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

  /// 选项洗牌的会话盐：同一个词在不同局、不同阶梯出现时，选项顺序与干扰项都不同，
  /// 避免用户记住「第 3 个选项是对的」而不是记住词义。
  final int _optionSalt = math.Random().nextInt(1 << 32);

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

  /// 拼写只差连字符/空格写法：判对但最高只能记「模糊」。
  bool _pendingFormatMismatch = false;
  bool lastFormatMismatch = false;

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

  /// 0.15 例句填空。
  bool get isCloze => displayCard?.type == QuestionType.cloze;

  /// 0.15 依赖 AI 判分的题型（造句 / 中译英）。
  bool get isAiJudged =>
      displayCard?.type == QuestionType.sentenceMaking ||
      displayCard?.type == QuestionType.translation;

  /// 需要键盘输入的题型（拼写 / 填空 / AI 判分题）。
  bool get needsTextInput => isSpelling || isCloze || isAiJudged;

  bool get isJudge => displayCard?.type == QuestionType.judge;

  /// 是否允许使用拼写提示（开关语义：允许，而不是自动显示）。
  bool get spellingHintAllowed => preferences.spellHint && isSpelling;

  /// 当前这题是否已经点开提示（每题重置）。
  bool _spellingHintOpen = false;

  bool get spellingHintOpen => _spellingHintOpen && spellingHintAllowed;

  /// 本词本局是否用过提示：用过的那次最高只能记「模糊」。
  bool spellingHintUsedFor(String itemId) => _hintUsedItems.contains(itemId);

  /// 拼写提示内容：首字母 + 字母数 + 部分字母（首字母打开、其余用下划线遮住）。
  String get spellingHintText {
    final current = displayCard;
    if (current == null) return '';
    final word = current.item.word;
    if (word.isEmpty) return '';
    final masked = _maskSpellingHint(word);
    return '提示：首字母 ${word.substring(0, 1)} · ${word.length} 个字母 · $masked';
  }

  /// 点「提示」：只对当前拼写题生效，且受偏好开关控制。
  void revealSpellingHint() {
    final current = card;
    if (current == null || phase != QuizPhase.question) return;
    if (!spellingHintAllowed) return;
    if (_spellingHintOpen) return;
    _spellingHintOpen = true;
    _hintUsedItems.add(current.item.id);
    _notify();
  }

  /// 0.12 提示阶梯：同一个词本局答错 1 次后出提示，第 3 次是最后一次机会。
  int get currentHintLevel {
    final current = card;
    if (current == null) return 0;
    return session?.hintLevelFor(current.item.id) ?? 0;
  }

  bool get hintShown => phase == QuizPhase.question && currentHintLevel > 0;

  /// 第 3 次出现：答错就结束这个词。
  bool get lastChance => currentHintLevel >= 2;

  /// 提示内容：拼写/选词给首字母，看词选义给释义片段。
  String? get hintText {
    if (!hintShown) return null;
    final current = card;
    if (current == null) return null;
    final word = current.item.word;
    final first = word.isEmpty ? '' : word.substring(0, 1);
    final suffix = lastChance ? '这是本局最后一次，答错就结束这个词。' : '';
    return switch (current.type) {
      QuestionType.spelling || QuestionType.listenSpelling =>
        '提示：首字母 $first · ${word.length} 个字母。$suffix',
      QuestionType.wordToDefinition =>
        '提示：释义开头「${_definitionSnippet(current)}…」。$suffix',
      _ => '提示：首字母 $first。$suffix',
    };
  }

  String _definitionSnippet(StudyCard current) {
    final text = current.item.primaryDefinition?.text ?? '';
    final trimmed = text.trim();
    return trimmed.length <= 4 ? trimmed : trimmed.substring(0, 4);
  }

  /// 首字母保留、其余字母用下划线遮住；≥5 个字母时额外露出最后一个字母。
  static String _maskSpellingHint(String word) {
    if (word.length <= 2) return word.substring(0, 1);
    final revealLast = word.length >= 5;
    final parts = <String>[word.substring(0, 1)];
    for (var i = 1; i < word.length - 1; i++) {
      parts.add('_');
    }
    parts.add(revealLast ? word.substring(word.length - 1) : '_');
    return parts.join(' ');
  }

  /// 反馈态可以斩掉当前词；斩词只影响队列，不写调度。
  bool get canCutCurrent =>
      displayCard != null && phase == QuizPhase.feedback;

  /// 答对后是否显示三档按钮（答错只显示「继续」）。
  bool get showRatingChoices =>
      phase == QuizPhase.feedback && _pendingCard != null && _pendingCorrect;

  /// 用了拼写提示 / 只差连字符写法的那次「认识」置灰，最高只能记「模糊」。
  bool get knownRatingDisabled =>
      _pendingCard != null && (_pendingUsedHint || _pendingFormatMismatch);

  /// 反馈是否是「结算那次」：决定要不要显示「下次 X 天后」。
  bool get willSettle =>
      _pendingCard != null ? _pendingSettles : settledThisAnswer;

  /// 答错时：这个词本局还会不会再出现（回炉）。
  ///
  /// 只有「本局还有剩余阶梯 / 已插入回炉卡」才会再考；否则这词本局结束，
  /// 由 SM-2 排到明天。反馈里说清楚，用户不会以为答错了没被记录。
  bool get wrongWillRepeat {
    final card = lastAnswer?.card;
    if (card == null || settledThisAnswer) return false;
    return session?.hasRemainingSlots(card.item.id) ?? false;
  }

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
    QuestionType.cloze => '例句填空',
    QuestionType.sentenceMaking => '造句',
    QuestionType.translation => '中译英',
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
      QuestionType.cloze => current.clozeText ?? '',
      QuestionType.sentenceMaking => current.item.word,
      QuestionType.translation => current.aiSourceText ?? '',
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
    limitReached = false;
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

      // 听音与 AI 能力只取决于偏好与配置，先探测：断点续做也要用同一套题型口径。
      await _probeSpeech();
      await _probeAi();

      // 0.15 断点续做：App 被杀过也要回到未结算处，不能因为今天的配额
      // 已经用完而把用户挡在「今天没有要背的词」页面上。
      if (await _tryResumeProgress(now)) {
        phase = QuizPhase.question;
        _notify();
        _speakIfNeeded();
        return;
      }

      final repository = _ref.read(wordItemRepositoryProvider);
      if (mode == QuizMode.wrong) {
        // 0.12：错词本可跨书重练；单本时沿用原路径。
        final bookIds = wrongBookIds.isEmpty ? <String>[bookId] : wrongBookIds;
        final merged = <WordItem>[];
        for (final id in bookIds) {
          merged.addAll(await repository.wrongWords(id, limit: 60));
        }
        // 按最近答错时间倒序；同一词只在最近那本出现一次（_uniqueWords 再去重）。
        merged.sort((a, b) {
          final at = a.wrongAt?.millisecondsSinceEpoch ?? 0;
          final bt = b.wrongAt?.millisecondsSinceEpoch ?? 0;
          return bt.compareTo(at);
        });
        final source = merged.take(60).toList(growable: false);
        if (source.isEmpty) {
          _fail('今天没有错词需要重练。');
          return;
        }
        if (bookIds.length > 1) bookName = '错词重练（${bookIds.length} 本）';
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
        // 0.12：积压时默认顺延新词（不静默改配额），计划页与开局同一口径。
        final summary = await _ref
            .read(studyOverviewRepositoryProvider)
            .summary(now: now);
        final deferredNew = todayOverride == null &&
            isBacklog(
              dueToday: summary.dueToday,
              totalNewLimit: summary.totalNewLimit,
            );
        // 「恢复新词」写进偏好的是**所有词书配额之和**，但开局必须按当前这本
        // 词书自己的上限收敛，否则一本 20 词的书一局会被塞进 40+ 个新词，
        // 既破坏多词书隔离，也让计划页与开局题量对不上。
        final newQuota = deferredNew
            ? 0
            : math.min(
                todayOverride ?? overview.newRemaining,
                overview.book.dailyNewLimit,
              );
        deferNotice = deferredNew
            ? '待复习积压，今天默认先排复习、不学新词（配额没改）。'
                '想学新词可以去计划页点「恢复新词」。'
            : null;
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
          final newExhausted = overview.newRemaining <= 0 || newQuota <= 0;
          limitReached = newExhausted &&
              overview.stats.dueToday == 0 &&
              !deferredNew;
          _fail(
            limitReached
                ? '今日新词已学完，去计划页调整。'
                : _emptyQueueMessage(
                    dueToday: overview.stats.dueToday,
                    reviewLimit: overview.book.dailyReviewLimit,
                  ),
          );
          return;
        }
        limitReached = false;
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

      await _loadExamples();
      final queue = buildRepetitionQueue(
        newWords: _newItems,
        dueWords: _dueItems,
        speechAvailable: speechAvailable,
        preferences: preferences,
        clozeSentences: _clozeSentences,
        translationSentences: _translationSentences,
      );
      if (queue.isEmpty) {
        _fail('可用单词不足，凑不出这一局。');
        return;
      }
      session = RepetitionSession(
        queue,
        preferences: preferences,
        speechAvailable: speechAvailable,
        clozeSentences: _clozeSentences,
        translationSentences: _translationSentences,
      );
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

  /// 0.15：AI 判分题只有在「配置 + Key 就绪」时才保留，否则按关处理并提示。
  Future<void> _probeAi() async {
    final needsAi = preferences.sentenceMaking || preferences.translation;
    if (!needsAi) {
      aiReady = false;
      return;
    }
    try {
      final availability = await _ref.read(aiAvailabilityProvider.future);
      aiReady = availability.ready;
      if (!aiReady) {
        _aiNotice = 'AI 判分题（造句 / 中译英）需要可用的 AI 配置，这次先跳过，其它题型不受影响。';
      }
    } on Object {
      aiReady = false;
      _aiNotice = '读不到 AI 配置，这次跳过造句与中译英，其它题型不受影响。';
    }
    if (!aiReady) preferences = preferences.withoutAiQuestionTypes();
  }

  String? _aiNotice;

  String? get aiNotice => _aiNotice;

  /// 0.15：批量取例句，供例句填空与中译英出题；取不到就只出其它题型。
  Future<void> _loadExamples() async {
    _clozeSentences = const {};
    _translationSentences = const {};
    if (!preferences.cloze && !preferences.translation) return;
    final keys = <String>{
      for (final item in [..._newItems, ..._dueItems]) item.wordKey,
    };
    await _loadExamplesFor(keys);
  }

  Future<void> _loadExamplesFor(Set<String> keys) async {
    if (keys.isEmpty) return;
    try {
      final examples =
          await _ref.read(wordContentRepositoryProvider).firstExamplesFor(keys);
      _clozeSentences = {
        for (final entry in examples.entries) entry.key: entry.value.textEn,
      };
      _translationSentences = {
        for (final entry in examples.entries)
          if (entry.value.textZh.isNotEmpty) entry.key: entry.value.textZh,
      };
    } on Object {
      _clozeSentences = const {};
      _translationSentences = const {};
    }
  }

  /// 0.15 断点续做：能恢复就回到上次未结算的那一题。
  ///
  /// 词条在两次启动之间被删/被斩时整局作废（避免队列下标错位），
  /// 已经结算的词不会重复结算：会话里带 settled 标记，
  /// 数据库 `session_word_result` 唯一键再兜一层。
  Future<bool> _tryResumeProgress(DateTime now) async {
    if (_progressDisabled) return false;
    final store = _ref.read(sessionProgressStoreProvider);
    final SessionProgress? progress;
    try {
      progress = await store.load(bookId: bookId, mode: mode.name);
    } on Object {
      _progressDisabled = true;
      return false;
    }
    if (progress == null) return false;
    // 上次的队列里含 AI 判分题、这次却没有可用配置：整局作废重新开局，
    // 免得把用户卡在一道注定判不了分的题上（因为下标不能错位，不能只删卡）。
    if (!aiReady &&
        progress.cards.any(
          (seed) => LearningPreferences.requiresAi(seed.type),
        )) {
      await store.clear(bookId: bookId, mode: mode.name);
      return false;
    }
    try {
      final repository = _ref.read(wordItemRepositoryProvider);
      final items = <String, WordItem>{};
      for (final seed in progress.cards) {
        if (items.containsKey(seed.itemId)) continue;
        final item = await repository.findById(seed.itemId);
        if (item == null || item.isDeleted || item.isCut) {
          await store.clear(bookId: bookId, mode: mode.name);
          return false;
        }
        items[seed.itemId] = item;
      }
      final cards = [
        for (final seed in progress.cards) seed.toCard(items[seed.itemId]!),
      ];
      if (cards.isEmpty) {
        await store.clear(bookId: bookId, mode: mode.name);
        return false;
      }
      await _loadExamplesFor({
        for (final card in cards) card.item.wordKey,
      });
      session = RepetitionSession.restore(
        cards: cards,
        cursor: progress.cursor,
        runs: progress.runs,
        answeredSlots: progress.answeredSlots,
        preferences: preferences,
        speechAvailable: speechAvailable,
        clozeSentences: _clozeSentences,
        translationSentences: _translationSentences,
      );
      _sessionId = progress.sessionId;
      _startedAt = progress.startedAt;
      _pool = List.unmodifiable({
        for (final card in cards) card.item.id: card.item,
      }.values);
      _hintUsedItems.addAll(progress.hintUsedItems);
      _chosenByItem.addAll(progress.chosenByItem);
      _elapsedByItem.addAll({
        for (final entry in progress.elapsedMsByItem.entries)
          entry.key: Duration(milliseconds: entry.value),
      });
      for (final record in progress.answers) {
        if (record.slot < 0 || record.slot >= cards.length) continue;
        final card = cards[record.slot];
        _answers.add(
          StudyAnswer(
            card: card,
            correct: record.correct,
            quality: record.quality,
            elapsed: Duration(milliseconds: record.elapsedMs),
            timing: card.timing,
            reviewedAt:
                DateTime.fromMillisecondsSinceEpoch(record.reviewedAtMs),
            rating: record.rating,
            usedHint: record.usedHint,
          ),
        );
      }
      resumeNotice =
          '已恢复上次未完成的一局：第 ${progress.cursor + 1}/${cards.length} 题。'
          '已结算的词不会重复结算。';
      _prepareQuestion();
      return true;
    } on Object {
      try {
        await store.clear(bookId: bookId, mode: mode.name);
      } on Object {
        // 清理失败不影响重新开局。
      }
      return false;
    }
  }

  /// 0.15 保存当前未结算进度；已全部答完则清掉记录。
  Future<void> _saveProgress() async {
    if (_progressDisabled) return;
    final current = session;
    if (current == null || _sessionId.isEmpty) return;
    final store = _ref.read(sessionProgressStoreProvider);
    if (current.isFinished) {
      await discardProgress();
      return;
    }
    final slots = current.answeredSlots;
    final answers = <SessionAnswerRecord>[];
    for (var i = 0; i < _answers.length && i < slots.length; i++) {
      final answer = _answers[i];
      answers.add(
        SessionAnswerRecord(
          slot: slots[i],
          correct: answer.correct,
          quality: answer.quality,
          elapsedMs: answer.elapsed.inMilliseconds,
          reviewedAtMs: answer.reviewedAt.millisecondsSinceEpoch,
          rating: answer.rating,
          usedHint: answer.usedHint,
          chosen: '',
        ),
      );
    }
    final progress = SessionProgress(
      sessionId: _sessionId,
      bookId: bookId,
      mode: mode.name,
      startedAt: _startedAt ?? _ref.read(clockProvider).now(),
      updatedAt: _ref.read(clockProvider).now(),
      cursor: current.cursor,
      cards: current.cards.map(SessionCardSeed.fromCard).toList(growable: false),
      runs: current.exportRuns(),
      answeredSlots: slots,
      answers: answers,
      elapsedMsByItem: {
        for (final entry in _elapsedByItem.entries)
          entry.key: entry.value.inMilliseconds,
      },
      chosenByItem: {..._chosenByItem},
      hintUsedItems: {..._hintUsedItems},
    );
    try {
      await store.save(progress);
    } on Object {
      // 存不下来只影响续做，不影响这一局本身。
      _progressDisabled = true;
    }
  }

  /// 一局结束时把「实际耗时」落库（幂等：同一 sessionId 只写一条）。
  ///
  /// 只写 study_run，不动调度；写失败只影响用时统计，不影响本局结果。
  Future<void> _recordRun() async {
    final started = _startedAt;
    if (started == null || _sessionId.isEmpty || _answers.isEmpty) return;
    final now = _ref.read(clockProvider).now();
    final activeMs = _answers.fold<int>(
      0,
      (sum, answer) => sum + answer.elapsed.inMilliseconds,
    );
    try {
      await _ref.read(studyRunRepositoryProvider).record(
        StudyRunDraft(
          id: _sessionId,
          bookId: bookId,
          mode: mode.name,
          day: studyDayKey(now),
          startedAt: started,
          finishedAt: now,
          activeMs: activeMs,
          answered: _answers.length,
          correct: _answers.where((answer) => answer.correct).length,
        ),
      );
    } on Object {
      // 统计写入失败不能影响已经完成的这一局。
    }
  }

  /// 用户主动结束本局（或整局答完）时清掉断点，下一次重新开局。
  Future<void> discardProgress() async {
    try {
      await _ref
          .read(sessionProgressStoreProvider)
          .clear(bookId: bookId, mode: mode.name);
    } on Object {
      _progressDisabled = true;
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
    // 提示是按题触发的：换题即收起，不能带到下一题。
    _spellingHintOpen = false;
    lastFormatMismatch = false;
    aiJudgeReason = null;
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
    // 种子带上「第几次出现 / 题型 / 本局盐」：同一词在重复阶梯里不会复用同一套选项顺序。
    final seed = Object.hash(
      current.item.id,
      current.occurrence,
      current.type.index,
      _optionSalt,
    );
    list.shuffle(math.Random(seed));
    final optionCount = preferences.optionCount == 3 ? 3 : 4;
    options = [correct, ...list.take(optionCount - 1)];
    options.shuffle(math.Random(seed ^ 0x5DEECE66D));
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
      usedHint: hintShown,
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
      usedHint: hintShown,
    );
  }

  /// 拼写判定：统一走 [judgeSpelling]，测试局与刷题局同一口径。
  ///
  /// 大小写 / 空格差异算精确；连字符与空格写法差异算近似正确（判对但记模糊）；
  /// 少字母、错序、多字母一律判错。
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
    final judgement = judgeSpelling(
      expected: current.item.word,
      input: trimmed,
    );
    await _beginAnswer(
      current: current,
      correct: judgement.correct,
      chosen: trimmed,
      usedHint: spellingHintUsedFor(current.item.id) || hintShown,
      formatMismatch: judgement.nearMiss,
    );
  }

  /// 例句填空：离线判分，口径与拼写完全一致（错字判错，只容大小写与空格差异）。
  Future<void> submitCloze(String input) async {
    if (!canAnswer) return;
    final current = card;
    if (current == null || current.type != QuestionType.cloze) return;
    final trimmed = input.trim();
    if (normalizeSpelling(trimmed).isEmpty) {
      actionError = '还没填，先写一下再提交。';
      _notify();
      return;
    }
    final judgement = judgeSpelling(
      expected: current.item.word,
      input: trimmed,
    );
    await _beginAnswer(
      current: current,
      correct: judgement.correct,
      chosen: trimmed,
      usedHint: false,
      formatMismatch: judgement.nearMiss,
    );
  }

  /// 0.15 造句 / 中译英：判分走 AI。失败时保留当前题，让用户重试或跳过本词。
  Future<void> submitAiAnswer(String input) async {
    if (!canAnswer || aiJudging) return;
    final current = card;
    if (current == null || !isAiJudged) return;
    final trimmed = input.trim();
    if (trimmed.isEmpty) {
      actionError = '还没写内容，先写一下再提交。';
      _notify();
      return;
    }
    if (!aiReady) {
      actionError = 'AI 判分不可用（没有可用配置），可以跳过这个词，其它题型不受影响。';
      _notify();
      return;
    }
    aiJudging = true;
    actionError = null;
    _notify();
    try {
      final verdict = await _ref.read(aiAnswerJudgeProvider).judge(
            type: current.type,
            word: current.item.word,
            definition: current.item.primaryDefinition?.text ?? '',
            sourceText: current.aiSourceText,
            answer: trimmed,
          );
      aiJudging = false;
      aiJudgeReason = verdict.reason;
      await _beginAnswer(
        current: current,
        correct: verdict.correct,
        chosen: trimmed,
        usedHint: false,
      );
    } on Object catch (error) {
      aiJudging = false;
      actionError = 'AI 判分失败：$error 可以重试，或跳过这个词（本局不结算）。';
      _notify();
    }
  }

  /// AI 判分不可用 / 一直失败时跳过当前词：本局不结算，也不影响其它词。
  Future<void> abandonCurrentWord() async {
    final current = card;
    if (current == null) return;
    session?.dropWord(current.item.id);
    actionError = null;
    await _saveProgress();
    _lastAdvanceAt = null;
    await advance();
  }

  /// 用户改选档位：一题最多改一次，之后锁定（AC-2302 / AC-2307）。
  void chooseRating(AnswerRating rating) {
    if (!showRatingChoices || ratingLocked) return;
    final capped = (_pendingUsedHint || _pendingFormatMismatch) &&
        rating == AnswerRating.known;
    selectedRating = capped ? AnswerRating.fuzzy : rating;
    ratingLocked = true;
    _notify();
  }

  Future<void> _beginAnswer({
    required StudyCard current,
    required bool correct,
    required String chosen,
    required bool usedHint,
    bool formatMismatch = false,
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
    _pendingFormatMismatch = formatMismatch;
    _pendingSettles = session!.willSettleAfterCurrent(current.item.id);
    chosenOption = chosen;
    lastFormatMismatch = formatMismatch;

    if (correct) {
      // 预选只看时长：≤ 阈值【认识】，> 阈值【模糊】；
      // 用了提示或只差连字符/空格写法，最高只能【模糊】。
      final hesitant = elapsed > current.timing.threshold;
      selectedRating = (usedHint || hesitant || formatMismatch)
          ? AnswerRating.fuzzy
          : AnswerRating.known;
      ratingLocked = usedHint || formatMismatch;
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
        source: mode == QuizMode.wrong
            ? ReviewSource.wrongBook
            : ReviewSource.study,
      );
      await _flushCommit();
      return;
    }
    // 中途出现不写调度，但进度要立刻落盘：App 被杀也能从下一题继续。
    await _saveProgress();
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
            source: payload.source,
          );
      nextIntervalDays = outcome.state.intervalDays;
      actionError = null;
      _failedCommit = null;
      // 结算写成功才算「这一题真的过去了」，此时再推进断点：
      // 写库失败时保留上一次的断点，恢复后重答这一题，不会漏结算。
      await _saveProgress();
      return true;
    } on Object catch (error) {
      actionError = '这次结算没写进本地库，点「重试提交」再写一次（不会重复计）。$error';
      return false;
    } finally {
      _submitting = false;
      _notify();
    }
  }

  /// 0.12 斩词：把当前词标为「斩掉（不再出现）」。
  ///
  /// 只写 cut_at 并移除本局剩余出现，不结算、不改任何历史与调度字段。
  Future<void> cutCurrentWord() async {
    final current = displayCard ?? card;
    if (current == null) return;
    try {
      await _ref
          .read(wordItemRepositoryProvider)
          .setCut(current.item.id, cut: true);
      session?.dropWord(current.item.id);
      _cutItems.add(current.item.id);
      await _saveProgress();
      cutNotice = '已斩掉「${current.item.word}」，本局和以后都不会再出现（可在词书详情撤销）。';
      _ref.invalidate(studySummaryProvider);
      _ref.invalidate(booksOverviewProvider);
      _ref.invalidate(bookOverviewProvider(current.item.wordBookId));
      _notify();
    } on Object catch (error) {
      actionError = '斩词失败：$error';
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
    _pendingFormatMismatch = false;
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
      await discardProgress();
      await _recordRun();
      _notify();
      return;
    }
    _prepareQuestion();
    phase = QuizPhase.question;
    _notify();
    _speakIfNeeded();
  }

  /// 自动发音：听音题必播一次；其它题型按「自动发音」偏好。
  void _speakIfNeeded() {
    final current = card;
    if (current == null || !speechAvailable) return;
    final isListen = current.type == QuestionType.listenToDefinition ||
        current.type == QuestionType.listenSpelling ||
        current.type == QuestionType.listening;
    if (!isListen) {
      final auto = preferences.autoPron;
      final shouldSpeak =
          auto == AutoPron.all || (auto == AutoPron.newWords && current.isNew);
      if (!shouldSpeak) return;
    }
    unawaited(replay());
  }

  /// 重播当前词发音（题面喇叭 / 反馈态都走这里）。
  ///
  /// 只碰语音：不重置答题计时、不参与判分、不写任何调度字段。
  /// 播放失败不弹错误，按「语音不可用」降级并收起喇叭。
  Future<void> replay() async {
    final current = displayCard ?? card;
    if (current == null || !speechAvailable || speaking) return;
    speaking = true;
    _notify();
    try {
      await _ref.read(speechServiceProvider).speak(current.item.word);
    } on Object {
      speechAvailable = false;
      speechNotice = '语音播放失败，已按「无可用语音」处理，不影响答题。';
    } finally {
      speaking = false;
      _notify();
    }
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
      wrongBookIds: mode == QuizMode.wrong ? wrongBookIds : const [],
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
    this.source = ReviewSource.study,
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

  /// 0.15 流水来源：错词本重练不占当天复习名额。
  final ReviewSource source;
}
