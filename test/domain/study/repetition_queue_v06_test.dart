import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/repetition_session.dart';

WordItem makeItem(String id, {String? phonetic}) {
  final created = DateTime(2026, 12, 1);
  return WordItem(
    id: id,
    wordBookId: 'book_a',
    word: 'word$id',
    wordKey: 'word$id',
    phonetic: phonetic,
    scheduling: const SchedulingState(status: WordStatus.newWord),
    definitions: [
      WordDefinition(
        id: 'd_$id',
        wordItemId: id,
        text: '释义$id',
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

List<WordItem> makeWords(int count, {bool phonetic = false}) => [
      for (var i = 0; i < count; i++)
        makeItem('$i', phonetic: phonetic ? 'wɜːd$i' : null),
    ];

void main() {
  group('题池六类与降级（10 §4）', () {
    test('默认：新词 = 看词选义 → 看义选词 → 拼写', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(6),
        dueWords: const [],
        speechAvailable: false,
      );
      for (var i = 0; i < 6; i++) {
        final ladder = queue.where((card) => card.item.id == '$i').toList();
        expect(ladder.map((card) => card.type), [
          QuestionType.wordToDefinition,
          QuestionType.definitionToWord,
          QuestionType.spelling,
        ]);
      }
    });

    test('听音选义：有音标且 TTS 可用时进入回忆档（AC-2316）', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(8, phonetic: true),
        dueWords: const [],
        speechAvailable: true,
      );
      final recallTypes = queue
          .where((card) => card.occurrence == 1)
          .map((card) => card.type)
          .toSet();
      expect(recallTypes, contains(QuestionType.listenToDefinition));
      // 没有音标时不硬出听音题。
      final noPhonetic = buildRepetitionQueue(
        newWords: makeWords(8),
        dueWords: const [],
        speechAvailable: true,
      );
      expect(
        noPhonetic
            .where((card) => card.occurrence == 1)
            .every((card) => card.type != QuestionType.listenToDefinition),
        isTrue,
      );
    });

    test('TTS 不可用：听音选义回落看义选词（AC-2317）', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(6, phonetic: true),
        dueWords: const [],
        speechAvailable: false,
      );
      expect(
        queue.any((card) =>
            card.type == QuestionType.listenToDefinition ||
            card.type == QuestionType.listenSpelling),
        isFalse,
      );
    });

    test('拼写两类全关：第三档走判断题（AC-2314）', () {
      final prefs = LearningPreferences.defaults.copyWith(
        spell: false,
        listenSpell: false,
      );
      final queue = buildRepetitionQueue(
        newWords: makeWords(6),
        dueWords: const [],
        speechAvailable: false,
        preferences: prefs,
      );
      expect(
        queue
            .where((card) => card.occurrence == 2)
            .every((card) => card.type == QuestionType.judge),
        isTrue,
      );
      // 复习词也只有回忆 + 判断，题量不缩水。
      final review = buildRepetitionQueue(
        newWords: const [],
        dueWords: makeWords(6),
        speechAvailable: false,
        preferences: prefs,
      );
      expect(review, hasLength(12));
      expect(
        review
            .where((card) => card.occurrence == 1)
            .every((card) => card.type == QuestionType.judge),
        isTrue,
      );
    });

    test('拼写范围仅新词：复习词退化为两次回忆（AC-2318）', () {
      final prefs = LearningPreferences.defaults.copyWith(
        spellScope: SpellScope.newOnly,
      );
      final review = buildRepetitionQueue(
        newWords: const [],
        dueWords: makeWords(6),
        speechAvailable: false,
        preferences: prefs,
      );
      expect(review, hasLength(12));
      expect(
        review.every((card) =>
            card.type == QuestionType.definitionToWord ||
            card.type == QuestionType.listenToDefinition),
        isTrue,
      );
    });

    test('拼写范围关：第三档判断题', () {
      final prefs = LearningPreferences.defaults.copyWith(
        spellScope: SpellScope.off,
      );
      final queue = buildRepetitionQueue(
        newWords: makeWords(6),
        dueWords: const [],
        speechAvailable: false,
        preferences: prefs,
      );
      expect(
        queue
            .where((card) => card.occurrence == 2)
            .every((card) => card.type == QuestionType.judge),
        isTrue,
      );
    });

    test('选项数 3：3 个词也能出选择题；2 个词降级判断（AC-2319/AC-837）', () {
      final prefs = LearningPreferences.defaults.copyWith(optionCount: 3);
      final three = buildRepetitionQueue(
        newWords: makeWords(3),
        dueWords: const [],
        speechAvailable: false,
        preferences: prefs,
      );
      expect(
        three.every((card) => card.type != QuestionType.judge),
        isTrue,
      );
      final two = buildRepetitionQueue(
        newWords: makeWords(2),
        dueWords: const [],
        speechAvailable: false,
        preferences: prefs,
      );
      expect(
        two.every((card) => card.type == QuestionType.judge),
        isTrue,
      );
    });

    test('判断题锁定不可关（AC-2311）', () {
      final prefs = LearningPreferences.defaults.withQuestion(
        QuestionType.judge,
        false,
      );
      expect(prefs.isQuestionEnabled(QuestionType.judge), isTrue);
      final queue = buildRepetitionQueue(
        newWords: makeWords(2),
        dueWords: const [],
        speechAvailable: false,
        preferences: prefs,
      );
      expect(
        queue.every((card) => card.type == QuestionType.judge),
        isTrue,
      );
    });
  });

  group('三档取最差（10 §2.3）', () {
    RepetitionSession sessionOf(int words) => RepetitionSession(
          buildRepetitionQueue(
            newWords: makeWords(words),
            dueWords: const [],
            speechAvailable: false,
          ),
        );

    /// 对某个词按给定档位依次作答，返回该词结算时的 q。
    int settleWith(List<AnswerRating> ratings) {
      final session = sessionOf(5);
      final seen = <String, int>{};
      int? settledQuality;
      while (session.current != null) {
        final card = session.current!;
        final index = seen.update(card.item.id, (v) => v + 1, ifAbsent: () => 0);
        var rating = ratings.length > index
            ? ratings[index]
            : AnswerRating.known;
        if (card.item.id != '0') rating = AnswerRating.known;
        final result = session.submit(rating: rating);
        if (result!.settled && card.item.id == '0') {
          settledQuality = result.quality;
        }
      }
      return settledQuality!;
    }

    test('全认识 → q=4；有模糊无忘记 → q=3；任一忘记 → q=2', () {
      expect(
        settleWith([
          AnswerRating.known,
          AnswerRating.known,
          AnswerRating.known,
        ]),
        4,
      );
      expect(
        settleWith([
          AnswerRating.known,
          AnswerRating.fuzzy,
          AnswerRating.known,
        ]),
        3,
      );
      expect(
        settleWith([
          AnswerRating.forgot,
          AnswerRating.known,
          AnswerRating.known,
        ]),
        2,
      );
      expect(
        settleWith([
          AnswerRating.known,
          AnswerRating.known,
          AnswerRating.forgot,
        ]),
        2,
      );
    });

    test('q 只可能是 2/3/4，不存在 q=5', () {
      final values = <int>{};
      for (final combo in [
        [AnswerRating.known, AnswerRating.known, AnswerRating.known],
        [AnswerRating.fuzzy, AnswerRating.fuzzy, AnswerRating.fuzzy],
        [AnswerRating.forgot, AnswerRating.forgot, AnswerRating.forgot],
      ]) {
        values.add(settleWith(combo));
      }
      expect(values.every((q) => q >= 2 && q <= 4), isTrue);
      expect(values.contains(5), isFalse);
    });

    test('用了拼写提示的「认识」按模糊计（10 §2.1）', () {
      final session = sessionOf(5);
      int? settledQuality;
      while (session.current != null) {
        final card = session.current!;
        final result = session.submit(
          rating: AnswerRating.known,
          usedHint: card.item.id == '0',
        );
        if (result!.settled && card.item.id == '0') {
          settledQuality = result.quality;
        }
      }
      expect(settledQuality, 3);
    });
  });

  group('重复阶梯回归（0.5 保留）', () {
    test('同词不连续、间隔 ≥3、题型不重复', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(20),
        dueWords: const [],
        speechAvailable: false,
      );
      final indices = <String, List<int>>{};
      for (var i = 0; i < queue.length; i++) {
        indices.putIfAbsent(queue[i].item.id, () => []).add(i);
        if (i > 0) {
          expect(queue[i].item.id, isNot(queue[i - 1].item.id));
        }
      }
      for (final entry in indices.entries) {
        expect(entry.value, hasLength(3));
        for (var i = 1; i < entry.value.length; i++) {
          expect(entry.value[i] - entry.value[i - 1] - 1 >= 3, isTrue);
        }
      }
      final lastType = <String, QuestionType>{};
      for (final card in queue) {
        final previous = lastType[card.item.id];
        if (previous != null) {
          expect(card.type, isNot(previous));
        }
        lastType[card.item.id] = card.type;
      }
    });

    test('400 题整词截断，未入选的词一次都不出现', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(200),
        dueWords: const [],
        speechAvailable: false,
      );
      expect(queue.length, lessThanOrEqualTo(400));
      final counts = <String, int>{};
      for (final card in queue) {
        counts.update(card.item.id, (v) => v + 1, ifAbsent: () => 1);
      }
      expect(counts.values.every((count) => count == 3), isTrue);
      expect(counts.length, lessThan(200));
    });
  });
}
