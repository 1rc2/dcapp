import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show ByteData, rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../../domain/import/import_ports.dart';

/// 内置词库的元信息（来自 asset 内的 meta 表）。
class DictionaryMeta {
  const DictionaryMeta({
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
    this.assetPath = 'assets/dict/dict_v1.db',
    this.databaseName = 'dict_v1.db',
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

  Future<void> close() async {
    await _database?.close();
    _database = null;
  }
}
