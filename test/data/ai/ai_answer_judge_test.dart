import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wordbook/data/ai/ai_answer_judge.dart';
import 'package:wordbook/data/ai/ai_gateway.dart';
import 'package:wordbook/domain/ai/ai_provider.dart';
import 'package:wordbook/domain/study/question_policy.dart';

class _FakeProviders implements AiProviderRepository {
  _FakeProviders({this.config, this.key = 'sk-test'});

  final AiProviderConfig? config;
  String? key;
  String? failMessage;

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
  }) =>
      throw UnimplementedError();

  @override
  Future<String?> readKey(AiProviderConfig config) async {
    if (failMessage != null) throw AiKeyUnavailable(failMessage!);
    return key;
  }

  @override
  Future<void> clear() async {}

  @override
  Future<void> markTested(String configId, {required bool ok}) async {}
}

AiProviderConfig _config() => AiProviderConfig(
      id: 'c1',
      providerId: 'deepseek',
      displayName: 'DeepSeek',
      baseUrl: 'https://api.deepseek.com/v1',
      model: 'deepseek-chat',
      keyRef: 'k1',
      createdAt: DateTime(2026, 12, 1),
      updatedAt: DateTime(2026, 12, 1),
    );

AiAnswerJudgeGateway _judge(
  Future<http.Response> Function(http.Request request) handler, {
  AiProviderRepository? providers,
}) =>
    AiAnswerJudgeGateway(
      providers: providers ?? _FakeProviders(config: _config()),
      gateway: AiGateway(
        clientFactory: () => MockClient(handler),
        maxAttempts: 1,
      ),
    );

http.Response _ok(String content) => http.Response(
      jsonEncode({
        'choices': [
          {
            'message': {'content': content},
          },
        ],
        'usage': {'prompt_tokens': 10, 'completion_tokens': 5},
      }),
      200,
      headers: {'content-type': 'application/json'},
    );

void main() {
  test('造句判分：correct=true 时返回正确与点评', () async {
    var seen = '';
    final judge = _judge((request) async {
      final body = jsonDecode(request.body) as Map<String, Object?>;
      seen = jsonEncode(body['messages']);
      return _ok('{"correct":true,"reason":"用词准确"}');
    });

    final verdict = await judge.judge(
      type: QuestionType.sentenceMaking,
      word: 'abandon',
      definition: 'v. 放弃',
      answer: 'They abandoned the old plan.',
    );
    expect(verdict.correct, isTrue);
    expect(verdict.reason, '用词准确');
    expect(seen, contains('abandon'));
    expect(seen, contains('造句'));
  });

  test('中译英判分：score 也认；<60 视为错', () async {
    final judge = _judge(
      (_) async => _ok('{"score":45,"reason":"意思不符"}'),
    );
    final verdict = await judge.judge(
      type: QuestionType.translation,
      word: 'abandon',
      definition: 'v. 放弃',
      sourceText: '他们放弃了计划。',
      answer: 'They kept the plan.',
    );
    expect(verdict.correct, isFalse);
    expect(verdict.reason, '意思不符');
  });

  test('未配置 / 缺 Key：直接抛不可重试的错误，不发起请求', () async {
    var called = false;
    final judge = _judge(
      (_) async {
        called = true;
        return _ok('{"correct":true}');
      },
      providers: _FakeProviders(key: ''),
    );
    await expectLater(
      judge.judge(
        type: QuestionType.sentenceMaking,
        word: 'abandon',
        definition: 'v. 放弃',
        answer: 'I abandon it.',
      ),
      throwsA(
        isA<AiCallException>().having((e) => e.retryable, 'retryable', isFalse),
      ),
    );
    expect(called, isFalse);

    final noConfig = _judge(
      (_) async => _ok('{"correct":true}'),
      providers: _FakeProviders(),
    );
    await expectLater(
      noConfig.judge(
        type: QuestionType.translation,
        word: 'abandon',
        definition: 'v. 放弃',
        answer: 'x',
      ),
      throwsA(isA<AiCallException>()),
    );
  });

  test('返回内容不是 JSON：抛可重试错误，不瞎判对错', () async {
    final judge = _judge((_) async => _ok('完全不是 JSON'));
    await expectLater(
      judge.judge(
        type: QuestionType.sentenceMaking,
        word: 'abandon',
        definition: 'v. 放弃',
        answer: 'I abandon it.',
      ),
      throwsA(
        isA<AiCallException>().having((e) => e.retryable, 'retryable', isTrue),
      ),
    );
  });
}
