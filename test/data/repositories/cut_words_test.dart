import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/repositories/review_commit_service.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/study_session.dart';

import '../../helpers/test_database.dart';

/// 0.12 斩词 / 错词手动移出的仓储口径。
void main() {
  late TestDatabase fixture;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late SqliteWordBookRepository books;
  late SqliteWordItemRepository items;
  late ReviewCommitService commits;

  setUp(() async {
    fixture = await TestDatabase.create();
    clock = FixedClock(DateTime(2026, 12, 19, 9));
    ids = SequentialIdGenerator('cut');
    books = SqliteWordBookRepository(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
    items = SqliteWordItemRepository(fixture.database, clock: clock, ids: ids);
    commits = ReviewCommitService(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
  });

  tearDown(() async {
    await fixture.dispose();
  });

  Future<String> seed() async {
    final book = await books.create(name: '斩词测试书');
    final db = await fixture.database.database;
    final now = clock.now().millisecondsSinceEpoch;
    Future<void> insert(
      String id,
      String word, {
      String status = 'new',
      int? nextReviewAt,
      int? lastCorrect,
      int? wrongAt,
    }) async {
      await db.insert('word_item', {
        'id': id,
        'word_book_id': book.id,
        'word': word,
        'word_key': word,
        'status': status,
        'next_review_at': nextReviewAt,
        'last_review_correct': lastCorrect,
        'wrong_at': wrongAt,
        'created_at': now,
        'updated_at': now,
      });
      await db.insert('word_definition', {
        'id': 'd_$id',
        'word_item_id': id,
        'text': '释义 $word',
        'source': 'user_import',
        'position': 0,
        'text_key': '释义 $word',
        'created_at': now,
        'updated_at': now,
      });
    }

    await insert('n1', 'alpha');
    await insert('n2', 'beta');
    await insert(
      'd1',
      'gamma',
      status: 'review',
      nextReviewAt: now - 1000,
    );
    await insert(
      'r1',
      'delta',
      status: 'learning',
      lastCorrect: 0,
      wrongAt: now - 3600000,
    );
    return book.id;
  }

  test('斩词：新词/复习/错词队列都跳过，已斩列表可撤销', () async {
    final bookId = await seed();
    await items.setCut('n1', cut: true);
    await items.setCut('d1', cut: true);
    await items.setCut('r1', cut: true);

    expect((await items.newQueue(bookId, limit: 10)).map((e) => e.id), ['n2']);
    expect(await items.dueQueue(bookId, now: clock.now()), isEmpty);
    expect(await items.wrongWords(bookId), isEmpty);
    expect(await items.cutCount(bookId), 3);
    expect(
      (await items.cutWords(bookId)).map((e) => e.id).toSet(),
      {'n1', 'd1', 'r1'},
    );

    // 撤销：回到新词队列，词条一直是同一条（没有删除/重建）。
    await items.setCut('n1', cut: false);
    expect(
      (await items.newQueue(bookId, limit: 10)).map((e) => e.id),
      ['n1', 'n2'],
    );
    expect(await items.cutCount(bookId), 2);
  });

  test('斩词不改调度与历史：状态、间隔、错词时间保持原样', () async {
    final bookId = await seed();
    expect(bookId, isNotEmpty);
    final before = (await items.findById('d1'))!;
    await items.setCut('d1', cut: true);
    final after = (await items.findById('d1'))!;
    expect(after.scheduling.status, before.scheduling.status);
    expect(after.scheduling.intervalDays, before.scheduling.intervalDays);
    expect(after.scheduling.nextReviewAt, before.scheduling.nextReviewAt);
    expect(after.cutAt, isNotNull);

    final wrongBefore = (await items.findById('r1'))!;
    await items.setCut('r1', cut: true);
    final wrongAfter = (await items.findById('r1'))!;
    expect(wrongAfter.isCut, isTrue);
    expect(wrongAfter.lastReviewCorrect, false);
    expect(wrongAfter.wrongAt, wrongBefore.wrongAt);
  });

  test('手动移出错词本：只清最近答错标记，之后再答错会回流', () async {
    final bookId = await seed();
    await items.dismissWrongWord('r1');
    expect(await items.wrongWords(bookId), isEmpty);

    final after = (await items.findById('r1'))!;
    expect(after.scheduling.status.dbValue, 'learning', reason: '调度状态不变');
    expect(after.scheduling.intervalDays, 0);
    expect(after.lastReviewCorrect, true);

    // 再次答错：写回 last_review_correct=0 + wrong_at，重新进入错词本。
    await commits.commitAnswer(
      card: StudyCard(item: after, type: QuestionType.wordToDefinition),
      correct: false,
      elapsed: const Duration(seconds: 3),
      reviewedAt: clock.now(),
      qualityOverride: 2,
    );
    final wrong = await items.wrongWords(bookId);
    expect(wrong.map((e) => e.id), ['r1']);
  });
}
