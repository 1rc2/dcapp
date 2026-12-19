/// 0.14 测试局出题：一题一词，不重复阶梯、不写调度。
///
/// 只使用不依赖语音、也不需要用户自评的题型：
/// 看词选义 / 看义选词 / 拼写（偏好里开启时）。判断与听音题留给日常局。
library;

import 'dart:math' as math;

import '../entities/word_item.dart';
import '../settings/learning_preferences.dart';

enum TestQuestionKind { wordToDefinition, definitionToWord, spelling }

class TestQuestion {
  const TestQuestion({
    required this.item,
    required this.kind,
    this.options = const [],
    required this.correctText,
  });

  final WordItem item;
  final TestQuestionKind kind;

  /// 选择题的选项（已打乱）；拼写题为空。
  final List<String> options;

  final String correctText;

  bool get isSpelling => kind == TestQuestionKind.spelling;

  /// 落 `test_answer.correct_text` 的题型标识。
  String get questionType => switch (kind) {
        TestQuestionKind.wordToDefinition => 'en2def',
        TestQuestionKind.definitionToWord => 'def2en',
        TestQuestionKind.spelling => 'spell',
      };
}

/// 从抽好的词表生成测试题。
///
/// * 每个词只出一道题，题量 = min([count], 可用词数)；
/// * 选择题干扰项来自同一批词，至少 2 个选项才出题，否则降级拼写或跳过；
/// * 随机源可注入，保证同一输入在测试中稳定。
List<TestQuestion> buildTestQuestions({
  required List<WordItem> words,
  required int count,
  LearningPreferences preferences = LearningPreferences.defaults,
  math.Random? random,
}) {
  if (words.isEmpty || count <= 0) return const [];
  final rng = random ?? math.Random(7);
  final kinds = <TestQuestionKind>[
    TestQuestionKind.wordToDefinition,
    TestQuestionKind.definitionToWord,
    if (preferences.spell || preferences.listenSpell) TestQuestionKind.spelling,
  ];
  final optionCount = preferences.optionCount == 3 ? 3 : 4;

  final result = <TestQuestion>[];
  var cursor = 0;
  for (final item in words) {
    if (result.length >= count) break;
    final kind = kinds[cursor % kinds.length];
    cursor++;

    final question = _buildOne(
      item: item,
      kind: kind,
      pool: words,
      optionCount: optionCount,
      rng: rng,
    );
    if (question != null) {
      result.add(question);
      continue;
    }
    // 选择题凑不出干扰项时降级拼写（有拼写开关），否则跳过这个词。
    if (preferences.spell || preferences.listenSpell) {
      final spelling = _buildOne(
        item: item,
        kind: TestQuestionKind.spelling,
        pool: words,
        optionCount: optionCount,
        rng: rng,
      );
      if (spelling != null) result.add(spelling);
    }
  }
  return List.unmodifiable(result);
}

TestQuestion? _buildOne({
  required WordItem item,
  required TestQuestionKind kind,
  required List<WordItem> pool,
  required int optionCount,
  required math.Random rng,
}) {
  if (kind == TestQuestionKind.spelling) {
    if (item.word.trim().isEmpty) return null;
    return TestQuestion(item: item, kind: kind, correctText: item.word);
  }

  final correct = kind == TestQuestionKind.wordToDefinition
      ? (item.primaryDefinition?.text.trim() ?? '')
      : item.word.trim();
  if (correct.isEmpty) return null;

  final candidates = <String>{};
  for (final other in pool) {
    if (other.id == item.id) continue;
    final text = kind == TestQuestionKind.wordToDefinition
        ? (other.primaryDefinition?.text.trim() ?? '')
        : other.word.trim();
    if (text.isNotEmpty && text != correct) candidates.add(text);
  }
  if (candidates.isEmpty) return null;

  final list = candidates.toList(growable: true)..shuffle(rng);
  final options = [correct, ...list.take(math.max(1, optionCount - 1))];
  if (options.length < 2) return null;
  options.shuffle(math.Random(correct.hashCode ^ rng.nextInt(1 << 20)));
  return TestQuestion(
    item: item,
    kind: kind,
    options: List.unmodifiable(options),
    correctText: correct,
  );
}
