import 'ai_failure.dart';

/// 连通性测试结果（06 文档 A1.3）。
class AiConnectionResult {
  const AiConnectionResult._({
    required this.ok,
    required this.latency,
    this.model = '',
    this.failure,
  });

  const AiConnectionResult.success({
    required Duration latency,
    required String model,
  }) : this._(ok: true, latency: latency, model: model);

  const AiConnectionResult.failure(AiCallException failure)
    : this._(ok: false, latency: Duration.zero, failure: failure);

  final bool ok;
  final Duration latency;
  final String model;
  final AiCallException? failure;
}
