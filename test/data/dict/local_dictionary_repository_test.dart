import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/data/dict/local_dictionary_repository.dart';

const String _dictSchema = '''
CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE entry (
  word_key TEXT PRIMARY KEY,
  word TEXT NOT NULL,
  phonetic TEXT,
  defs_json TEXT NOT NULL,
  license TEXT
);
''';

Future<String> buildSampleDictionary(Directory dir) async {
  sqfliteFfiInit();
  final path = p.join(dir.path, 'sample_dict.db');
  final db = await databaseFactoryFfi.openDatabase(
    path,
    options: OpenDatabaseOptions(
      version: 1,
      onCreate: (db, version) async {
        for (final statement in _dictSchema.split(';')) {
          final sql = statement.trim();
          if (sql.isNotEmpty) await db.execute(sql);
        }
      },
    ),
  );
  await db.insert('meta', {'key': 'dict_version', 'value': '1'});
  await db.insert('meta', {'key': 'word_count', 'value': '3'});
  await db.insert('meta', {'key': 'license', 'value': 'MIT'});
  await db.insert('meta', {'key': 'built_at', 'value': '2026-12-16'});
  await db.insert('entry', {
    'word_key': 'abandon',
    'word': 'abandon',
    'phonetic': "/ə'bændən/",
    'defs_json': '["v. 放弃","n. 放任"]',
    'license': 'MIT',
  });
  await db.insert('entry', {
    'word_key': 'ability',
    'word': 'ability',
    'phonetic': null,
    'defs_json': '["n. 能力"]',
    'license': 'MIT',
  });
  await db.insert('entry', {
    'word_key': 'broken',
    'word': 'broken',
    'phonetic': null,
    'defs_json': 'not-json',
    'license': 'MIT',
  });
  await db.close();
  return path;
}

void main() {
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_dict_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('首次启动从 asset 安装，再打开只读库查询', () async {
    final source = await buildSampleDictionary(dir);
    final bytes = await File(source).readAsBytes();
    final appDir = p.join(dir.path, 'app');
    final repository = LocalDictionaryRepository(
      directoryPath: appDir,
      databaseName: 'dict_v3.db',
      factory: databaseFactoryFfi,
      assetLoader: (assetPath) async {
        expect(assetPath, 'assets/dict/dict_v3.db');
        return Uint8List.fromList(bytes);
      },
    );

    expect(File(p.join(appDir, 'dict_v3.db')).existsSync(), isFalse);
    final found = await repository.lookup(['abandon', 'ability', 'missing']);
    expect(found['abandon'], 'v. 放弃；n. 放任');
    expect(found['ability'], 'n. 能力');
    expect(found.containsKey('missing'), isFalse);

    // 坏 JSON 不抛错、不返回空串，直接当作无释义
    expect(await repository.lookup(['broken']), isEmpty);
    expect(File(p.join(appDir, 'dict_v3.db')).existsSync(), isTrue);
    expect(File(p.join(appDir, 'dict_v3.db.tmp')).existsSync(), isFalse);

    expect(await repository.wordCount(), 3);
    final meta = await repository.meta();
    expect(meta!.dictVersion, '1');
    expect(meta.license, 'MIT');
    expect(meta.builtAt, '2026-12-16');

    await repository.close();
  });

  test('批量查询超过 SQLite 变量上限时自动分块', () async {
    final source = await buildSampleDictionary(dir);
    final repository = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => Uint8List.fromList(await File(source).readAsBytes()),
    );
    final keys = [
      for (var i = 0; i < 1200; i++) 'word_$i',
      'abandon',
    ];
    final found = await repository.lookup(keys);
    expect(found.keys, ['abandon']);
    await repository.close();
  });

  test('重复 key 只查一次，保持结果一致', () async {
    final source = await buildSampleDictionary(dir);
    final repository = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => Uint8List.fromList(await File(source).readAsBytes()),
    );
    final found = await repository.lookup(['ability', 'ability', 'ability']);
    expect(found.length, 1);
    await repository.close();
  });

  test('随包 asset：2 万词以上、MIT、七本官方词书齐备', () async {
    final file = File('assets/dict/dict_v3.db');
    expect(file.existsSync(), isTrue, reason: '请先运行 tool/build_local_dict.py 生成词库');
    expect(File('assets/dict/LICENSE-ECDICT.txt').existsSync(), isTrue);

    final repository = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => Uint8List.fromList(await file.readAsBytes()),
    );
    expect(await repository.wordCount(), greaterThanOrEqualTo(20000));
    final meta = await repository.meta();
    expect(meta!.license, 'MIT');
    expect(meta.source, contains('ECDICT'));

    final found = await repository.lookup(['abandon', 'ability']);
    expect(found['abandon'], contains('放弃'));
    expect(found['ability'], isNotNull);

    final books = await repository.officialBooks();
    expect(books.length, 7);
    expect(
      {for (final book in books) book.title},
      {'四级核心', '六级核心', '考研核心', '托福核心', '雅思核心', '高频核心', '28考研刘晓燕'},
    );
    expect(books.every((book) => book.wordCount > 3000), isTrue);

    final highFreq = books.firstWhere((book) => book.id == 'official_highfreq');
    expect(highFreq.wordCount, 5000);
    final entries = await repository.officialBookEntries(highFreq.id);
    expect(entries.length, 5000);
    expect(entries.first.definitions, isNotEmpty);

    // 0.9：用户导入的《28考研刘晓燕》与六本并列，来源标注不是官方授权。
    final liu = books.firstWhere((book) => book.id == 'official_liuxiaoyan28');
    expect(liu.title, '28考研刘晓燕');
    expect(liu.wordCount, 5059);
    expect(liu.source, '用户导入 · 刘晓燕 28考研');
    expect(liu.license, '非官方授权');
    final liuEntries = await repository.officialBookEntries(liu.id);
    expect(liuEntries.length, 5059);
    expect(
      liuEntries.map((entry) => entry.unitTitle).toSet(),
      {for (var i = 1; i <= 18; i++) 'U$i'},
    );
    expect(liuEntries.where((entry) => entry.unitTitle == 'U18'), hasLength(600));
    expect(liuEntries.first.unitTitle, 'U1');
    await repository.close();
  });
}
