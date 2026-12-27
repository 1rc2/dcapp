import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/repositories/session_progress_store_sqlite.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/session_progress.dart';

import '../../helpers/test_database.dart';

SessionProgress buildProgress({
  String sessionId = 's1',
  int cursor = 3,
}) =>
    SessionProgress(
      sessionId: sessionId,
      bookId: 'book_a',
      mode: 'today',
      startedAt: DateTime(2026, 12, 17, 9),
      updatedAt: DateTime(2026, 12, 17, 9, 20),
      cursor: cursor,
      cards: [
        SessionCardSeed(
          itemId: 'w0',
          type: QuestionType.spelling,
          isNew: true,
          occurrence: 1,
        ),
        SessionCardSeed(
          itemId: 'w1',
          type: QuestionType.judge,
          occurrence: 1,
          judgePairCorrect: false,
          judgeDefinitionText: '别的释义',
          isReplay: true,
        ),
      ],
      runs: {
        'w0': const WordRunState(
          answered: 3,
          attempts: 3,
          worst: AnswerRating.known,
          settled: true,
        ),
        'w1': const WordRunState(answered: 0, attempts: 0),
      },
      answeredSlots: const [0],
      answers: [
        SessionAnswerRecord(
          slot: 0,
          correct: true,
          quality: 4,
          elapsedMs: 3000,
          reviewedAtMs: DateTime(2026, 12, 17, 9, 5).millisecondsSinceEpoch,
          rating: AnswerRating.known,
          usedHint: false,
          chosen: 'abandon',
        ),
      ],
      elapsedMsByItem: const {'w0': 3000},
      chosenByItem: const {},
      hintUsedItems: const {'w1'},
    );

void main() {
  late TestDatabase fixture;
  late SqliteSessionProgressStore store;

  setUp(() async {
    fixture = await TestDatabase.create();
    store = SqliteSessionProgressStore(database: fixture.database);
  });

  tearDown(() async {
    await fixture.dispose();
  });

  test('保存后能读回：队列、进度、答案与提示来源一致', () async {
    await store.save(buildProgress());
    final loaded = await store.load(bookId: 'book_a', mode: 'today');
    expect(loaded, isNotNull);
    expect(loaded!.sessionId, 's1');
    expect(loaded.cursor, 3);
    expect(loaded.cards, hasLength(2));
    expect(loaded.cards[1].judgePairCorrect, isFalse);
    expect(loaded.cards[1].judgeDefinitionText, '别的释义');
    expect(loaded.runs['w0']!.settled, isTrue);
    expect(loaded.answeredSlots, [0]);
    expect(loaded.answers.single.quality, 4);
    expect(loaded.hintUsedItems, {'w1'});
  });

  test('同一本书同一模式只保留一条：再次保存即覆盖', () async {
    await store.save(buildProgress(cursor: 1));
    await store.save(buildProgress(sessionId: 's2', cursor: 5));
    final loaded = await store.load(bookId: 'book_a', mode: 'today');
    expect(loaded!.sessionId, 's2');
    expect(loaded.cursor, 5);
    final db = await fixture.database.database;
    final rows = await db.query('quiz_progress');
    expect(rows, hasLength(1));
  });

  test('不同模式互不影响（刷题 / 错词本各自一条）', () async {
    await store.save(buildProgress());
    await store.save(
      SessionProgress(
        sessionId: 's9',
        bookId: 'book_a',
        mode: 'wrong',
        startedAt: DateTime(2026, 12, 17, 9),
        updatedAt: DateTime(2026, 12, 17, 9),
        cursor: 0,
        cards: const [],
        runs: const {},
        answeredSlots: const [],
        answers: const [],
      ),
    );
    expect(await store.load(bookId: 'book_a', mode: 'today'), isNotNull);
    expect((await store.load(bookId: 'book_a', mode: 'wrong'))!.sessionId, 's9');
  });

  test('清理后读不到；重开数据库仍能读出未清理的进度', () async {
    await store.save(buildProgress());
    expect(await store.load(bookId: 'book_a', mode: 'today'), isNotNull);

    // 关掉再开：模拟冷启动。
    await fixture.database.close();
    final reopened = SqliteSessionProgressStore(database: fixture.database);
    expect(await reopened.load(bookId: 'book_a', mode: 'today'), isNotNull);

    await reopened.clear(bookId: 'book_a', mode: 'today');
    expect(await reopened.load(bookId: 'book_a', mode: 'today'), isNull);
  });
}
