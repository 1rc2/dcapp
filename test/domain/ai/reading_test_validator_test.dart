import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/ai/reading_test.dart';

import '../../helpers/reading_fixtures.dart';

/// 06 文档 A3.2：6 项校验都必须能拒绝不合格输出。
void main() {
  const validator = ReadingTestValidator();
  const parser = ReadingTestParser();

  test('合格数据：6 项校验全过', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final issues = validator.validate(
      set: set,
      words: words,
      wordCount: words.length,
    );
    expect(issues, isEmpty);
  });

  test('校验 1：给定词没出现在文中 → 拒绝', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final broken = ReadingTestSet(
      passage: set.passage.replaceAll('apple', 'pear'),
      questions: set.questions,
    );
    final issues = validator.validate(
      set: broken,
      words: words,
      wordCount: words.length,
    );
    expect(issues.map((issue) => issue.check), contains(1));
    expect(issues.first.reason, contains('apple'));
  });

  test('校验 1：容忍 -s / -ed / -ing 词形变化', () {
    final words = ['apple', 'brave', 'candle', 'dolphin', 'engine'];
    final set = validReadingSet(
      wordCount: 5,
      words: words,
      passageOverride:
          'Apples and braver candles were dolphining engines. '
          '${List.filled(55, 'filler').join(' ')}',
    );
    final issues = validator.validate(
      set: set,
      words: words,
      wordCount: words.length,
    );
    expect(issues.where((issue) => issue.check == 1), isEmpty);
  });

  test('校验 2：文章词数超出 ±20% → 拒绝', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final broken = ReadingTestSet(
      passage: 'apple brave candle dolphin engine short passage here',
      questions: set.questions,
    );
    final issues = validator.validate(
      set: broken,
      words: words,
      wordCount: words.length,
    );
    expect(issues.map((issue) => issue.check), contains(2));
  });

  test('校验 3：选项不是 4 个 / 重复 / answerIndex 越界 → 拒绝', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);

    ReadingTestSet withFirst(ReadingQuestion question) => ReadingTestSet(
      passage: set.passage,
      questions: [question, ...set.questions.skip(1)],
    );

    final threeOptions = withFirst(
      ReadingQuestion(
        type: ReadingQuestionType.mainIdea,
        stem: 'Q?',
        options: const ['a', 'b', 'c'],
        answerIndex: 0,
        evidence: set.questions.first.evidence,
      ),
    );
    final duplicated = withFirst(
      ReadingQuestion(
        type: ReadingQuestionType.mainIdea,
        stem: 'Q?',
        options: const ['a', 'a', 'c', 'd'],
        answerIndex: 0,
        evidence: set.questions.first.evidence,
      ),
    );
    final outOfRange = withFirst(
      ReadingQuestion(
        type: ReadingQuestionType.mainIdea,
        stem: 'Q?',
        options: const ['a', 'b', 'c', 'd'],
        answerIndex: 4,
        evidence: set.questions.first.evidence,
      ),
    );

    for (final broken in [threeOptions, duplicated, outOfRange]) {
      final issues = validator.validate(
        set: broken,
        words: words,
        wordCount: words.length,
      );
      expect(issues.map((issue) => issue.check), contains(3));
    }
  });

  test('校验 4：evidence 不是原文子串 → 拒绝', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final broken = ReadingTestSet(
      passage: set.passage,
      questions: [
        ReadingQuestion(
          type: ReadingQuestionType.detail,
          stem: 'Q?',
          options: const ['a', 'b', 'c', 'd'],
          answerIndex: 1,
          evidence: '这句话不在原文里。',
        ),
        ...set.questions.skip(1),
      ],
    );
    final issues = validator.validate(
      set: broken,
      words: words,
      wordCount: words.length,
    );
    expect(issues.map((issue) => issue.check), contains(4));
  });

  test('校验 5：题干包含正确选项原文（泄题）→ 拒绝', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final broken = ReadingTestSet(
      passage: set.passage,
      questions: [
        ReadingQuestion(
          type: ReadingQuestionType.detail,
          stem: 'The answer is alpha, right?',
          options: const ['alpha', 'beta', 'gamma', 'delta'],
          answerIndex: 0,
          evidence: set.questions.first.evidence,
        ),
        ...set.questions.skip(1),
      ],
    );
    final issues = validator.validate(
      set: broken,
      words: words,
      wordCount: words.length,
    );
    expect(issues.map((issue) => issue.check), contains(5));
  });

  test('校验 6：JSON 不可解析 / 缺字段 / 题量不对 → 拒绝', () {
    expect(parser.parse(null, wordCount: 5).issues.single.check, 6);
    expect(
      parser.parse({'questions': []}, wordCount: 5).issues.single.check,
      6,
    );
    expect(
      parser.parse({'passage': 'x', 'questions': []}, wordCount: 5)
          .issues
          .single
          .check,
      6,
    );

    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final decoded = {
      'passage': set.passage,
      // N=5 应为 3 道题，这里只给 2 道。
      'questions': [
        for (final question in set.questions.take(2)) question.toJson(),
      ],
    };
    expect(parser.parse(decoded, wordCount: 5).issues.single.check, 6);

    final missingField = {
      'passage': set.passage,
      'questions': [
        {'type': 'main_idea', 'stem': 'Q?'},
        for (final question in set.questions.skip(1)) question.toJson(),
      ],
    };
    expect(parser.parse(missingField, wordCount: 5).issues.single.check, 6);
  });

  test('合格 JSON 能解析成强类型并保留 evidence', () {
    final words = defaultReadingWords(5);
    final set = validReadingSet(wordCount: 5, words: words);
    final parsed = parser.parse(
      {
        'passage': set.passage,
        'questions': [for (final question in set.questions) question.toJson()],
      },
      wordCount: 5,
    );
    expect(parsed.isValid, isTrue);
    expect(parsed.set!.questions.length, 3);
    expect(parsed.set!.questions.first.evidence, contains('mentions'));
  });
}
