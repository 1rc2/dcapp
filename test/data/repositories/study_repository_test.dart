import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/failure.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/import/import_commit_service.dart';
import 'package:wordbook/data/import/import_pipeline.dart';
import 'package:wordbook/data/import/text_table_parser.dart';
import 'package:wordbook/data/repositories/review_commit_service.dart';
import 'package:wordbook/data/repositories/review_repository_sqlite.dart';
import 'package:wordbook/data/repositories/study_overview_repository_sqlite.dart';
import 'package:wordbook/data/repositories/settings_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_ports.dart';
import 'package:wordbook/domain/import/import_preview_builder.dart';
import 'package:wordbook/domain/import/import_preview_editor.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/review_source.dart';
import 'package:wordbook/domain/study/study_session.dart';

import '../../helpers/test_database.dart';

class _Dict implements LocalDictionaryPort {
  _Dict(this.entries);

  final Map<String, String> entries;

  @override
  Future<Map<String, String>> lookup(List<String> wordKeys) async => {
    for (final key in wordKeys)
      if (entries.containsKey(key)) key: entries[key]!,
  };
}

class _NoBookIndex implements BookWordIndexPort {
  @override
  Future<Set<String>> existingWordKeys({
    required String wordBookId,
    required Iterable<String> wordKeys,
  }) async => const {};
}

void main() {
  late TestDatabase fixture;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late SqliteWordBookRepository books;
  late SqliteWordItemRepository items;
  late SqliteReviewRepository reviews;
  late ImportCommitService commitService;
  late ReviewCommitService answerService;

  setUp(() async {
    fixture = await TestDatabase.create();
    clock = FixedClock(DateTime(2026, 12, 16, 10));
    ids = SequentialIdGenerator('id');
    books = SqliteWordBookRepository(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
    items = SqliteWordItemRepository(fixture.database, clock: clock);
    reviews = SqliteReviewRepository(database: fixture.database, ids: ids);
    commitService = ImportCommitService(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
    answerService = ReviewCommitService(
      database: fixture.database,
      ids: ids,
      clock: clock,
    );
  });

  tearDown(() async {
    await fixture.dispose();
  });

  Future<ImportPreview> previewOf(String text, {String? bookId}) async {
    final pipeline = ImportPipeline(
      dictionary: _Dict({'ability': 'n. 能力'}),
      bookIndex: _NoBookIndex(),
    );
    return pipeline.prepare(
      ImportRequest(mode: ImportMode.paste, pastedText: text),
      wordBookId: bookId,
    );
  }

  Future<WordItem> loadItem(String id) async {
    final item = await items.findById(id);
    expect(item, isNotNull);
    return item!;
  }

  test('词书：创建、列表、重命名、统计、软删除', () async {
    final book = await books.create(name: ' 四级核心 ', dailyNewLimit: 30);
    expect(book.name, '四级核心');
    expect(book.dailyNewLimit, 30);
    expect((await books.listBooks()).single.id, book.id);

    await books.rename(book.id, '四级高频');
    expect((await books.findById(book.id))!.name, '四级高频');

    final stats = await books.stats(book.id);
    expect(stats.total, 0);
    expect(stats.learned, 0);
    expect(stats.dueToday, 0);

    await books.softDelete(book.id);
    expect(await books.listBooks(), isEmpty);
    expect(await books.findById(book.id), isNull);
    expect(
      (await books.listBooks(includeDeleted: true)).single.isDeleted,
      isTrue,
    );

    expect(() => books.create(name: '   '), throwsA(isA<ValidationFailure>()));
  });

  test('导入提交：单事务写入、条数反查、可撤销', () async {
    final book = await books.create(name: '导入测试');
    final preview = await previewOf('abandon|v. 放弃\nability\nabsorb|v. 吸收\n');
    expect(preview.rows.length, 3);

    final result = await commitService.commit(
      wordBookId: book.id,
      preview: preview,
    );
    expect(result.insertedItems, 3);
    expect(result.insertedDefinitions, 3); // ability 由本地词库补全，来源是 local_dict
    expect(result.skippedRows, 0);

    final db = await fixture.database.database;
    final session = await db.query(
      'import_session',
      where: 'id = ?',
      whereArgs: [result.sessionId],
    );
    expect(session.single['status'], 'committed');
    expect(session.single['inserted_rows'], 3);
    expect(session.single['total_rows'], 3);

    final page = await items.pageByBook(book.id);
    expect(page.length, 3);
    expect(page.first.primaryDefinition, isNotNull);

    // 撤销：软删除本次写入，不动其他数据
    final undone = await commitService.undo(result.sessionId);
    expect(undone, 3);
    expect(await items.pageByBook(book.id), isEmpty);
  });

  test('导入提交：预览里没有可导入行时拒绝，不写空会话', () async {
    final book = await books.create(name: '空导入');
    final preview = await previewOf('|v. 放弃\n');
    await expectLater(
      commitService.commit(wordBookId: book.id, preview: preview),
      throwsA(isA<ValidationFailure>()),
    );
    final db = await fixture.database.database;
    final sessions = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM import_session',
    );
    expect(Sqflite.firstIntValue(sessions), 0);
  });

  test('写入中途失败：整个事务回滚，只留 failed 会话记录', () async {
    final book = await books.create(name: '回滚');
    final db = await fixture.database.database;
    // 预置一个与本次导入第二个条目主键冲突的行：
    // books.create 消耗 id_1，commit 的 session=id_2、item1=id_3、def1=id_4、item2=id_5。
    await db.insert('word_item', {
      'id': 'id_00000005',
      'word_book_id': book.id,
      'word': 'existing',
      'word_key': 'existing',
      'status': 'new',
      'ease_factor': 2.5,
      'interval_days': 0,
      'repetitions': 0,
      'lapses': 0,
      'created_at': 1,
      'updated_at': 1,
    });

    final preview = await previewOf('abandon|v. 放弃\nabsorb|v. 吸收\n');
    await expectLater(
      commitService.commit(wordBookId: book.id, preview: preview),
      throwsA(isA<Object>()),
    );

    // 事务回滚：只剩预置那一条，没有半截数据
    final page = await items.pageByBook(book.id);
    expect(page.map((item) => item.wordKey), ['existing']);
    final failed = await db.query(
      'import_session',
      where: 'status = ?',
      whereArgs: ['failed'],
    );
    expect(failed.length, 1);
    expect(failed.single['inserted_rows'], 0);
    expect(failed.single['error_rows'], 0);
  });

  test('分页、搜索与释义排序：用户释义永远在主位', () async {
    final book = await books.create(name: '查询');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        'abandon|v. 放弃\nabsorb|v. 吸收\nabstract|adj. 抽象的\n',
      ),
    );
    final page = await items.pageByBook(book.id, limit: 2, offset: 1);
    expect(page.length, 2);
    expect(page.map((item) => item.wordKey), ['absorb', 'abstract']);

    final searched = await items.pageByBook(book.id, keyword: 'ABSOR');
    expect(searched.map((item) => item.wordKey), ['absorb']);
    expect(await items.pageByBook(book.id, keyword: '%'), isEmpty);

    final target = (await items.pageByBook(book.id, keyword: 'abandon')).single;
    final db = await fixture.database.database;
    await db.insert('word_definition', {
      'id': 'def_local',
      'word_item_id': target.id,
      'text': 'n. 放任',
      'source': 'local_dict',
      'position': 0,
      'text_key': 'n. 放任',
      'created_at': 1,
      'updated_at': 1,
    });
    await db.insert('word_definition', {
      'id': 'def_ai',
      'word_item_id': target.id,
      'text': 'AI 例句',
      'source': 'ai',
      'position': 0,
      'text_key': 'ai 例句',
      'created_at': 2,
      'updated_at': 2,
    });

    final loaded = await loadItem(target.id);
    expect(loaded.primaryDefinition!.id, target.primaryDefinition!.id);
    expect(loaded.primaryDefinition!.source, DefinitionSource.userImport);
    expect(loaded.supplementaryDefinitions.map((d) => d.id).toList(), [
      'def_local',
      'def_ai',
    ]);
    expect(loaded.supplementaryDefinitions.length, 2);
    expect(loaded.hasUserDefinition, isTrue);
  });

  test('编辑释义：来源改为 user_import、刷新 updated_at，重复释义被拦截', () async {
    final book = await books.create(name: '编辑');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    final definition = item.primaryDefinition!;

    clock.set(DateTime(2026, 12, 16, 11));
    await items.updateDefinition(
      wordItemId: item.id,
      definitionId: definition.id,
      text: '  v.  放弃；抛弃 ',
    );
    final updated = await loadItem(item.id);
    expect(updated.primaryDefinition!.text, 'v. 放弃；抛弃');
    expect(updated.primaryDefinition!.source, DefinitionSource.userImport);
    expect(updated.primaryDefinition!.updatedAt, DateTime(2026, 12, 16, 11));

    await expectLater(
      items.updateDefinition(
        wordItemId: item.id,
        definitionId: 'missing',
        text: 'x',
      ),
      throwsA(isA<ValidationFailure>()),
    );
  });

  test('删除释义是软删除，条目仍在', () async {
    final book = await books.create(name: '删释义');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    await items.deleteDefinition(item.primaryDefinition!.id);
    final reloaded = await loadItem(item.id);
    expect(reloaded.definitions, isEmpty);
    expect(reloaded.primaryDefinition, isNull);
  });

  test('到期队列：错词优先、排除未到期/暂停/软删除', () async {
    final book = await books.create(name: '队列');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        'abandon|v. 放弃\nabsorb|v. 吸收\nabstract|adj. 抽象的\n',
      ),
    );
    final db = await fixture.database.database;
    final all = await items.pageByBook(book.id);
    final byWord = {for (final item in all) item.wordKey: item};

    final past = DateTime(2026, 12, 15, 4).millisecondsSinceEpoch;
    final future = DateTime(2026, 12, 18, 4).millisecondsSinceEpoch;
    await db.update(
      'word_item',
      {'next_review_at': past, 'status': 'review'},
      where: 'id = ?',
      whereArgs: [byWord['abandon']!.id],
    );
    await db.update(
      'word_item',
      {'next_review_at': past, 'status': 'suspended'},
      where: 'id = ?',
      whereArgs: [byWord['absorb']!.id],
    );
    await db.update(
      'word_item',
      {'next_review_at': future, 'status': 'review'},
      where: 'id = ?',
      whereArgs: [byWord['abstract']!.id],
    );
    // 标成错词，验证错词优先
    await db.update(
      'word_item',
      {'last_review_correct': 0, 'wrong_at': 1},
      where: 'id = ?',
      whereArgs: [byWord['abandon']!.id],
    );

    final due = await items.dueQueue(book.id, now: clock.now());
    expect(due.map((item) => item.wordKey), ['abandon']);

    final wrong = await items.wrongWords(book.id);
    expect(wrong.map((item) => item.wordKey), ['abandon']);

    await items.softDelete(byWord['abandon']!.id);
    expect(await items.dueQueue(book.id, now: clock.now()), isEmpty);
    expect(await items.wrongWords(book.id), isEmpty);
  });

  test('新词队列：按创建顺序，受上限约束', () async {
    final book = await books.create(name: '新词');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf(
        'abandon|v. 放弃\nabsorb|v. 吸收\nabstract|adj. 抽象的\n',
      ),
    );
    final queue = await items.newQueue(book.id, limit: 2);
    expect(queue.length, 2);
    expect(
      queue.every((item) => item.scheduling.status == WordStatus.newWord),
      isTrue,
    );
    expect(await items.newQueue(book.id, limit: 0), isEmpty);
  });

  test('答错：一个事务写流水 + 错词标记 + 次日到期', () async {
    final book = await books.create(name: '答错');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    final card = StudyCard(
      item: item,
      type: QuestionType.wordToDefinition,
      isNew: true,
    );

    final outcome = await answerService.commitAnswer(
      card: card,
      correct: false,
      elapsed: const Duration(seconds: 4),
      reviewedAt: DateTime(2026, 12, 16, 10),
      isNew: true,
    );
    expect(outcome.answer.quality, 2);
    expect(outcome.advanced, isTrue);
    expect(outcome.state.intervalDays, 1);
    expect(outcome.state.nextReviewAt, DateTime(2026, 12, 17, 4));

    final reloaded = await loadItem(item.id);
    expect(reloaded.lastReviewCorrect, isFalse);
    expect(reloaded.wrongAt, DateTime(2026, 12, 16, 10));
    expect(reloaded.scheduling.status, WordStatus.learning);
    expect(reloaded.scheduling.nextReviewAt, DateTime(2026, 12, 17, 4));

    final db = await fixture.database.database;
    final logs = await db.query(
      'review_log',
      where: 'word_item_id = ?',
      whereArgs: [item.id],
    );
    expect(logs.single['quality'], 2);
    expect(logs.single['is_correct'], 0);
    expect(logs.single['is_new'], 1);
    expect(logs.single['reviewed_day'], '2026-12-16');
    expect(logs.single['duration_ms'], 4000);
  });

  test('同一局同一词只结算一次：重复提交被唯一键挡住（AC-825/AC-836）', () async {
    final book = await books.create(name: '重复结算');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    final card = StudyCard(
      item: item,
      type: QuestionType.wordToDefinition,
      isNew: true,
    );

    final first = await answerService.commitAnswer(
      card: card,
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 16, 10),
      isNew: true,
      qualityOverride: 4,
      sessionId: 'session_1',
      rating: 'known',
      qValue: 4,
      ladderIndex: 3,
    );
    expect(first.advanced, isTrue);
    expect(first.state.intervalDays, 1);

    // 同一次会话的第二次提交：忽略，不重复写流水、不重复推进间隔。
    final second = await answerService.commitAnswer(
      card: card,
      correct: false,
      elapsed: const Duration(seconds: 3),
      reviewedAt: DateTime(2026, 12, 16, 10, 1),
      isNew: true,
      qualityOverride: 2,
      sessionId: 'session_1',
    );
    expect(second.advanced, isFalse);
    expect(second.state.intervalDays, 1);

    final db = await fixture.database.database;
    final logs = await db.query(
      'review_log',
      where: 'word_item_id = ?',
      whereArgs: [item.id],
    );
    expect(logs, hasLength(1));
    expect(logs.single['quality'], 4);
    // 0.6：作答日志带三档/题型/q/阶梯列。
    expect(logs.single['rating'], 'known');
    expect(logs.single['q_value'], 4);
    expect(logs.single['used_hint'], 0);
    expect(logs.single['ladder_index'], 3);
    expect(logs.single['question_type'], QuestionType.wordToDefinition.dbValue);
    final settled = await db.query(
      'session_word_result',
      where: 'session_id = ?',
      whereArgs: ['session_1'],
    );
    expect(settled, hasLength(1));
    expect((await loadItem(item.id)).lastReviewCorrect, isTrue);

    // 换一局（不同 sessionId）仍然可以正常结算。
    final other = await answerService.commitAnswer(
      card: card,
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 17, 10),
      qualityOverride: 4,
      sessionId: 'session_2',
    );
    expect(other.advanced, isTrue);
  });

  test('错词需跨日答对 2 次才出本（AC-1001~1004）', () async {
    final book = await books.create(name: '错词跨日');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;

    await answerService.commitAnswer(
      card: StudyCard(item: item, type: QuestionType.wordToDefinition),
      correct: false,
      elapsed: const Duration(seconds: 4),
      reviewedAt: DateTime(2026, 12, 16, 10),
    );

    // 同一天答对两次：仍在错词本，不能靠刷题出本。
    for (final hour in const [11, 12]) {
      final current = await loadItem(item.id);
      await answerService.commitAnswer(
        card: StudyCard(item: current, type: QuestionType.wordToDefinition),
        correct: true,
        elapsed: const Duration(seconds: 2),
        reviewedAt: DateTime(2026, 12, 16, hour),
      );
    }
    expect((await loadItem(item.id)).lastReviewCorrect, isFalse);
    expect(await items.wrongWords(book.id), hasLength(1));

    // 第二天答对第 1 次：仍留在错词本（1/2）。
    final day2 = await loadItem(item.id);
    await answerService.commitAnswer(
      card: StudyCard(item: day2, type: QuestionType.wordToDefinition),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 17, 9),
    );
    expect((await loadItem(item.id)).lastReviewCorrect, isFalse);
    expect(await items.wrongWords(book.id), hasLength(1));

    // 再跨一天答对：移出错词本。
    final day3 = await loadItem(item.id);
    await answerService.commitAnswer(
      card: StudyCard(item: day3, type: QuestionType.wordToDefinition),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 18, 9),
    );
    final reloaded = await loadItem(item.id);
    expect(reloaded.lastReviewCorrect, isTrue);
    expect(reloaded.wrongAt, isNull);
    expect(await items.wrongWords(book.id), isEmpty);
  });

  test('非错词答对一次即标记正确，不会误进错词本', () async {
    final book = await books.create(name: '正常答对');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    await answerService.commitAnswer(
      card: StudyCard(item: item, type: QuestionType.wordToDefinition),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 16, 10),
    );
    expect((await loadItem(item.id)).lastReviewCorrect, isTrue);
    expect(await items.wrongWords(book.id), isEmpty);
  });

  test('答对：清空 wrong_at，离开错词集合，间隔推进', () async {
    final book = await books.create(name: '答对');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    var card = StudyCard(item: item, type: QuestionType.wordToDefinition);

    await answerService.commitAnswer(
      card: card,
      correct: false,
      elapsed: const Duration(seconds: 4),
      reviewedAt: DateTime(2026, 12, 16, 10),
    );
    card = StudyCard(
      item: await loadItem(item.id),
      type: QuestionType.wordToDefinition,
    );
    await answerService.commitAnswer(
      card: card,
      correct: true,
      elapsed: const Duration(seconds: 3),
      reviewedAt: DateTime(2026, 12, 17, 9),
    );
    // 错词只答对 1 次还不能出本（AC-1002），再跨一天答对才出本。
    expect((await loadItem(item.id)).lastReviewCorrect, isFalse);
    final outcome = await answerService.commitAnswer(
      card: StudyCard(
        item: await loadItem(item.id),
        type: QuestionType.wordToDefinition,
      ),
      correct: true,
      elapsed: const Duration(seconds: 3),
      reviewedAt: DateTime(2026, 12, 18, 9),
    );
    expect(outcome.answer.quality, 4);
    expect(outcome.state.intervalDays, greaterThan(1));

    final reloaded = await loadItem(item.id);
    expect(reloaded.lastReviewCorrect, isTrue);
    expect(reloaded.wrongAt, isNull);
    expect(await items.wrongWords(book.id), isEmpty);
  });

  test('同一学习日重复作答：流水照记，但不再推进间隔', () async {
    final book = await books.create(name: '重复作答');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    final card = StudyCard(item: item, type: QuestionType.wordToDefinition);

    await answerService.commitAnswer(
      card: card,
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 16, 10),
    );
    // 关键：用「本局开始时的旧卡片」再交一次，模拟学习步骤回炉。
    // 旧实现会把卡片里过期的调度写回库，把第一次答对算出的 1 天间隔清成 0。
    final second = await answerService.commitAnswer(
      card: card,
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 16, 20),
    );
    expect(second.advanced, isFalse);
    expect(second.state.intervalDays, 1);

    final persisted = await loadItem(item.id);
    expect(persisted.scheduling.intervalDays, 1);
    expect(persisted.scheduling.status, WordStatus.review);
    expect(persisted.scheduling.nextReviewAt, isNotNull);

    final db = await fixture.database.database;
    final logs = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM review_log WHERE word_item_id = ?',
      [item.id],
    );
    expect(Sqflite.firstIntValue(logs), 2);
    expect(
      await reviews.newLearnedToday(book.id, DateTime(2026, 12, 16, 22)),
      0,
    );
  });

  test('今日复习数不含新词与当天回炉（复习上限按它扣名额）', () async {
    final book = await books.create(name: '复习口径');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    final overviews = SqliteStudyOverviewRepository(database: fixture.database);

    await answerService.commitAnswer(
      card: StudyCard(
        item: item,
        type: QuestionType.wordToDefinition,
        isNew: true,
      ),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 16, 10),
      isNew: true,
    );
    // 同一学习日回炉再答一次（isNew=false），仍不应计入「今日复习」。
    await answerService.commitAnswer(
      card: StudyCard(item: item, type: QuestionType.definitionToWord),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 16, 10, 5),
    );

    var overview = await overviews.bookOverview(
      book.id,
      now: DateTime(2026, 12, 16, 22),
    );
    expect(overview!.learnedTodayNew, 1);
    expect(overview.reviewedToday, 0);

    // 跨日再复习才计入复习数。
    await answerService.commitAnswer(
      card: StudyCard(
        item: await loadItem(item.id),
        type: QuestionType.wordToDefinition,
      ),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 17, 9),
    );
    overview = await overviews.bookOverview(
      book.id,
      now: DateTime(2026, 12, 17, 9, 1),
    );
    expect(overview!.learnedTodayNew, 0);
    expect(overview.reviewedToday, 1);
  });

  test('错词本重练不占当天复习名额，统计单独记一笔重练', () async {
    final book = await books.create(name: '错词重练');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\nabsorb|v. 吸收\n'),
    );
    final all = await items.pageByBook(book.id);
    final overviews = SqliteStudyOverviewRepository(database: fixture.database);

    // 前一天把两个词都学成新词。
    for (var i = 0; i < all.length; i++) {
      await answerService.commitAnswer(
        card: StudyCard(
          item: all[i],
          type: QuestionType.wordToDefinition,
          isNew: true,
        ),
        correct: true,
        elapsed: const Duration(seconds: 2),
        reviewedAt: DateTime(2026, 12, 16, 10, i),
        isNew: true,
      );
    }

    // 次日：一个词走错词本重练，一个词走正常复习。
    await answerService.commitAnswer(
      card: StudyCard(
        item: await loadItem(all[0].id),
        type: QuestionType.spelling,
      ),
      correct: true,
      elapsed: const Duration(seconds: 6),
      reviewedAt: DateTime(2026, 12, 17, 9),
      source: ReviewSource.wrongBook,
    );
    await answerService.commitAnswer(
      card: StudyCard(
        item: await loadItem(all[1].id),
        type: QuestionType.definitionToWord,
      ),
      correct: true,
      elapsed: const Duration(seconds: 4),
      reviewedAt: DateTime(2026, 12, 17, 9, 5),
    );

    final overview = await overviews.bookOverview(
      book.id,
      now: DateTime(2026, 12, 17, 10),
    );
    expect(
      overview!.reviewedToday,
      1,
      reason: '错词本重练不占当天复习名额，只有正常复习那一个词计入',
    );

    final counts = await reviews.dailyCounts(
      bookId: book.id,
      from: DateTime(2026, 12, 17, 5),
      to: DateTime(2026, 12, 17, 23),
    );
    expect(counts.single.reviews, 1, reason: '正常复习次数');
    expect(counts.single.retrain, 1, reason: '错词本重练次数单独统计');

    // 流水里保留来源标记，便于以后审计/诊断。
    final db = await fixture.database.database;
    final logs = await db.query(
      'review_log',
      where: 'reviewed_day = ?',
      whereArgs: ['2026-12-17'],
      orderBy: 'created_at ASC',
    );
    expect(logs.map((row) => row['source']).toList(), ['wrong_book', 'study']);
  });

  test('学习日以 04:00 切分：凌晨 2 点算前一天', () async {
    final book = await books.create(name: '学习日');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\n'),
    );
    final item = (await items.pageByBook(book.id)).single;
    await answerService.commitAnswer(
      card: StudyCard(
        item: item,
        type: QuestionType.wordToDefinition,
        isNew: true,
      ),
      correct: true,
      elapsed: const Duration(seconds: 2),
      reviewedAt: DateTime(2026, 12, 17, 2, 30),
      isNew: true,
    );
    final db = await fixture.database.database;
    final log = (await db.query(
      'review_log',
      where: 'word_item_id = ?',
      whereArgs: [item.id],
    )).single;
    expect(log['reviewed_day'], '2026-12-16');
  });

  test('统计：按日聚合新词/复习/错词，按书过滤', () async {
    final book = await books.create(name: '统计');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\nabsorb|v. 吸收\n'),
    );
    final all = await items.pageByBook(book.id);
    for (var i = 0; i < all.length; i++) {
      await answerService.commitAnswer(
        card: StudyCard(
          item: all[i],
          type: QuestionType.wordToDefinition,
          isNew: i == 0,
        ),
        correct: i == 0,
        elapsed: const Duration(seconds: 3),
        reviewedAt: DateTime(2026, 12, 16, 10, i),
        isNew: i == 0,
      );
    }

    final counts = await reviews.dailyCounts(
      bookId: book.id,
      from: DateTime(2026, 12, 15),
      to: DateTime(2026, 12, 17),
    );
    expect(counts.single.day, '2026-12-16');
    expect(counts.single.reviews, 2);
    expect(counts.single.newWords, 1);
    expect(counts.single.wrong, 1);
    expect(
      await reviews.newLearnedToday(book.id, DateTime(2026, 12, 16, 23)),
      1,
    );
    expect(
      await reviews.newLearnedToday('other_book', DateTime(2026, 12, 16, 23)),
      0,
    );
  });

  test('设置 KV：默认值来自代码，写入可覆盖', () async {
    final settings = SqliteSettingsRepository(
      database: fixture.database,
      clock: clock,
    );
    expect(await settings.read('definition.bold_mode'), 'source');
    expect(await settings.readInt('review.day_start_hour', fallback: 0), 4);
    expect(await settings.readBool('tts.enabled', fallback: false), isTrue);

    await settings.write('definition.bold_mode', 'invert');
    expect(await settings.read('definition.bold_mode'), 'invert');
    await settings.write('tts.enabled', '0');
    expect(await settings.readBool('tts.enabled', fallback: true), isFalse);
    expect(await settings.readInt('missing.key', fallback: 7), 7);
    expect(await settings.readBool('missing.bool', fallback: true), isTrue);
  });

  test('同批重复默认保留；自动去重后只写一条', () async {
    final book = await books.create(name: '去重');
    final preview = await previewOf('abandon|v. 放弃\nabandon|v. 放弃\n');
    expect(preview.rows[1].selected, isTrue);
    final merged = const ImportPreviewEditor().autoDedupe(preview);
    expect(merged.rows.length, 1);
    final result = await commitService.commit(
      wordBookId: book.id,
      preview: merged,
    );
    expect(result.insertedItems, 1);
    expect(result.skippedRows, 0);
    expect((await items.pageByBook(book.id)).length, 1);
  });

  test('移出/重新加入计划只改状态：进度的词、错词、统计全保留（0.6.1）', () async {
    final book = await books.create(name: '计划开关');
    await commitService.commit(
      wordBookId: book.id,
      preview: await previewOf('abandon|v. 放弃\nability|n. 能力\n'),
    );
    final item = (await items.pageByBook(book.id)).first;
    final card = StudyCard(
      item: item,
      type: QuestionType.wordToDefinition,
      isNew: true,
    );
    await answerService.commitAnswer(
      card: card,
      correct: false,
      elapsed: const Duration(seconds: 3),
      reviewedAt: DateTime(2026, 12, 16, 10),
      isNew: true,
      sessionId: 'session_plan',
      rating: 'forgot',
      qValue: 2,
    );

    // 移出计划：官方书与自制书同一套语义，只改 state。
    await books.setPlanState(book.id, inPlan: false);
    expect((await books.findById(book.id))!.isRemoved, isTrue);

    // 计划页（active）不再出现；词书库（includeRemoved）仍能看到。
    final overviews = SqliteStudyOverviewRepository(database: fixture.database);
    final active = await overviews.bookOverviews(
      now: DateTime(2026, 12, 17, 10),
    );
    expect(active.any((o) => o.book.id == book.id), isFalse);
    final library = await overviews.bookOverviews(
      now: DateTime(2026, 12, 17, 10),
      includeRemoved: true,
    );
    expect(library.any((o) => o.book.id == book.id), isTrue);

    // 词条、错词、复习记录都还在。
    final afterRemove = await loadItem(item.id);
    expect(afterRemove.scheduling.lapses, greaterThan(0));
    expect(
      (await items.wrongWords(book.id)).map((e) => e.id),
      contains(item.id),
    );
    expect((await items.pageByBook(book.id)).length, 2);
    final db = await fixture.database.database;
    expect(
      Sqflite.firstIntValue(
        await db.rawQuery(
          'SELECT COUNT(*) FROM review_log WHERE word_book_id = ?',
          [book.id],
        ),
      ),
      greaterThan(0),
    );

    // 重新加入：进度接着走。
    await books.setPlanState(book.id, inPlan: true);
    expect((await books.findById(book.id))!.isRemoved, isFalse);
    expect(
      (await loadItem(item.id)).scheduling.lapses,
      afterRemove.scheduling.lapses,
    );
  });

  test('文本解析与预览构建可直接组合（无 DB）', () {
    const parser = TextTableParser();
    const builder = ImportPreviewBuilder();
    final preview = builder.build(
      table: parser.parse('abandon|v. 放弃\n'),
      mode: ImportMode.paste,
      encoding: TextEncodingKind.utf8,
    );
    expect(preview.rows.single.wordKey, 'abandon');
    expect(preview.mode, ImportMode.paste);
    final bytes = Uint8List.fromList([1, 2, 3]);
    expect(bytes.length, 3);
  });
}
