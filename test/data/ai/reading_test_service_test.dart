import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/ai/ai_gateway.dart';
import 'package:wordbook/data/ai/reading_test_service.dart';
import 'package:wordbook/domain/ai/reading_test.dart';

import '../../helpers/reading_fixtures.dart';

class _FakeGateway extends AiGateway {
  _FakeGateway(this.contents);

  final List<String> contents;
  int calls = 0;

  @override
  Future<AiChatResponse> chat({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<AiMessage> messages,
    AiChatOptions options = const AiChatOptions(),
    AiCancelToken? cancelToken,
  }) async {
    final content = contents[calls < contents.length ? calls : contents.length - 1];
    calls++;
    return AiChatResponse(content: content, rawBody: content);
  }
}

void main() {
  List<ReadingWordCandidate> candidates(int count) => [
    for (final word in defaultReadingWords(count))
      ReadingWordCandidate(
        wordItemId: 'id-$word',
        word: word,
        definition: 'n. $word 的释义',
      ),
  ];

  Future<ReadingTestGeneration> generate(
    _FakeGateway gateway, {
    required List<ReadingWordCandidate> words,
  }) {
    return ReadingTestService(
      gateway: gateway,
      timeout: const Duration(seconds: 5),
    ).generate(
      baseUrl: 'https://api.example.com/v1',
      apiKey: 'sk-test-12345678',
      model: 'test-model',
      words: words,
      difficulty: ReadingDifficulty.standard,
    );
  }

  test('第一次不合格、第二次合格：只重试 1 次并返回', () async {
    final words = candidates(5);
    final valid = validReadingSet(wordCount: 5, words: defaultReadingWords(5));
    // 第一份少了 apple，触发校验 1。
    final broken = validReadingSet(
      wordCount: 5,
      words: defaultReadingWords(5),
      passageOverride: valid.passage.replaceAll('apple', 'pear'),
    );
    final gateway = _FakeGateway([
      readingJson(broken),
      readingJson(valid),
    ]);

    final generation = await generate(gateway, words: words);

    expect(gateway.calls, 2);
    expect(generation.attempts, 2);
    expect(
      generation.set.passage.contains('apple'),
      isTrue,
    );
  });

  test('两次都不合格：整篇丢弃，抛 ReadingTestRejected 且只请求 2 次', () async {
    final words = candidates(5);
    final valid = validReadingSet(wordCount: 5, words: defaultReadingWords(5));
    final broken = validReadingSet(
      wordCount: 5,
      words: defaultReadingWords(5),
      passageOverride: valid.passage.replaceAll('apple', 'pear'),
    );
    final gateway = _FakeGateway([readingJson(broken), readingJson(broken)]);

    await expectLater(
      generate(gateway, words: words),
      throwsA(
        isA<ReadingTestRejected>()
            .having((error) => error.attempts, 'attempts', 2)
            .having(
              (error) => error.issues.map((issue) => issue.check),
              'checks',
              contains(1),
            ),
      ),
    );
    expect(gateway.calls, 2);
  });

  test('非 JSON 输出先判校验 6，再重试', () async {
    final words = candidates(5);
    final valid = validReadingSet(wordCount: 5, words: defaultReadingWords(5));
    final gateway = _FakeGateway(['抱歉，我无法生成。', readingJson(valid)]);

    final generation = await generate(gateway, words: words);

    expect(gateway.calls, 2);
    expect(generation.set.questions.length, 3);
  });

  test('N>8 时要求 5 道题，题量不对按校验 6 拒绝', () async {
    final words = candidates(10);
    final tenWords = defaultReadingWords(10);
    final onlyThree = validReadingSet(
      wordCount: 10,
      words: tenWords,
      questionsOverride: validReadingSet(
        wordCount: 5,
        words: tenWords.take(5).toList(),
      ).questions,
    );
    final gateway = _FakeGateway([
      readingJson(onlyThree),
      readingJson(onlyThree),
    ]);

    await expectLater(
      generate(gateway, words: words),
      throwsA(
        isA<ReadingTestRejected>().having(
          (error) => error.issues.map((issue) => issue.check),
          'checks',
          contains(6),
        ),
      ),
    );
  });
}
