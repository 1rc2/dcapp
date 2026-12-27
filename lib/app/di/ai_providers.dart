import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/ai/ai_answer_judge.dart';
import '../../data/ai/ai_chat_stream_client.dart';
import '../../data/ai/ai_connection_tester.dart';
import '../../data/ai/ai_gateway.dart';
import '../../data/ai/ai_provider_repository_sqlite.dart';
import '../../data/ai/chat_repository_sqlite.dart';
import '../../data/ai/reading_test_repository_sqlite.dart';
import '../../data/ai/reading_test_service.dart';
import '../../data/ai/reading_word_source_sqlite.dart';
import '../../domain/ai/ai_availability.dart';
import '../../domain/ai/ai_chat.dart';
import '../../domain/ai/ai_provider.dart';
import '../../domain/ai/reading_test.dart';
import '../../domain/study/ai_judge.dart';
import 'providers.dart';

/// AI 配置仓储：数据库只存 key_ref，Key 进系统安全存储。
final aiProviderRepositoryProvider = Provider<AiProviderRepository>((ref) {
  return SqliteAiProviderRepository(
    database: ref.watch(appDatabaseProvider),
    keyStore: ref.watch(keyStoreProvider),
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

final aiConnectionTesterProvider = Provider<AiConnectionTester>(
  (ref) => AiConnectionTester(),
);

/// AI 可用状态：没有配置 / 缺 Key / Key 读取失败 / 已就绪，四态分开。
///
/// 密钥读取失败（换机恢复、改锁屏导致 Keystore 失效）与「没配置」必须分开：
/// 前者要提示用户重填，后者只需引导去配置。
final aiAvailabilityProvider = FutureProvider.autoDispose<AiAvailability>((
  ref,
) async {
  final repository = ref.watch(aiProviderRepositoryProvider);
  final config = await repository.active();
  if (config == null) return const AiAvailability();
  try {
    final key = await repository.readKey(config);
    final hasKey = key != null && key.trim().isNotEmpty;
    return AiAvailability(
      state: hasKey ? AiConfigState.ready : AiConfigState.missingKey,
      config: config,
    );
  } on AiKeyUnavailable catch (error) {
    return AiAvailability(
      state: AiConfigState.keyUnreadable,
      config: config,
      keyError: error.message,
    );
  }
});

/// 一次性请求（阅读测试用）：不自动重试，失败立刻回到用户手里。
final aiGatewayProvider = Provider<AiGateway>((ref) => AiGateway());

/// 0.15 造句 / 中译英判分：只有偏好里开启且 AI 配置就绪时才会被调用。
final aiAnswerJudgeProvider = Provider<AiAnswerJudge>((ref) {
  return AiAnswerJudgeGateway(
    providers: ref.watch(aiProviderRepositoryProvider),
    gateway: ref.watch(aiGatewayProvider),
  );
});

/// 流式对话客户端。
final aiChatStreamClientProvider = Provider<AiChatStreamClient>(
  (ref) => HttpAiChatStreamClient(),
);

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return SqliteChatRepository(
    database: ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
  );
});

final readingTestRepositoryProvider = Provider<ReadingTestRepository>((ref) {
  return SqliteReadingTestRepository(
    database: ref.watch(appDatabaseProvider),
    ids: ref.watch(idGeneratorProvider),
    clock: ref.watch(clockProvider),
  );
});

final readingWordSourceProvider = Provider<ReadingWordSource>((ref) {
  return SqliteReadingWordSource(
    database: ref.watch(appDatabaseProvider),
    clock: ref.watch(clockProvider),
  );
});

final readingTestServiceProvider = Provider<ReadingTestService>((ref) {
  // 180s 超时如果内部还自动重试 3 次，用户会等 9 分钟；这里只发一次。
  return ReadingTestService(gateway: AiGateway(maxAttempts: 1));
});
