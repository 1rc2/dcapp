import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/failure.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/dict/local_dictionary_repository.dart';
import 'package:wordbook/data/library/official_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/domain/library/official_library.dart';

import '../../helpers/test_database.dart';
import '../../helpers/test_dictionary.dart';

void main() {
  sqfliteFfiInit();

  late Directory dir;
  late TestDatabase testDb;
  late TestDictionary dictionary;
  late LocalDictionaryRepository dictionaryRepository;
  late SqliteOfficialBookRepository repository;
  late SequentialIdGenerator ids;
  late FixedClock clock;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_library_');
    testDb = await TestDatabase.create();
    dictionary = await TestDictionary.build(dir);
    dictionaryRepository = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => dictionary.bytes,
    );
    ids = SequentialIdGenerator('lib');
    clock = FixedClock(DateTime(2026, 12, 17, 9));
    repository = SqliteOfficialBookRepository(
      database: testDb.database,
      dictionary: dictionaryRepository,
      ids: ids,
      clock: clock,
    );
  });

  tearDown(() async {
    await dictionaryRepository.close();
    await testDb.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('词书库初始状态：六本模板 -> 这里两本，全部未添加，词量取入库实测', () async {
    final cards = await repository.list();
    expect(cards.length, 2);
    expect(cards.map((card) => card.title), ['四级核心', '六级核心']);
    expect(cards.every((card) => card.status == OfficialBookStatus.notAdded), isTrue);
    expect(cards[0].wordCount, 4);
    expect(cards[1].wordCount, 4);
    expect(cards[0].subtitle, contains('ECDICT'));
  });

  test('加入计划：落成本地词书与词条，重复加入被拦截', () async {
    final result = await repository.addToPlan('official_cet4');
    expect(result.resumed, isFalse);
    expect(result.wordCount, 4);

    final db = await testDb.database.database;
    final book = (await db.query('word_book', where: 'id = ?', whereArgs: [result.userBookId])).first;
    expect(book['source_book_id'], 'official_cet4');
    expect(book['state'], 'active');

    final items = await db.query('word_item', where: 'word_book_id = ?', whereArgs: [result.userBookId]);
    expect(items.length, 4);
    final definitions = await db.rawQuery(
      '''SELECT d.source FROM word_definition d
         JOIN word_item i ON i.id = d.word_item_id
         WHERE i.word_book_id = ?''',
      [result.userBookId],
    );
    expect(definitions, isNotEmpty);
    expect(definitions.every((row) => row['source'] == 'local_dict'), isTrue);

    await expectLater(
      repository.addToPlan('official_cet4'),
      throwsA(isA<ValidationFailure>().having((e) => e.message, 'message', contains('已经在计划中'))),
    );

    final cards = await repository.list();
    expect(cards.first.status, OfficialBookStatus.active);
    expect(cards.first.learned, 0);
  });

  test('跨书重叠：第二本加入时统计与第一本的交集', () async {
    await repository.addToPlan('official_cet4');
    final result = await repository.addToPlan('official_cet6');
    expect(result.overlaps.length, 1);
    expect(result.overlaps.first.bookName, '四级核心');
    expect(result.overlaps.first.count, 2, reason: 'abandon / ability 两词重叠');
    expect(result.toastMessage, contains('进度各自独立'));

    final cards = await repository.list();
    final cet6 = cards.firstWhere((card) => card.id == 'official_cet6');
    expect(cet6.overlapNotice, contains('与《四级核心》重叠 2 词'));
  });

  test('官方词书只读：不能改名、不能补释义', () async {
    final result = await repository.addToPlan('official_cet4');
    final bookRepository = SqliteWordBookRepository(
      database: testDb.database,
      ids: ids,
      clock: clock,
    );
    await expectLater(
      bookRepository.rename(result.userBookId, '我自己改名'),
      throwsA(isA<ValidationFailure>().having((e) => e.message, 'message', contains('只读'))),
    );

    final itemRepository = SqliteWordItemRepository(testDb.database, clock: clock, ids: ids);
    final item = (await itemRepository.pageByBook(result.userBookId, limit: 1)).first;
    await expectLater(
      itemRepository.addDefinition(wordItemId: item.id, text: '我的释义'),
      throwsA(isA<ValidationFailure>().having((e) => e.message, 'message', contains('官方词书不能修改'))),
    );
  });

  test('词书分层：完整版/核心版单独成书、进度独立、书名带 ·核心', () async {
    var cards = await repository.list();
    final before = cards.firstWhere((card) => card.id == 'official_cet4');
    expect(before.coreWordCount, 4, reason: '测试词典只有 4 词，核心版不超过总量');
    expect(before.coreStatus, OfficialBookStatus.notAdded);

    final core = await repository.addToPlan(
      'official_cet4',
      edition: BookEdition.core,
    );
    expect(core.title, '四级核心·核心');
    expect(core.edition, BookEdition.core);
    final db = await testDb.database.database;
    final coreBook = (await db.query(
      'word_book',
      where: 'id = ?',
      whereArgs: [core.userBookId],
    )).single;
    expect(coreBook['name'], '四级核心·核心');
    expect(coreBook['edition'], 'core');
    expect(coreBook['source_book_id'], 'official_cet4');

    final full = await repository.addToPlan('official_cet4');
    expect(full.userBookId, isNot(core.userBookId), reason: '两版各是一本书');
    expect(full.edition, BookEdition.full);

    cards = await repository.list();
    var cet4 = cards.firstWhere((card) => card.id == 'official_cet4');
    expect(cet4.status, OfficialBookStatus.active);
    expect(cet4.coreStatus, OfficialBookStatus.active);
    expect(cet4.coreUserBookId, core.userBookId);
    expect(cet4.subtitle, contains('完整 4 词'));
    expect(cet4.subtitle, contains('核心 4 词'));

    // 进度完全独立：只推进核心版的 abandon。
    await db.update(
      'word_item',
      {'status': 'review'},
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [core.userBookId, 'abandon'],
    );
    cards = await repository.list();
    cet4 = cards.firstWhere((card) => card.id == 'official_cet4');
    expect(cet4.coreLearned, 1);
    expect(cet4.learned, 0);

    await expectLater(
      repository.addToPlan('official_cet4', edition: BookEdition.core),
      throwsA(
        isA<ValidationFailure>().having(
          (e) => e.message,
          'message',
          contains('已经在计划中'),
        ),
      ),
    );
  });

  test('移出计划只改状态：进度与错词保留，重新加入接着学', () async {
    final added = await repository.addToPlan('official_cet4');
    final db = await testDb.database.database;
    await db.update(
      'word_item',
      {'status': 'review', 'last_review_correct': 0, 'wrong_at': 100},
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [added.userBookId, 'abandon'],
    );

    await repository.removeFromPlan(added.userBookId);
    var cards = await repository.list();
    var cet4 = cards.firstWhere((card) => card.id == 'official_cet4');
    expect(cet4.status, OfficialBookStatus.removed);
    expect(cet4.learned, 1);

    final keptItems =
        await db.query('word_item', where: 'word_book_id = ?', whereArgs: [added.userBookId]);
    expect(keptItems.length, 4, reason: '移出不删词条');

    final resumed = await repository.addToPlan('official_cet4');
    expect(resumed.resumed, isTrue);
    expect(resumed.userBookId, added.userBookId);
    expect(resumed.learnedBefore, 1);
    expect(resumed.toastMessage, contains('上次学到 1/4'));

    cards = await repository.list();
    cet4 = cards.firstWhere((card) => card.id == 'official_cet4');
    expect(cet4.status, OfficialBookStatus.active);
    expect(cet4.learned, 1);

    final afterItems =
        await db.query('word_item', where: 'word_book_id = ?', whereArgs: [added.userBookId]);
    expect(afterItems.length, 4, reason: '重新加入不重复落词');
  });

  test('多词书进度隔离：同一单词在两本书中互不影响', () async {
    final cet4 = await repository.addToPlan('official_cet4');
    final cet6 = await repository.addToPlan('official_cet6');
    final db = await testDb.database.database;
    await db.update(
      'word_item',
      {'status': 'review', 'last_review_correct': 0},
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [cet4.userBookId, 'abandon'],
    );

    final cet6Abandon = (await db.query(
      'word_item',
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [cet6.userBookId, 'abandon'],
    ))
        .single;
    expect(cet6Abandon['status'], 'new');
    expect(cet6Abandon['last_review_correct'], isNull);

    final cards = await repository.list();
    expect(cards.firstWhere((card) => card.id == 'official_cet4').learned, 1);
    expect(cards.firstWhere((card) => card.id == 'official_cet6').learned, 0);
  });

  test('词书库卡片的待复习数排除已斩词，与计划页口径一致', () async {
    final added = await repository.addToPlan('official_cet4');
    final db = await testDb.database.database;
    // 一个到期词 + 一个到期但已斩的词。
    await db.update(
      'word_item',
      {'status': 'review', 'next_review_at': 1000},
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [added.userBookId, 'abandon'],
    );
    await db.update(
      'word_item',
      {'status': 'review', 'next_review_at': 1000, 'cut_at': 2000},
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [added.userBookId, 'ability'],
    );

    final cards = await repository.list();
    final cet4 = cards.firstWhere((card) => card.id == 'official_cet4');
    expect(cet4.dueCount, 1, reason: '斩掉的词不进待复习，与计划页/统计页一致');
    expect(cet4.learned, 2, reason: '已学计数仍包含斩词，历史不丢');
  });

  test('移出后再删除：active 状态不允许直接删除', () async {
    final added = await repository.addToPlan('official_cet4');
    final bookRepository = SqliteWordBookRepository(
      database: testDb.database,
      ids: ids,
      clock: clock,
    );
    await expectLater(
      bookRepository.softDelete(added.userBookId),
      throwsA(isA<ValidationFailure>().having((e) => e.message, 'message', contains('先移出计划'))),
    );
    await repository.removeFromPlan(added.userBookId);
    await bookRepository.softDelete(added.userBookId);
    final cards = await repository.list();
    expect(cards.first.status, OfficialBookStatus.notAdded);
  });

  test('官方词书：position 按内置词频顺序，出词顺序与词库一致', () async {
    final entries = await dictionaryRepository.officialBookEntries('official_cet4');
    final added = await repository.addToPlan('official_cet4');
    final itemRepository = SqliteWordItemRepository(testDb.database, clock: clock, ids: ids);
    final queue = await itemRepository.newQueue(added.userBookId, limit: 10);
    expect(queue.map((item) => item.word).toList(), entries.map((e) => e.word).toList());
    expect(queue.map((item) => item.position).toList(), [0, 1, 2, 3]);
  });
}
