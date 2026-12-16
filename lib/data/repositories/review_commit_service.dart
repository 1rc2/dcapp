import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../core/study_day.dart';
import '../../domain/srs/sm2.dart';
import '../../domain/study/review_committer.dart';
import '../../domain/study/study_session.dart';
import '../db/app_database.dart';
import 'word_item_repository_sqlite.dart';

/// 一次答题 = 一个事务：写 review_log + 更新 word_item 调度与错词标记。
///
/// 为什么单独一个服务而不是两个仓储调用：
///   * 05 文档要求「一次答题一个事务」，跨仓储各开事务会出现写了流水没更新状态；
///   * SM-2 只在 [Sm2Scheduler.review] 一处计算，这里只负责编排与落库；
///   * 错词归集（last_review_correct / wrong_at）与调度字段同时更新，
///     「答错 → 次日重练」「答对 → 离开错词集合」不会出现中间态。
class ReviewCommitService implements ReviewCommitter {
  ReviewCommitService({
    required AppDatabase database,
    required IdGenerator ids,
    Clock clock = const SystemClock(),
    Sm2Scheduler scheduler = const Sm2Scheduler(),
    this.dayStartHour = defaultStudyDayStartHour,
  })  : _database = database,
        _ids = ids,
        _clock = clock,
        _scheduler = scheduler;

  final AppDatabase _database;
  final IdGenerator _ids;
  final Clock _clock;
  final Sm2Scheduler _scheduler;
  final int dayStartHour;

  @override
  Future<ReviewCommitOutcome> commitAnswer({
    required StudyCard card,
    required bool correct,
    required Duration elapsed,
    required DateTime reviewedAt,
    bool isNew = false,
  }) async {
    final answer = StudyAnswer(
      card: card,
      correct: correct,
      quality: Sm2Scheduler.qualityFromAnswer(
        correct: correct,
        elapsed: elapsed,
        timing: card.timing,
      ),
      elapsed: elapsed,
      timing: card.timing,
      reviewedAt: reviewedAt,
    );
    final advancedState =
        _scheduler.review(state: card.item.scheduling, quality: answer.quality, reviewedAt: reviewedAt);
    final dayKey = studyDayKey(reviewedAt, dayStartHour: dayStartHour);
    final db = await _database.database;
    var advanced = true;

    await db.transaction((txn) async {
      // 同一学习日重复作答同一词：流水照记，但不重复推进间隔（避免刷间隔）。
      final sameDay = await txn.query(
        'review_log',
        columns: ['id'],
        where: 'word_item_id = ? AND reviewed_day = ?',
        whereArgs: [card.item.id, dayKey],
        limit: 1,
      );
      advanced = sameDay.isEmpty;

      final state = advanced ? advancedState : card.item.scheduling;
      await txn.insert('review_log', {
        'id': _ids.next(),
        'word_item_id': card.item.id,
        'word_book_id': card.item.wordBookId,
        'question_type': card.type.dbValue,
        'quality': answer.quality,
        'is_correct': correct ? 1 : 0,
        'is_new': isNew ? 1 : 0,
        'duration_ms': elapsed.inMilliseconds,
        'reviewed_day': dayKey,
        'created_at': reviewedAt.millisecondsSinceEpoch,
      });
      await txn.update(
        'word_item',
        SqliteWordItemRepository.reviewUpdateValues(
          state,
          correct: correct,
          reviewedAt: reviewedAt,
        ),
        where: 'id = ?',
        whereArgs: [card.item.id],
      );
    });

    return ReviewCommitOutcome(
      answer: answer,
      state: advanced ? advancedState : card.item.scheduling,
      advanced: advanced,
    );
  }

  /// 供上层在需要「用时钟的时间」时使用，避免 UI 自己拼 DateTime.now()。
  DateTime now() => _clock.now();
}
