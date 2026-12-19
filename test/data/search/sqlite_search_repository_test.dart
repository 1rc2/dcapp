import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/core/text/word_normalizer.dart';
import 'package:wordbook/data/dict/local_dictionary_repository.dart';
import 'package:wordbook/data/library/official_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_book_repository_sqlite.dart';
import 'package:wordbook/data/search/sqlite_search_repository.dart';
import 'package:wordbook/domain/search/search.dart';

import '../../helpers/test_database.dart';
import '../../helpers/test_dictionary.dart';

void main() {
  sqfliteFfiInit();

  late Directory dir;
  late TestDatabase testDb;
  late TestDictionary dictionary;
  late LocalDictionaryRepository dictionaryRepository;
  late SqliteSearchRepository searchRepository;
  late SqliteOfficialBookRepository officialRepository;
  late SqliteWordBookRepository bookRepository;
  late SequentialIdGenerator ids;
  late FixedClock clock;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_search_');
    testDb = await TestDatabase.create();
    dictionary = await TestDictionary.build(dir);
    dictionaryRepository = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => dictionary.bytes,
    );
    ids = SequentialIdGenerator('search');
    clock = FixedClock(DateTime(2026, 12, 17, 9));
    searchRepository = SqliteSearchRepository(
      database: testDb.database,
      dictionary: dictionaryRepository,
      ids: ids,
      clock: clock,
    );
    officialRepository = SqliteOfficialBookRepository(
      database: testDb.database,
      dictionary: dictionaryRepository,
      ids: ids,
      clock: clock,
    );
    bookRepository = SqliteWordBookRepository(database: testDb.database, ids: ids, clock: clock);
  });

  tearDown(() async {
    await dictionaryRepository.close();
    await testDb.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  Future<List<SearchHit>> search(String raw, {String? bookId, String? sourceBookId, bool userOnly = false}) {
    return searchRepository.search(
      SearchQuery.parse(raw),
      bookId: bookId,
      sourceBookId: sourceBookId,
      userBooksOnly: userOnly,
    );
  }

  Future<String> insertUserBookWithWord(String word, String definition) async {
    final book = await bookRepository.create(name: '我的词书');
    final db = await testDb.database.database;
    final now = clock.now().millisecondsSinceEpoch;
    final itemId = ids.next();
    await db.insert('word_item', {
      'id': itemId,
      'word_book_id': book.id,
      'word': word,
      'word_key': normalizeWordKey(word),
      'status': 'new',
      'ease_factor': 2.5,
      'interval_days': 0,
      'repetitions': 0,
      'lapses': 0,
      'created_at': now,
      'updated_at': now,
    });
    await db.insert('word_definition', {
      'id': ids.next(),
      'word_item_id': itemId,
      'text': definition,
      'source': 'user_import',
      'position': 0,
      'text_key': normalizeDefinitionKey(definition),
      'created_at': now,
      'updated_at': now,
    });
    return book.id;
  }

  test('匹配层级：完全 > 前缀 > 包含 > 中文释义包含', () async {
    expect((await search('abandon')).first.wordKey, 'abandon');
    expect((await search('aban')).map((hit) => hit.wordKey), ['abandon']);
    expect((await search('band')).map((hit) => hit.wordKey), ['band', 'abandon']);
    expect((await search('放弃')).first.wordKey, 'abandon');
    expect((await search('放弃')).first.matchKind, SearchMatchKind.definition);
  });

  test('归一化：大小写、全角、空格/连字符', () async {
    expect((await search('ＡＢＡＮ')).first.wordKey, 'abandon');
    expect((await search('  AbAnDoN  ')).first.wordKey, 'abandon');
    final ice = await search('icecream');
    expect(ice.first.wordKey, 'ice cream');
    expect(ice.first.matchKind, SearchMatchKind.exact);
    expect((await search('ICE CREAM')).first.wordKey, 'ice cream');
  });

  test('排序：在计划的词优先于词频，再按词频与字母序', () async {
    var hits = await search('app');
    expect(hits.map((hit) => hit.wordKey), ['apple', 'apply']);

    await officialRepository.addToPlan('official_cet6');
    hits = await search('app');
    expect(hits.first.wordKey, 'apply', reason: 'apply 已在计划，优先于更高频的 apple');
    expect(hits.first.inPlan, isTrue);
    expect(hits.first.planBookNames, ['六级核心']);

    final again = await search('app');
    expect(again.map((hit) => hit.wordKey), hits.map((hit) => hit.wordKey));
  });

  test('我的词书参与搜索，并给出已在计划/已学标记', () async {
    await insertUserBookWithWord('husband', 'n. 丈夫');
    final hits = await search('band');
    expect(hits.map((hit) => hit.wordKey), ['band', 'husband', 'abandon']);
    final husband = hits.firstWhere((hit) => hit.wordKey == 'husband');
    expect(husband.inPlan, isTrue);
    expect(husband.planBookNames, ['我的词书']);
    expect(husband.fromDictionary, isFalse);
    expect(husband.definitions, ['n. 丈夫']);
  });

  test('词书内搜索：只返回该词书的词', () async {
    final added = await officialRepository.addToPlan('official_cet4');
    final hits = await search('a', bookId: added.userBookId);
    expect(hits.map((hit) => hit.wordKey).toSet(), {'abandon', 'ability', 'apple', 'banana'});
    expect(hits.any((hit) => hit.wordKey == 'apply'), isFalse);
  });

  test('斩词不删词条：搜索仍命中，并带「已斩」状态', () async {
    final bookId = await insertUserBookWithWord('husband', 'n. 丈夫');
    final db = await testDb.database.database;
    await db.update(
      'word_item',
      {'cut_at': clock.now().millisecondsSinceEpoch},
      where: 'word_book_id = ?',
      whereArgs: [bookId],
    );
    final hits = await search('husband');
    expect(hits, isNotEmpty);
    expect(hits.first.wordKey, 'husband');
    expect(hits.first.isCut, isTrue);
    expect(hits.first.cutBookNames, ['我的词书']);
    expect(hits.first.inPlan, isTrue);
  });

  test('个人词书内搜索：不混入内置词库的其他词', () async {
    final bookId = await insertUserBookWithWord('husband', 'n. 丈夫');
    final hits = await search('band', bookId: bookId);
    expect(hits.map((hit) => hit.wordKey), ['husband']);
  });

  test('官方词书 chip：未加入计划也能限定范围', () async {
    final hits = await search('ab', sourceBookId: 'official_cet6');
    expect(hits.map((hit) => hit.wordKey).toSet(), {'abandon', 'ability'});
    expect(hits.every((hit) => hit.officialBooks.any((book) => book.title == '六级核心')), isTrue);
  });

  test('只搜我的词书', () async {
    await insertUserBookWithWord('husband', 'n. 丈夫');
    final hits = await search('husband', userOnly: true);
    expect(hits.length, 1);
    expect(hits.first.wordKey, 'husband');
    final dictionaryHits = await search('abandon', userOnly: true);
    expect(dictionaryHits, isEmpty);
  });

  test('无结果时给出编辑距离内的候选', () async {
    expect(await searchRepository.suggest('abandan'), 'abandon');
    expect(await searchRepository.suggest('zzzzzz'), isNull);
  });

  test('用搜索结果新建词书：预填 1 词，来源保持内置词库', () async {
    final hit = (await search('abandon')).first;
    final bookId = await searchRepository.createBookWithWord(hit);

    final db = await testDb.database.database;
    final book = (await db.query('word_book', where: 'id = ?', whereArgs: [bookId])).single;
    expect(book['name'], '我的词书 1');
    expect(book['source_book_id'], isNull);
    final items = await db.query('word_item', where: 'word_book_id = ?', whereArgs: [bookId]);
    expect(items.length, 1);
    expect(items.first['word_key'], 'abandon');
    final defs = await db.query('word_definition', where: 'word_item_id = ?', whereArgs: [items.first['id']]);
    expect(defs, isNotEmpty);
    expect(defs.first['source'], 'local_dict');
  });
}
