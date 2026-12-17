import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/ai/ai_connection_tester.dart';
import '../../data/ai/ai_provider_repository_sqlite.dart';
import '../../domain/ai/ai_provider.dart';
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

/// AI 可用状态：有没有配置 + 密钥能不能读出来。
///
/// 密钥读取失败（换机恢复、改锁屏导致 Keystore 失效）与「没配置」必须分开：
/// 前者要提示用户重填，后者只需引导去配置。
class AiAvailability {
  const AiAvailability({this.config, this.hasKey = false, this.keyError});

  final AiProviderConfig? config;
  final bool hasKey;
  final String? keyError;

  bool get configured => config != null && hasKey && keyError == null;
  bool get needsReentry => keyError != null;
}

final aiAvailabilityProvider = FutureProvider.autoDispose<AiAvailability>((
  ref,
) async {
  final repository = ref.watch(aiProviderRepositoryProvider);
  final config = await repository.active();
  if (config == null) return const AiAvailability();
  try {
    final key = await repository.readKey(config);
    return AiAvailability(
      config: config,
      hasKey: key != null && key.trim().isNotEmpty,
    );
  } on AiKeyUnavailable catch (error) {
    return AiAvailability(config: config, keyError: error.message);
  }
});
