import 'dart:math' as math;

import '../entities/word_item.dart';
import '../settings/learning_preferences.dart';

import 'cloze.dart';
import 'question_policy.dart';
import 'session_progress.dart';
import 'study_session.dart';

/// 重复阶梯参数（07 文档 §1.2，P0 固定常量）。
class RepetitionSettings {
  const RepetitionSettings({
    this.newWordRepetitions = 3,
    this.reviewRepetitions = 2,
    this.minGap = 3,
    this.dailyAppearanceCap = 5,
    this.maxAttemptsPerWord = 3,
    this.maxQuestions = 400,
  });

  final int newWordRepetitions;
  final int reviewRepetitions;

  /// 同词两次出现之间至少隔几张其他词卡。
  final int minGap;

  /// 每词每日出现上限（含回炉）。
  final int dailyAppearanceCap;

  /// 0.12：每词每局最多尝试次数（答错重排队后不再无限循环）。
  final int maxAttemptsPerWord;

  /// 单局硬上限。
  final int maxQuestions;

  static const RepetitionSettings defaults = RepetitionSettings();
}

/// 一次作答的结果；只有 [settled] 为 true 时才写 SM-2。
class RepetitionSubmit {
  const RepetitionSubmit({
    required this.card,
    required this.rating,
    required this.worstRating,
    required this.settled,
    required this.quality,
    required this.aggregateCorrect,
  });

  final StudyCard card;

  /// 本次自评档位（答错固定为忘记；用了拼写提示会降到模糊）。
  final AnswerRating rating;

  /// 该词本局到目前为止的最差档（结算用）。
  final AnswerRating worstRating;
  final bool settled;

  /// 中间出现不结算时为 0。
  final int quality;

  /// 结算用的汇总正确性（任一次忘记即 false）。
  final bool aggregateCorrect;

  bool get correct => rating != AnswerRating.forgot;
}

/// 一局内的重复阶梯会话。
///
/// 与旧 [StudySession] 的区别：
///   * 同一个词按阶梯出现多次（新词 3 次 / 复习词 2 次）；
///   * 中途答错把该词下一阶梯提前到「当前题号 + 8」，消耗阶梯而不是新增；
///   * 每个词只在最后一次出现后结算一次，中途不写调度；
///   * 0.6 起每次出现记录用户的三档自评，结算取最差档（10 文档 §2.3）。
class RepetitionSession {
  RepetitionSession(
    Iterable<StudyCard> cards, {
    this.settings = RepetitionSettings.defaults,
    this.preferences = LearningPreferences.defaults,
    this.speechAvailable = false,
    this.clozeSentences = const {},
    this.translationSentences = const {},
  }) : _queue = List<StudyCard>.of(cards) {
    for (final card in _queue) {
      _runs.putIfAbsent(card.item.id, _WordRun.new);
      _itemsById.putIfAbsent(card.item.id, () => card.item);
    }
  }

  /// 0.15 断点续做：用持久化的队列、游标与每词进度重建本局。
  ///
  /// 已结算的词带着 `settled` 标记恢复，不会再结算一次；
  /// [answeredSlots] 指向 [cards] 下标，用于恢复「已答第几题」与小结。
  RepetitionSession.restore({
    required List<StudyCard> cards,
    required int cursor,
    required Map<String, WordRunState> runs,
    required List<int> answeredSlots,
    this.settings = RepetitionSettings.defaults,
    this.preferences = LearningPreferences.defaults,
    this.speechAvailable = false,
    this.clozeSentences = const {},
    this.translationSentences = const {},
  })  : _queue = List<StudyCard>.of(cards),
        _cursor = cursor.clamp(0, cards.length) {
    for (final card in _queue) {
      _itemsById.putIfAbsent(card.item.id, () => card.item);
    }
    for (final entry in runs.entries) {
      _runs[entry.key] = _WordRun.fromState(entry.value);
    }
    for (final slot in answeredSlots) {
      if (slot < 0 || slot >= _queue.length) continue;
      _answeredIndices.add(slot);
      _answeredCards.add(_queue[slot]);
    }
  }

  final RepetitionSettings settings;

  /// 回炉卡也要遵守题型开关与拼写范围，不能在关掉拼写后突然出拼写题。
  final LearningPreferences preferences;

  /// 回炉卡选听音题型时需要知道设备到底有没有语音。
  final bool speechAvailable;

  /// 0.15 例句表：wordKey → 英文例句（回炉卡重建挖空题时要用）。
  final Map<String, String> clozeSentences;

  /// 0.15 中译英来源：wordKey → 中文例句。
  final Map<String, String> translationSentences;

  final List<StudyCard> _queue;
  final Map<String, _WordRun> _runs = {};

  /// 本局出现过的词，回炉判断题要拿「别的词的释义」当干扰项。
  final Map<String, WordItem> _itemsById = {};
  final List<StudyCard> _answeredCards = [];
  final Set<int> _answeredIndices = {};
  int _cursor = 0;

  List<StudyCard> get cards => List.unmodifiable(_queue);
  int get totalQuestions => _queue.length;
  int get answeredQuestions => _answeredCards.length;
  int get totalWords => _runs.values.where((run) => !run.dropped).length;
  int get settledWords =>
      _runs.values.where((run) => run.settled && !run.dropped).length;

  /// 这个词本局已经尝试过几次（0.12 提示阶梯用）。
  int attemptsFor(String itemId) => _runs[itemId]?.attempts ?? 0;

  /// 0.12 提示等级：错 1 次 = 1（首字母/释义片段），错 2 次 = 2（最后一次机会）。
  int hintLevelFor(String itemId) {
    final wrong = _runs[itemId]?.wrongCount ?? 0;
    return wrong > 2 ? 2 : wrong;
  }

  /// 当前这次作答后该词是否会结算（含「已到第 3 次」的强制结算）。
  bool willSettleAfterCurrent(String itemId) {
    final run = _runs[itemId];
    if (run == null || run.settled) return false;
    if (run.attempts + 1 >= settings.maxAttemptsPerWord) return true;
    return !hasRemainingSlotsAfterCurrent(itemId);
  }

  /// 0.12 斩词：把该词在本局剩下的所有出现都拿掉，且不写调度。
  ///
  /// 只影响本局队列；词条、释义与历史记录都保留（仓储只写 cut_at）。
  void dropWord(String itemId) {
    for (var i = _queue.length - 1; i >= _cursor; i--) {
      if (_queue[i].item.id == itemId) _queue.removeAt(i);
    }
    final run = _runs[itemId];
    if (run == null) return;
    run.dropped = true;
    run.settled = true;
  }

  StudyCard? get current => _cursor >= _queue.length ? null : _queue[_cursor];
  bool get isFinished => current == null;

  /// 当前题号（断点续做保存用）。
  int get cursor => _cursor;

  bool hasAnsweredSlot(int index) => _answeredIndices.contains(index);

  /// 某个词是否还会再出现（用于题面/解析展示「下次间隔」）。
  bool hasRemainingSlots(String itemId) {
    for (var i = _cursor; i < _queue.length; i++) {
      if (_queue[i].item.id == itemId) return true;
    }
    return false;
  }

  /// 当前题之后是否还有同词出现（用于判断「本题是否是该词结算那次」）。
  bool hasRemainingSlotsAfterCurrent(String itemId) {
    for (var i = _cursor + 1; i < _queue.length; i++) {
      if (_queue[i].item.id == itemId) return true;
    }
    return false;
  }

  /// 提交当前题；重复提交返回 null（幂等）。
  RepetitionSubmit? submit({
    required AnswerRating rating,
    bool usedHint = false,
  }) {
    final slotIndex = _cursor;
    final card = current;
    if (card == null || !_answeredIndices.add(slotIndex)) return null;

    // 用了拼写提示的那次最高按模糊计（10 §2.1/§2.3）。
    final effective = usedHint && rating == AnswerRating.known
        ? AnswerRating.fuzzy
        : rating;
    final run = _runs[card.item.id]!;
    run.worst = run.worst == null
        ? effective
        : AnswerRating.worst([run.worst!, effective]);
    run.answered++;
    run.attempts++;
    if (effective == AnswerRating.forgot) run.wrongCount++;
    _answeredCards.add(card);
    _cursor++;

    // 0.12：每词每局最多 3 次。答错先尝试把同词排到队尾（优先用剩余阶梯，
    // 没有阶梯就补 1 张回炉卡）；到第 3 次仍未答对才结束该词并结算「忘记」。
    final exhausted = run.attempts >= settings.maxAttemptsPerWord;
    if (effective == AnswerRating.forgot && !exhausted) {
      _insertReplay(card, slotIndex, run);
    }
    final settled = !run.settled &&
        (exhausted || !hasRemainingSlots(card.item.id));
    if (settled) {
      run.settled = true;
      if (exhausted) _dropRemainingSlots(card.item.id);
    }
    final q = run.worst!.quality;
    return RepetitionSubmit(
      card: card,
      rating: effective,
      worstRating: run.worst!,
      settled: settled,
      quality: settled ? q : 0,
      aggregateCorrect: run.worst != AnswerRating.forgot,
    );
  }

  /// 答错：下一阶梯提前到「当前题号 + 8」；没有剩余阶梯时最多补 1 张回炉。
  void _insertReplay(StudyCard answered, int slotIndex, _WordRun run) {
    if (run.attempts >= settings.maxAttemptsPerWord) return;
    final nextIndex = _firstRemainingIndexAfter(answered.item.id);
    final insertAt = math.min(_queue.length, slotIndex + 8);
    if (nextIndex != null) {
      final next = _queue.removeAt(nextIndex);
      _queue.insert(math.min(insertAt, _queue.length), next);
      return;
    }
    if (run.replayUsed) return;
    if (run.answered + 1 > settings.dailyAppearanceCap) return;
    run.replayUsed = true;
    _queue.insert(
      math.min(insertAt, _queue.length),
      _buildReplayCard(answered),
    );
  }

  /// 答错后补的回炉卡：题型必须与刚答过的不同，且必须遵守题型开关。
  ///
  /// 以前无论开关如何都用「拼写」兜底，关掉拼写后仍会冒出拼写题。
  StudyCard _buildReplayCard(StudyCard answered) {
    final type = _fallbackType(answered);
    final occurrence = answered.occurrence + 1;
    return _buildCard(
      answered.item,
      type: type,
      isNew: answered.isNew,
      occurrence: occurrence,
      pool: _itemsById.values.toList(),
      isReplay: true,
    );
  }

  /// 造一张卡：判断题要带配对的释义，挖空题要带挖空后的例句。
  StudyCard _buildCard(
    WordItem item, {
    required QuestionType type,
    required bool isNew,
    required int occurrence,
    required List<WordItem> pool,
    bool isReplay = false,
  }) {
    if (type == QuestionType.judge) {
      final judge = _buildJudge(item, pool, occurrence);
      return StudyCard(
        item: item,
        type: type,
        isNew: isNew,
        occurrence: occurrence,
        judgePairCorrect: judge.paired,
        judgeDefinitionText: judge.text,
        isReplay: isReplay,
      );
    }
    if (type == QuestionType.cloze) {
      final source = clozeSentences[item.wordKey];
      final blanked = source == null ? null : buildClozeSentence(source, item.word);
      if (blanked != null) {
        return StudyCard(
          item: item,
          type: type,
          isNew: isNew,
          occurrence: occurrence,
          isReplay: isReplay,
          clozeText: blanked,
          clozeSourceText: source,
        );
      }
      // 例句在入队后被删/挖不出空：退回拼写或判断，绝不出一张空白的题。
      return _buildCard(
        item,
        type: _spellingAvailable(preferences, isNew)
            ? QuestionType.spelling
            : QuestionType.judge,
        isNew: isNew,
        occurrence: occurrence,
        pool: pool,
        isReplay: isReplay,
      );
    }
    if (type == QuestionType.translation) {
      final source = translationSentences[item.wordKey];
      if (source != null && source.trim().isNotEmpty) {
        return StudyCard(
          item: item,
          type: type,
          isNew: isNew,
          occurrence: occurrence,
          isReplay: isReplay,
          aiSourceText: source,
        );
      }
      // 没有中文例句就退回造句（同样依赖 AI，但只需要释义）。
      return _buildCard(
        item,
        type: QuestionType.sentenceMaking,
        isNew: isNew,
        occurrence: occurrence,
        pool: pool,
        isReplay: isReplay,
      );
    }
    return StudyCard(
      item: item,
      type: type,
      isNew: isNew,
      occurrence: occurrence,
      isReplay: isReplay,
    );
  }

  /// 到第 3 次仍未答对：把该词剩下的出现全部移除，立即按最差档结算。
  void _dropRemainingSlots(String itemId) {
    for (var i = _queue.length - 1; i >= _cursor; i--) {
      if (_queue[i].item.id == itemId) _queue.removeAt(i);
    }
  }

  int? _firstRemainingIndexAfter(String itemId) {
    for (var i = _cursor; i < _queue.length; i++) {
      if (_queue[i].item.id == itemId) return i;
    }
    return null;
  }

  /// 回炉题型：优先用产出档（拼写类），不可用或与刚答过的题型重复时
  /// 退到回忆档，词量实在不够才用判断题（判断题始终可用）。
  QuestionType _fallbackType(StudyCard answered) {
    final produce = _produceType(
      answered.item,
      preferences: preferences,
      speechAvailable: speechAvailable,
      isNew: answered.isNew,
      clozeSentences: clozeSentences,
      translationSentences: translationSentences,
      seed: answered.occurrence + 1,
    );
    if (produce != answered.type) return produce;
    // 词量够才敢出选择题：否则选项凑不出干扰项，反而变成「只有一个选项」。
    if (_itemsById.length >= preferences.optionCount) {
      final recall = _recallType(
        answered.item,
        preferences: preferences,
        speechAvailable: speechAvailable,
        parity: answered.occurrence + 1,
      );
      if (recall != answered.type) return recall;
    }
    return QuestionType.judge;
  }

  List<StudyCard> get answeredCards => List.unmodifiable(_answeredCards);

  /// 已作答的题号（队列下标），用于断点续做。
  List<int> get answeredSlots {
    final slots = _answeredIndices.toList()..sort();
    return List<int>.unmodifiable(slots);
  }

  /// 导出每词进度（断点续做用）。
  Map<String, WordRunState> exportRuns() => {
        for (final entry in _runs.entries) entry.key: entry.value.toState(),
      };
}

class _WordRun {
  int answered = 0;

  /// 0.12：本局尝试次数与答错次数（提示阶梯依据）。
  int attempts = 0;
  int wrongCount = 0;
  AnswerRating? worst;
  bool replayUsed = false;
  bool settled = false;

  /// 被斩词从本局移除：不算结算，也不写调度。
  bool dropped = false;

  WordRunState toState() => WordRunState(
        answered: answered,
        attempts: attempts,
        wrongCount: wrongCount,
        worst: worst,
        replayUsed: replayUsed,
        settled: settled,
        dropped: dropped,
      );

  static _WordRun fromState(WordRunState state) => _WordRun()
    ..answered = state.answered
    ..attempts = state.attempts
    ..wrongCount = state.wrongCount
    ..worst = state.worst
    ..replayUsed = state.replayUsed
    ..settled = state.settled
    ..dropped = state.dropped;
}

/// 按「阶梯 + 最小间隔」生成一局的题卡。
///
/// 题型池与保底规则见 10 文档 §4：en2def / def2en / listen2def / spell /
/// listen_spell / cloze / sentence / translate / judge（锁定）。
/// 词池小于「选项数」时选择题凑不出干扰项，降级为判断题；只有 1 个词时允许连续，不崩溃。
///
/// [clozeSentences] / [translationSentences] 是「wordKey → 例句」；
/// 只有真的能挖出空的词才会排填空题，缺例句的词照常出其它题型，
/// 不减少题量、也不会卡住。
List<StudyCard> buildRepetitionQueue({
  required List<WordItem> newWords,
  required List<WordItem> dueWords,
  required bool speechAvailable,
  LearningPreferences preferences = LearningPreferences.defaults,
  RepetitionSettings settings = RepetitionSettings.defaults,
  Map<String, String> clozeSentences = const {},
  Map<String, String> translationSentences = const {},
  math.Random? random,
}) {
  final rng = random ?? math.Random();
  final orderedNew = preferences.wordOrder == WordOrder.random
      ? (List<WordItem>.of(newWords)..shuffle(rng))
      : newWords;
  final orderedDue = preferences.wordOrder == WordOrder.random
      ? (List<WordItem>.of(dueWords)..shuffle(rng))
      : dueWords;

  final pool = [...orderedNew, ...orderedDue];
  if (pool.isEmpty) return const [];
  final smallPool = pool.length < preferences.optionCount;

  final perWord = <String, List<StudyCard>>{};
  final slots = <StudyCard>[];
  for (final (index, item) in orderedNew.indexed) {
    perWord[item.id] = _ladderFor(
      item,
      repetitions: settings.newWordRepetitions,
      isNew: true,
      pool: pool,
      speechAvailable: speechAvailable,
      preferences: preferences,
      smallPool: smallPool,
      wordIndex: index,
      clozeSentences: clozeSentences,
      translationSentences: translationSentences,
    );
  }
  for (final (index, item) in orderedDue.indexed) {
    if (perWord.containsKey(item.id)) continue;
    perWord[item.id] = _ladderFor(
      item,
      repetitions: settings.reviewRepetitions,
      isNew: false,
      pool: pool,
      speechAvailable: speechAvailable,
      preferences: preferences,
      smallPool: smallPool,
      wordIndex: orderedNew.length + index,
      clozeSentences: clozeSentences,
      translationSentences: translationSentences,
    );
  }

  // 轮次优先排序：所有词的第 1 次、第 2 次……这样贪心排布更容易拉开间隔。
  final maxRounds = perWord.values.fold<int>(0, (m, l) => math.max(m, l.length));
  for (var round = 0; round < maxRounds; round++) {
    for (final ladder in perWord.values) {
      if (round < ladder.length) slots.add(ladder[round]);
    }
  }

  final arranged = _arrange(slots, settings.minGap);
  if (arranged.length <= settings.maxQuestions) return arranged;
  return _truncateToWordBoundary(arranged, settings.maxQuestions);
}

/// 单局硬上限：只保留能在上限内走完整阶梯的词。
///
/// 不能从中间硬截断——被截断的词只要少了一次阶梯，结算就会按「少出现几次」
/// 走，等于把没学完的词也写进了调度。这里的做法是往前退到词边界，
/// 被退掉的词整词顺延到下一局（AC-832）。
List<StudyCard> _truncateToWordBoundary(List<StudyCard> cards, int maxQuestions) {
  var cut = maxQuestions;
  while (cut > 0) {
    final kept = <String>{};
    for (var i = 0; i < cut; i++) {
      kept.add(cards[i].item.id);
    }
    var complete = true;
    for (var i = cut; i < cards.length; i++) {
      if (kept.contains(cards[i].item.id)) {
        complete = false;
        break;
      }
    }
    if (complete) break;
    cut--;
  }
  return cut <= 0 ? const [] : List<StudyCard>.unmodifiable(cards.sublist(0, cut));
}

List<StudyCard> _ladderFor(
  WordItem item, {
  required int repetitions,
  required bool isNew,
  required List<WordItem> pool,
  required bool speechAvailable,
  required LearningPreferences preferences,
  required bool smallPool,
  int wordIndex = 0,
  Map<String, String> clozeSentences = const {},
  Map<String, String> translationSentences = const {},
}) {
  final types = <QuestionType>[];
  if (smallPool) {
    // 词量不足选项数：全部降级判断题；只有 1 个词时无法造「否」，
    // 有拼写就拼写，否则用永远配对的判断题兜底（不崩溃）。
    final fallback = pool.length < 2 && _spellingAvailable(preferences, isNew)
        ? QuestionType.spelling
        : QuestionType.judge;
    types.addAll(List<QuestionType>.filled(repetitions, fallback));
  } else if (isNew) {
    types.add(QuestionType.wordToDefinition);
    if (repetitions > 1) {
      types.add(
        _recallType(
          item,
          preferences: preferences,
          speechAvailable: speechAvailable,
          parity: 0,
        ),
      );
    }
    for (var i = 2; i < repetitions; i++) {
      types.add(
        _produceType(
          item,
          preferences: preferences,
          speechAvailable: speechAvailable,
          isNew: isNew,
          clozeSentences: clozeSentences,
          translationSentences: translationSentences,
          seed: wordIndex + i,
        ),
      );
    }
  } else {
    types.add(
      _recallType(
        item,
        preferences: preferences,
        speechAvailable: speechAvailable,
        parity: 0,
      ),
    );
    for (var i = 1; i < repetitions; i++) {
      final produce = _reviewProduceType(
        item,
        preferences: preferences,
        speechAvailable: speechAvailable,
        clozeSentences: clozeSentences,
        translationSentences: translationSentences,
        seed: i,
      );
      types.add(
        produce ??
            _recallType(
              item,
              preferences: preferences,
              speechAvailable: speechAvailable,
              parity: i,
            ),
      );
    }
  }

  // 硬规则：相邻两次题型尽量不同；可选题型不足时允许重复（07 §1.3）。
  if (!smallPool) {
    for (var i = 1; i < types.length; i++) {
      if (types[i] == types[i - 1]) {
        types[i] = _alternateType(
          types[i],
          item,
          preferences: preferences,
          speechAvailable: speechAvailable,
        );
      }
    }
  }

  final cards = <StudyCard>[];
  for (var occurrence = 0; occurrence < types.length; occurrence++) {
    final type = types[occurrence];
    final judge =
        type == QuestionType.judge ? _buildJudge(item, pool, occurrence) : null;
    final clozeSource =
        type == QuestionType.cloze ? clozeSentences[item.wordKey] : null;
    final clozeText = clozeSource == null
        ? null
        : buildClozeSentence(clozeSource, item.word);
    final aiSource = type == QuestionType.translation
        ? translationSentences[item.wordKey]
        : null;
    cards.add(
      StudyCard(
        item: item,
        type: type,
        isNew: isNew,
        occurrence: occurrence,
        judgePairCorrect: judge?.paired ?? true,
        judgeDefinitionText: judge?.text,
        clozeText: clozeText,
        clozeSourceText: clozeText == null ? null : clozeSource,
        aiSourceText: aiSource,
      ),
    );
  }
  return cards;
}

/// 回忆档：优先「看义选词」，有音标且 TTS 可用时按词轮换「听音选义」。
QuestionType _recallType(
  WordItem item, {
  required LearningPreferences preferences,
  required bool speechAvailable,
  required int parity,
}) {
  final listenReady = preferences.effectiveListen2def &&
      speechAvailable &&
      (item.phonetic?.isNotEmpty ?? false);
  if (!listenReady) return QuestionType.definitionToWord;
  // 两个回忆位（拼写范围=仅新词时的复习词）交替题型。
  final preferListen = (item.wordKey.hashCode + parity).isEven;
  return preferListen
      ? QuestionType.listenToDefinition
      : QuestionType.definitionToWord;
}

/// 产出档：拼写 / 听音拼写 / 例句填空 / 造句 / 中译英 里按词与阶梯轮换。
///
/// 保底语义保持不变：一个可用的产出题型都没有时用判断题兜底；
/// 缺例句的词只是不进填空/中译英，不影响其它题型与题量。
QuestionType _produceType(
  WordItem item, {
  required LearningPreferences preferences,
  required bool speechAvailable,
  required bool isNew,
  Map<String, String> clozeSentences = const {},
  Map<String, String> translationSentences = const {},
  int seed = 0,
}) {
  final pool = <QuestionType>[
    if (_spellingAvailable(preferences, isNew))
      _spellingProduceType(
        item,
        preferences: preferences,
        speechAvailable: speechAvailable,
      ),
    if (preferences.cloze &&
        buildClozeSentence(clozeSentences[item.wordKey] ?? '', item.word) != null)
      QuestionType.cloze,
    // 中译英比造句更具体（还要求有中文例句），排前面优先轮换到。
    if (preferences.translation &&
        (translationSentences[item.wordKey]?.trim().isNotEmpty ?? false))
      QuestionType.translation,
    if (preferences.sentenceMaking) QuestionType.sentenceMaking,
  ];
  if (pool.isEmpty) return QuestionType.judge;
  if (pool.length == 1) return pool.first;
  // 按「词序 + 阶梯次数」轮换，保证同一局可复现，且同一批词里各种产出题型
  // 都能被排到（不会因为 hashCode 集中在同一类）。
  final index = seed.abs() % pool.length;
  return pool[index];
}

/// 拼写类的产出题型（拼写 / 听音拼写），两者不可用时返回拼写。
QuestionType _spellingProduceType(
  WordItem item, {
  required LearningPreferences preferences,
  required bool speechAvailable,
}) {
  final spellOn = preferences.spell;
  final listenOn = preferences.effectiveListenSpell && speechAvailable;
  if (spellOn && listenOn) {
    return item.wordKey.hashCode.isEven
        ? QuestionType.spelling
        : QuestionType.listenSpelling;
  }
  return listenOn ? QuestionType.listenSpelling : QuestionType.spelling;
}

/// 复习词的产出位；返回 null 表示退化为第二次回忆（AC-2318）。
QuestionType? _reviewProduceType(
  WordItem item, {
  required LearningPreferences preferences,
  required bool speechAvailable,
  Map<String, String> clozeSentences = const {},
  Map<String, String> translationSentences = const {},
  int seed = 0,
}) {
  final hasCloze = preferences.cloze &&
      buildClozeSentence(clozeSentences[item.wordKey] ?? '', item.word) != null;
  final hasAi = preferences.sentenceMaking ||
      (preferences.translation &&
          (translationSentences[item.wordKey]?.trim().isNotEmpty ?? false));
  if (_spellingAvailable(preferences, false) || hasCloze || hasAi) {
    return _produceType(
      item,
      preferences: preferences,
      speechAvailable: speechAvailable,
      isNew: false,
      clozeSentences: clozeSentences,
      translationSentences: translationSentences,
      seed: seed,
    );
  }
  // 拼写范围=仅新词：复习词不考拼写，但保留 2 次回忆，题量不缩水。
  final spellingTypesEnabled = preferences.spell || preferences.listenSpell;
  if (spellingTypesEnabled && preferences.spellScope == SpellScope.newOnly) {
    return null;
  }
  return QuestionType.judge;
}

bool _spellingAvailable(LearningPreferences preferences, bool isNew) =>
    (preferences.spell || preferences.listenSpell) &&
    preferences.spellingAllowed(isNew: isNew);

QuestionType _alternateType(
  QuestionType type,
  WordItem item, {
  required LearningPreferences preferences,
  required bool speechAvailable,
}) {
  final listenReady = preferences.effectiveListen2def &&
      speechAvailable &&
      (item.phonetic?.isNotEmpty ?? false);
  return switch (type) {
    QuestionType.definitionToWord =>
      listenReady ? QuestionType.listenToDefinition : QuestionType.definitionToWord,
    QuestionType.listenToDefinition => QuestionType.definitionToWord,
    QuestionType.spelling => QuestionType.judge,
    QuestionType.listenSpelling => QuestionType.spelling,
    QuestionType.judge => QuestionType.spelling,
    // 0.15：填空与 AI 题相邻重复时退到判断，绝不出空题面/无法判分的题。
    QuestionType.cloze => QuestionType.judge,
    QuestionType.sentenceMaking => QuestionType.judge,
    QuestionType.translation => QuestionType.judge,
    _ => type,
  };
}

/// 生成一条判断题的「展示释义 + 是否配对」。
///
/// 关键约束：**展示的释义与配对标记必须同源**。以前先掷「配不配对」再找释义，
/// 词量只有 1 个或所有释义重复时找不到「别的释义」，会出现
/// 「显示自己的释义、却要求答不配对」的无解题。现在找不到别的释义时一律判为配对。
({String text, bool paired}) _buildJudge(
  WordItem item,
  List<WordItem> pool,
  int seed,
) {
  final own = item.primaryDefinition?.text ?? '';
  if (own.isEmpty) return (text: own, paired: true);

  final others = <String>[];
  for (final other in pool) {
    if (other.id == item.id) continue;
    final text = other.primaryDefinition?.text;
    if (text != null && text.isNotEmpty && text != own) others.add(text);
  }
  if (others.isEmpty) return (text: own, paired: true);

  // 一半出真、一半出假；同一局内按 seed（第几次出现）可复现。
  final wantFalse = (item.wordKey.hashCode + seed).isEven;
  if (!wantFalse) return (text: own, paired: true);
  return (text: others[seed % others.length], paired: false);
}

/// 贪心排布：优先插「距上次出现 ≥ minGap 张」的卡；排不下放宽到 1 张；
/// 只剩同一个词时允许连续（词量不足的边界）。
List<StudyCard> _arrange(List<StudyCard> slots, int minGap) {
  final remaining = List<StudyCard>.of(slots);
  final result = <StudyCard>[];
  final lastIndex = <String, int>{};

  while (remaining.isNotEmpty) {
    var pick = -1;
    for (var i = 0; i < remaining.length; i++) {
      final id = remaining[i].item.id;
      final last = lastIndex[id];
      if (last == null || result.length - 1 - last >= minGap) {
        pick = i;
        break;
      }
    }
    if (pick < 0) {
      for (var i = 0; i < remaining.length; i++) {
        final id = remaining[i].item.id;
        if (lastIndex[id] != result.length - 1) {
          pick = i;
          break;
        }
      }
    }
    if (pick < 0) pick = 0;
    final card = remaining.removeAt(pick);
    lastIndex[card.item.id] = result.length;
    result.add(card);
  }
  return result;
}
