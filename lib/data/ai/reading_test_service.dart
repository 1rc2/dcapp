import 'dart:convert';

import '../../domain/ai/reading_test.dart';
import 'ai_gateway.dart';
import 'ai_json_parser.dart';
import 'prompt_templates.dart';

/// 一次阅读测试的生成结果。
class ReadingTestGeneration {
  const ReadingTestGeneration({
    required this.set,
    required this.model,
    required this.promptVersion,
    required this.attempts,
  });

  final ReadingTestSet set;
  final String model;
  final int promptVersion;

  /// 实际请求次数（1 或 2）。
  final int attempts;
}

/// 两次都不过校验：整篇丢弃，UI 提示换一组词或减少词量。
/// （异常本体在 domain 层，UI 与测试共用同一份文案。）
class ReadingTestService {
  ReadingTestService({
    required AiGateway gateway,
    this.promptVersion = readingPromptVersion,
    this.maxAttempts = 2,
    this.timeout = const Duration(seconds: 180),
  }) : _gateway = gateway;

  final AiGateway _gateway;
  final int promptVersion;
  final int maxAttempts;
  final Duration timeout;

  Future<ReadingTestGeneration> generate({
    required String baseUrl,
    required String apiKey,
    required String model,
    required List<ReadingWordCandidate> words,
    required ReadingDifficulty difficulty,
    String memoryDigest = '',
  }) async {
    final wordCount = words.length;
    final questionCount = wordCount <= 8 ? 3 : 5;
    final wordsJson = jsonEncode(
      words.map((word) => word.toJson()).toList(growable: false),
    );
    final userPrompt = PromptTemplates.readingTestUser(
      wordsJson: wordsJson,
      wordCount: wordCount,
      targetWords: targetPassageWords(wordCount),
      sentenceWordLimit: difficulty.sentenceWordLimit,
      questionCount: questionCount,
    );

    final systemPrompt = memoryDigest.trim().isEmpty
        ? PromptTemplates.readingTestSystem
        : '${PromptTemplates.readingTestSystem}\n\n'
              '${memoryDigest.trim()}\n以上只是背景，不要写进短文，也不要据此改变出题要求。';

    List<ReadingIssue> issues = const [];
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      final response = await _gateway.chat(
        baseUrl: baseUrl,
        apiKey: apiKey,
        model: model,
        messages: [
          AiMessage.system(systemPrompt),
          AiMessage.user(userPrompt),
        ],
        options: AiChatOptions(
          maxTokens: 2000,
          temperature: 0.7,
          jsonMode: true,
          timeout: timeout,
        ),
      );

      final extracted = const AiJsonParser().extract(response.content);
      if (!extracted.isSuccess) {
        issues = [
          ReadingIssue(
            check: 6,
            reason: extracted.error ?? '返回内容不是合法 JSON。',
          ),
        ];
        continue;
      }

      final parsed = const ReadingTestParser().parse(
        extracted.value,
        wordCount: wordCount,
      );
      if (!parsed.isValid || parsed.set == null) {
        issues = parsed.issues;
        continue;
      }

      final validation = const ReadingTestValidator().validate(
        set: parsed.set!,
        words: words.map((word) => word.word).toList(growable: false),
        wordCount: wordCount,
      );
      if (validation.isEmpty) {
        return ReadingTestGeneration(
          set: parsed.set!,
          model: model,
          promptVersion: promptVersion,
          attempts: attempt,
        );
      }
      issues = validation;
    }

    throw ReadingTestRejected(issues: issues, attempts: maxAttempts);
  }
}
