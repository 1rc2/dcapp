import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;
import 'package:sqflite/sqflite.dart';

import '../../domain/content/word_content.dart';
import '../db/app_database.dart';

/// 内容线仓储：把 asset 里的 JSONL 一次性铺进主库三张展示表。
///
/// 为什么落主库而不是读 asset：词根匹配与「按词查内容」都要走索引查询；
/// 三张表只存展示数据、不参与调度，备份里多出来的体积有限。
/// 铺设用 `app_setting.content.seed_version` 做幂等标记，升级内容版本才重铺。
class SqliteWordContentRepository implements WordContentRepository {
  SqliteWordContentRepository({
    required AppDatabase database,
    Future<String> Function(String path)? assetLoader,
    this.contentAsset = 'assets/content/content_v1.jsonl',
    this.seedVersion = '1',
  }) : _database = database,
       _assetLoader = assetLoader;

  final AppDatabase _database;
  final Future<String> Function(String path)? _assetLoader;
  final String contentAsset;
  final String seedVersion;

  static const _seedKey = 'content.seed_version';

  bool _seeded = false;
  Future<void>? _seeding;
  List<WordRoot>? _roots;

  @override
  Future<void> ensureSeeded() {
    if (_seeded) return Future<void>.value();
    return _seeding ??= _seed().whenComplete(() => _seeding = null);
  }

  Future<void> _seed() async {
    final db = await _database.database;
    final rows = await db.query(
      'app_setting',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: const [_seedKey],
      limit: 1,
    );
    if (rows.isNotEmpty && rows.first['value'] == seedVersion) {
      _seeded = true;
      return;
    }

    final loader = _assetLoader ?? rootBundle.loadString;
    final raw = await loader(contentAsset);
    final examples = <List<Object?>>[];
    final phrases = <List<Object?>>[];
    final roots = <List<Object?>>[];
    final exampleCount = <String, int>{};
    final phraseCount = <String, int>{};

    for (final line in const LineSplitter().convert(raw)) {
      if (line.isEmpty) continue;
      final decoded = jsonDecode(line);
      if (decoded is! Map<String, Object?>) continue;
      switch (decoded['t']) {
        case 'e':
          final key = decoded['k'] as String? ?? '';
          if (key.isEmpty) continue;
          final position = exampleCount[key] ?? 0;
          if (position >= 4) continue;
          exampleCount[key] = position + 1;
          examples.add([
            key,
            decoded['e'] as String? ?? '',
            decoded['z'] as String? ?? '',
            decoded['s'] as String? ?? 'Tatoeba',
            decoded['l'] as String? ?? 'CC BY 2.0 FR',
            decoded['u'] as String?,
            position,
          ]);
        case 'p':
          final key = decoded['k'] as String? ?? '';
          if (key.isEmpty) continue;
          final position = phraseCount[key] ?? 0;
          if (position >= 4) continue;
          phraseCount[key] = position + 1;
          phrases.add([
            key,
            decoded['p'] as String? ?? '',
            decoded['z'] as String? ?? '',
            decoded['s'] as String? ?? 'ECDICT · MIT',
            position,
          ]);
        case 'r':
          final root = decoded['r'] as String? ?? '';
          if (root.isEmpty) continue;
          roots.add([
            root,
            decoded['m'] as String? ?? '',
            decoded['n'] as String?,
            decoded['x'] as String?,
            decoded['v'] as String? ?? '',
          ]);
      }
    }

    await db.transaction((txn) async {
      await txn.delete('example_sentence');
      await txn.delete('word_phrase');
      await txn.delete('word_root');
      await _insertAll(txn, 'example_sentence', [
        'word_key',
        'text_en',
        'text_zh',
        'source',
        'license',
        'source_url',
        'position',
      ], examples);
      await _insertAll(txn, 'word_phrase', [
        'word_key',
        'phrase',
        'meaning',
        'source',
        'position',
      ], phrases);
      await _insertAll(txn, 'word_root', [
        'root',
        'meaning',
        'note',
        'examples',
        'variants',
      ], roots);
      await txn.insert('app_setting', {
        'key': _seedKey,
        'value': seedVersion,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    });
    _seeded = true;
    _roots = null;
  }

  Future<void> _insertAll(
    DatabaseExecutor txn,
    String table,
    List<String> columns,
    List<List<Object?>> rows,
  ) async {
    const chunk = 400;
    for (var start = 0; start < rows.length; start += chunk) {
      final end = start + chunk < rows.length ? start + chunk : rows.length;
      final batch = txn.batch();
      for (var i = start; i < end; i++) {
        batch.insert(table, {
          for (var c = 0; c < columns.length; c++) columns[c]: rows[i][c],
        });
      }
      await batch.commit(noResult: true);
    }
  }

  @override
  Future<WordContent> forWord(String wordKey) async {
    await ensureSeeded();
    final db = await _database.database;
    final exampleRows = await db.query(
      'example_sentence',
      where: 'word_key = ?',
      whereArgs: [wordKey],
      orderBy: 'position ASC',
      limit: 4,
    );
    final phraseRows = await db.query(
      'word_phrase',
      where: 'word_key = ?',
      whereArgs: [wordKey],
      orderBy: 'position ASC',
      limit: 4,
    );
    final roots = await _allRoots();
    return WordContent(
      examples: [
        for (final row in exampleRows)
          ExampleSentence(
            wordKey: row['word_key'] as String,
            textEn: row['text_en'] as String,
            textZh: row['text_zh'] as String,
            source: row['source'] as String,
            license: row['license'] as String,
            sourceUrl: row['source_url'] as String?,
          ),
      ],
      phrases: [
        for (final row in phraseRows)
          WordPhrase(
            wordKey: row['word_key'] as String,
            phrase: row['phrase'] as String,
            meaning: row['meaning'] as String,
            source: row['source'] as String,
          ),
      ],
      roots: matchRoots(roots, wordKey),
    );
  }

  Future<List<WordRoot>> _allRoots() async {
    final cached = _roots;
    if (cached != null) return cached;
    final db = await _database.database;
    final rows = await db.query('word_root', orderBy: 'root ASC');
    final roots = [
      for (final row in rows)
        WordRoot(
          root: row['root'] as String,
          meaning: row['meaning'] as String,
          note: row['note'] as String?,
          examples: row['examples'] as String?,
          variants: (row['variants'] as String? ?? '')
              .split('|')
              .where((value) => value.isNotEmpty)
              .toList(growable: false),
        ),
    ];
    _roots = roots;
    return roots;
  }

  @override
  Future<Map<String, WordExample>> firstExamplesFor(
    Iterable<String> wordKeys,
  ) async {
    final keys = wordKeys.where((key) => key.isNotEmpty).toSet().toList();
    if (keys.isEmpty) return const {};
    await ensureSeeded();
    final db = await _database.database;
    final result = <String, WordExample>{};
    const chunk = 400;
    for (var start = 0; start < keys.length; start += chunk) {
      final end = start + chunk < keys.length ? start + chunk : keys.length;
      final slice = keys.sublist(start, end);
      final placeholders = List.filled(slice.length, '?').join(',');
      final rows = await db.rawQuery(
        'SELECT word_key, text_en, text_zh FROM example_sentence '
        'WHERE word_key IN ($placeholders) AND position = 0',
        slice,
      );
      for (final row in rows) {
        final text = (row['text_en'] as String? ?? '').trim();
        if (text.isEmpty) continue;
        result[row['word_key'] as String] = WordExample(
          textEn: text,
          textZh: (row['text_zh'] as String? ?? '').trim(),
        );
      }
    }
    return result;
  }

  @override
  Future<ContentStats> stats() async {
    await ensureSeeded();
    final db = await _database.database;
    Future<int> count(String table) async {
      final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $table');
      return (rows.first['c'] as num?)?.toInt() ?? 0;
    }

    return ContentStats(
      examples: await count('example_sentence'),
      phrases: await count('word_phrase'),
      roots: await count('word_root'),
    );
  }
}
