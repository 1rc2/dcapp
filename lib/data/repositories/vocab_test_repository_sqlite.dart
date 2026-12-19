import 'dart:convert';

import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../domain/repositories/repositories.dart';
import '../../domain/study/vocab_estimate.dart';
import '../db/app_database.dart';
import '../dict/local_dictionary_repository.dart';

/// 0.14 词汇量快速测评的仓储实现。
///
/// 抽样只读内置词库（独立只读库），结果只写 `vocab_test` 自己的表，
/// 不碰任何词书、进度或调度数据。
class SqliteVocabTestRepository implements VocabTestRepository {
  SqliteVocabTestRepository({
    required AppDatabase database,
    required LocalDictionaryRepository dictionary,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
  })  : _database = database,
        _dictionary = dictionary,
        _ids = ids,
        _clock = clock;

  final AppDatabase _database;
  final LocalDictionaryRepository _dictionary;
  final IdGenerator _ids;
  final Clock _clock;

  @override
  Future<VocabSampleSet> sample({int perBand = 5}) async {
    final words = <VocabSampleWord>[];
    final populations = <int>[];
    for (final band in vocabBands) {
      final population = await _dictionary.countByFreqRange(
        band.minRank,
        band.maxRank,
      );
      populations.add(population);
      final entries = await _dictionary.sampleByFreqRange(
        band.minRank,
        band.maxRank,
        limit: perBand,
      );
      for (final entry in entries) {
        final definition = entry.joinedDefinition.trim();
        if (definition.isEmpty) continue;
        words.add(
          VocabSampleWord(
            word: entry.word,
            definition: definition,
            bandIndex: band.index,
          ),
        );
      }
    }
    return VocabSampleSet(words: words, populations: populations);
  }

  @override
  Future<List<VocabTestRecord>> history({int limit = 5}) async {
    final db = await _database.database;
    final rows = await db.query(
      'vocab_test',
      orderBy: 'taken_at DESC, id DESC',
      limit: limit,
    );
    return rows.map(_recordFromRow).toList(growable: false);
  }

  @override
  Future<void> save(VocabTestRecord record) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      await txn.insert('vocab_test', {
        'id': record.id,
        'taken_at': record.takenAt.millisecondsSinceEpoch,
        'estimated_low': record.low,
        'estimated_high': record.high,
        'known_count': record.known,
        'unsure_count': record.unsure,
        'unknown_count': record.unknown,
        'band_json': jsonEncode([
          for (final band in record.bands)
            {
              'index': band.band.index,
              'population': band.population,
              'answered': band.answered,
              'known': band.known,
              'unsure': band.unsure,
            },
        ]),
      });
      // 只保留最近 5 次（题目要求），旧记录直接删。
      await txn.rawDelete(
        'DELETE FROM vocab_test WHERE id NOT IN ('
        'SELECT id FROM vocab_test ORDER BY taken_at DESC, id DESC LIMIT 5)',
      );
    });
  }

  VocabTestRecord _recordFromRow(Map<String, Object?> row) {
    final bands = <VocabBandStat>[];
    try {
      final decoded = jsonDecode(row['band_json'] as String? ?? '[]');
      if (decoded is List) {
        for (final item in decoded) {
          if (item is! Map) continue;
          final index = (item['index'] as num?)?.toInt() ?? -1;
          final band = vocabBands.firstWhere(
            (candidate) => candidate.index == index,
            orElse: () => vocabBands.first,
          );
          bands.add(
            VocabBandStat(
              band: band,
              population: (item['population'] as num?)?.toInt() ?? 0,
              answered: (item['answered'] as num?)?.toInt() ?? 0,
              known: (item['known'] as num?)?.toInt() ?? 0,
              unsure: (item['unsure'] as num?)?.toInt() ?? 0,
            ),
          );
        }
      }
    } on FormatException {
      // 损坏的历史记录按空档处理，不影响新测评。
    }
    return VocabTestRecord(
      id: row['id'] as String,
      takenAt: _date(row['taken_at']) ?? _clock.now(),
      low: (row['estimated_low'] as num?)?.toInt() ?? 0,
      high: (row['estimated_high'] as num?)?.toInt() ?? 0,
      point: 0,
      known: (row['known_count'] as num?)?.toInt() ?? 0,
      unsure: (row['unsure_count'] as num?)?.toInt() ?? 0,
      unknown: (row['unknown_count'] as num?)?.toInt() ?? 0,
      bands: bands,
    );
  }

  /// 新记录 id（由调用方生成，保证一次测评只落一行）。
  String nextId() => _ids.next();

  static DateTime? _date(Object? value) {
    final millis = (value as num?)?.toInt();
    return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
  }
}
