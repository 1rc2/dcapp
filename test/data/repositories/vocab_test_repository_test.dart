import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/dict/local_dictionary_repository.dart';
import 'package:wordbook/data/repositories/vocab_test_repository_sqlite.dart';
import 'package:wordbook/domain/study/vocab_estimate.dart';

import '../../helpers/test_database.dart';

/// 0.14 词汇量测评：按词频档抽样，只保留最近 5 次。
void main() {
  late TestDatabase fixture;
  late Directory dictDir;
  late LocalDictionaryRepository dictionary;
  late FixedClock clock;
  late SequentialIdGenerator ids;
  late SqliteVocabTestRepository repository;

  setUp(() async {
    sqfliteFfiInit();
    fixture = await TestDatabase.create();
    dictDir = await Directory.systemTemp.createTemp('dict_vocab_');
    final dictPath = p.join(dictDir.path, 'dict_v3.db');
    final db = await databaseFactoryFfi.openDatabase(dictPath);
    await db.execute(
      'CREATE TABLE entry ('
      'word_key TEXT PRIMARY KEY, word TEXT NOT NULL, word_norm TEXT NOT NULL, '
      'phonetic TEXT, defs_json TEXT NOT NULL, freq_rank INTEGER, license TEXT)',
    );
    // 每个词频档 6 个词，确保每档能抽 5 个。
    for (final band in vocabBands) {
      for (var i = 0; i < 6; i++) {
        final key = 'w${band.index}_$i';
        await db.insert('entry', {
          'word_key': key,
          'word': key,
          'word_norm': key,
          'defs_json': '["释义 $key"]',
          'freq_rank': band.minRank + i,
        });
      }
    }
    await db.close();
    dictionary = LocalDictionaryRepository(
      directoryPath: dictDir.path,
      databaseName: 'dict_v3.db',
      factory: databaseFactoryFfi,
    );
    clock = FixedClock(DateTime(2026, 12, 19, 9));
    ids = SequentialIdGenerator('v');
    repository = SqliteVocabTestRepository(
      database: fixture.database,
      dictionary: dictionary,
      ids: ids,
      clock: clock,
    );
  });

  tearDown(() async {
    await dictionary.close();
    await fixture.dispose();
    if (await dictDir.exists()) await dictDir.delete(recursive: true);
  });

  test('抽样：6 档各 5 词，共 30 词，并返回每档词库规模', () async {
    final sample = await repository.sample();
    expect(sample.words, hasLength(30));
    expect(sample.populations, hasLength(6));
    expect(sample.populations, everyElement(6));
    expect(
      sample.words.map((word) => word.bandIndex).toSet(),
      {0, 1, 2, 3, 4, 5},
    );
    expect(sample.words.every((word) => word.definition.isNotEmpty), isTrue);
  });

  test('保存测评：只保留最近 5 次', () async {
    for (var i = 0; i < 6; i++) {
      final takenAt = clock.now().add(Duration(minutes: i));
      await repository.save(
        VocabTestRecord(
          id: 'r$i',
          takenAt: takenAt,
          low: 1000 + i * 100,
          high: 1200 + i * 100,
          point: 1100 + i * 100,
          known: 10,
          unsure: 10,
          unknown: 10,
          bands: [
            for (final band in vocabBands)
              VocabBandStat(
                band: band,
                population: 6,
                answered: 5,
                known: 2,
                unsure: 1,
              ),
          ],
        ),
      );
    }

    final history = await repository.history();
    expect(history, hasLength(5));
    expect(history.first.id, 'r5', reason: '最新一次排最前');
    expect(history.map((record) => record.id), isNot(contains('r0')));

    final db = await fixture.database.database;
    expect(
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM vocab_test')),
      5,
    );
    // 测评不产生任何词书 / 调度数据。
    expect(
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM word_item')),
      0,
    );
    expect(
      Sqflite.firstIntValue(await db.rawQuery('SELECT COUNT(*) FROM review_log')),
      0,
    );
  });

  test('历史记录能还原分档明细', () async {
    await repository.save(
      VocabTestRecord(
        id: 'r1',
        takenAt: clock.now(),
        low: 4200,
        high: 5100,
        point: 4650,
        known: 20,
        unsure: 5,
        unknown: 5,
        bands: [
          for (final band in vocabBands)
            VocabBandStat(
              band: band,
              population: 1000,
              answered: 5,
              known: 3,
              unsure: 1,
            ),
        ],
      ),
    );
    final record = (await repository.history()).single;
    expect(record.low, 4200);
    expect(record.high, 5100);
    expect(record.bands, hasLength(6));
    expect(record.bands.first.known, 3);
    expect(record.bands.first.unsure, 1);
    expect(record.bands.first.population, 1000);
    expect(record.rangeLabel, '4,200–5,100');
  });
}
