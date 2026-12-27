import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/repetition_session.dart';
import 'package:wordbook/domain/study/study_session.dart';

WordItem makeItem(String id) {
  final created = DateTime(2026, 12, 19);
  return WordItem(
    id: id,
    wordBookId: 'book_a',
    word: 'word$id',
    wordKey: 'word$id',
    definitions: [
      WordDefinition(
        id: 'd_$id',
        wordItemId: id,
        text: '释义 $id',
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

List<StudyCard> ladder(WordItem item, int count) => [
      for (var i = 0; i < count; i++)
        StudyCard(
          item: item,
          type: QuestionType.wordToDefinition,
          isNew: true,
          occurrence: i,
        ),
    ];

void main() {
  test('每词每局最多 3 次：第 3 次答错立即结算「忘记」并结束该词', () {
    final item = makeItem('a');
    final session = RepetitionSession(ladder(item, 3));

    final first = session.submit(rating: AnswerRating.forgot);
    expect(first!.settled, isFalse);
    expect(session.hintLevelFor('a'), 1, reason: '第 1 次错后给提示');

    final second = session.submit(rating: AnswerRating.forgot);
    expect(second!.settled, isFalse);
    expect(session.hintLevelFor('a'), 2, reason: '第 2 次错是最后一次机会');

    final third = session.submit(rating: AnswerRating.forgot);
    expect(third!.settled, isTrue);
    expect(third.quality, AnswerRating.forgot.quality);
    expect(session.attemptsFor('a'), 3);
    expect(session.isFinished, isTrue, reason: '到 3 次必须结束，不能无限循环');
  });

  test('只有一张卡时答错会补回炉，但仍在 3 次内结束', () {
    final item = makeItem('a');
    final session = RepetitionSession(ladder(item, 1));
    final first = session.submit(rating: AnswerRating.forgot);
    expect(first!.settled, isFalse);
    expect(session.totalQuestions, 2, reason: '答错插入 1 张回炉卡');

    final second = session.submit(rating: AnswerRating.forgot);
    expect(second!.settled, isTrue);
    expect(session.attemptsFor('a'), 2);
    expect(session.totalQuestions, 2);
  });

  test('无提示答对才算通过：用过提示按「模糊」结算', () {
    final item = makeItem('a');
    final session = RepetitionSession(ladder(item, 3));

    final first = session.submit(rating: AnswerRating.known, usedHint: true);
    expect(first!.settled, isFalse);
    expect(first.rating, AnswerRating.fuzzy);

    session.submit(rating: AnswerRating.known);
    final last = session.submit(rating: AnswerRating.known);
    expect(last!.settled, isTrue);
    expect(last.worstRating, AnswerRating.fuzzy);
    expect(last.quality, AnswerRating.fuzzy.quality);
  });

  test('任一错仍按「忘记」：中途答对不会拉高结算档', () {
    final item = makeItem('a');
    final session = RepetitionSession(ladder(item, 3));
    session.submit(rating: AnswerRating.forgot);
    session.submit(rating: AnswerRating.known);
    final last = session.submit(rating: AnswerRating.known);
    expect(last!.worstRating, AnswerRating.forgot);
    expect(last.quality, AnswerRating.forgot.quality);
  });

  test('斩词 dropWord：本局剩余出现全部移除，且不算结算', () {
    final a = makeItem('a');
    final b = makeItem('b');
    final session = RepetitionSession([...ladder(a, 2), ...ladder(b, 2)]);
    session.dropWord('a');
    expect(session.totalQuestions, 2);
    expect(session.totalWords, 1);
    expect(session.current!.item.id, 'b');
    session.submit(rating: AnswerRating.known);
    final last = session.submit(rating: AnswerRating.known);
    expect(last!.settled, isTrue);
    expect(session.settledWords, 1);
    expect(session.isFinished, isTrue);
  });

  test('判断题：找不到第二个词的释义时一律判「配对正确」，不出无解题', () {
    final item = makeItem('a');
    final prefs = LearningPreferences.defaults.copyWith(
      spell: false,
      listenSpell: false,
    );
    final queue = buildRepetitionQueue(
      newWords: [item],
      dueWords: const [],
      speechAvailable: false,
      preferences: prefs,
    );
    expect(queue, isNotEmpty);
    for (final card in queue) {
      expect(card.type, QuestionType.judge);
      // 只有 1 个词：拿不到「别的释义」，就必须显示自己的释义并判配对。
      expect(card.judgeDefinitionText, '释义 a');
      expect(card.judgePairCorrect, isTrue);
    }
  });

  test('关掉拼写后，答错回炉卡不会再冒出拼写题', () {
    final item = makeItem('a');
    final session = RepetitionSession(
      [
        StudyCard(
          item: item,
          type: QuestionType.definitionToWord,
          occurrence: 0,
        ),
        StudyCard(
          item: item,
          type: QuestionType.judge,
          occurrence: 1,
          judgeDefinitionText: '释义 a',
        ),
      ],
      preferences: LearningPreferences.defaults.copyWith(
        spell: false,
        listenSpell: false,
      ),
    );

    expect(session.submit(rating: AnswerRating.forgot)!.settled, isFalse);
    expect(session.submit(rating: AnswerRating.forgot)!.settled, isFalse);
    // 最后一次机会用完了：补一张回炉卡，题型必须仍遵守「拼写关闭」。
    final replay = session.current!;
    expect(replay.isReplay, isTrue);
    expect(replay.type, QuestionType.judge);
    expect(replay.judgeDefinitionText, isNotEmpty);
    expect(
      replay.judgePairCorrect,
      replay.judgeDefinitionText == '释义 a',
      reason: '配对标记必须和展示的释义一致',
    );

    final last = session.submit(rating: AnswerRating.forgot)!;
    expect(last.settled, isTrue);
    expect(session.attemptsFor('a'), 3, reason: '回炉仍受每词 3 次上限约束');
  });
}
