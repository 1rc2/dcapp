import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/test_quiz.dart';

WordItem _word(String id, {bool withDefinition = true}) {
  return WordItem(
    id: id,
    wordBookId: 'b1',
    word: id,
    wordKey: id,
    createdAt: DateTime(2026, 1, 1),
    updatedAt: DateTime(2026, 1, 1),
    definitions: withDefinition
        ? [
            WordDefinition(
              id: 'd_$id',
              wordItemId: id,
              text: '释义 $id',
              source: DefinitionSource.userImport,
              position: 0,
              createdAt: DateTime(2026, 1, 1),
              updatedAt: DateTime(2026, 1, 1),
            ),
          ]
        : const [],
  );
}

void main() {
  test('测试题一题一词，题量不超过所选，选择题包含正确答案', () {
    final words = [for (var i = 0; i < 12; i++) _word('w$i')];
    final questions = buildTestQuestions(
      words: words,
      count: 10,
      preferences: LearningPreferences.defaults,
    );

    expect(questions, hasLength(10));
    expect(questions.map((q) => q.item.id).toSet(), hasLength(10));
    for (final question in questions) {
      if (question.isSpelling) continue;
      expect(question.options, contains(question.correctText));
      expect(question.options.length, greaterThanOrEqualTo(2));
    }
  });

  test('题型按偏好循环：关闭拼写时只出两类选择题', () {
    final words = [for (var i = 0; i < 6; i++) _word('w$i')];
    final questions = buildTestQuestions(
      words: words,
      count: 6,
      preferences: LearningPreferences.defaults.copyWith(spell: false),
    );
    expect(questions.every((q) => !q.isSpelling), isTrue);
    expect(
      questions.map((q) => q.kind).toSet(),
      {TestQuestionKind.wordToDefinition, TestQuestionKind.definitionToWord},
    );
  });

  test('开启拼写时会出现拼写题；拼写题不生成选项', () {
    final words = [for (var i = 0; i < 6; i++) _word('w$i')];
    final questions = buildTestQuestions(
      words: words,
      count: 6,
      preferences: LearningPreferences.defaults,
    );
    final spelling = questions.where((q) => q.isSpelling).toList();
    expect(spelling, isNotEmpty);
    expect(spelling.every((q) => q.options.isEmpty), isTrue);
    expect(spelling.first.correctText, spelling.first.item.word);
  });

  test('没有释义的词跳过选择题，开启拼写时降级为拼写', () {
    final words = [
      _word('no_def', withDefinition: false),
      _word('w1'),
      _word('w2'),
    ];
    final questions = buildTestQuestions(
      words: words,
      count: 3,
      preferences: LearningPreferences.defaults,
    );
    expect(questions, hasLength(3));
    final first = questions.firstWhere((q) => q.item.id == 'no_def');
    expect(first.isSpelling, isTrue);
  });

  test('词表少于题量时只出可用题数', () {
    final questions = buildTestQuestions(
      words: [_word('a'), _word('b')],
      count: 10,
      preferences: LearningPreferences.defaults,
    );
    expect(questions.length, 2);
  });
}
