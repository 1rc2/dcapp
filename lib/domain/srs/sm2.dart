import 'dart:math' as math;

import '../../core/study_day.dart';
import '../entities/word_item.dart';

/// 作答时限档位：普通题 8 秒，听音题 / 长释义 12 秒。
/// 只影响「答对算 q=3 还是 q=4」，不影响 q=2（答错）。
enum AnswerTiming {
  standard(Duration(seconds: 8)),
  extended(Duration(seconds: 12));

  const AnswerTiming(this.threshold);
  final Duration threshold;
}

/// SM-2 参数。默认值与经典论文一致，仅把「最长间隔」与「学习日边界」显式化。
class Sm2Config {
  const Sm2Config({
    this.minEaseFactor = 1.3,
    this.maxEaseFactor = 2.8,
    this.maxIntervalDays = 365,
    this.dayStartHour = 4,
    this.masteredIntervalDays = 30,
  });

  final double minEaseFactor;
  final double maxEaseFactor;
  final int maxIntervalDays;

  /// 学习日从本地时间几点开始。默认 04:00：熬夜到 1 点仍算「昨天」的任务，
  /// 但不会把 23:59 与 00:01 拆成两天。
  final int dayStartHour;
  final int masteredIntervalDays;
}

/// 纯函数 SM-2 调度器：不读时钟、不写库，输入输出都是值对象。
///
/// 与产品的约定：
///   * SM-2 只吃「本次作答质量 q」，不吃 AI 掌握分（见 05 文档）；
///   * q < 3 视为遗忘：repetitions 归零、间隔回到 1 天、lapses+1；
///   * 难度因子 EF 每次作答都更新并夹在 [1.3, 2.8]，避免连续答错后永远 1 天。
class Sm2Scheduler {
  const Sm2Scheduler([this.config = const Sm2Config()]);

  final Sm2Config config;

  SchedulingState review({
    required SchedulingState state,
    required int quality,
    required DateTime reviewedAt,
  }) {
    if (state.status == WordStatus.suspended) return state;

    final q = quality < 0 ? 0 : (quality > 5 ? 5 : quality);
    final double nextEase = (state.easeFactor +
            (0.1 - (5 - q) * (0.08 + (5 - q) * 0.02)))
        .clamp(config.minEaseFactor, config.maxEaseFactor)
        .toDouble();

    late final int repetitions;
    late final int intervalDays;
    late final int lapses;
    late final WordStatus status;

    if (q < 3) {
      repetitions = 0;
      intervalDays = 1;
      lapses = state.lapses + 1;
      status = WordStatus.learning;
    } else {
      lapses = state.lapses;
      repetitions = state.repetitions + 1;
      if (repetitions == 1) {
        intervalDays = 1;
      } else if (repetitions == 2) {
        intervalDays = 6;
      } else {
        intervalDays = math.max(
          1,
          (math.max(state.intervalDays, 1) * nextEase).round(),
        );
      }
      status = intervalDays >= config.masteredIntervalDays
          ? WordStatus.mastered
          : WordStatus.review;
    }

    final clampedInterval = math.min(intervalDays, config.maxIntervalDays);
    return state.copyWith(
      status: status,
      easeFactor: nextEase,
      intervalDays: clampedInterval,
      repetitions: repetitions,
      lapses: lapses,
      lastReviewAt: reviewedAt,
      nextReviewAt: dueAt(reviewedAt, clampedInterval),
    );
  }

  /// 下次复习时间：学习日边界 + intervalDays，返回本地时间。
  /// 落库时统一 `millisecondsSinceEpoch`。
  DateTime dueAt(DateTime reviewedAt, int intervalDays) {
    return studyDayStart(reviewedAt, dayStartHour: config.dayStartHour)
        .add(Duration(days: intervalDays));
  }

  /// 把「一次作答」映射为产品定稿的四档 q：2 / 3 / 4 / 5。
  ///
  /// 规则（唯一入口，避免各题型各写一套）：
  ///   * 答错 → q=2（当场不重考，同一局不再出现，次日错词重练）
  ///   * 答对且用时可接受 → q=4
  ///   * 答对但超时 → q=3
  ///   * 普通题 8 秒；听音题、长释义 12 秒
  ///
  /// q=5 保留给后续「更熟练掌握」的判定（如极速作答/用户主动标记），
  /// P0 自动评分不产生 q=5；算法本身仍接受 0..5。
  static int qualityFromAnswer({
    required bool correct,
    required Duration elapsed,
    AnswerTiming timing = AnswerTiming.standard,
  }) {
    if (!correct) return 2;
    return elapsed <= timing.threshold ? 4 : 3;
  }
}
