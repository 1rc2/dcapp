import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/repositories/learning_stats_repository_sqlite.dart';
import 'package:wordbook/data/repositories/study_run_repository_sqlite.dart';
import 'package:wordbook/domain/repositories/analysis_repositories.dart';

import '../../helpers/test_database.dart';

void main() {
  late TestDatabase db;

  setUp(() async {
    db = await TestDatabase.create(name: 'stats.db');
    final raw = await db.database.database;
    await raw.insert('word_book', {
      'id': 'b1',
      'name': '四级核心',
      'daily_new_limit': 20,
      'created_at': 1,
      'updated_at': 1,
      'state': 'active',
    });
    for (final id in const ['w1', 'w2']) {
      await raw.insert('word_item', {
        'id': id,
        'word_book_id': 'b1',
        'word': id == 'w1' ? 'abandon' : 'ability',
        'word_key': id == 'w1' ? 'abandon' : 'ability',
        'status': 'review',
        'created_at': 1,
        'updated_at': 1,
        // w1 今天到期；w2 明天才到期。
        'next_review_at': id == 'w1'
            ? DateTime(2026, 12, 26, 8).millisecondsSinceEpoch
            : DateTime(2026, 12, 27, 8).millisecondsSinceEpoch,
      });
    }
    // 今天两次结算（一次新词），昨天一次结算。
    final logs = [
      ('l1', 'w1', 'en2def', 1, 1, 4000, '2026-12-26'),
      ('l2', 'w2', 'spell', 0, 0, 8000, '2026-12-26'),
      ('l3', 'w1', 'en2def', 1, 0, 6000, '2026-12-25'),
    ];
    for (final (id, wordId, type, correct, isNew, ms, day) in logs) {
      await raw.insert('review_log', {
        'id': id,
        'word_item_id': wordId,
        'word_book_id': 'b1',
        'question_type': type,
        'quality': correct == 1 ? 4 : 2,
        'is_correct': correct,
        'is_new': isNew,
        'duration_ms': ms,
        'reviewed_day': day,
        'created_at': DateTime(2026, 12, 26, 9).millisecondsSinceEpoch,
        'source': 'study',
      });
    }
  });

  tearDown(() async {
    await db.dispose();
  });

  test('从真实流水聚合：用时、题型、每日时长与计划进度', () async {
    final runs = SqliteStudyRunRepository(database: db.database);
    await runs.record(
      StudyRunDraft(
        id: 's1',
        bookId: 'b1',
        mode: 'today',
        day: '2026-12-26',
        startedAt: DateTime(2026, 12, 26, 20),
        finishedAt: DateTime(2026, 12, 26, 20, 10),
        activeMs: 45000,
        answered: 12,
        correct: 10,
      ),
    );
    // 幂等：同一局重复写入不会多一条。
    await runs.record(
      StudyRunDraft(
        id: 's1',
        bookId: 'b1',
        mode: 'today',
        day: '2026-12-26',
        startedAt: DateTime(2026, 12, 26, 20),
        finishedAt: DateTime(2026, 12, 26, 20, 12),
        activeMs: 60000,
        answered: 12,
        correct: 10,
      ),
    );
    expect((await runs.recent()).single.activeMs, 45000);

    final repository = SqliteLearningStatsRepository(database: db.database);
    final stats = await repository.load(now: DateTime(2026, 12, 26, 21));

    expect(stats.answerCount, 3);
    expect(stats.correctCount, 2);
    expect(stats.pace.secondsPerWord, 6);
    expect(stats.dueToday, 1);
    expect(stats.dailyTaskWords, 21, reason: '每日新词 20 + 今日到期 1');

    final today = stats.days.last;
    expect(today.day, '2026-12-26');
    expect(today.answers, 2);
    expect(today.newWords, 1);
    // 有整局记录时优先用整局 active_ms，而不是逐题求和。
    expect(today.activeMs, 45000);
    expect(today.durationEstimated, isFalse);

    final yesterday = stats.days[stats.days.length - 2];
    expect(yesterday.day, '2026-12-25');
    expect(yesterday.activeMs, 6000);
    expect(yesterday.durationEstimated, isTrue);

    expect(stats.types, hasLength(2));
    expect(stats.plans.single.name, '四级核心');
    expect(stats.plans.single.total, 2);
    expect(stats.plans.single.learned, 2);
    expect(stats.plans.single.remaining, 0);

    // 计划已学完：remainingDays 为 0，不受样本是否充足影响。
    expect(stats.remainingDays, 0);
  });

  test('统计只读：加载前后 word_item 不被改动', () async {
    final raw = await db.database.database;
    final before = (await raw.query('word_item', orderBy: 'id')).toString();
    final repository = SqliteLearningStatsRepository(database: db.database);
    await repository.load(now: DateTime(2026, 12, 26, 21));
    final after = (await raw.query('word_item', orderBy: 'id')).toString();
    expect(after, before, reason: '统计只读，不得改动 word_item');
  });
}
