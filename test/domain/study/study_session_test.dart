import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/srs/sm2.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/study_session.dart';

WordItem makeItem(
  String id, {
  String word = 'abandon',
  String? definition = 'v. 放弃',
  DateTime? dueAt,
  DateTime? wrongAt,
  bool? lastReviewCorrect,
}) {
  final created = DateTime(2026, 12, 1);
  return WordItem(
    id: id,
    wordBookId: 'book_a',
    word: word,
    wordKey: word.toLowerCase(),
    scheduling: SchedulingState(
      status: WordStatus.review,
      intervalDays: 1,
      repetitions: 1,
      nextReviewAt: dueAt,
    ),
    wrongAt: wrongAt,
    lastReviewCorrect: lastReviewCorrect,
    definitions: definition == null
        ? const []
        : [
            WordDefinition(
              id: 'd_$id',
              wordItemId: id,
              text: definition,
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

StudyCard makeCard(
  String id, {
  String? definition = 'v. 放弃',
  DateTime? dueAt,
  DateTime? wrongAt,
  QuestionType type = QuestionType.wordToDefinition,
}) {
  return StudyCard(
    item: makeItem(id, definition: definition, dueAt: dueAt, wrongAt: wrongAt),
    type: type,
  );
}

void main() {
  group('四档评分与时限（题面 ≥24 字符放宽到 12 秒）', () {
    test('普通短题面：8 秒内 q=4，超过 q=3', () {
      final card = makeCard('w1', definition: 'v. 放弃');
      expect(card.timing, AnswerTiming.standard);
      expect(
        Sm2Scheduler.qualityFromAnswer(correct: true, elapsed: const Duration(seconds: 8), timing: card.timing),
        4,
      );
      expect(
        Sm2Scheduler.qualityFromAnswer(correct: true, elapsed: const Duration(seconds: 9), timing: card.timing),
        3,
      );
    });

    test('题面恰好 24 字符：看义选词为 12 秒档；看词选义仍是 8 秒档', () {
      final boundary = 'a' * longDefinitionCharacterThreshold;
      expect(boundary.length, 24);
      expect(answerTimingFor(type: QuestionType.definitionToWord, stemCharacters: 24),
          AnswerTiming.extended);
      expect(answerTimingFor(type: QuestionType.definitionToWord, stemCharacters: 23),
          AnswerTiming.standard);
      expect(answerTimingFor(type: QuestionType.wordToDefinition, stemCharacters: 24),
          AnswerTiming.standard);

      final longDefinitionCard = makeCard(
        'w2',
        definition: boundary,
        type: QuestionType.definitionToWord,
      );
      expect(longDefinitionCard.timing, AnswerTiming.extended);
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: true,
          elapsed: const Duration(seconds: 12),
          timing: longDefinitionCard.timing,
        ),
        4,
      );
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: true,
          elapsed: const Duration(seconds: 13),
          timing: longDefinitionCard.timing,
        ),
        3,
      );

      // 看词选义的题面是单词本身，不因释义长而放宽
      final longDefinitionButShortWord = makeCard('w3', definition: boundary);
      expect(longDefinitionButShortWord.timing, AnswerTiming.standard);
    });

    test('听音题固定 12 秒档；答错始终 q=2', () {
      expect(answerTimingFor(type: QuestionType.listening, stemCharacters: 1), AnswerTiming.extended);
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: false,
          elapsed: const Duration(milliseconds: 200),
          timing: AnswerTiming.extended,
        ),
        2,
      );
    });
  });

  group('会话不重复', () {
    test('答错的词不会在本局再次出现', () {
      final session = StudySession([
        makeCard('w1'),
        makeCard('w2'),
        makeCard('w3'),
      ]);

      expect(session.current!.item.id, 'w1');
      final answer = session.submit(
        correct: false,
        elapsed: const Duration(seconds: 3),
        reviewedAt: DateTime(2026, 12, 16, 10),
      );
      expect(answer.quality, 2);
      expect(session.wrongItemIds, ['w1']);

      expect(session.current!.item.id, 'w2');
      session.submit(
        correct: true,
        elapsed: const Duration(seconds: 2),
        reviewedAt: DateTime(2026, 12, 16, 10, 1),
      );
      expect(session.current!.item.id, 'w3');
      session.submit(
        correct: true,
        elapsed: const Duration(seconds: 2),
        reviewedAt: DateTime(2026, 12, 16, 10, 2),
      );

      expect(session.isFinished, isTrue);
      expect(session.current, isNull);
      expect(session.hasAnswered('w1'), isTrue);
      expect(session.answers.length, 3);
      expect(session.wrongItemIds, ['w1']);
    });

    test('重复传入的卡片自动去重；跳过不产生作答记录', () {
      final session = StudySession([
        makeCard('w1'),
        makeCard('w1'),
        makeCard('w2'),
      ]);
      expect(session.total, 2);
      session.skip();
      expect(session.answers, isEmpty);
      expect(session.hasAnswered('w1'), isTrue);
      expect(session.current!.item.id, 'w2');
    });

    test('回炉卡插在 8 张之后，且本局只多这一张', () {
      final session = StudySession([
        for (var i = 0; i < 20; i++) makeCard('w$i'),
      ]);
      final first = session.current!;
      session.submit(
        correct: true,
        elapsed: const Duration(seconds: 1),
        reviewedAt: DateTime(2026, 12, 16, 10),
      );
      session.requeue(first);

      expect(session.total, 21);
      expect(session.hasAnswered(first.item.id), isFalse);

      // 再答 8 张，第 9 张就是回炉卡（不是第 9 张之外的某个位置）。
      for (var i = 1; i <= 8; i++) {
        session.submit(
          correct: true,
          elapsed: const Duration(seconds: 1),
          reviewedAt: DateTime(2026, 12, 16, 10, i),
        );
      }
      expect(session.current!.item.id, first.item.id);
      expect(session.cards.where((c) => c.item.id == first.item.id), hasLength(2));
    });

    test('会话结束后继续提交会抛错', () {
      final session = StudySession([makeCard('w1')]);
      session.submit(
        correct: true,
        elapsed: const Duration(seconds: 1),
        reviewedAt: DateTime(2026, 12, 16, 10),
      );
      expect(
        () => session.submit(
          correct: true,
          elapsed: const Duration(seconds: 1),
          reviewedAt: DateTime(2026, 12, 16, 10),
        ),
        throwsStateError,
      );
    });
  });

  group('队列组装', () {
    final now = DateTime(2026, 12, 16, 10);

    test('错词优先，其次按到期时间，随机源可复现', () {
      final queue = buildStudyQueue(
        due: [
          makeCard('due_late', dueAt: now.subtract(const Duration(hours: 1))),
          makeCard('wrong_old', dueAt: now, wrongAt: now.subtract(const Duration(days: 1))),
          makeCard('due_early', dueAt: now.subtract(const Duration(days: 2))),
          makeCard('wrong_new', dueAt: now, wrongAt: now.subtract(const Duration(hours: 2))),
        ],
        newWords: const [],
        wrongItemIds: {'wrong_old', 'wrong_new'},
        random: Random(7),
      );
      expect(queue.map((c) => c.item.id).toList(), [
        'wrong_new',
        'wrong_old',
        'due_early',
        'due_late',
      ]);
    });

    test('到期与新词各自受上限约束，并去重', () {
      final queue = buildStudyQueue(
        due: [
          makeCard('d1', dueAt: now),
          makeCard('d2', dueAt: now),
          makeCard('d3', dueAt: now),
        ],
        newWords: [makeCard('n1'), makeCard('n2'), makeCard('d1')],
        wrongItemIds: const {},
        reviewLimit: 2,
        newLimit: 1,
        random: Random(1),
      );
      expect(queue.length, 3);
      expect(queue.where((c) => c.item.id == 'd1').length, 1);
    });

    test('错词不会因为复习上限被挤掉', () {
      final queue = buildStudyQueue(
        due: [
          makeCard('d1', dueAt: now.subtract(const Duration(days: 5))),
          makeCard('d2', dueAt: now.subtract(const Duration(days: 4))),
          makeCard('wrong', dueAt: now.subtract(const Duration(hours: 1)), wrongAt: now),
        ],
        newWords: const [],
        wrongItemIds: {'wrong'},
        reviewLimit: 2,
        random: Random(2),
      );
      expect(queue.map((c) => c.item.id), contains('wrong'));
    });
  });

  group('错词次日重练', () {
    test('答错后 next_review_at 落在次日 04:00，次日队列自然包含', () {
      const scheduler = Sm2Scheduler();
      final reviewedAt = DateTime(2026, 12, 16, 23, 30);
      final state = scheduler.review(
        state: makeItem('w1').scheduling,
        quality: Sm2Scheduler.qualityFromAnswer(
          correct: false,
          elapsed: const Duration(seconds: 5),
        ),
        reviewedAt: reviewedAt,
      );
      expect(state.intervalDays, 1);
      expect(state.nextReviewAt, DateTime(2026, 12, 17, 4));
      expect(state.isDue(DateTime(2026, 12, 16, 23, 59)), isFalse);
      expect(state.isDue(DateTime(2026, 12, 17, 4)), isTrue);
    });
  });
}
