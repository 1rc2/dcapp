import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/content/sqlite_word_content_repository.dart';

import '../../helpers/test_database.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestDatabase fixture;
  late String asset;
  late int loads;

  setUp(() async {
    fixture = await TestDatabase.create();
    loads = 0;
    asset = [
      {
        't': 'e',
        'k': 'apple',
        'e': 'I eat apples.',
        'z': '我吃苹果。',
        's': 'Tatoeba',
        'l': 'CC BY 2.0 FR',
        'u': 'https://tatoeba.org/en/sentences/show/1',
      },
      {
        't': 'e',
        'k': 'apple',
        'e': 'An apple a day.',
        'z': '一天一苹果。',
        's': 'Tatoeba',
        'l': 'CC BY 2.0 FR',
        'u': 'https://tatoeba.org/en/sentences/show/2',
      },
      {
        't': 'p',
        'k': 'apple',
        'p': 'apple pie',
        'z': '苹果派',
        's': 'ECDICT · MIT',
      },
      {
        't': 'r',
        'r': 'ab-/abs-',
        'm': '离开',
        'n': '拉丁语 ab。',
        'x': 'absent, abstract',
        'v': 'ab|abs',
      },
    ].map(jsonEncode).join('\n');
  });

  tearDown(() async {
    await fixture.dispose();
  });

  SqliteWordContentRepository build({String version = 'test'}) {
    return SqliteWordContentRepository(
      database: fixture.database,
      assetLoader: (_) async {
        loads++;
        return asset;
      },
      contentAsset: 'memory.jsonl',
      seedVersion: version,
    );
  }

  test('首次查询从 asset 铺库：例句按位置、词组与词根可查', () async {
    final repository = build();
    final content = await repository.forWord('apple');

    expect(content.examples, hasLength(2));
    expect(content.examples.first.textEn, 'I eat apples.');
    expect(content.examples.first.attribution, 'Tatoeba · CC BY 2.0 FR');
    expect(content.examples.first.sourceUrl, contains('tatoeba.org'));
    expect(content.phrases.single.phrase, 'apple pie');
    expect(content.roots, isEmpty);
    expect(loads, 1);

    // 词根按词形匹配：absent / abstract 都能命中 ab-/abs-。
    expect((await repository.forWord('absent')).roots.single.root, 'ab-/abs-');
    expect(
      (await repository.forWord('abstract')).roots.single.root,
      'ab-/abs-',
    );
  });

  test('重复查询与再次铺库幂等：不会重复插入', () async {
    final repository = build();
    await repository.forWord('apple');
    await repository.forWord('apple');
    final stats = await repository.stats();
    expect(stats.examples, 2);
    expect(stats.phrases, 1);
    expect(stats.roots, 1);
    expect(loads, 1);

    // 内容版本变化才重铺，重铺后条数不变。
    final upgraded = build(version: 'v2');
    final again = await upgraded.stats();
    expect(again.examples, 2);
    expect(again.phrases, 1);
    expect(again.roots, 1);
    expect(loads, 2);
  });

  test('没有内容的词返回空对象，不抛错', () async {
    final repository = build();
    final content = await repository.forWord('zzz-not-found');
    expect(content.isEmpty, isTrue);
  });

  test('真实 asset 可铺库：条数与许可符合 0.13 数据口径', () async {
    final repository = SqliteWordContentRepository(database: fixture.database);
    final stats = await repository.stats();
    expect(stats.examples, greaterThan(9000));
    expect(stats.phrases, greaterThan(14000));
    expect(stats.roots, 278);

    final content = await repository.forWord('apple');
    expect(content.examples, isNotEmpty);
    expect(content.examples.first.textZh, isNotEmpty);
    expect(content.examples.first.license, 'CC BY 2.0 FR');
    expect(content.examples.first.source, 'Tatoeba');
    expect(content.examples.first.sourceUrl, contains('tatoeba.org'));
  });
}
