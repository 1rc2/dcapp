import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/entities/word_item.dart';
import 'package:wordbook/domain/srs/sm2.dart';

void main() {
  const scheduler = Sm2Scheduler();
  final reviewedAt = DateTime(2026, 12, 16, 10, 30);

  group('SM-2 间隔序列', () {
    test('首次答对（q=4）：1 天，次日 04:00 到期', () {
      final next = scheduler.review(
        state: const SchedulingState(),
        quality: 4,
        reviewedAt: reviewedAt,
      );
      expect(next.repetitions, 1);
      expect(next.intervalDays, 1);
      expect(next.status, WordStatus.review);
      expect(next.nextReviewAt, DateTime(2026, 12, 17, 4));
      expect(next.easeFactor, closeTo(2.5, 1e-9));
    });

    test('连续答对：1 → 6 → round(6*EF)', () {
      var state = const SchedulingState();
      state = scheduler.review(state: state, quality: 4, reviewedAt: reviewedAt);
      state = scheduler.review(state: state, quality: 4, reviewedAt: reviewedAt);
      expect(state.intervalDays, 6);
      state = scheduler.review(state: state, quality: 4, reviewedAt: reviewedAt);
      expect(state.intervalDays, 15);
      expect(state.repetitions, 3);
    });

    test('q=3（超时答对）仍算通过，但 EF 下调', () {
      final state = scheduler.review(
        state: const SchedulingState(),
        quality: 3,
        reviewedAt: reviewedAt,
      );
      expect(state.repetitions, 1);
      expect(state.intervalDays, 1);
      expect(state.status, WordStatus.review);
      expect(state.easeFactor, closeTo(2.36, 1e-9));
    });

    test('间隔达到 30 天进入 mastered', () {
      var state = const SchedulingState(
        status: WordStatus.review,
        repetitions: 4,
        intervalDays: 30,
      );
      state = scheduler.review(state: state, quality: 5, reviewedAt: reviewedAt);
      expect(state.status, WordStatus.mastered);
      expect(state.intervalDays, greaterThanOrEqualTo(30));
    });

    test('最长间隔被截断到 365 天', () {
      var state = const SchedulingState(
        status: WordStatus.review,
        repetitions: 10,
        intervalDays: 300,
      );
      state = scheduler.review(state: state, quality: 5, reviewedAt: reviewedAt);
      expect(state.intervalDays, 365);
    });
  });

  group('答错路径（q=2）', () {
    test('repetitions 归零、lapses+1、EF 下调、次日重练', () {
      final state = scheduler.review(
        state: const SchedulingState(
          status: WordStatus.review,
          repetitions: 2,
          intervalDays: 6,
        ),
        quality: 2,
        reviewedAt: reviewedAt,
      );
      expect(state.repetitions, 0);
      expect(state.intervalDays, 1);
      expect(state.lapses, 1);
      expect(state.status, WordStatus.learning);
      expect(state.easeFactor, closeTo(2.18, 1e-9));

      // 当天不再出现：次日上午仍不到期，次日 04:00 后到期
      expect(state.isDue(reviewedAt.add(const Duration(hours: 6))), isFalse);
      expect(state.isDue(DateTime(2026, 12, 17, 5)), isTrue);
    });

    test('EF 下限 1.3：连续答错不会跌破', () {
      var state = const SchedulingState(easeFactor: 1.3);
      for (var i = 0; i < 5; i++) {
        state = scheduler.review(state: state, quality: 2, reviewedAt: reviewedAt);
      }
      expect(state.easeFactor, 1.3);
    });

    test('算法防御：q 越界时夹紧到 0..5（P0 自动评分不会产生越界值）', () {
      final state = scheduler.review(
        state: const SchedulingState(),
        quality: 9,
        reviewedAt: reviewedAt,
      );
      expect(state.easeFactor, closeTo(2.6, 1e-9));
    });

    test('suspended 单词不参与调度', () {
      const frozen = SchedulingState(status: WordStatus.suspended);
      expect(
        scheduler.review(state: frozen, quality: 5, reviewedAt: reviewedAt).status,
        WordStatus.suspended,
      );
    });
  });

  group('学习日边界', () {
    test('凌晨 2 点仍算前一天，到期时间为今天 04:00', () {
      final due = scheduler.dueAt(DateTime(2026, 12, 16, 2, 0), 1);
      expect(due, DateTime(2026, 12, 16, 4));
    });

    test('上午 10 点到期为次日 04:00', () {
      final due = scheduler.dueAt(DateTime(2026, 12, 16, 10, 0), 1);
      expect(due, DateTime(2026, 12, 17, 4));
    });
  });

  group('四档评分与时限', () {
    test('答错一律 q=2', () {
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: false,
          elapsed: const Duration(seconds: 2),
        ),
        2,
      );
    });

    test('普通题 8 秒内答对 q=4，超过 q=3', () {
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: true,
          elapsed: const Duration(seconds: 8),
        ),
        4,
      );
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: true,
          elapsed: const Duration(seconds: 9),
        ),
        3,
      );
    });

    test('听音题 / 长释义放宽到 12 秒', () {
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: true,
          elapsed: const Duration(seconds: 12),
          timing: AnswerTiming.extended,
        ),
        4,
      );
      expect(
        Sm2Scheduler.qualityFromAnswer(
          correct: true,
          elapsed: const Duration(seconds: 13),
          timing: AnswerTiming.extended,
        ),
        3,
      );
    });
  });
}
