import '../../core/clock.dart';
import '../../core/ids.dart';
import '../../core/study_day.dart';
import '../../domain/entities/word_item.dart';
import '../../domain/srs/sm2.dart';
import '../../domain/study/review_committer.dart';
import '../../domain/study/review_source.dart';
import '../../domain/study/study_session.dart';
import '../db/app_database.dart';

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
  }) : _database = database,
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
    int? qualityOverride,
    String? sessionId,
    String? rating,
    int? qValue,
    bool usedHint = false,
    int? ladderIndex,
    ReviewSource source = ReviewSource.study,
  }) async {
    // 0.6：q 只来自三档自评；这里不再按时长兜底（AC-2310）。
    // 调用方没给档位时按「答对=认识 / 答错=忘记」处理。
    final quality = qualityOverride ?? (correct ? 4 : 2);
    final answer = StudyAnswer(
      card: card,
      correct: correct,
      quality: quality,
      elapsed: elapsed,
      timing: card.timing,
      reviewedAt: reviewedAt,
    );
    final advancedState = _scheduler.review(
      state: card.item.scheduling,
      quality: quality,
      reviewedAt: reviewedAt,
    );
    final dayKey = studyDayKey(reviewedAt, dayStartHour: dayStartHour);
    final db = await _database.database;
    SchedulingState? finalState;
    var advanced = true;

    await db.transaction((txn) async {
      // 每词每局只结算一次：唯一键挡住重复提交（重试/连点/恢复）
      if (sessionId != null) {
        final inserted = await txn.rawInsert(
          'INSERT OR IGNORE INTO session_word_result '
          '(session_id, word_item_id, settled_at, correct, quality) '
          'VALUES (?, ?, ?, ?, ?)',
          [sessionId, card.item.id, reviewedAt.millisecondsSinceEpoch, correct ? 1 : 0, quality],
        );
        if (inserted == 0) {
          final row = (await txn.query(
            'word_item',
            columns: [
              'status', 'ease_factor', 'interval_days', 'repetitions', 'lapses',
              'next_review_at', 'last_review_at',
            ],
            where: 'id = ?',
            whereArgs: [card.item.id],
            limit: 1,
          )).first;
          finalState = SchedulingState(
            status: WordStatus.fromDb((row['status'] as String?) ?? WordStatus.newWord.dbValue),
            easeFactor: (row['ease_factor'] as num?)?.toDouble() ?? 2.5,
            intervalDays: (row['interval_days'] as num?)?.toInt() ?? 0,
            repetitions: (row['repetitions'] as num?)?.toInt() ?? 0,
            lapses: (row['lapses'] as num?)?.toInt() ?? 0,
            nextReviewAt: _millisToDate(row['next_review_at']),
            lastReviewAt: _millisToDate(row['last_review_at']),
          );
          advanced = false;
          return;
        }
      }

      // 同一学习日重复作答同一词：流水照记，但不重复推进间隔（避免刷间隔）。
      final sameDay = await txn.query(
        'review_log',
        columns: ['id'],
        where: 'word_item_id = ? AND reviewed_day = ?',
        whereArgs: [card.item.id, dayKey],
        limit: 1,
      );
      advanced = sameDay.isEmpty;

      // 错词出本规则（04 AC-1001~1004）：答错进本；之后必须「跨学习日」
      // 连续答对 2 次才出本。同一天连刷两次不能出本，防止作弊式刷词。
      final current = await txn.query(
        'word_item',
        columns: [
          'status',
          'ease_factor',
          'interval_days',
          'repetitions',
          'lapses',
          'next_review_at',
          'last_review_at',
          'last_review_correct',
          'correct_streak',
          'last_correct_day',
          'wrong_at',
        ],
        where: 'id = ?',
        whereArgs: [card.item.id],
        limit: 1,
      );
      final currentRow = current.isEmpty
          ? const <String, Object?>{}
          : current.first;
      // 同一天重复作答（学习步骤回炉 / 手动再练）必须沿用库里已有的调度，
      // 不能用卡片的旧快照：卡片可能是本局开始时的状态，写回去会把第一次
      // 答对刚算出的间隔清成 0，第二天又被当成新词。
      final SchedulingState currentState = SchedulingState(
        status: WordStatus.fromDb(
          (currentRow['status'] as String?) ?? WordStatus.newWord.dbValue,
        ),
        easeFactor: (currentRow['ease_factor'] as num?)?.toDouble() ?? 2.5,
        intervalDays: (currentRow['interval_days'] as num?)?.toInt() ?? 0,
        repetitions: (currentRow['repetitions'] as num?)?.toInt() ?? 0,
        lapses: (currentRow['lapses'] as num?)?.toInt() ?? 0,
        nextReviewAt: _millisToDate(currentRow['next_review_at']),
        lastReviewAt: _millisToDate(currentRow['last_review_at']),
      );
      final state = advanced ? advancedState : currentState;
      finalState = state;

      final previousCorrect = (currentRow['last_review_correct'] as num?)
          ?.toInt();
      final previousStreak =
          (currentRow['correct_streak'] as num?)?.toInt() ?? 0;
      final lastCorrectDay = currentRow['last_correct_day'] as String?;
      final previousWrongAt = (currentRow['wrong_at'] as num?)?.toInt();

      final wasWrong = previousCorrect == 0;
      // 答错当天再答对不算「跨日答对」：否则当天连刷两次就能把错词刷出去。
      final wrongDay = previousWrongAt == null
          ? null
          : studyDayKey(
              DateTime.fromMillisecondsSinceEpoch(previousWrongAt),
              dayStartHour: dayStartHour,
            );
      final sameDayAsWrong = wasWrong && wrongDay == dayKey;
      final streak = correct
          ? (lastCorrectDay == dayKey || sameDayAsWrong
                ? previousStreak
                : previousStreak + 1)
          : 0;
      final leavesWrongBook = correct && (!wasWrong || streak >= 2);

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
        'rating': rating,
        'q_value': qValue ?? quality,
        'used_hint': usedHint ? 1 : 0,
        'ladder_index': ladderIndex,
        'source': source.dbValue,
      });
      await txn.update(
        'word_item',
        {
          'status': state.status.dbValue,
          'ease_factor': state.easeFactor,
          'interval_days': state.intervalDays,
          'repetitions': state.repetitions,
          'lapses': state.lapses,
          'next_review_at': state.nextReviewAt?.millisecondsSinceEpoch,
          'last_review_at':
              (state.lastReviewAt ?? reviewedAt).millisecondsSinceEpoch,
          'last_review_correct': correct ? (leavesWrongBook ? 1 : 0) : 0,
          'wrong_at': correct
              ? (leavesWrongBook ? null : previousWrongAt)
              : reviewedAt.millisecondsSinceEpoch,
          'correct_streak': streak,
          'last_correct_day': correct ? dayKey : null,
          'updated_at': reviewedAt.millisecondsSinceEpoch,
        },
        where: 'id = ?',
        whereArgs: [card.item.id],
      );
    });

    return ReviewCommitOutcome(
      answer: answer,
      state: finalState ?? advancedState,
      advanced: advanced,
    );
  }

  /// 供上层在需要「用时钟的时间」时使用，避免 UI 自己拼 DateTime.now()。
  DateTime now() => _clock.now();
}

DateTime? _millisToDate(Object? value) {
  final millis = (value as num?)?.toInt();
  return millis == null ? null : DateTime.fromMillisecondsSinceEpoch(millis);
}
