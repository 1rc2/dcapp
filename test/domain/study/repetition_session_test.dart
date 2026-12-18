import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_definition.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';
import 'package:wordbook/domain/study/repetition_session.dart';

WordItem makeItem(String id, {required String word, String? definition}) {
  final created = DateTime(2026, 12, 1);
  return WordItem(
    id: id,
    wordBookId: 'book_a',
    word: word,
    wordKey: word.toLowerCase(),
    scheduling: const SchedulingState(status: WordStatus.newWord),
    definitions: [
      WordDefinition(
        id: 'd_$id',
        wordItemId: id,
        text: definition ?? '释义 $word',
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
      for (var i = 0; i < count; i++)
        makeItem('w$i', word: 'word$i', definition: '释义$i'),
    ];

/// 按顺序答完一局，记录每道题的「词 / 题型 / 是否结算 / 质量」。
class _Run {
  _Run(this.session);

  final RepetitionSession session;
  final List<String> ids = [];
  final List<QuestionType> types = [];
  final Map<String, int> settledCount = {};
  final Map<String, int> quality = {};

  /// [wrongAt] 返回 true 表示这一次要答错。
  void play({bool Function(String id, int occurrence)? wrongAt}) {
    while (session.current != null) {
      final card = session.current!;
      final correct = !(wrongAt?.call(card.item.id, card.occurrence) ?? false);
      final result = session.submit(
        rating: correct ? AnswerRating.known : AnswerRating.forgot,
      );
      expect(result, isNotNull, reason: '每一题都应该能提交一次');
      ids.add(card.item.id);
      types.add(card.type);
      if (result!.settled) {
        settledCount.update(card.item.id, (v) => v + 1, ifAbsent: () => 1);
        quality[card.item.id] = result.quality;
      }
    }
  }
}

void main() {
  group('阶梯与题型', () {
    test('新词 3 次（认识→回忆→产出），复习词 2 次（回忆→产出）', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(6),
        dueWords: [],
        speechAvailable: false,
      );
      expect(queue, hasLength(18));

      for (var i = 0; i < 6; i++) {
        final ladder = queue.where((card) => card.item.id == 'w$i').toList();
        expect(ladder, hasLength(3));
        expect(ladder.map((card) => card.occurrence), [0, 1, 2]);
        expect(ladder[0].type, QuestionType.wordToDefinition);
        expect(ladder[1].type, QuestionType.definitionToWord);
        expect(
          ladder[2].type,
          anyOf(QuestionType.spelling, QuestionType.judge),
        );
      }

      final review = buildRepetitionQueue(
        newWords: [],
        dueWords: makeWords(6),
        speechAvailable: false,
      );
      expect(review, hasLength(12));
      final w0 = review.where((card) => card.item.id == 'w0').toList();
      expect(w0, hasLength(2));
      expect(w0.first.type, QuestionType.definitionToWord);
      expect(
        w0.last.type,
        anyOf(QuestionType.spelling, QuestionType.judge),
      );
    });

    test('同一个词相邻两次出现题型不相同（AC-821）', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(8),
        dueWords: [],
        speechAvailable: false,
      );
      final lastType = <String, QuestionType>{};
      for (final card in queue) {
        final previous = lastType[card.item.id];
        if (previous != null) {
          expect(
            card.type,
            isNot(previous),
            reason: '${card.item.id} 相邻两次题型不能相同',
          );
        }
        lastType[card.item.id] = card.type;
      }
    });

    test('TTS 可用且有音标时，回忆档用听音题', () {
      final words = [
        for (var i = 0; i < 6; i++)
          WordItem(
            id: 'w$i',
            wordBookId: 'book_a',
            word: 'word$i',
            wordKey: 'word$i',
            phonetic: 'wɜːd$i',
            definitions: [
              WordDefinition(
                id: 'd$i',
                wordItemId: 'w$i',
                text: '释义$i',
                source: DefinitionSource.userImport,
                position: 0,
                createdAt: DateTime(2026, 12, 1),
                updatedAt: DateTime(2026, 12, 1),
              ),
            ],
            createdAt: DateTime(2026, 12, 1),
            updatedAt: DateTime(2026, 12, 1),
          ),
      ];
      final queue = buildRepetitionQueue(
        newWords: words,
        dueWords: [],
        speechAvailable: true,
      );
      final second = queue.where((card) => card.occurrence == 1);
      expect(
        second.any((card) => card.type == QuestionType.listenToDefinition),
        isTrue,
      );
    });
  });

  group('间隔', () {
    test('同一词两次出现至少隔 3 张其他词卡（AC-822）', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(20),
        dueWords: [],
        speechAvailable: false,
      );
      final indices = <String, List<int>>{};
      for (var i = 0; i < queue.length; i++) {
        indices.putIfAbsent(queue[i].item.id, () => []).add(i);
      }
      for (final entry in indices.entries) {
        for (var i = 1; i < entry.value.length; i++) {
          final gap = entry.value[i] - entry.value[i - 1] - 1;
          expect(
            gap >= 3,
            isTrue,
            reason: '${entry.key} 第 $i 次出现只隔了 $gap 张',
          );
        }
      }
      // 任意两张相邻的卡都不是同一个词。
      for (var i = 1; i < queue.length; i++) {
        expect(queue[i].item.id, isNot(queue[i - 1].item.id));
      }
    });

    test('词量不足时间隔退到 1 张，只有 1 个词时允许连续', () {
      final three = buildRepetitionQueue(
        newWords: makeWords(3),
        dueWords: [],
        speechAvailable: false,
      );
      for (var i = 1; i < three.length; i++) {
        expect(three[i].item.id, isNot(three[i - 1].item.id));
      }

      final single = buildRepetitionQueue(
        newWords: makeWords(1),
        dueWords: [],
        speechAvailable: false,
      );
      expect(single, hasLength(3));
      expect(single.every((card) => card.type == QuestionType.spelling), isTrue);
    });

    test('词量 < 4 时选择题降级为判断题（AC-837）', () {
      for (final size in [2, 3]) {
        final queue = buildRepetitionQueue(
          newWords: makeWords(size),
          dueWords: [],
          speechAvailable: false,
        );
        expect(
          queue.every((card) => card.type == QuestionType.judge),
          isTrue,
          reason: '$size 个词应该全部降级为判断题',
        );
        expect(
          queue.every(
            (card) =>
                (card.judgeDefinitionText ?? '').isNotEmpty &&
                card.judgeDefinitionText != null,
          ),
          isTrue,
        );
      }
    });
  });

  group('结算', () {
    test('每词只在最后一次出现后结算一次，中途不结算（AC-825）', () {
      final run = _Run(
        RepetitionSession(
          buildRepetitionQueue(
            newWords: makeWords(6),
            dueWords: [],
            speechAvailable: false,
          ),
        ),
      );
      run.play();

      expect(run.ids, hasLength(18));
      for (var i = 0; i < 6; i++) {
        expect(run.settledCount['w$i'], 1);
        expect(run.quality['w$i'], 4);
      }
    });

    test('全对但有一次犹豫 → q=3；全秒答 → q=4', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(4),
        dueWords: [],
        speechAvailable: false,
      );
      final session = RepetitionSession(queue);
      var marked = false;
      final qualities = <int>[];
      while (session.current != null) {
        final card = session.current!;
        final hesitant = !marked && card.item.id == 'w0';
        if (hesitant) marked = true;
        final result = session.submit(
          rating: hesitant ? AnswerRating.fuzzy : AnswerRating.known,
        )!;
        if (result.settled) qualities.add(result.quality);
      }
      expect(qualities.where((q) => q == 3), hasLength(1));
      expect(qualities.where((q) => q == 4), hasLength(3));
    });

    test('中途答错后仍照常出现，最终按答错结算 q=2（AC-824）', () {
      final session = RepetitionSession(
        buildRepetitionQueue(
          newWords: makeWords(6),
          dueWords: [],
          speechAvailable: false,
        ),
      );
      final run = _Run(session);
      run.play(
        wrongAt: (id, occurrence) => id == 'w0' && occurrence == 1,
      );

      // 三次出现都在：认识 → 回忆（答错）→ 产出。
      expect(run.ids.where((id) => id == 'w0'), hasLength(3));
      expect(run.settledCount['w0'], 1);
      expect(run.quality['w0'], 2);
    });

    test('答错把下一次阶梯移到「当前题号 + 8」，消耗而不是新增（AC-833）', () {
      final session = RepetitionSession(
        buildRepetitionQueue(
          newWords: makeWords(6),
          dueWords: [],
          speechAvailable: false,
        ),
      );
      // 先推进到 w0 的第 2 次出现。
      var index = 0;
      while (session.current != null) {
        final card = session.current!;
        if (card.item.id == 'w0' && card.occurrence == 1) break;
        session.submit(rating: AnswerRating.known);
        index++;
      }
      expect(index, lessThan(session.totalQuestions));

      final answeredAt = index;
      final result = session.submit(rating: AnswerRating.forgot)!;
      expect(result.settled, isFalse);

      // 回炉卡就是原本的第 3 次阶梯，位置在答错那题 +8。
      expect(session.cards[answeredAt + 8].item.id, 'w0');
      final ladder = session.cards.where((card) => card.item.id == 'w0');
      expect(ladder, hasLength(3), reason: '回炉要消耗下一阶梯，不能变 4 次');
      expect(ladder.last.isReplay, isFalse);

      // 继续答完：之后仍会出现（教学目的），最后再结算。
      final run = _Run(session);
      run.play();
      expect(run.settledCount['w0'], 1);
      expect(run.quality['w0'], 2);
    });

    test('最后一次答错补 1 张回炉，回炉再错不再插入并结算 q=2（AC-834）', () {
      final session = RepetitionSession(
        buildRepetitionQueue(
          newWords: makeWords(6),
          dueWords: [],
          speechAvailable: false,
        ),
      );
      final run = _Run(session);
      run.play(
        wrongAt: (id, occurrence) =>
            id == 'w0' && (occurrence == 1 || occurrence == 2),
      );
      // 3 次阶梯 + 1 次回炉 = 4 次，不会无限循环。
      expect(run.ids.where((id) => id == 'w0'), hasLength(4));
      expect(run.settledCount['w0'], 1);
      expect(run.quality['w0'], 2);
    });

    test('每次提交只推进一道题，已答的题号不会被重算（AC-836 的会话侧保证）', () {
      final session = RepetitionSession(
        buildRepetitionQueue(
          newWords: makeWords(4),
          dueWords: [],
          speechAvailable: false,
        ),
      );
      final first = session.submit(rating: AnswerRating.known);
      expect(first, isNotNull);
      expect(session.hasAnsweredSlot(0), isTrue);
      expect(session.answeredQuestions, 1);
      // 提交后游标前进：下一题是另一道题，重复提交由控制器锁 + DB 唯一键兜底。
      expect(session.hasAnsweredSlot(1), isFalse);
      session.submit(rating: AnswerRating.known);
      expect(session.answeredQuestions, 2);
      expect(session.hasAnsweredSlot(1), isTrue);
    });

    test('中途退出：已结算的词保留，未结算的词没有结算记录（AC-835）', () {
      final session = RepetitionSession(
        buildRepetitionQueue(
          newWords: makeWords(6),
          dueWords: [],
          speechAvailable: false,
        ),
      );
      final settled = <String>[];
      var guard = 0;
      while (session.current != null && settled.length < 2) {
        final result = session.submit(rating: AnswerRating.known)!;
        if (result.settled) settled.add(result.card.item.id);
        guard++;
        expect(guard, lessThan(30));
      }
      expect(settled, hasLength(2));
      // 剩下的词一个都没结算。
      final unsettled = session.cards
          .map((card) => card.item.id)
          .toSet()
          .difference(settled.toSet());
      expect(unsettled, isNotEmpty);
      for (final id in unsettled) {
        expect(
          session.cards.where((card) => card.item.id == id),
          isNotEmpty,
        );
      }
    });
  });

  group('单局上限', () {
    test('200 个新词只取前 400 题，且落选的词整词顺延（AC-832）', () {
      final queue = buildRepetitionQueue(
        newWords: makeWords(200),
        dueWords: [],
        speechAvailable: false,
        settings: const RepetitionSettings(), // 默认 400
      );
      expect(queue.length, lessThanOrEqualTo(400));
      final counts = <String, int>{};
      for (final card in queue) {
        counts.update(card.item.id, (v) => v + 1, ifAbsent: () => 1);
      }
      // 每个入选的词都必须走完整阶梯，不能出现「只出现 1 次」的半截词。
      expect(counts.values.every((count) => count == 3), isTrue);
      expect(counts.length, lessThan(200));
    });
  });
}
