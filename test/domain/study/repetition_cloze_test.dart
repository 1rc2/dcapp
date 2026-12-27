import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/repetition_session.dart';

WordItem makeItem(String id, String word) {
  final created = DateTime(2026, 12, 1);
  return WordItem(
    id: id,
    wordBookId: 'book_a',
    word: word,
    wordKey: word.toLowerCase(),
    definitions: [
      WordDefinition(
        id: 'd_$id',
        wordItemId: id,
        text: '释义 $word',
        source: DefinitionSource.userImport,
        position: 0,
        createdAt: created,
        updatedAt: created,
      ),
    ],
    createdAt: created,
    updatedAt: created,
  );
}

List<WordItem> makeWords(int count) => [
      for (var i = 0; i < count; i++) makeItem('w$i', 'word$i'),
    ];

void main() {
  test('有例句的词排例句填空，缺例句的词照常出其它题型且题量不变', () {
    final words = makeWords(6);
    final sentences = {
      'word0': 'We should word0 this plan today.',
      'word1': 'Please word1 the water slowly.',
    };
    final queue = buildRepetitionQueue(
      newWords: words,
      dueWords: const [],
      speechAvailable: false,
      clozeSentences: sentences,
    );

    // 题量仍是 6 × 3，不能因为有的词没例句就少出题。
    expect(queue, hasLength(18));
    final cloze = queue.where((card) => card.type == QuestionType.cloze).toList();
    expect(cloze, isNotEmpty);
    for (final card in cloze) {
      expect(sentences.containsKey(card.item.wordKey), isTrue);
      expect(card.clozeText, contains('______'));
      expect(card.clozeSourceText, isNotNull);
    }
    // 没有例句的词一张填空都不排。
    for (final card in queue) {
      if (!sentences.containsKey(card.item.wordKey)) {
        expect(card.type, isNot(QuestionType.cloze));
      }
    }
  });

  test('同一词每局最多一张填空题，且相邻两次题型不同', () {
    final words = makeWords(20);
    final sentences = {
      for (final item in words) item.wordKey: 'A sentence with ${item.word} inside.',
    };
    final queue = buildRepetitionQueue(
      newWords: words,
      dueWords: const [],
      speechAvailable: false,
      clozeSentences: sentences,
    );

    final lastType = <String, QuestionType>{};
    final clozeCount = <String, int>{};
    for (final card in queue) {
      final previous = lastType[card.item.id];
      if (previous != null) {
        expect(card.type, isNot(previous), reason: '${card.item.id} 相邻题型重复');
      }
      lastType[card.item.id] = card.type;
      if (card.type == QuestionType.cloze) {
        clozeCount.update(card.item.id, (v) => v + 1, ifAbsent: () => 1);
      }
    }
    expect(clozeCount.values.every((count) => count <= 1), isTrue);

    // 同词间隔仍 ≥ 3 张。
    final indices = <String, List<int>>{};
    for (var i = 0; i < queue.length; i++) {
      indices.putIfAbsent(queue[i].item.id, () => []).add(i);
    }
    for (final entry in indices.entries) {
      for (var i = 1; i < entry.value.length; i++) {
        expect(entry.value[i] - entry.value[i - 1] - 1, greaterThanOrEqualTo(3));
      }
    }
  });

  test('关闭填空题后不再出现 cloze；缺例句时铺满判断题仍能凑出一局', () {
    final words = makeWords(6);
    final off = buildRepetitionQueue(
      newWords: words,
      dueWords: const [],
      speechAvailable: false,
      preferences: LearningPreferences.defaults.copyWith(cloze: false),
      clozeSentences: {'word0': 'They word0 it.'},
    );
    expect(off.any((card) => card.type == QuestionType.cloze), isFalse);

    final noExamples = buildRepetitionQueue(
      newWords: makeWords(3),
      dueWords: const [],
      speechAvailable: false,
      clozeSentences: const {},
    );
    expect(noExamples, hasLength(9));
    expect(
      noExamples.every((card) => card.type == QuestionType.judge),
      isTrue,
      reason: '词量不足选项数时仍按判断题兜底',
    );
  });

  test('拼写全关且没有可用产出题型时回落判断题', () {
    final queue = buildRepetitionQueue(
      newWords: makeWords(6),
      dueWords: const [],
      speechAvailable: false,
      preferences: LearningPreferences.defaults.copyWith(
        spell: false,
        listenSpell: false,
        cloze: false,
      ),
      clozeSentences: {'word0': 'They word0 it.'},
    );
    expect(
      queue.where((card) => card.occurrence == 2).every(
            (card) => card.type == QuestionType.judge,
          ),
      isTrue,
    );
  });

  test('AI 判分题型：需要中文例句才排中译英，否则退到造句', () {
    final words = makeWords(6);
    final queue = buildRepetitionQueue(
      newWords: words,
      dueWords: const [],
      speechAvailable: false,
      preferences: LearningPreferences.defaults.copyWith(
        spell: false,
        cloze: false,
        sentenceMaking: true,
        translation: true,
      ),
      translationSentences: {'word0': '他们放弃了计划。'},
    );
    final translation = queue.where((card) => card.type == QuestionType.translation);
    expect(translation, isNotEmpty);
    expect(
      translation.every((card) => card.aiSourceText == '他们放弃了计划。'),
      isTrue,
    );
    expect(
      queue.where((card) => card.item.id != 'w0').any(
            (card) => card.type == QuestionType.translation,
          ),
      isFalse,
      reason: '没有中文例句的词不排中译英',
    );
    expect(queue.any((card) => card.type == QuestionType.sentenceMaking), isTrue);
  });
}
