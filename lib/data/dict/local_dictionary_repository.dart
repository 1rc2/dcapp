import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../domain/import/import_ports.dart';

/// 内置词库的元信息（来自 asset 内的 meta 表）。
class DictionaryMeta {  const DictionaryMeta({
    required this.schemaVersion,
    required this.dictVersion,
    required this.wordCount,
    required this.license,
    required this.builtAt,
    this.source,
    this.notice,
  });

  final String? schemaVersion;
  final String? dictVersion;
  final String? wordCount;
  final String? license;
  final String? builtAt;
  final String? source;
  final String? notice;
}

/// 词库中的一条词条。官方词书只读展示与「加入计划」时使用。
class DictionaryEntry {
  const DictionaryEntry({
    required this.wordKey,
    required this.word,
    this.wordNorm,
    this.phonetic,
    this.definitions = const [],
    this.freqRank,
    this.unitIndex = 0,
    this.unitTitle,
    this.sectionIndex = 0,
    this.sectionTitle,
  });

  final String wordKey;
  final String word;

  /// 去掉空格/连字符的小写键（`ice cream` = `icecream`），搜索归一化用。
  final String? wordNorm;
  final String? phonetic;
  final List<String> definitions;
  final int? freqRank;

  /// 官方词书内的单元 / 小节（0.9 起；没有分组的书全为 0 / null）。
  final int unitIndex;
  final String? unitTitle;
  final int sectionIndex;
  final String? sectionTitle;

  String get joinedDefinition => definitions.join('；');
}

/// 官方词书模板（来自 dict 资产的 official_book 表）。
class OfficialBookInfo {
  const OfficialBookInfo({
    required this.id,
    required this.title,
    required this.tagRule,
    required this.sortOrder,
    required this.wordCount,
    this.license = 'MIT',
    this.source = 'ECDICT',
  });

  final String id;
  final String title;
  final String tagRule;
  final int sortOrder;
  final int wordCount;
  final String license;
  final String source;
}

/// 某个单词属于哪本官方词书（搜索结果 chips 用）。
class OfficialBookRef {
  const OfficialBookRef({required this.id, required this.title, required this.sortOrder});

  final String id;
  final String title;
  final int sortOrder;
}

/// 本地内置词库：独立只读 SQLite（asset），首次启动复制到应用目录。
///
/// 为什么不用主库表：词库可整体替换、体积大、与用户数据无关，放在主库会
/// 让备份/导出变重，也需要为每次词库升级写迁移。独立库 + dict.version 更省事。
///
/// 查询接口只做「word_key IN (...)」分块查询：SQLite 默认变量上限 999，
/// 这里按 400 一块，1 万词约 25 次索引查询。
class LocalDictionaryRepository implements LocalDictionaryPort {
  LocalDictionaryRepository({
    required this.directoryPath,
    this.assetPath = 'assets/dict/dict_v3.db',
    this.databaseName = 'dict_v3.db',
    DatabaseFactory? factory,
    Future<Uint8List> Function(String assetPath)? assetLoader,
  })  : _factory = factory,
        _assetLoader = assetLoader;

  final String directoryPath;
  final String assetPath;
  final String databaseName;
  final DatabaseFactory? _factory;
  final Future<Uint8List> Function(String assetPath)? _assetLoader;

  Database? _database;

  DatabaseFactory get _resolvedFactory => _factory ?? databaseFactory;

  String get databasePath => p.join(directoryPath, databaseName);

  Future<Database> get _db async {
    if (_database != null) return _database!;
    final file = File(databasePath);
    if (!await file.exists()) {
      await ensureInstalled();
    }
    _database = await _resolvedFactory.openDatabase(
      file.path,
      options: OpenDatabaseOptions(readOnly: true),
    );
    return _database!;
  }

  /// 首次启动把 asset 复制到应用目录。先写临时文件再 rename，避免半截文件被当成完整词库。
  Future<void> ensureInstalled() async {
    final file = File(databasePath);
    if (await file.exists()) return;
    await Directory(directoryPath).create(recursive: true);

    final loader = _assetLoader;
    final Uint8List bytes;
    if (loader != null) {
      bytes = await loader(assetPath);
    } else {
      final ByteData data = await rootBundle.load(assetPath);
      bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    }

    final temp = File('$databasePath.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    await temp.rename(databasePath);
    // 旧版本词库直接删掉，避免升级后占双份空间。
    for (final legacyName in const ['dict_v1.db', 'dict_v2.db']) {
      if (databaseName == legacyName) continue;
      final legacy = File(p.join(directoryPath, legacyName));
      if (await legacy.exists()) await legacy.delete();
    }
  }

  @override
  Future<Map<String, String>> lookup(List<String> wordKeys) async {
    if (wordKeys.isEmpty) return const {};
    final db = await _db;
    final result = <String, String>{};
    final unique = wordKeys.toSet().toList(growable: false);

    const chunkSize = 400;
    for (var start = 0; start < unique.length; start += chunkSize) {
      final end = (start + chunkSize < unique.length) ? start + chunkSize : unique.length;
      final chunk = unique.sublist(start, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db.rawQuery(
        'SELECT word_key, defs_json FROM entry WHERE word_key IN ($placeholders)',
        chunk,
      );
      for (final row in rows) {
        final key = row['word_key'] as String?;
        final json = row['defs_json'] as String?;
        if (key == null || json == null) continue;
        final text = joinDefinitions(json);
        if (text != null) result[key] = text;
      }
    }
    return result;
  }

  /// 词条总量，供「关于」页与自检展示。
  Future<int> wordCount() async {
    final db = await _db;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM entry');
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// 0.14 词汇量测评：某个词频档里的词条总数。
  Future<int> countByFreqRange(int minRank, int maxRank) async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM entry WHERE freq_rank BETWEEN ? AND ?',
      [minRank, maxRank],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// 0.14 词汇量测评：某个词频档内随机抽 [limit] 个词。
  Future<List<DictionaryEntry>> sampleByFreqRange(
    int minRank,
    int maxRank, {
    int limit = 5,
  }) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''SELECT word_key, word, word_norm, phonetic, defs_json, freq_rank
         FROM entry
         WHERE freq_rank BETWEEN ? AND ?
         ORDER BY RANDOM()
         LIMIT ?''',
      [minRank, maxRank, limit],
    );
    return rows.map(_entryFromRow).toList(growable: false);
  }

  /// 词库元信息（版本、许可、构建时间）。
  Future<DictionaryMeta?> meta() async {
    final db = await _db;
    final rows = await db.rawQuery('SELECT key, value FROM meta');
    if (rows.isEmpty) return null;
    final map = <String, String>{
      for (final row in rows) row['key'] as String: row['value'] as String,
    };
    return DictionaryMeta(
      schemaVersion: map['schema_version'],
      dictVersion: map['dict_version'],
      wordCount: map['word_count'],
      license: map['license'],
      builtAt: map['built_at'],
      source: map['source'],
      notice: map['notice'],
    );
  }

  /// `["adj.严重的","v.使适应"]` -> `adj.严重的；v.使适应`（PRD 要求单行展示）。
  static String? joinDefinitions(String json) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is List) {
        final parts = decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
        return parts.isEmpty ? null : parts.join('；');
      }
      if (decoded is String) return decoded.trim().isEmpty ? null : decoded.trim();
    } on FormatException {
      return null;
    }
    return null;
  }

  /// 六本官方词书的模板信息（固定顺序）。
  Future<List<OfficialBookInfo>> officialBooks() async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT id, title, tag_rule, sort_order, word_count, license, source '
      'FROM official_book ORDER BY sort_order ASC',
    );
    return rows
        .map((row) => OfficialBookInfo(
              id: row['id'] as String,
              title: row['title'] as String,
              tagRule: row['tag_rule'] as String? ?? '',
              sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
              wordCount: (row['word_count'] as num?)?.toInt() ?? 0,
              license: row['license'] as String? ?? 'MIT',
              source: row['source'] as String? ?? 'ECDICT',
            ))
        .toList(growable: false);
  }

  /// 某本官方词书的全部词条，按入库时的顺序返回（含单元 / 小节）。
  ///
  /// 释义优先用这本书自己的 defs_json（用户导入词表），没有才回落到 ECDICT。
  Future<List<DictionaryEntry>> officialBookEntries(String bookId) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''SELECT e.word_key, COALESCE(obe.word, e.word) AS word, e.word_norm, e.phonetic,
                COALESCE(obe.defs_json, e.defs_json) AS defs_json, e.freq_rank,
                obe.unit_index, obe.unit_title, obe.section_index, obe.section_title
         FROM official_book_entry obe
         JOIN entry e ON e.word_key = obe.word_key
         WHERE obe.book_id = ?
         ORDER BY obe.seq ASC''',
      [bookId],
    );
    return rows
        .map(
          (row) => DictionaryEntry(
            wordKey: row['word_key'] as String,
            word: row['word'] as String,
            wordNorm: row['word_norm'] as String?,
            phonetic: row['phonetic'] as String?,
            definitions: _parseDefinitions(row['defs_json'] as String?),
            freqRank: (row['freq_rank'] as num?)?.toInt(),
            unitIndex: (row['unit_index'] as num?)?.toInt() ?? 0,
            unitTitle: row['unit_title'] as String?,
            sectionIndex: (row['section_index'] as num?)?.toInt() ?? 0,
            sectionTitle: row['section_title'] as String?,
          ),
        )
        .toList(growable: false);
  }

  Future<DictionaryEntry?> entryByKey(String wordKey) async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT word_key, word, word_norm, phonetic, defs_json, freq_rank FROM entry WHERE word_key = ? LIMIT 1',
      [wordKey],
    );
    return rows.isEmpty ? null : _entryFromRow(rows.first);
  }

  /// 搜索词条：英文完全 / 前缀 / 包含 + 中文释义包含。
  ///
  /// 匹配层级在领域层计算，这里只负责召回候选并限制数量。
  Future<List<DictionaryEntry>> searchEntries({
    required String wordKey,
    required String compact,
    int limit = 500,
    String? bookId,
    bool searchDefinitions = true,
  }) async {
    final db = await _db;
    final keyPrefix = '${_escapeLike(wordKey)}%';
    final compactPrefix = '${_escapeLike(compact)}%';
    final keyContains = '%${_escapeLike(wordKey)}%';
    final compactContains = '%${_escapeLike(compact)}%';
    final definitionContains = '%${_escapeLike(wordKey)}%';
    final definitionClause = searchDefinitions ? "OR e.defs_json LIKE ? ESCAPE '\\'" : '';

    final join = bookId == null
        ? ''
        : 'JOIN official_book_entry obe ON obe.word_key = e.word_key AND obe.book_id = ?';
    final args = <Object?>[
      ?bookId,
      wordKey,
      compact,
      compactPrefix,
      keyPrefix,
      compactContains,
      keyContains,
      if (searchDefinitions) definitionContains,
      limit,
    ];
    final rows = await db.rawQuery(
      '''SELECT e.word_key, e.word, e.word_norm, e.phonetic, e.defs_json, e.freq_rank
         FROM entry e
         $join
         WHERE (e.word_key = ? OR e.word_norm = ?
            OR e.word_norm LIKE ? ESCAPE '\\' OR e.word_key LIKE ? ESCAPE '\\'
            OR e.word_norm LIKE ? ESCAPE '\\' OR e.word_key LIKE ? ESCAPE '\\'
            $definitionClause)
         ORDER BY (e.freq_rank IS NULL), e.freq_rank ASC, e.word_key ASC
         LIMIT ?''',
      args,
    );
    return rows.map(_entryFromRow).toList(growable: false);
  }

  /// 批量查「这些词分别属于哪些官方词书」。
  Future<Map<String, List<OfficialBookRef>>> officialBooksForKeys(
    Iterable<String> wordKeys,
  ) async {
    final unique = wordKeys.toSet().toList(growable: false);
    if (unique.isEmpty) return const {};
    final db = await _db;
    final result = <String, List<OfficialBookRef>>{};
    const chunkSize = 400;
    for (var start = 0; start < unique.length; start += chunkSize) {
      final end = (start + chunkSize < unique.length) ? start + chunkSize : unique.length;
      final chunk = unique.sublist(start, end);
      final placeholders = List.filled(chunk.length, '?').join(',');
      final rows = await db.rawQuery(
        '''SELECT obe.word_key, ob.id, ob.title, ob.sort_order
           FROM official_book_entry obe
           JOIN official_book ob ON ob.id = obe.book_id
           WHERE obe.word_key IN ($placeholders)
           ORDER BY ob.sort_order ASC''',
        chunk,
      );
      for (final row in rows) {
        result
            .putIfAbsent(row['word_key'] as String, () => [])
            .add(OfficialBookRef(
              id: row['id'] as String,
              title: row['title'] as String,
              sortOrder: (row['sort_order'] as num?)?.toInt() ?? 0,
            ));
      }
    }
    return result;
  }

  /// 近似候选：只按前缀召回少量词，由领域层算编辑距离。
  Future<List<DictionaryEntry>> suggestCandidates(String prefix, {int limit = 120}) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''SELECT word_key, word, word_norm, phonetic, defs_json, freq_rank
         FROM entry
         WHERE word_key LIKE ? ESCAPE '\\'
         ORDER BY (freq_rank IS NULL), freq_rank ASC, word_key ASC
         LIMIT ?''',
      ['${_escapeLike(prefix)}%', limit],
    );
    return rows.map(_entryFromRow).toList(growable: false);
  }

  static DictionaryEntry _entryFromRow(Map<String, Object?> row) {
    return DictionaryEntry(
      wordKey: row['word_key'] as String,
      word: row['word'] as String,
      wordNorm: row['word_norm'] as String?,
      phonetic: row['phonetic'] as String?,
      definitions: _parseDefinitions(row['defs_json'] as String?),
      freqRank: (row['freq_rank'] as num?)?.toInt(),
    );
  }

  static List<String> _parseDefinitions(String? json) {
    if (json == null) return const [];
    try {
      final decoded = jsonDecode(json);
      if (decoded is List) {
        return decoded
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(growable: false);
      }
      final text = decoded.toString().trim();
      return text.isEmpty ? const [] : [text];
    } on FormatException {
      return const [];
    }
  }

  static String _escapeLike(String input) =>
      input.replaceAll(r'\', r'\\').replaceAll('%', r'\%').replaceAll('_', r'\_');

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
