import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/repetition_session.dart';
import 'package:wordbook/domain/study/session_progress.dart';

WordItem makeItem(String id) {
  final created = DateTime(2026, 12, 1);
  return WordItem(
    id: id,
    wordBookId: 'book_a',
    word: 'word$id',
    wordKey: 'word$id',
    definitions: [
      WordDefinition(
        id: 'd_$id',
        wordItemId: id,
        text: '释义$id',
        source: DefinitionSource.userImport,
        position: 0,
        createdAt: created,
        updatedAt: created,
      ),
    ],
    createdAt: created,
    updatedAt: created,
  );
}

List<WordItem> makeWords(int count) => [
      for (var i = 0; i < count; i++) makeItem('$i'),
    ];

/// 把会话跑到结束，统计每词结算次数与质量。
Map<String, int> playOut(RepetitionSession session) {
  final settled = <String, int>{};
  while (session.current != null) {
    final card = session.current!;
    final result = session.submit(rating: AnswerRating.known)!;
    if (result.settled) {
      settled.update(card.item.id, (v) => v + 1, ifAbsent: () => 1);
    }
  }
  return settled;
}

void main() {
  test('快照后恢复：题号、已答数与每词进度都保留', () {
    final queue = buildRepetitionQueue(
      newWords: makeWords(4),
      dueWords: const [],
      speechAvailable: false,
    );
    final session = RepetitionSession(queue);
    for (var i = 0; i < 4; i++) {
      session.submit(rating: AnswerRating.known);
    }
    final expectedNext = session.current!.item.id;

    final restored = RepetitionSession.restore(
      cards: session.cards,
      cursor: session.cursor,
      runs: session.exportRuns(),
      answeredSlots: session.answeredSlots,
    );
    expect(restored.answeredQuestions, 4);
    expect(restored.current!.item.id, expectedNext);
    expect(restored.totalQuestions, session.totalQuestions);
    // 进度导出可重复：再导一次得到相同的题号。
    expect(restored.answeredSlots, session.answeredSlots);
  });

  test('恢复后继续：每个词仍只结算一次，不重复结算', () {
    final queue = buildRepetitionQueue(
      newWords: makeWords(4),
      dueWords: const [],
      speechAvailable: false,
    );
    final session = RepetitionSession(queue);
    // 先答 5 题（此时还没有词结算：新词第 3 次出现才结算）。
    for (var i = 0; i < 5; i++) {
      final result = session.submit(rating: AnswerRating.known)!;
      expect(result.settled, isFalse);
    }

    final restored = RepetitionSession.restore(
      cards: session.cards,
      cursor: session.cursor,
      runs: session.exportRuns(),
      answeredSlots: session.answeredSlots,
    );
    final settled = playOut(restored);
    expect(settled.values.every((count) => count == 1), isTrue);
    // 4 个词全部结算，且都只结算一次。
    expect(settled.keys, hasLength(4));
  });

  test('已结算的词恢复后不再结算（中途退出再继续）', () {
    final queue = buildRepetitionQueue(
      newWords: makeWords(6),
      dueWords: const [],
      speechAvailable: false,
    );
    final session = RepetitionSession(queue);
    final settledBefore = <String>[];
    while (session.current != null && settledBefore.length < 2) {
      final card = session.current!;
      final result = session.submit(rating: AnswerRating.known)!;
      if (result.settled) settledBefore.add(card.item.id);
    }

    final restored = RepetitionSession.restore(
      cards: session.cards,
      cursor: session.cursor,
      runs: session.exportRuns(),
      answeredSlots: session.answeredSlots,
    );
    final settledAfter = <String, int>{};
    while (restored.current != null) {
      final card = restored.current!;
      final result = restored.submit(rating: AnswerRating.known)!;
      if (result.settled) {
        settledAfter.update(card.item.id, (v) => v + 1, ifAbsent: () => 1);
      }
    }
    for (final id in settledBefore) {
      expect(settledAfter.containsKey(id), isFalse, reason: '$id 已结算过');
    }
    expect(settledAfter.values.every((count) => count == 1), isTrue);
  });

  test('答题顺序快照（slot）能原样恢复，用于小结页统计', () {
    final queue = buildRepetitionQueue(
      newWords: makeWords(4),
      dueWords: const [],
      speechAvailable: false,
    );
    final session = RepetitionSession(queue);
    session.submit(rating: AnswerRating.known);
    session.submit(rating: AnswerRating.forgot);
    final slots = session.answeredSlots;
    expect(slots, [0, 1]);

    final restored = RepetitionSession.restore(
      cards: session.cards,
      cursor: session.cursor,
      runs: session.exportRuns(),
      answeredSlots: slots,
    );
    expect(restored.answeredSlots, slots);
    expect(restored.answeredCards.map((card) => card.item.id).toList(),
        session.answeredCards.map((card) => card.item.id).toList());
  });

  test('SessionProgress 编解码：卡片、进度、答案、提示来源都能还原', () {
    final progress = SessionProgress(
      sessionId: 's1',
      bookId: 'book_a',
      mode: 'today',
      startedAt: DateTime(2026, 12, 17, 9),
      updatedAt: DateTime(2026, 12, 17, 9, 30),
      cursor: 2,
      cards: [
        SessionCardSeed(
          itemId: 'w0',
          type: QuestionType.cloze,
          isNew: true,
          occurrence: 2,
          clozeText: 'They ______ it.',
          clozeSourceText: 'They abandon it.',
        ),
      ],
      runs: {
        'w0': const WordRunState(
          answered: 2,
          attempts: 2,
          wrongCount: 1,
          worst: AnswerRating.fuzzy,
          replayUsed: true,
          settled: true,
        ),
      },
      answeredSlots: const [0, 1],
      answers: [
        SessionAnswerRecord(
          slot: 0,
          correct: true,
          quality: 3,
          elapsedMs: 4200,
          reviewedAtMs: DateTime(2026, 12, 17, 9, 1).millisecondsSinceEpoch,
          rating: AnswerRating.fuzzy,
          usedHint: true,
          chosen: 'abandon',
        ),
      ],
      elapsedMsByItem: const {'w0': 4200},
      chosenByItem: const {'w0': 'abandn'},
      hintUsedItems: const {'w0'},
    );

    final decoded = SessionProgress.decode(
      bookId: progress.bookId,
      mode: progress.mode,
      cursorFallback: 0,
      cardsJson: progress.encodeCards(),
      runsJson: progress.encodeRuns(),
      metaJson: progress.encodeMeta(),
    );
    expect(decoded, isNotNull);
    expect(decoded!.sessionId, 's1');
    expect(decoded.cursor, 2);
    expect(decoded.cards.single.type, QuestionType.cloze);
    expect(decoded.cards.single.clozeText, 'They ______ it.');
    expect(decoded.runs['w0']!.settled, isTrue);
    expect(decoded.runs['w0']!.worst, AnswerRating.fuzzy);
    expect(decoded.answers.single.slot, 0);
    expect(decoded.answers.single.usedHint, isTrue);
    expect(decoded.hintUsedItems, {'w0'});
    expect(decoded.chosenByItem['w0'], 'abandn');
  });

  test('坏 JSON 当作没有可续的局，不抛异常', () {
    final decoded = SessionProgress.decode(
      bookId: 'b',
      mode: 'today',
      cursorFallback: 0,
      cardsJson: 'not json',
      runsJson: '{}',
      metaJson: '{}',
    );
    expect(decoded, isNull);
  });
}
