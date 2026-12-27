import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/core/ids.dart';
import 'package:wordbook/data/ai/ai_analysis_service.dart';
import 'package:wordbook/data/ai/ai_gateway.dart';
import 'package:wordbook/data/ai/ai_memory_service.dart';
import 'package:wordbook/data/repositories/ai_analysis_repository_sqlite.dart';
import 'package:wordbook/data/repositories/ai_memory_repository_sqlite.dart';
import 'package:wordbook/domain/ai/ai_provider.dart';
import 'package:wordbook/domain/repositories/analysis_repositories.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/learning_stats.dart';

import '../../helpers/test_database.dart';

class _FakeProviders implements AiProviderRepository {
  _FakeProviders({this.config});

  final AiProviderConfig? config;

  @override
  Future<List<AiProviderConfig>> list() async =>
      config == null ? const [] : [config!];

  @override
  Future<AiProviderConfig?> active() async => config;

  @override
  Future<AiProviderConfig> save(
    AiProviderDraft draft, {
    String? apiKey,
    bool activate = true,
  }) => throw UnimplementedError();

  @override
  Future<String?> readKey(AiProviderConfig config) async => 'sk-test';

  @override
  Future<void> clear() async {}

  @override
  Future<void> markTested(String configId, {required bool ok}) async {}
}

class _FakeStatsRepository implements LearningStatsRepository {
  _FakeStatsRepository(this.stats);

  final LearningStats stats;

  @override
  Future<LearningStats> load({required DateTime now, int windowDays = 14}) async =>
      stats;
}

class _FakePreferences implements LearningPreferencesRepository {
  @override
  Future<LearningPreferences> load() async => LearningPreferences.defaults;

  @override
  Future<void> save(LearningPreferences preferences) async {}
}

AiProviderConfig _config() => AiProviderConfig(
  id: 'c1',
  providerId: 'deepseek',
  displayName: 'DeepSeek',
  baseUrl: 'https://api.deepseek.com/v1',
  model: 'deepseek-chat',
  keyRef: 'secret-ref',
  createdAt: DateTime(2026, 12, 1),
  updatedAt: DateTime(2026, 12, 1),
);

LearningStats _stats() => LearningStats.build(
  answers: [
    for (var i = 0; i < 24; i++)
      StudyAnswerSample(
        wordItemId: 'w${i % 6}',
        word: 'word$i',
        questionType: 'en2def',
        day: i < 12 ? '2026-12-25' : '2026-12-26',
        correct: i % 3 != 0,
        durationMs: 4000,
        isNew: i < 4,
      ),
  ],
  runs: const [],
  plans: const [
    BookPlanSample(
      bookId: 'b1',
      name: '四级',
      total: 100,
      learned: 40,
      dailyNewLimit: 20,
    ),
  ],
  days: const [
    '2026-12-20',
    '2026-12-21',
    '2026-12-22',
    '2026-12-23',
    '2026-12-24',
    '2026-12-25',
    '2026-12-26',
  ],
  generatedAt: DateTime(2026, 12, 26, 21),
);

http.Response _ok(String content) => http.Response(
  jsonEncode({
    'choices': [
      {
        'message': {'content': content},
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json'},
);

const _analysisJson =
    '{"recent_status":"近两天正确率约 67%","weak_words":[{"word":"word1","reason":"拼写错 2 次"}],'
    '"weak_types":[{"type":"拼写","reason":"正确率偏低"}],'
    '"pacing":{"daily_new_words":15,"time_advice":"早上 20 分钟","reason":"每词约 4 秒"},'
    '"stage_summary":"输出型题型需要加练","next_actions":["每天补 10 个拼写题"]}';

void main() {
  late TestDatabase db;
  late FixedClock clock;
  late SqliteAiAnalysisRepository analyses;
  late AiMemoryService memory;
  late _FakeStatsRepository statsRepository;

  setUp(() async {
    db = await TestDatabase.create(name: 'analysis.db');
    clock = FixedClock(DateTime(2026, 12, 26, 21));
    analyses = SqliteAiAnalysisRepository(database: db.database);
    statsRepository = _FakeStatsRepository(_stats());
    memory = AiMemoryService(
      repository: SqliteAiMemoryRepository(
        database: db.database,
        ids: UuidIdGenerator(),
        clock: clock,
      ),
      statsRepository: statsRepository,
      preferencesRepository: _FakePreferences(),
      clock: clock,
    );
  });

  tearDown(() async {
    await db.dispose();
  });

  AiAnalysisService buildService({
    AiProviderRepository? providers,
    required Future<http.Response> Function(http.Request request) handler,
  }) {
    return AiAnalysisService(
      providers: providers ?? _FakeProviders(config: _config()),
      analyses: analyses,
      statsRepository: statsRepository,
      memory: memory,
      ids: UuidIdGenerator(),
      clock: clock,
      gateway: AiGateway(clientFactory: () => MockClient(handler), maxAttempts: 1),
    );
  }

  test('未配置：直接报不可重试错误，不发起请求、不写记录', () async {
    var called = false;
    final service = buildService(
      providers: _FakeProviders(),
      handler: (_) async {
        called = true;
        return _ok(_analysisJson);
      },
    );
    await expectLater(
      service.generate(),
      throwsA(
        isA<AiCallException>()
            .having((e) => e.kind, 'kind', AiFailureKind.auth)
            .having((e) => e.retryable, 'retryable', isFalse),
      ),
    );
    expect(called, isFalse);
    expect(await analyses.history(), isEmpty);
  });

  test('生成成功并落库：同一份统计第二次直接复用，不重复调 AI', () async {
    var calls = 0;
    final service = buildService(
      handler: (_) async {
        calls++;
        return _ok(_analysisJson);
      },
    );
    final first = await service.generate();
    expect(calls, 1);
    expect(first.result.stageSummary, '输出型题型需要加练');
    expect(first.result.pacing.dailyNewWords, 15);
    expect(first.snapshot.answerCount, 24);
    expect(first.feedback, isNull);

    final second = await service.generate();
    expect(calls, 1, reason: '同一 trigger_key 必须复用已有记录');
    expect(second.id, first.id);
    expect(await analyses.history(), hasLength(1));

    // 建议同步进记忆，且重复生成不会写第二条。
    final memories = await memory.digest();
    expect(memories, contains('输出型题型需要加练'));
  });

  test('模型返回坏 JSON：抛可重试错误，历史里不留半成品', () async {
    final service = buildService(handler: (_) async => _ok('不是 JSON'));
    await expectLater(
      service.generate(),
      throwsA(
        isA<AiCallException>().having((e) => e.retryable, 'retryable', isTrue),
      ),
    );
    expect(await analyses.history(), isEmpty);
  });

  test('提示词注入有界记忆：系统提示与摘要都在请求里', () async {
    var systemText = '';
    final service = buildService(
      handler: (request) async {
        final body = jsonDecode(request.body) as Map<String, Object?>;
        systemText = jsonEncode(body['messages']);
        return _ok(_analysisJson);
      },
    );
    await service.generate();
    expect(systemText, contains('英语学习数据分析师'));
    expect(systemText, contains('本地学习记忆'));
    // 摘要不会超过默认上限（600 字）太多，避免把 token 撑爆。
    expect(systemText.length, lessThan(6000));
  });
}
