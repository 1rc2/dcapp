import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/study/quiz_plan.dart';

void main() {
  group('计划页题量预估（07 §5）', () {
    test('20 个新词 + 46 个复习：按词 × 阶梯算，含 10% 回炉余量并向十位取整', () {
      final estimate = estimateQuizPlan(newWords: 20, reviewWords: 46);
      // 20×3 + 46×2 = 152 → ×1.1 = 167.2 → 170
      expect(estimate.questions, 170);
      expect(estimate.newWords, 20);
      expect(estimate.reviewWords, 46);
      expect(estimate.minutes, greaterThan(0));
    });

    test('新词上限调到 10：新词部分是 30 道题，不是 10 道（AC-830）', () {
      final estimate = estimateQuizPlan(newWords: 10, reviewWords: 0);
      // 10×3 = 30 → ×1.1 = 33 → 40
      expect(estimate.questions, 40);
    });

    test('超过 150 题给黄条；超过 400 题提示单局上限', () {
      expect(estimateQuizPlan(newWords: 20, reviewWords: 200).isHeavy, isTrue);
      expect(estimateQuizPlan(newWords: 20, reviewWords: 46).isHeavy, isTrue);
      expect(estimateQuizPlan(newWords: 5, reviewWords: 5).isHeavy, isFalse);
      expect(estimateQuizPlan(newWords: 20, reviewWords: 200).isOverCap, isTrue);
    });

    test('没有任务时是 0 题 0 分钟', () {
      final estimate = estimateQuizPlan(newWords: 0, reviewWords: 0);
      expect(estimate.questions, 0);
      expect(estimate.minutes, 0);
    });
  });

  group('0.12 积压判定（计划页默认顺延新词）', () {
    test('待复习 > 新词上限×3 且 >60 才算积压', () {
      expect(isBacklog(dueToday: 61, totalNewLimit: 20), isTrue);
      expect(isBacklog(dueToday: 60, totalNewLimit: 20), isFalse);
      expect(isBacklog(dueToday: 61, totalNewLimit: 0), isFalse,
          reason: '新词上限为 0 时本来就只复习，不算积压');
      expect(isBacklog(dueToday: 61, totalNewLimit: 30), isFalse,
          reason: '61 不大于 90');
    });
  });
}
