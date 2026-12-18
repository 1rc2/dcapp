import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../core/settings_keys.dart';
import '../../domain/entities/word_book.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/study/question_policy.dart';
import '../../domain/study/study_session.dart';
import '../../platform/tts/speech_service.dart';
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

  /// 拼写题的容错提示（「只差 1 个字母」），只在本题反馈里显示。
  String? spellingHint;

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

  /// 本局可用的复习名额（受每日复习上限约束）与「积压保护」是否已停新词。
  int _dueBudget = 40;
  bool _newBlockedByBacklog = false;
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

  bool get isSpelling => card?.type == QuestionType.spelling;

  String get questionLabel => switch (card?.type) {
    QuestionType.wordToDefinition => '看词选义',
    QuestionType.definitionToWord => '看义选词',
    QuestionType.listening => '听音选词',
    QuestionType.spelling => '拼写',
    _ => '选择题',
  };

  String get questionText {
    final current = card;
    if (current == null) return '';
    return switch (current.type) {
      QuestionType.wordToDefinition => current.item.word,
      QuestionType.definitionToWord || QuestionType.spelling =>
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
        // 每日复习上限：到量后当天不再推复习，剩下的名额才给新词，
        // 这样「休假一周回来」不会一次面对几百个到期词。
        final reviewBudget = math.max(
          0,
          overview.book.dailyReviewLimit - overview.reviewedToday,
        );
        _dueBudget = math.min(40, reviewBudget);
        // 积压保护：待复习超过上限的 2.5 倍时先不加新词，否则雪球只会越滚越大。
        _newBlockedByBacklog =
            overview.book.dailyReviewLimit > 0 &&
            overview.stats.dueToday > overview.book.dailyReviewLimit * 2.5;
        final due = _dueBudget == 0
            ? const <WordItem>[]
            : await repository.dueQueue(bookId, now: now, limit: _dueBudget);
        final newWords = (overview.newRemaining == 0 || _newBlockedByBacklog)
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
          _fail(
            _emptyQueueMessage(
              dueToday: overview.stats.dueToday,
              reviewLimit: overview.book.dailyReviewLimit,
            ),
          );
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

  /// 队列为空的三种原因分开说，否则用户以为「没词可背」，其实是上限拦住了。
  String _emptyQueueMessage({
    required int dueToday,
    required int reviewLimit,
  }) {
    if (_dueBudget == 0 && dueToday > 0) {
      return '今天的复习量已经到上限（$reviewLimit 个）了，明天再继续。'
          '想一次多背点，可以在计划页把复习上限调高。';
    }
    if (_newBlockedByBacklog && dueToday > 0) {
      return '现在积压了 $dueToday 个待复习，先消化它们再加新词。'
          '计划页可以调高「复习上限」，或明天再来。';
    }
    return '今天没有要背的词了。要么明天的任务还没到，要么词书里的词都学完了。';
  }

  List<WordItem> _withDefinitions(List<WordItem> items) => items
      .where((item) {
        final primary = item.primaryDefinition;
        return primary != null && primary.text.trim().isNotEmpty;
      })
      .toList(growable: false);

  /// 读设置里的发音开关/语速/口音，再探测设备语音能力。
  /// 关掉发音时不报「设备没语音」，而是明确说明是设置关的。
  Future<void> _probeSpeech() async {
    final service = _ref.read(speechServiceProvider);
    final enabled = await _readSettingBool(SettingKeys.ttsEnabled, true);
    final rate = await _readSettingDouble(SettingKeys.ttsRate, 0.45);
    final locale = await _readSetting(SettingKeys.ttsLocale, 'en-US');
    try {
      await service.apply(
        SpeechConfig(
          enabled: enabled,
          rate: rate.clamp(0.2, 0.9).toDouble(),
          locale: locale,
        ),
      );
      final capability = await service
          .probe()
          .timeout(const Duration(seconds: 2));
      speechAvailable = capability.available;
      if (!speechAvailable) {
        speechNotice = enabled
            ? '这台设备没有可用的英文语音，听音题已换成了看词选义。'
            : '发音已在设置里关闭，听音题换成了看词选义。';
      }
    } on Object {
      speechAvailable = false;
      speechNotice = '这台设备没有可用的语音，听音题已换成了看词选义。';
    }
  }

  Future<String?> _readSetting(String key, String fallback) async {
    try {
      return await _ref.read(settingsRepositoryProvider).read(key) ?? fallback;
    } on Object {
      return fallback;
    }
  }

  Future<bool> _readSettingBool(String key, bool fallback) async {
    try {
      return await _ref
          .read(settingsRepositoryProvider)
          .readBool(key, fallback: fallback);
    } on Object {
      return fallback;
    }
  }

  Future<double> _readSettingDouble(String key, double fallback) async {
    final raw = await _readSetting(key, '$fallback');
    return double.tryParse(raw ?? '') ?? fallback;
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
          .take(
            math.max(0, math.min(_dueBudget, limit - newTake.length)),
          )
          .toList(growable: false);
      selected.addAll(_interleave(dueTake, newTake));
    }

    for (var index = 0; index < selected.length; index++) {
      final card = selected[index];
      selected[index] = StudyCard(
        item: card.item,
        type: _questionTypeFor(card, index),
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

  /// 题型阶梯（防「划过去就算会」）：
  ///   * 新词：英→中 / 中→英，偶尔听音，先把「认得」建立起来；
  ///   * 已经复习过 2 次以上且间隔 ≥1 天：拼写与听音交替，能写出来才算真会。
  /// 选择题只需要再认，拼写需要主动回忆，后者对长期记忆的收益明显更高。
  QuestionType _questionTypeFor(StudyCard card, int index) {
    if (mode == QuizMode.wrong) return QuestionType.wordToDefinition;
    final scheduling = card.item.scheduling;
    final mature =
        scheduling.repetitions >= 2 && scheduling.intervalDays >= 1;
    if (mature) {
      return index.isEven
          ? QuestionType.spelling
          : (speechAvailable
                ? QuestionType.listening
                : QuestionType.definitionToWord);
    }
    if (index % 3 == 2 && speechAvailable) return QuestionType.listening;
    return index.isEven
        ? QuestionType.wordToDefinition
        : QuestionType.definitionToWord;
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
    spellingHint = null;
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
    await _commit(
      current: current,
      correct: option == correctOption,
      chosen: option,
    );
  }

  /// 拼写判定（对齐业界做法）：
  ///   * 归一化后完全一致 → 正确；
  ///   * 只差 1~2 个字母（按词长分级容错）→ 仍算「认识」，但只给 q=3，间隔更保守；
  ///   * 其余 → 错误。
  Future<void> submitSpelling(String input) async {
    if (!canAnswer) return;
    final current = card;
    if (current == null || current.type != QuestionType.spelling) return;
    final expected = _normalizeSpelling(current.item.word);
    final actual = _normalizeSpelling(input);
    if (actual.isEmpty) return;
    if (actual == expected) {
      await _commit(current: current, correct: true, chosen: input.trim());
      return;
    }
    final distance = _damerauDistance(expected, actual);
    if (distance <= _allowedTypos(expected.length)) {
      spellingHint =
          '只差 $distance 个字母：正确拼写是 ${current.item.word}。'
          '本题按「认识」记，复习间隔会保守一点。';
      await _commit(
        current: current,
        correct: true,
        chosen: input.trim(),
        qualityOverride: 3,
      );
      return;
    }
    await _commit(current: current, correct: false, chosen: input.trim());
  }

  /// 归一化：全角空格/NBSP、弯引号、长短破折号、大小写、内部多余空白。
  /// 不做「删掉撇号/连字符」这种全局替换（会把 don't 和 dont 混为一谈）。
  static String _normalizeSpelling(String value) => value
      .replaceAll(RegExp(r'[\u00A0\u3000]'), ' ')
      .replaceAll('’', "'")
      .replaceAll('‘', "'")
      .replaceAll('–', '-')
      .replaceAll('—', '-')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ')
      .toLowerCase();

  /// 容错档位：≤4 个字母必须精确；5~7 容 1 个；≥8 容 2 个。
  static int _allowedTypos(int length) {
    if (length <= 4) return 0;
    if (length <= 7) return 1;
    return 2;
  }

  /// Damerau-Levenshtein：把相邻字母写反（teh → the）只算 1 次编辑。
  static int _damerauDistance(String a, String b) {
    final rows = a.length + 1;
    final cols = b.length + 1;
    final d = List.generate(rows, (_) => List<int>.filled(cols, 0));
    for (var i = 0; i < rows; i++) {
      d[i][0] = i;
    }
    for (var j = 0; j < cols; j++) {
      d[0][j] = j;
    }
    for (var i = 1; i < rows; i++) {
      for (var j = 1; j < cols; j++) {
        final cost = a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1;
        var value = math.min(
          math.min(d[i - 1][j] + 1, d[i][j - 1] + 1),
          d[i - 1][j - 1] + cost,
        );
        if (i > 1 &&
            j > 1 &&
            a.codeUnitAt(i - 1) == b.codeUnitAt(j - 2) &&
            a.codeUnitAt(i - 2) == b.codeUnitAt(j - 1)) {
          value = math.min(value, d[i - 2][j - 2] + 1);
        }
        d[i][j] = value;
      }
    }
    return d[a.length][b.length];
  }

  Future<void> _commit({
    required StudyCard current,
    required bool correct,
    required String chosen,
    int? qualityOverride,
  }) async {
    _submitting = true;
    _notify();
    final now = _ref.read(clockProvider).now();
    final elapsed = _shownAt == null
        ? Duration.zero
        : now.difference(_shownAt!);
    try {
      final outcome = await _ref
          .read(reviewCommitServiceProvider)
          .commitAnswer(
            card: current,
            correct: correct,
            elapsed: elapsed,
            reviewedAt: now,
            isNew: current.isNew,
            qualityOverride: qualityOverride,
          );
      final answer = session!.submit(
        correct: correct,
        elapsed: elapsed,
        reviewedAt: now,
        qualityOverride: qualityOverride,
      );
      _chosenByItem[current.item.id] = chosen;
      chosenOption = chosen;
      quality = answer.quality;
      lastAnswer = answer;
      nextIntervalDays = outcome.state.intervalDays;
      // 学习步骤：当天第一次学会的新词，本局隔 8 张再考一次（中→英）。
      // 只对新卡生效，避免回炉卡被反复插回队列。
      if (correct && current.isNew) {
        session?.requeue(
          StudyCard(
            item: current.item,
            type: QuestionType.definitionToWord,
            isNew: false,
          ),
        );
      }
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
          // 本次答错后 lapses 会 +1，所以用快照 +1 判断是否已是顽固词。
          isStubborn: answer.card.item.scheduling.lapses + 1 >= 4,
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
