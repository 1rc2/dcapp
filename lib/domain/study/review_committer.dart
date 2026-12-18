import '../entities/word_item.dart';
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

    /// 覆盖自动评分：拼写「只差一两个字母」按认识处理，但只给 q=3（间隔更保守）。
    int? qualityOverride,
  });
}
