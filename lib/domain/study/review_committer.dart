import '../entities/word_item.dart';
import 'review_source.dart';
import 'study_session.dart';

/// 一次作答的持久化结果。
class ReviewCommitOutcome {
  const ReviewCommitOutcome({
    required this.answer,
    required this.state,
    required this.advanced,
  });

  final StudyAnswer answer;

  /// 作答后的调度状态（落库后的值）。
  final SchedulingState state;

  /// 是否推进了 SM-2。同一学习日重复作答同一词时为 false（只记流水）。
  final bool advanced;
}

/// 答题落库端口：UI 只依赖这个接口，测试可替换为内存实现。
abstract interface class ReviewCommitter {
  Future<ReviewCommitOutcome> commitAnswer({
    required StudyCard card,
    required bool correct,
    required Duration elapsed,
    required DateTime reviewedAt,
    bool isNew = false,

    /// 覆盖自动评分：重复阶梯在「该词最后一次出现」时用汇总口径结算
    /// （任一次答错 q=2 / 有犹豫 q=3 / 全秒答 q=4）。
    int? qualityOverride,

    /// 本局会话 id：同一局同一个词只结算一次（唯一键幂等，07 §3）。
    String? sessionId,

    /// 0.6：结算时的最差自评档位（known / fuzzy / forgot）。
    String? rating,

    /// 0.6：本次结算折算的 q（2/3/4）。
    int? qValue,

    /// 拼写题是否用了提示。
    bool usedHint = false,

    /// 该词在本局的第几次出现（1 起）。
    int? ladderIndex,

    /// 0.15 流水来源：错词本重练不占当天复习名额。
    ReviewSource source = ReviewSource.study,
  });
}
