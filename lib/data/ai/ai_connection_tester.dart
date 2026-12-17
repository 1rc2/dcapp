import '../../domain/ai/ai_connection.dart';
import 'ai_gateway.dart';

/// 测试连接：发 1 次最小请求（`ping`，max_tokens=8），10s 超时，不自动重试。
///
/// 不重试是有意的：用户点「测试连接」就是要立刻知道通不通，重试会把 10s
/// 拖成 30s，还会把限流掩盖成「一直在转圈」。
class AiConnectionTester {
  AiConnectionTester({AiGateway? gateway})
    : _gateway = gateway ?? AiGateway(maxAttempts: 1);

  final AiGateway _gateway;

  static const Duration timeout = Duration(seconds: 10);

  Future<AiConnectionResult> test({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    final stopwatch = Stopwatch()..start();
    try {
      await _gateway.chat(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: const [AiMessage.user('ping')],
        options: const AiChatOptions(
          maxTokens: 8,
          temperature: 0,
          jsonMode: false,
          timeout: timeout,
        ),
      );
      stopwatch.stop();
      return AiConnectionResult.success(
        latency: stopwatch.elapsed,
        model: model,
      );
    } on AiCallException catch (error) {
      stopwatch.stop();
      return AiConnectionResult.failure(error);
    } on Object catch (error) {
      // 兜底也必须分类，不允许 UI 出现「未知错误」。
      return AiConnectionResult.failure(
        AiCallException(
          kind: AiFailureKind.badRequest,
          message: '请求失败，请检查 Base URL 与网络设置。',
          retryable: true,
          rawBody: '$error',
        ),
      );
    }
  }
}
