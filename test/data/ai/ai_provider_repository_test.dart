import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/failure.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/ai/ai_provider_repository_sqlite.dart';
import 'package:wordbook/domain/ai/ai_provider.dart';
import 'package:wordbook/platform/secure/key_store.dart';

import '../../helpers/test_database.dart';

class _MemoryKeyStore implements SecureKeyStore {
  final Map<String, String> values = {};
  bool failReads = false;

  @override
  Future<void> delete(String ref) async => values.remove(ref);

  @override
  Future<String?> read(String ref) async {
    if (failReads) throw StateError('keystore unavailable');
    return values[ref];
  }

  @override
  Future<void> write(String ref, String value) async => values[ref] = value;
}

void main() {
  late TestDatabase database;
  late _MemoryKeyStore keyStore;
  late SqliteAiProviderRepository repository;

  setUp(() async {
    database = await TestDatabase.create(name: 'ai.db');
    keyStore = _MemoryKeyStore();
    repository = SqliteAiProviderRepository(
      database: database.database,
      keyStore: keyStore,
      ids: UuidIdGenerator(),
    );
  });

  tearDown(() async {
    await database.dispose();
  });

  AiProviderDraft draft({
    String id = 'deepseek',
    String model = 'deepseek-chat',
  }) {
    return AiProviderDraft(
      providerId: id,
      displayName: id,
      baseUrl: 'https://api.deepseek.com/v1/',
      model: model,
    );
  }

  test('Key 只进安全存储：库里只有 key_ref', () async {
    const key = 'sk-very-secret-1234567890';
    final config = await repository.save(draft(), apiKey: key);

    final db = await database.database.database;
    final rows = await db.query('ai_provider_config');
    expect(rows, hasLength(1));
    final row = rows.first;
    expect(row['key_ref'], SqliteAiProviderRepository.keyRefFor(config.id));
    expect(row.toString(), isNot(contains(key)));
    expect(keyStore.values[row['key_ref']], key);
    expect(await repository.readKey(config), key);
  });

  test('同一时间只有一条启用配置', () async {
    final first = await repository.save(draft(), apiKey: 'sk-11111111');
    final second = await repository.save(
      AiProviderDraft(
        providerId: 'openai',
        displayName: 'openai',
        baseUrl: 'https://api.openai.com/v1',
        model: 'gpt-4o-mini',
      ),
      apiKey: 'sk-22222222',
    );

    expect((await repository.active())?.id, second.id);
    final all = await repository.list();
    expect(all.where((config) => config.isActive), hasLength(1));
    expect(all.firstWhere((config) => config.id == first.id).isActive, isFalse);
  });

  test('重复保存同一预设复用记录，不重复堆配置、不丢 Key', () async {
    const key = 'sk-33333333';
    final first = await repository.save(draft(), apiKey: key);
    final second = await repository.save(
      draft(model: 'deepseek-reasoner'),
      apiKey: null,
    );

    expect(second.id, first.id);
    expect(second.model, 'deepseek-reasoner');
    expect(await repository.readKey(second), key);
    expect(await repository.list(), hasLength(1));
  });

  test('清除配置：删除安全存储里的 Key 并软删除记录', () async {
    final config = await repository.save(draft(), apiKey: 'sk-44444444');
    await repository.clear();

    expect(await repository.active(), isNull);
    expect(await repository.list(), isEmpty);
    expect(keyStore.values, isEmpty);
    expect(config.keyRef, isNotEmpty);
  });

  test('安全存储读取失败要抛 AiKeyUnavailable，不能静默当成没配置', () async {
    final config = await repository.save(draft(), apiKey: 'sk-55555555');
    keyStore.failReads = true;
    await expectLater(
      repository.readKey(config),
      throwsA(isA<AiKeyUnavailable>()),
    );
  });

  test('非法 Base URL 直接拒绝', () async {
    await expectLater(
      repository.save(
        AiProviderDraft(
          providerId: 'custom',
          displayName: 'custom',
          baseUrl: 'http://example.com/v1',
          model: 'm',
        ),
        apiKey: 'sk-66666666',
      ),
      throwsA(isA<ValidationFailure>()),
    );
    expect(await repository.list(), isEmpty);
  });
}
