import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wordbook/data/ai/ai_gateway.dart';

/// 06 文档 A1.4 的 10 类错误必须一一落到具体分类，不能出现「未知错误」。
void main() {
  const key = 'sk-test-1234567890';

  AiGateway gatewayWith(
    Future<http.Response> Function(http.Request request) handler, {
    int maxAttempts = 1,
  }) {
    return AiGateway(
      clientFactory: () => MockClient(handler),
      maxAttempts: maxAttempts,
    );
  }

  Future<AiCallException> failureOf(
    http.Response response, {
    String model = 'deepseek-chat',
  }) async {
    final gateway = gatewayWith((_) async => response);
    try {
      await gateway.chat(
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: key,
        model: model,
        messages: const [AiMessage.user('ping')],
        options: const AiChatOptions(jsonMode: false),
      );
      fail('应当抛出 AiCallException');
    } on AiCallException catch (error) {
      return error;
    }
  }

  http.Response jsonError(int status, String message) => http.Response(
    jsonEncode({
      'error': {'message': message},
    }),
    status,
  );

  test('401 → Key 无效', () async {
    final error = await failureOf(jsonError(401, 'invalid api key'));
    expect(error.kind, AiFailureKind.auth);
    expect(error.message, contains('Key 无效或已失效'));
    expect(error.retryable, isFalse);
    expect(error.kind.actionLabel, '重新填写');
  });

  test('403 → 无权限或服务未开通', () async {
    final error = await failureOf(jsonError(403, 'forbidden'));
    expect(error.kind, AiFailureKind.forbidden);
    expect(error.message, contains('没有调用该模型的权限'));
  });

  test('402 → 额度不足', () async {
    final error = await failureOf(jsonError(402, 'insufficient balance'));
    expect(error.kind, AiFailureKind.quota);
    expect(error.message, contains('额度不足'));
  });

  test('429 → 限流且可重试', () async {
    final error = await failureOf(jsonError(429, 'rate limit'));
    expect(error.kind, AiFailureKind.rateLimited);
    expect(error.retryable, isTrue);
    expect(error.message, contains('请求太频繁'));
  });

  test('404 → 模型不存在，文案带模型名', () async {
    final error = await failureOf(
      jsonError(404, 'model not found'),
      model: 'deepseek-x',
    );
    expect(error.kind, AiFailureKind.modelNotFound);
    expect(error.message, contains('deepseek-x'));
  });

  test('400 上下文超限', () async {
    final error = await failureOf(
      jsonError(400, "This model's maximum context length is 8192 tokens"),
    );
    expect(error.kind, AiFailureKind.contextTooLong);
    expect(error.message, contains('内容太长'));
  });

  test('400 内容策略拒绝', () async {
    final error = await failureOf(jsonError(400, 'content_filter triggered'));
    expect(error.kind, AiFailureKind.contentPolicy);
    expect(error.message, contains('内容被服务商拒绝'));
  });

  test('5xx → 服务端故障且可重试', () async {
    final error = await failureOf(jsonError(503, 'overloaded'));
    expect(error.kind, AiFailureKind.server);
    expect(error.retryable, isTrue);
  });

  test('DNS/Socket → 网络不可达', () async {
    final gateway = gatewayWith((_) async {
      throw http.ClientException('Failed host lookup: api.deepseek.com');
    });
    try {
      await gateway.chat(
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: key,
        model: 'deepseek-chat',
        messages: const [AiMessage.user('ping')],
      );
      fail('应当抛出 AiCallException');
    } on AiCallException catch (error) {
      expect(error.kind, AiFailureKind.network);
      expect(error.message, contains('网络不可达'));
      expect(error.retryable, isTrue);
    }
  });

  test('TLS/证书 → 安全连接失败', () async {
    final gateway = gatewayWith((_) async {
      throw http.ClientException(
        'HandshakeException: CERTIFICATE_VERIFY_FAILED',
      );
    });
    try {
      await gateway.chat(
        baseUrl: 'https://api.deepseek.com/v1',
        apiKey: key,
        model: 'deepseek-chat',
        messages: const [AiMessage.user('ping')],
      );
      fail('应当抛出 AiCallException');
    } on AiCallException catch (error) {
      expect(error.kind, AiFailureKind.tls);
      expect(error.message, contains('安全连接失败'));
      expect(error.retryable, isFalse);
    }
  });

  test('超时 → timeout，文案明确', () async {
    final gateway = gatewayWith((_) async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return http.Response('{"choices":[]}', 200);
    });
    try {
      await gateway.chat(
        baseUrl: 'https://a.com/v1',
        apiKey: key,
        model: 'm',
        messages: const [AiMessage.user('ping')],
        options: const AiChatOptions(timeout: Duration(milliseconds: 10)),
      );
      fail('应当抛出 AiCallException');
    } on AiCallException catch (error) {
      expect(error.kind, AiFailureKind.timeout);
      expect(error.message, contains('连接超时'));
    }
  });

  test('2xx 但内容为空 → emptyResponse', () async {
    final error = await failureOf(http.Response('{"choices":[]}', 200));
    expect(error.kind, AiFailureKind.emptyResponse);
  });

  test('错误体里的 Key 必须脱敏', () async {
    final gateway = gatewayWith(
      (_) async => jsonError(500, 'upstream echo $key'),
    );
    try {
      await gateway.chat(
        baseUrl: 'https://a.com/v1',
        apiKey: key,
        model: 'm',
        messages: const [AiMessage.user('ping')],
      );
      fail('应当抛出 AiCallException');
    } on AiCallException catch (error) {
      expect(error.rawBody, isNotNull);
      expect(error.rawBody, isNot(contains(key)));
      expect(error.kind, AiFailureKind.server);
    }
  });

  test('Authorization 头按 Bearer 传输，请求体不含 Key', () async {
    late http.Request captured;
    final gateway = gatewayWith((request) async {
      captured = request;
      return http.Response(
        jsonEncode({
          'choices': [
            {
              'message': {'content': 'pong'},
            },
          ],
        }),
        200,
      );
    });
    await gateway.chat(
      baseUrl: 'https://a.com/v1/',
      apiKey: key,
      model: 'm',
      messages: const [AiMessage.user('ping')],
    );
    expect(captured.url.toString(), 'https://a.com/v1/chat/completions');
    expect(captured.headers['Authorization'], 'Bearer $key');
    expect(captured.body, isNot(contains(key)));
  });

  test('429 重试次数受 maxAttempts 限制', () async {
    var calls = 0;
    final gateway = gatewayWith((_) async {
      calls++;
      return jsonError(429, 'rate limit');
    }, maxAttempts: 2);
    // 重试会 sleep 约 1s，这里用假时间不划算，直接接受一次等待。
    await expectLater(
      gateway.chat(
        baseUrl: 'https://a.com/v1',
        apiKey: key,
        model: 'm',
        messages: const [AiMessage.user('ping')],
      ),
      throwsA(
        isA<AiCallException>().having(
          (e) => e.kind,
          'kind',
          AiFailureKind.rateLimited,
        ),
      ),
    );
    expect(calls, 2);
  }, timeout: const Timeout(Duration(seconds: 15)));
}
