import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/dict/local_dictionary_repository.dart';
import 'package:wordbook/data/library/official_book_repository_sqlite.dart';
import 'package:wordbook/data/repositories/word_item_repository_sqlite.dart';
import 'package:wordbook/data/search/sqlite_search_repository.dart';
import 'package:wordbook/domain/library/official_library.dart';
import 'package:wordbook/domain/search/search.dart';

import '../../helpers/test_database.dart';

const String _bookId = 'official_liuxiaoyan28';

class _FixtureRow {
  const _FixtureRow(this.word, this.unitTitle, this.sectionTitle);

  final String word;
  final String? unitTitle;
  final String? sectionTitle;
}

/// 词表源文件（与 dict_v3 构建时同一份，md5 654446e7d6a1634a78be8465a17b46ce）。
List<_FixtureRow> _parseFixture() {
  final rows = <_FixtureRow>[];
  String? unit;
  String? section;
  for (final line in File('test/fixtures/liuxiaoyan_u1-u18.txt').readAsLinesSync()) {
    final text = line.trim();
    if (text.isEmpty) continue;
    if (text.startsWith('##')) {
      section = text.substring(2).trim();
      continue;
    }
    if (text.startsWith('#')) {
      unit = text.substring(1).trim();
      section = null;
      continue;
    }
    rows.add(_FixtureRow(text.split('|').first.trim(), unit, section));
  }
  return rows;
}

void main() {
  sqfliteFfiInit();

  late Directory dir;
  late TestDatabase testDb;
  late LocalDictionaryRepository dictionary;
  late SqliteOfficialBookRepository official;
  late SqliteWordItemRepository items;
  late SqliteSearchRepository search;
  late SequentialIdGenerator ids;
  late FixedClock clock;
  final fixture = _parseFixture();

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_liu_');
    final asset = File('assets/dict/dict_v3.db');
    expect(asset.existsSync(), isTrue, reason: '先运行 tool/add_liuxiaoyan_book.py');
    final bytes = Uint8List.fromList(await asset.readAsBytes());
    dictionary = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => bytes,
    );
    testDb = await TestDatabase.create();
    ids = SequentialIdGenerator('liu');
    clock = FixedClock(DateTime(2026, 12, 18, 9));
    official = SqliteOfficialBookRepository(
      database: testDb.database,
      dictionary: dictionary,
      ids: ids,
      clock: clock,
    );
    items = SqliteWordItemRepository(testDb.database, clock: clock, ids: ids);
    search = SqliteSearchRepository(
      database: testDb.database,
      dictionary: dictionary,
      ids: ids,
      clock: clock,
    );
  });

  tearDown(() async {
    await dictionary.close();
    await testDb.dispose();
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('资产：《28考研刘晓燕》5059 词 / 18 单元 / U18 600，顺序与 TXT 一致', () async {
    final books = await dictionary.officialBooks();
    expect(books.length, 7);
    final liu = books.firstWhere((book) => book.id == _bookId);
    expect(liu.title, '28考研刘晓燕');
    expect(liu.wordCount, 5059);
    expect(liu.source, '用户导入 · 刘晓燕 28考研');
    expect(liu.license, '非官方授权');
    expect(liu.sortOrder, 7);

    // 原有六本的词量与来源不受影响
    expect(
      {
        for (final book in books)
          if (book.id != _bookId) book.wordCount,
      },
      {3849, 5407, 4801, 6974, 5040, 5000},
    );
    expect(
      books.firstWhere((book) => book.id == 'official_cet4').source,
      'ECDICT (https://github.com/skywind3000/ECDICT)',
    );

    final entries = await dictionary.officialBookEntries(_bookId);
    expect(entries, hasLength(5059));
    expect(entries, hasLength(fixture.length));
    expect(
      entries.map((entry) => entry.word).toList(),
      fixture.map((row) => row.word).toList(),
      reason: '入库顺序必须与 TXT 完全一致',
    );
    expect(
      entries.map((entry) => entry.unitTitle).toList(),
      fixture.map((row) => row.unitTitle).toList(),
    );
    expect(
      entries.map((entry) => entry.sectionTitle).toList(),
      fixture.map((row) => row.sectionTitle).toList(),
    );
    expect(
      entries.map((entry) => entry.unitTitle).toSet(),
      {for (var i = 1; i <= 18; i++) 'U$i'},
    );
    expect(
      entries.where((entry) => entry.unitTitle == 'U18'),
      hasLength(600),
    );
    expect(
      entries
          .where((entry) => entry.unitTitle == 'U18')
          .map((entry) => entry.sectionTitle)
          .toSet(),
      {'aa~dd', 'ee~hh', 'ii~ll', 'mm~pp', 'qq~tt、uu~zz'},
    );
    expect(
      entries.any(
        (entry) => entry.unitTitle == 'U16' && entry.sectionTitle == 'L66',
      ),
      isTrue,
      reason: 'U16 中间有 L66 小节',
    );
    // 释义取自词表原文（n.野心, 雄心, 抱负 / 夙愿）
    expect(entries.first.definitions.join('；'), contains('n.野心'));
  });

  test('加入计划：5059 词、单元小节落库、顺序与 TXT 一致，既有词书不受影响', () async {
    final cet4Before = await official.addToPlan('official_cet4');
    final cet4Items = await items.pageByBook(cet4Before.userBookId, limit: 4000);
    expect(cet4Items, hasLength(3849));

    final added = await official.addToPlan(_bookId);
    expect(added.resumed, isFalse);
    expect(added.wordCount, 5059);

    // 出词队列按 position（即 TXT 顺序），不是字母序
    final loaded = await items.newQueue(added.userBookId, limit: 5100);
    expect(loaded, hasLength(5059));
    expect(
      loaded.map((item) => item.word).toList(),
      fixture.map((row) => row.word).toList(),
    );
    expect(loaded.map((item) => item.position).toList(), List.generate(5059, (i) => i));
    expect(
      loaded.map((item) => item.unitTitle).toList(),
      fixture.map((row) => row.unitTitle).toList(),
    );
    expect(
      loaded.map((item) => item.sectionTitle).toList(),
      fixture.map((row) => row.sectionTitle).toList(),
    );
    expect(loaded.first.definitions, isNotEmpty);

    final units = await items.listUnits(added.userBookId);
    expect(units, hasLength(18));
    expect(units.map((unit) => unit.title).toList(), [
      for (var i = 1; i <= 18; i++) 'U$i',
    ]);
    expect(
      units.firstWhere((unit) => unit.title == 'U18').wordCount,
      600,
    );

    // 已加入的四级词条没有被新书影响
    final cet4After = await items.pageByBook(cet4Before.userBookId, limit: 4000);
    expect(cet4After, hasLength(3849));
    expect(cet4After.map((item) => item.word).toList(), cet4Items.map((item) => item.word).toList());
    expect(cet4After.every((item) => item.unitIndex == 0), isTrue);
  });

  test('移出再重新加入：进度保留、词条不重复', () async {
    final added = await official.addToPlan(_bookId);
    final db = await testDb.database.database;
    await db.update(
      'word_item',
      {'status': 'review', 'last_review_correct': 1},
      where: 'word_book_id = ? AND word_key = ?',
      whereArgs: [added.userBookId, 'ambition'],
    );

    await official.removeFromPlan(added.userBookId);
    var cards = await official.list();
    var liu = cards.firstWhere((card) => card.id == _bookId);
    expect(liu.status, OfficialBookStatus.removed);
    expect(liu.learned, 1);

    final resumed = await official.addToPlan(_bookId);
    expect(resumed.resumed, isTrue);
    expect(resumed.userBookId, added.userBookId);
    expect(resumed.learnedBefore, 1);

    cards = await official.list();
    liu = cards.firstWhere((card) => card.id == _bookId);
    expect(liu.status, OfficialBookStatus.active);

    final count = await items.pageByBook(added.userBookId, limit: 5100);
    expect(count, hasLength(5059), reason: '重新加入不重复落词');
    final units = await items.listUnits(added.userBookId);
    expect(units, hasLength(18), reason: '分组也不重复');
  });

  test('搜索命中新书的词，并标出所属计划词书', () async {
    final added = await official.addToPlan(_bookId);
    final hits = await search.search(SearchQuery.parse('ambition'));
    final hit = hits.firstWhere((item) => item.wordKey == 'ambition');
    expect(hit.planBookNames, contains('28考研刘晓燕'));
    expect(hit.definitions.join('；'), contains('n.野心'));

    // 限定在这本书里搜，同样能命中
    final scoped = await search.search(
      SearchQuery.parse('ambition'),
      bookId: added.userBookId,
    );
    expect(scoped.any((item) => item.wordKey == 'ambition'), isTrue);
  });
}
