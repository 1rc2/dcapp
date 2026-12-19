import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/repositories/test_record_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/domain/study/test_records.dart';

import '../../helpers/test_database.dart';

/// 0.14：测试局记录只写自己的表，不碰 word_item 调度字段。
void main() {
  late TestDatabase fixture;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late SqliteWordBookRepository books;
  late SqliteWordItemRepository items;
  late SqliteTestRecordRepository records;

  setUp(() async {
    fixture = await TestDatabase.create();
    clock = FixedClock(DateTime(2026, 12, 19, 9));
    ids = SequentialIdGenerator('t');
    books = SqliteWordBookRepository(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
    items = SqliteWordItemRepository(fixture.database, clock: clock, ids: ids);
    records = SqliteTestRecordRepository(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
  });

  tearDown(() async {
    await fixture.dispose();
  });

  Future<String> seed() async {
    final book = await books.create(name: '测试局词书');
    final db = await fixture.database.database;
    final now = clock.now().millisecondsSinceEpoch;
    await db.insert('word_item', {
      'id': 'w1',
      'word_book_id': book.id,
      'word': 'alpha',
      'word_key': 'alpha',
      'status': 'review',
      'ease_factor': 2.3,
      'interval_days': 12,
      'repetitions': 4,
      'lapses': 1,
      'next_review_at': now + 86400000,
      'last_review_at': now - 86400000,
      'last_review_correct': 1,
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('word_definition', {
      'id': 'd1',
      'word_item_id': 'w1',
      'text': 'n. 阿尔法',
      'source': 'user_import',
      'position': 0,
      'text_key': 'n. 阿尔法',
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('word_item', {
      'id': 'w2',
      'word_book_id': book.id,
      'word': 'beta',
      'word_key': 'beta',
      'status': 'new',
      'created_at': now,
      'updated_at': now,
    });
    return book.id;
  }

  test('保存测试局：会话与作答分别落表，可按历史回看', () async {
    final bookId = await seed();
    final startedAt = clock.now();
    final finishedAt = startedAt.add(const Duration(minutes: 3));
    final session = await records.saveSession(
      bookId: bookId,
      bookName: '测试局词书',
      startedAt: startedAt,
      finishedAt: finishedAt,
      answers: const [
        TestAnswerDraft(
          wordItemId: 'w1',
          word: 'alpha',
          questionType: 'en2def',
          correct: true,
          chosen: 'n. 阿尔法',
          correctText: 'n. 阿尔法',
          source: 'user_import',
        ),
        TestAnswerDraft(
          wordItemId: 'w2',
          word: 'beta',
          questionType: 'spell',
          correct: false,
          chosen: 'beto',
          correctText: 'beta',
        ),
      ],
    );

    expect(session.questionCount, 2);
    expect(session.correctCount, 1);
    expect(session.wrongCount, 1);
    expect(session.accuracy, 0.5);

    final history = await records.history();
    expect(history, hasLength(1));
    expect(history.single.id, session.id);

    final answers = await records.answersFor(session.id);
    expect(answers, hasLength(2));
    expect(answers.first.word, 'alpha');
    expect(answers.first.correct, isTrue);
    expect(answers.last.correct, isFalse);
    expect(answers.last.chosen, 'beto');
  });

  test('测试局不写调度：保存后 word_item 的 SM-2 字段原样保留', () async {
    final bookId = await seed();
    final db = await fixture.database.database;
    Future<Map<String, Object?>> row() async => (await db.query(
          'word_item',
          where: 'id = ?',
          whereArgs: ['w1'],
        ))
            .single;

    final before = await row();
    await records.saveSession(
      bookId: bookId,
      bookName: '测试局词书',
      startedAt: clock.now(),
      finishedAt: clock.now().add(const Duration(minutes: 1)),
      answers: const [
        TestAnswerDraft(
          wordItemId: 'w1',
          word: 'alpha',
          questionType: 'en2def',
          correct: false,
          chosen: '错的',
          correctText: 'n. 阿尔法',
        ),
      ],
    );
    final after = await row();

    expect(after['ease_factor'], before['ease_factor']);
    expect(after['interval_days'], before['interval_days']);
    expect(after['repetitions'], before['repetitions']);
    expect(after['lapses'], before['lapses']);
    expect(after['next_review_at'], before['next_review_at']);
    expect(after['status'], before['status']);
    expect(after['last_review_correct'], before['last_review_correct']);
    expect(after['wrong_at'], before['wrong_at']);
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM review_log'),
      ),
      0,
      reason: '测试局不写日常流水',
    );
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery('SELECT COUNT(*) FROM session_word_result'),
      ),
      0,
    );
  });

  test('手动加入错词重练：只写错词标记，不改调度', () async {
    final bookId = await seed();
    final db = await fixture.database.database;
    final before = (await db.query(
      'word_item',
      where: 'id = ?',
      whereArgs: ['w1'],
    ))
        .single;

    await items.markWrongForRetry('w1');

    final after = (await db.query(
      'word_item',
      where: 'id = ?',
      whereArgs: ['w1'],
    ))
        .single;
    expect(after['last_review_correct'], 0);
    expect(after['wrong_at'], clock.now().millisecondsSinceEpoch);
    expect(after['ease_factor'], before['ease_factor']);
    expect(after['interval_days'], before['interval_days']);
    expect(after['repetitions'], before['repetitions']);
    expect(after['next_review_at'], before['next_review_at']);

    final wrong = await items.wrongWords(bookId);
    expect(wrong.map((item) => item.id), ['w1']);
  });

  test('测试局抽词：排除斩词，包含已学词', () async {
    final bookId = await seed();
    await items.setCut('w2', cut: true);
    final sampled = await items.sampleForTest(bookId, limit: 10);
    expect(sampled.map((item) => item.id), ['w1']);
  });
}
