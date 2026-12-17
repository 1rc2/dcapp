/// AI 服务商配置实体与仓储契约。
///
/// 密钥不进数据库：`ai_provider_config` 只保存 `key_ref`，真实 Key 写在
/// iOS Keychain / Android Keystore（见 [SecureKeyStore]）。
library;

class AiProviderConfig {
  const AiProviderConfig({
    required this.id,
    required this.providerId,
    required this.displayName,
    required this.baseUrl,
    required this.model,
    required this.keyRef,
    this.maxTokens = 2048,
    this.temperature = 0.7,
    this.isActive = false,
    this.lastTestedAt,
    this.lastTestOk,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String providerId;
  final String displayName;
  final String baseUrl;
  final String model;
  final String keyRef;
  final int maxTokens;
  final double temperature;
  final bool isActive;
  final DateTime? lastTestedAt;
  final bool? lastTestOk;
  final DateTime createdAt;
  final DateTime updatedAt;

  AiProviderConfig copyWith({
    String? baseUrl,
    String? model,
    String? displayName,
    String? providerId,
    int? maxTokens,
    double? temperature,
    bool? isActive,
    DateTime? lastTestedAt,
    bool? lastTestOk,
    DateTime? updatedAt,
  }) {
    return AiProviderConfig(
      id: id,
      providerId: providerId ?? this.providerId,
      displayName: displayName ?? this.displayName,
      baseUrl: baseUrl ?? this.baseUrl,
      model: model ?? this.model,
      keyRef: keyRef,
      maxTokens: maxTokens ?? this.maxTokens,
      temperature: temperature ?? this.temperature,
      isActive: isActive ?? this.isActive,
      lastTestedAt: lastTestedAt ?? this.lastTestedAt,
      lastTestOk: lastTestOk ?? this.lastTestOk,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }
}

/// 保存草稿：id 为空表示新建（同预设复用同一条记录，避免堆一堆重复配置）。
class AiProviderDraft {
  const AiProviderDraft({
    this.id,
    required this.providerId,
    required this.displayName,
    required this.baseUrl,
    required this.model,
    this.maxTokens = 2048,
    this.temperature = 0.7,
  });

  final String? id;
  final String providerId;
  final String displayName;
  final String baseUrl;
  final String model;
  final int maxTokens;
  final double temperature;
}

abstract interface class AiProviderRepository {
  /// 按更新时间倒序；包含已停用但未删除的配置。
  Future<List<AiProviderConfig>> list();

  /// 当前启用的配置（最多一条）。
  Future<AiProviderConfig?> active();

  /// 新建或更新配置并启用；[apiKey] 为空表示保留原密钥。
  ///
  /// 同一 `providerId` 已存在时复用原记录（Key 也复用），避免重复配置。
  Future<AiProviderConfig> save(
    AiProviderDraft draft, {
    String? apiKey,
    bool activate = true,
  });

  /// 读取密钥。安全存储不可用（如换机恢复、改锁屏）时抛 [AiKeyUnavailable]。
  Future<String?> readKey(AiProviderConfig config);

  /// 清空当前配置：删除密钥 + 软删除记录。
  Future<void> clear();

  Future<void> markTested(String configId, {required bool ok});
}

/// 安全存储读失败：不能当成「没配 Key」处理，需要提示用户重填。
class AiKeyUnavailable implements Exception {
  const AiKeyUnavailable(this.message);

  final String message;

  @override
  String toString() => message;
}
