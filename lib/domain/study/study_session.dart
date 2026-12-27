import 'dart:math' as math;

import '../entities/word_item.dart';
import '../settings/learning_preferences.dart';
import '../srs/sm2.dart';
import 'question_policy.dart';

/// 一张学习卡片：单词快照 + 题型。
///
/// 快照来自 `WordItemRepository`，会话过程中不再回库，避免一次答题多次查询；
/// 题型决定作答时限（听音题/长题面 12 秒，其余 8 秒）。
class StudyCard {
  const StudyCard({
    required this.item,
    required this.type,
    this.isNew = false,
    this.occurrence = 0,
    this.judgePairCorrect = true,
    this.judgeDefinitionText,
    this.isReplay = false,
    this.clozeText,
    this.clozeSourceText,
    this.aiSourceText,
  });

  final WordItem item;
  final QuestionType type;

  /// 是否为本学习日首次出现的新词，落 `review_log.is_new`。
  final bool isNew;

  /// 该词在本局内的第几次出现（0 起）。
  final int occurrence;

  /// 判断题：显示的释义是否与该词配对。
  final bool judgePairCorrect;

  /// 判断题展示的释义文本（可能是别的词的释义）。
  final String? judgeDefinitionText;

  /// 是否是答错后补插的回炉卡。
  final bool isReplay;

  /// 0.15 例句填空：挖空后的例句（题面）。
  final String? clozeText;

  /// 0.15 例句填空：完整例句（反馈里展示）。
  final String? clozeSourceText;

  /// 0.15 AI 判分题的中文来源（中译英的待译句）；造句题为空。
  final String? aiSourceText;

  /// 题面长度：按「用户实际看到的题面」计算。
  ///   * 看义选词：题面是主释义；
  ///   * 看词选义 / 听音：题面是单词（听音另有固定 12 秒档）；
  /// 不能用主释义长度代替题面长度，否则长释义的看词选义会被误放宽。
  int get stemCharacters {
    if (type == QuestionType.judge) {
      return judgeDefinitionText?.runes.length ?? item.word.runes.length;
    }
    if (type == QuestionType.cloze) {
      return clozeText?.runes.length ?? item.word.runes.length;
    }
    if (type == QuestionType.sentenceMaking ||
        type == QuestionType.translation) {
      return aiSourceText?.runes.length ?? item.word.runes.length;
    }
    if (type == QuestionType.definitionToWord) {
      final definition = item.primaryDefinition?.text;
      return (definition == null || definition.isEmpty) ? item.word.runes.length : definition.runes.length;
    }
    return item.word.runes.length;
  }

  AnswerTiming get timing => type == QuestionType.judge
      ? AnswerTiming.extended
      : answerTimingFor(type: type, stemCharacters: stemCharacters);
}

/// 一次作答的纯计算结果（不含持久化）。
class StudyAnswer {
  const StudyAnswer({
    required this.card,
    required this.correct,
    required this.quality,
    required this.elapsed,
    required this.timing,
    required this.reviewedAt,
    this.rating,
    this.usedHint = false,
  });

  final StudyCard card;
  final bool correct;
  final int quality;
  final Duration elapsed;
  final AnswerTiming timing;
  final DateTime reviewedAt;

  /// 0.6 起：用户自评档位（答错固定为忘记）；旧数据为 null。
  final AnswerRating? rating;

  /// 拼写题是否用了提示（用了提示的那次最高按模糊计）。
  final bool usedHint;

  bool get isWrong => !correct;
}

/// 单局学习会话。
///
/// 产品口径（05 文档 4.2）：
///   * 答错**不当场重考**，同一局不再出现；
///   * 答错词由 SM-2 把到期时间推到次日学习日，次日进入错词重练；
///   * 听力题因 TTS 失败无法播放时用 [skip]，不计 q、不改调度。
///
/// 会话只向前推进，天然保证「同一局不重复」；重复传入的卡片会被去重。
class StudySession {
  StudySession(Iterable<StudyCard> cards) : _cards = _dedupe(cards);

  final List<StudyCard> _cards;
  final List<StudyAnswer> _answers = [];
  final Set<String> _wrongItemIds = {};
  final Set<String> _answeredItemIds = {};
  int _cursor = 0;

  static List<StudyCard> _dedupe(Iterable<StudyCard> cards) {
    final seen = <String>{};
    final result = <StudyCard>[];
    for (final card in cards) {
      if (seen.add(card.item.id)) result.add(card);
    }
    return result;
  }

  /// 学习步骤 / 错词回炉：把一张卡插到「再过 [after] 张之后」。
  ///
  /// 产品口径（对应 Anki 的 learning steps）：当天学会的新词不应该等到明天才再见，
  /// 同一局里隔几张卡再考一次，能让 SM-2 的第一次 1 天间隔更有依据。
  /// 重排的卡片会重新变为可作答状态，但不新增流水（同一天重复作答不推进间隔）。
  void requeue(StudyCard card, {int after = 8}) {
    final insertAt = math.min(_cards.length, _cursor + after);
    _cards.insert(insertAt, card);
    _answeredItemIds.remove(card.item.id);
  }

  List<StudyCard> get cards => _cards;
  List<StudyAnswer> get answers => List.unmodifiable(_answers);
  List<String> get wrongItemIds => List.unmodifiable(_wrongItemIds);
  int get total => _cards.length;
  int get answeredCount => _answers.length;
  bool get isFinished => current == null;

  StudyCard? get current => _cursor >= _cards.length ? null : _cards[_cursor];

  /// 提交一次作答。q 由 [Sm2Scheduler.qualityFromAnswer] 统一映射：
  /// 答错 q=2；答对按用时在 q=4 / q=3 之间取。
  StudyAnswer submit({
    required bool correct,
    required Duration elapsed,
    required DateTime reviewedAt,
    int? qualityOverride,
  }) {
    final card = current;
    if (card == null) {
      throw StateError('会话已结束，不能再提交作答。');
    }
    final answer = StudyAnswer(
      card: card,
      correct: correct,
      quality:
          qualityOverride ??
          Sm2Scheduler.qualityFromAnswer(
            correct: correct,
            elapsed: elapsed,
            timing: card.timing,
          ),
      elapsed: elapsed,
      timing: card.timing,
      reviewedAt: reviewedAt,
    );
    _answers.add(answer);
    _answeredItemIds.add(card.item.id);
    if (!correct) _wrongItemIds.add(card.item.id);
    _cursor++;
    return answer;
  }

  /// 跳过当前卡片（如听力题无法播放）：不计 q、不写流水，但本局不再出现。
  void skip() {
    final card = current;
    if (card == null) return;
    _answeredItemIds.add(card.item.id);
    _cursor++;
  }

  bool hasAnswered(String itemId) => _answeredItemIds.contains(itemId);
}

/// 组装一局队列（纯函数，随机源可注入便于回归测试）。
///
/// 顺序按产品口径：错词优先 → 到期早 → 随机；
/// 到期队列与新词队列各自受上限约束，错词即使排在后面也不会被上限误伤。
List<StudyCard> buildStudyQueue({
  required Iterable<StudyCard> due,
  required Iterable<StudyCard> newWords,
  required Set<String> wrongItemIds,
  int? reviewLimit,
  int? newLimit,
  math.Random? random,
}) {
  final rng = random ?? math.Random();
  final tieBreak = <String, double>{};
  double tieFor(String id) => tieBreak.putIfAbsent(id, rng.nextDouble);

  final dueSorted = due.toList()
    ..sort((a, b) {
      final aWrong = wrongItemIds.contains(a.item.id);
      final bWrong = wrongItemIds.contains(b.item.id);
      if (aWrong != bWrong) return aWrong ? -1 : 1;
      if (aWrong) {
        final aAt = a.item.wrongAt?.millisecondsSinceEpoch ?? 0;
        final bAt = b.item.wrongAt?.millisecondsSinceEpoch ?? 0;
        if (aAt != bAt) return bAt.compareTo(aAt); // 最近答错的排前面
      }
      final aDue = a.item.scheduling.nextReviewAt?.millisecondsSinceEpoch ?? 0;
      final bDue = b.item.scheduling.nextReviewAt?.millisecondsSinceEpoch ?? 0;
      if (aDue != bDue) return aDue.compareTo(bDue);
      return tieFor(a.item.id).compareTo(tieFor(b.item.id));
    });

  final newSorted = newWords.toList()
    ..sort((a, b) => tieFor(a.item.id).compareTo(tieFor(b.item.id)));

  final selectedDue = reviewLimit == null
      ? dueSorted
      : dueSorted.take(math.max(0, reviewLimit)).toList(growable: false);
  final selectedNew = newLimit == null
      ? newSorted
      : newSorted.take(math.max(0, newLimit)).toList(growable: false);

  final seen = <String>{};
  final merged = <StudyCard>[];
  for (final card in [...selectedDue, ...selectedNew]) {
    if (seen.add(card.item.id)) merged.add(card);
  }
  return List.unmodifiable(merged);
}
