import 'repetition_session.dart';

/// 计划页的题量与时长预估（07 §5）。
///
/// 与开局共用同一组阶梯常量：题量 = 新词 × 3 + 复习词 × 2 + 约 10% 回炉余量，
/// 再向十位取整。计划页与开局题量必须一致，否则用户点进去会觉得「怎么没完没了」。
class QuizPlanEstimate {
  const QuizPlanEstimate({
    required this.newWords,
    required this.reviewWords,
    required this.questions,
  });

  final int newWords;
  final int reviewWords;

  /// 预计题量（含约 10% 回炉余量，已向十位取整）。
  final int questions;

  /// 时间估算：选择题 6 秒、拼写题 10 秒（07 §5）。
  int get seconds {
    // 每个词一次「产出」，拼写与判断轮换，按一半估拼写题。
    final spelling = ((newWords + reviewWords) / 2).ceil();
    final capped = spelling > questions ? questions : spelling;
    final others = questions - capped;
    return others * 6 + capped * 10;
  }

  int get minutes => questions == 0 ? 0 : (seconds / 60).ceil();

  /// AC-831：超过 150 题给黄条提示，但不阻断开始。
  bool get isHeavy => questions > 150;

  /// AC-832：单局硬上限 400 题。
  bool get isOverCap => questions > RepetitionSettings.defaults.maxQuestions;

  @override
  String toString() => '$newWords 新词 + $reviewWords 复习 ≈ $questions 题';
}

/// 0.12 积压判定：待复习 > 新词上限 × 3 且 > 60（10 §6.1）。
///
/// 计划页与开局共用同一口径：积压时默认顺延新词、只排复习，
/// 但不修改任何配额；用户点「恢复新词」才在今天学新词。
bool isBacklog({required int dueToday, required int totalNewLimit}) =>
    totalNewLimit > 0 && dueToday > totalNewLimit * 3 && dueToday > 60;

QuizPlanEstimate estimateQuizPlan({
  required int newWords,
  required int reviewWords,
  RepetitionSettings settings = RepetitionSettings.defaults,
}) {
  final safeNew = newWords < 0 ? 0 : newWords;
  final safeReview = reviewWords < 0 ? 0 : reviewWords;
  final base = safeNew * settings.newWordRepetitions +
      safeReview * settings.reviewRepetitions;
  if (base == 0) {
    return const QuizPlanEstimate(newWords: 0, reviewWords: 0, questions: 0);
  }
  final withReplay = (base * 1.1).ceil();
  final questions = ((withReplay + 9) ~/ 10) * 10;
  return QuizPlanEstimate(
    newWords: safeNew,
    reviewWords: safeReview,
    questions: questions,
  );
}
