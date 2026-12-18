import 'dart:convert';

import 'package:wordbook/domain/ai/reading_test.dart';

/// 构造一份「能通过全部 6 项校验」的阅读测试数据，供校验/服务/UI 测试复用。
///
/// 词数严格等于 `wordCount × 12`：不足用 filler 补齐。
ReadingTestSet validReadingSet({
  int wordCount = 5,
  List<String>? words,
  String? passageOverride,
  List<ReadingQuestion>? questionsOverride,
}) {
  final wordList = words ?? _defaultWords(wordCount);
  final sentences = [
    for (var i = 0; i < wordList.length; i++)
      'Sentence ${i + 1} mentions ${wordList[i]}.',
  ];
  var passage = sentences.join(' ');
  final target = targetPassageWords(wordCount);
  while (countPassageWords(passage) < target) {
    passage = '$passage filler';
  }

  final questionCount = wordCount <= 8 ? 3 : 5;
  final questions =
      questionsOverride ??
      [
        for (var i = 0; i < questionCount; i++)
          ReadingQuestion(
            type: ReadingQuestionType.values[i % 3],
            stem: 'Question ${i + 1} about the passage?',
            options: const ['alpha', 'beta', 'gamma', 'delta'],
            answerIndex: i % 4,
            evidence: sentences[i % sentences.length],
          ),
      ];

  return ReadingTestSet(
    passage: passageOverride ?? passage,
    questions: questions,
  );
}

List<String> defaultReadingWords(int wordCount) => _defaultWords(wordCount);

List<String> _defaultWords(int wordCount) => [
  'apple',
  'brave',
  'candle',
  'dolphin',
  'engine',
  'forest',
  'garden',
  'harbor',
  'island',
  'jungle',
  'kettle',
  'ladder',
  'magnet',
  'needle',
  'orange',
  'pencil',
  'quiet',
  'rocket',
  'silver',
  'tunnel',
].take(wordCount).toList(growable: false);

String readingJson(ReadingTestSet set) => jsonEncode({
  'passage': set.passage,
  'questions': [for (final question in set.questions) question.toJson()],
});
