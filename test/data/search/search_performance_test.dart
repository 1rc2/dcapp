import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/dict/local_dictionary_repository.dart';
import 'package:wordbook/data/search/sqlite_search_repository.dart';
import 'package:wordbook/domain/search/search.dart';

import '../../helpers/test_database.dart';

/// 性能口径（05 文档 §5.6 / 04 AC-1906、AC-1916）：
///   * 2 万词库首次搜索（含打开只读库）< 300ms；
///   * 连续输入单次查询 ≤ 150ms。
///
/// 这里用随包真实词库跑，不含一次性 asset 安装（安装只在首启发生）。
void main() {
  sqfliteFfiInit();

  late Directory dir;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('wordbook_search_perf_');
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('2 万词词库：冷启动首次搜索 < 300ms，后续单次 ≤ 150ms', () async {
    final asset = File(p.join('assets', 'dict', 'dict_v3.db'));
    expect(asset.existsSync(), isTrue);
    final bytes = Uint8List.fromList(await asset.readAsBytes());
    final dictionary = LocalDictionaryRepository(
      directoryPath: p.join(dir.path, 'app'),
      factory: databaseFactoryFfi,
      assetLoader: (_) async => bytes,
    );
    await dictionary.ensureInstalled();

    final testDb = await TestDatabase.create();
    final repository = SqliteSearchRepository(
      database: testDb.database,
      dictionary: dictionary,
      ids: SequentialIdGenerator('perf'),
      clock: FixedClock(DateTime(2026, 12, 17, 9)),
    );

    final cold = Stopwatch()..start();
    final first = await repository.search(SearchQuery.parse('aban'));
    cold.stop();
    expect(first, isNotEmpty);
    expect(cold.elapsedMilliseconds, lessThan(300), reason: '首次搜索（含打开词库）应 < 300ms');

    final warm = Stopwatch()..start();
    final second = await repository.search(SearchQuery.parse('aband'));
    warm.stop();
    expect(second, isNotEmpty);
    expect(warm.elapsedMilliseconds, lessThanOrEqualTo(150), reason: '单次输入应 ≤ 150ms');

    final chinese = Stopwatch()..start();
    final definitionHits = await repository.search(SearchQuery.parse('放弃'));
    chinese.stop();
    expect(definitionHits, isNotEmpty);
    expect(chinese.elapsedMilliseconds, lessThan(300), reason: '中文释义包含搜索应 < 300ms');

    final capped = await repository.search(SearchQuery.parse('a'));
    expect(capped.length, lessThanOrEqualTo(200), reason: '结果最多 200 条');

    await dictionary.close();
    await testDb.dispose();
  });
}
