/// 0.15 单局断点续做：把「未结算的那一局」存下来的纯数据模型。
///
/// 只保存队列结构与每词进度，不保存任何 SM-2 调度结果：
///   * 卡片只存 itemId + 题型 + 判断题/填空题的展示字段；
///   * 冷启动时按 itemId 重新取词条（拿到最新释义与调度），
///     词条被删/被斩的词直接从队列里拿掉；
///   * 已结算的词带着 `settled` 标记，恢复后不会再结算一次，
///     数据库层 `session_word_result` 唯一键再兜一层。
library;

import 'dart:convert';

import '../entities/word_item.dart';
import '../settings/learning_preferences.dart';
import 'question_policy.dart';
import 'study_session.dart';

/// 每词在本局的进度（与 RepetitionSession 内部状态一一对应）。
class WordRunState {
  const WordRunState({
    this.answered = 0,
    this.attempts = 0,
    this.wrongCount = 0,
    this.worst,
    this.replayUsed = false,
    this.settled = false,
    this.dropped = false,
  });

  final int answered;
  final int attempts;
  final int wrongCount;
  final AnswerRating? worst;
  final bool replayUsed;
  final bool settled;
  final bool dropped;

  Map<String, Object?> toJson() => {
        'a': answered,
        't': attempts,
        'w': wrongCount,
        'r': worst?.dbValue,
        'p': replayUsed ? 1 : 0,
        's': settled ? 1 : 0,
        'd': dropped ? 1 : 0,
      };

  static WordRunState fromJson(Map<String, Object?> json) => WordRunState(
        answered: _int(json['a']),
        attempts: _int(json['t']),
        wrongCount: _int(json['w']),
        worst: AnswerRating.fromDb(json['r'] as String?),
        replayUsed: _int(json['p']) == 1,
        settled: _int(json['s']) == 1,
        dropped: _int(json['d']) == 1,
      );
}

/// 队列里一张卡的「可重放」快照（不含词条本体）。
class SessionCardSeed {
  const SessionCardSeed({
    required this.itemId,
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

  final String itemId;
  final QuestionType type;
  final bool isNew;
  final int occurrence;
  final bool judgePairCorrect;
  final String? judgeDefinitionText;
  final bool isReplay;
  final String? clozeText;
  final String? clozeSourceText;
  final String? aiSourceText;

  static SessionCardSeed fromCard(StudyCard card) => SessionCardSeed(
        itemId: card.item.id,
        type: card.type,
        isNew: card.isNew,
        occurrence: card.occurrence,
        judgePairCorrect: card.judgePairCorrect,
        judgeDefinitionText: card.judgeDefinitionText,
        isReplay: card.isReplay,
        clozeText: card.clozeText,
        clozeSourceText: card.clozeSourceText,
        aiSourceText: card.aiSourceText,
      );

  StudyCard toCard(WordItem item) => StudyCard(
        item: item,
        type: type,
        isNew: isNew,
        occurrence: occurrence,
        judgePairCorrect: judgePairCorrect,
        judgeDefinitionText: judgeDefinitionText,
        isReplay: isReplay,
        clozeText: clozeText,
        clozeSourceText: clozeSourceText,
        aiSourceText: aiSourceText,
      );

  Map<String, Object?> toJson() => {
        'i': itemId,
        't': type.dbValue,
        'n': isNew ? 1 : 0,
        'o': occurrence,
        'jc': judgePairCorrect ? 1 : 0,
        if (judgeDefinitionText != null) 'jt': judgeDefinitionText,
        'r': isReplay ? 1 : 0,
        if (clozeText != null) 'cz': clozeText,
        if (clozeSourceText != null) 'czo': clozeSourceText,
        if (aiSourceText != null) 'as': aiSourceText,
      };

  static SessionCardSeed fromJson(Map<String, Object?> json) => SessionCardSeed(
        itemId: json['i'] as String,
        type: _typeFromDb(json['t'] as String?),
        isNew: _int(json['n']) == 1,
        occurrence: _int(json['o']),
        judgePairCorrect: _int(json['jc'], fallback: 1) == 1,
        judgeDefinitionText: json['jt'] as String?,
        isReplay: _int(json['r']) == 1,
        clozeText: json['cz'] as String?,
        clozeSourceText: json['czo'] as String?,
        aiSourceText: json['as'] as String?,
      );
}

/// 一次已作答（但可能尚未结算）的记录，用于恢复小结页与用时/错项。
class SessionAnswerRecord {
  const SessionAnswerRecord({
    required this.slot,
    required this.correct,
    required this.quality,
    required this.elapsedMs,
    required this.reviewedAtMs,
    required this.rating,
    required this.usedHint,
    required this.chosen,
  });

  final int slot;
  final bool correct;
  final int quality;
  final int elapsedMs;
  final int reviewedAtMs;
  final AnswerRating? rating;
  final bool usedHint;
  final String chosen;

  Map<String, Object?> toJson() => {
        's': slot,
        'c': correct ? 1 : 0,
        'q': quality,
        'e': elapsedMs,
        'at': reviewedAtMs,
        'r': rating?.dbValue,
        'h': usedHint ? 1 : 0,
        'ch': chosen,
      };

  static SessionAnswerRecord fromJson(Map<String, Object?> json) =>
      SessionAnswerRecord(
        slot: _int(json['s']),
        correct: _int(json['c']) == 1,
        quality: _int(json['q']),
        elapsedMs: _int(json['e']),
        reviewedAtMs: _int(json['at']),
        rating: AnswerRating.fromDb(json['r'] as String?),
        usedHint: _int(json['h']) == 1,
        chosen: json['ch'] as String? ?? '',
      );
}

/// 一局未结算进度（持久化载荷）。
class SessionProgress {
  const SessionProgress({
    required this.sessionId,
    required this.bookId,
    required this.mode,
    required this.startedAt,
    required this.updatedAt,
    required this.cursor,
    required this.cards,
    required this.runs,
    required this.answeredSlots,
    required this.answers,
    this.elapsedMsByItem = const {},
    this.chosenByItem = const {},
    this.hintUsedItems = const {},
  });

  final String sessionId;
  final String bookId;
  final String mode;
  final DateTime startedAt;
  final DateTime updatedAt;
  final int cursor;
  final List<SessionCardSeed> cards;
  final Map<String, WordRunState> runs;
  final List<int> answeredSlots;
  final List<SessionAnswerRecord> answers;
  final Map<String, int> elapsedMsByItem;
  final Map<String, String> chosenByItem;
  final Set<String> hintUsedItems;

  String encodeCards() =>
      jsonEncode(cards.map((card) => card.toJson()).toList(growable: false));

  String encodeRuns() => jsonEncode({
        for (final entry in runs.entries) entry.key: entry.value.toJson(),
      });

  String encodeMeta() => jsonEncode({
        'sessionId': sessionId,
        'bookId': bookId,
        'mode': mode,
        'startedAt': startedAt.millisecondsSinceEpoch,
        'updatedAt': updatedAt.millisecondsSinceEpoch,
        'cursor': cursor,
        'answeredSlots': answeredSlots,
        'answers': answers.map((answer) => answer.toJson()).toList(growable: false),
        'elapsedMsByItem': elapsedMsByItem,
        'chosenByItem': chosenByItem,
        'hintUsedItems': hintUsedItems.toList(growable: false),
      });

  /// 从表里三列还原；任何一列坏掉都返回 null（当作没有可续的局）。
  static SessionProgress? decode({
    required String bookId,
    required String mode,
    required int cursorFallback,
    required String cardsJson,
    required String runsJson,
    required String metaJson,
  }) {
    try {
      final meta = jsonDecode(metaJson);
      if (meta is! Map<String, Object?>) return null;
      final cardList = jsonDecode(cardsJson);
      final runMap = jsonDecode(runsJson);
      if (cardList is! List || runMap is! Map) return null;
      return SessionProgress(
        sessionId: meta['sessionId'] as String,
        bookId: meta['bookId'] as String? ?? bookId,
        mode: meta['mode'] as String? ?? mode,
        startedAt: DateTime.fromMillisecondsSinceEpoch(_int(meta['startedAt'])),
        updatedAt: DateTime.fromMillisecondsSinceEpoch(_int(meta['updatedAt'])),
        cursor: _int(meta['cursor'], fallback: cursorFallback),
        cards: [
          for (final card in cardList)
            if (card is Map<String, Object?>) SessionCardSeed.fromJson(card),
        ],
        runs: {
          for (final entry in runMap.entries)
            if (entry.value is Map<String, Object?>)
              entry.key as String: WordRunState.fromJson(
                entry.value as Map<String, Object?>,
              ),
        },
        answeredSlots: [
          for (final slot in (meta['answeredSlots'] as List? ?? const []))
            if (slot is num) slot.toInt(),
        ],
        answers: [
          for (final answer in (meta['answers'] as List? ?? const []))
            if (answer is Map<String, Object?>) SessionAnswerRecord.fromJson(answer),
        ],
        elapsedMsByItem: {
          for (final entry in ((meta['elapsedMsByItem'] as Map?) ?? const {}).entries)
            entry.key as String: _int(entry.value),
        },
        chosenByItem: {
          for (final entry in ((meta['chosenByItem'] as Map?) ?? const {}).entries)
            entry.key as String: entry.value as String? ?? '',
        },
        hintUsedItems: {
          for (final id in (meta['hintUsedItems'] as List? ?? const []))
            if (id is String) id,
        },
      );
    } on Object {
      return null;
    }
  }
}

/// 断点续做的持久化端口（一局一条，按 bookId + mode 定位）。
abstract interface class SessionProgressStore {
  Future<SessionProgress?> load({required String bookId, required String mode});
  Future<void> save(SessionProgress progress);
  Future<void> clear({required String bookId, required String mode});
}

int _int(Object? value, {int fallback = 0}) {
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? fallback;
  return fallback;
}

QuestionType _typeFromDb(String? value) {
  for (final type in QuestionType.values) {
    if (type.dbValue == value) return type;
  }
  return QuestionType.wordToDefinition;
}
