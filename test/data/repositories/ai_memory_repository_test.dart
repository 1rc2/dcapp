import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/repositories/ai_memory_repository_sqlite.dart';
import 'package:wordbook/domain/ai/ai_memory.dart';

import '../../helpers/test_database.dart';

AiMemoryDraft _draft({
  AiMemoryKind kind = AiMemoryKind.dailySummary,
  String key = 'daily:2026-12-26',
  String title = '12-26 学习',
  String content = '30 次作答，正确率 80%',
  int weight = 70,
}) {
  return AiMemoryDraft(
    kind: kind,
    memoryKey: key,
    title: title,
    content: content,
    weight: weight,
    source: 'local_stats',
  );
}

void main() {
  late TestDatabase db;
  late SqliteAiMemoryRepository repository;

  setUp(() async {
    db = await TestDatabase.create(name: 'memory.db');
    repository = SqliteAiMemoryRepository(
      database: db.database,
      ids: UuidIdGenerator(),
      clock: FixedClock(DateTime(2026, 12, 26, 21)),
    );
  });

  tearDown(() async {
    await db.dispose();
  });

  test('同一 kind + key 幂等：重复写入只留一条并更新内容', () async {
    await repository.upsert(_draft());
    await repository.upsert(_draft(content: '更新后的摘要'));

    final items = await repository.list();
    expect(items, hasLength(1));
    expect(items.single.content, '更新后的摘要');
    expect(items.single.memoryKey, 'daily:2026-12-26');
  });

  test('不同 kind 可以复用同一个 key', () async {
    await repository.upsert(_draft());
    await repository.upsert(
      _draft(kind: AiMemoryKind.suggestion, key: 'daily:2026-12-26'),
    );
    expect(await repository.list(), hasLength(2));
  });

  test('清除单条后同 key 不会被重建（避免清除失效）', () async {
    await repository.upsert(_draft());
    final item = (await repository.list()).single;
    await repository.delete(item.id);
    expect(await repository.list(), isEmpty);

    // 下次刷新再写同一个 key：尊重用户删除，不复活。
    await repository.upsert(_draft(content: '又写了一次'));
    expect(await repository.list(), isEmpty);
  });

  test('清除全部：所有记忆一起隐藏，之后不重建', () async {
    await repository.upsert(_draft());
    await repository.upsert(
      _draft(kind: AiMemoryKind.weakWord, key: 'word:w1', title: 'abandon'),
    );
    expect(await repository.list(), hasLength(2));

    await repository.clearAll();
    expect(await repository.list(), isEmpty);

    await repository.upsert(_draft());
    await repository.upsert(
      _draft(kind: AiMemoryKind.weakWord, key: 'word:w1', title: 'abandon'),
    );
    expect(await repository.list(), isEmpty);
  });

  test('列表按重要度倒序返回', () async {
    await repository.upsert(_draft(weight: 50, key: 'a', title: '低'));
    await repository.upsert(
      _draft(kind: AiMemoryKind.preference, key: 'b', title: '高', weight: 90),
    );
    final items = await repository.list();
    expect(items.first.title, '高');
    expect(items.last.title, '低');
  });
}
