/// AI 配置可用状态：设置页与所有 AI 入口共用这一套口径。
///
/// 三态分开的原因：用户看到「不可用」时必须知道缺的是「没配」还是
/// 「Key 读不出来」——后者要重填，前者只是去配置，处理方式完全不同。
library;

import 'ai_provider.dart';

enum AiConfigState {
  /// 完全没有配置。
  notConfigured('未配置'),

  /// 服务商信息在，但本机没有保存 Key。
  missingKey('缺少 Key'),

  /// 安全存储读取失败（换机恢复、改锁屏等），需要重填。
  keyUnreadable('Key 读取失败'),

  /// 配置与 Key 都可用。
  ready('已配置');

  const AiConfigState(this.label);

  final String label;
}

class AiAvailability {
  const AiAvailability({
    this.state = AiConfigState.notConfigured,
    this.config,
    this.keyError,
  });

  final AiConfigState state;
  final AiProviderConfig? config;
  final String? keyError;

  bool get ready => state == AiConfigState.ready;
  bool get needsReentry => state == AiConfigState.keyUnreadable;

  /// 缺什么，用一句话说清楚。
  String get missingReason => switch (state) {
    AiConfigState.notConfigured => '还没有配置 AI 服务商与 API Key。',
    AiConfigState.missingKey => '服务商信息已填，但本机还没有保存 API Key。',
    AiConfigState.keyUnreadable =>
      keyError ?? '系统安全存储读取失败，需要重新填写 Key。',
    AiConfigState.ready => '配置已就绪。',
  };

  /// 设置页横幅标题。
  String get headline => switch (state) {
    AiConfigState.notConfigured => 'AI 还没配置',
    AiConfigState.missingKey => 'AI 缺少 Key',
    AiConfigState.keyUnreadable => 'AI Key 读取失败',
    AiConfigState.ready =>
      '${config?.displayName ?? 'AI'} · ${config?.model ?? ''}',
  };

  /// 引导动作文案。
  String get actionLabel =>
      state == AiConfigState.keyUnreadable ? '重新填写' : '去配置';
}
