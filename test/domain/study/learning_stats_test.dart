import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/study/learning_stats.dart';

StudyAnswerSample _answer({
  required String id,
  required String type,
  required String day,
  required bool correct,
  required int durationMs,
  bool isNew = false,
  String? word,
}) {
  return StudyAnswerSample(
    wordItemId: id,
    word: word ?? id,
    questionType: type,
    day: day,
    correct: correct,
    durationMs: durationMs,
    isNew: isNew,
  );
}

void main() {
  const days = [
    '2026-12-20',
    '2026-12-21',
    '2026-12-22',
    '2026-12-23',
    '2026-12-24',
    '2026-12-25',
    '2026-12-26',
  ];

  test('用时聚合：个人速度、题型平均用时、每词累计与每日时长', () {
    final answers = <StudyAnswerSample>[
      // 12-24：8 次作答（2 个新词），没有整局记录 → 用时按逐题求和（估算）
      for (var i = 0; i < 8; i++)
        _answer(
          id: i < 6 ? 'w${i % 3}' : 's${i % 2}',
          type: i < 6 ? 'en2def' : 'spell',
          day: '2026-12-24',
          correct: i < 5,
          durationMs: 5000,
          isNew: i < 2,
        ),
      // 12-25：6 次作答（2 个新词）
      for (var i = 0; i < 6; i++)
        _answer(
          id: i < 3 ? 'w${i % 3}' : 's${i % 2}',
          type: i < 3 ? 'en2def' : 'spell',
          day: '2026-12-25',
          correct: i < 4,
          durationMs: 5000,
          isNew: i < 2,
        ),
      // 12-26：6 次作答（2 个新词）
      for (var i = 0; i < 6; i++)
        _answer(
          id: i < 3 ? 'w${i % 3}' : 's${i % 2}',
          type: i < 3 ? 'en2def' : 'spell',
          day: '2026-12-26',
          correct: i < 5,
          durationMs: 5000,
          isNew: i < 2,
        ),
    ];
    final runs = [
      StudyRunSample(
        id: 'run1',
        bookId: 'b1',
        bookName: '四级',
        mode: 'today',
        day: '2026-12-26',
        startedAt: DateTime(2026, 12, 26, 20),
        activeMs: 60000,
        answered: 6,
        correct: 5,
      ),
    ];
    final stats = LearningStats.build(
      answers: answers,
      runs: runs,
      plans: const [
        BookPlanSample(
          bookId: 'b1',
          name: '四级',
          total: 100,
          learned: 40,
          dailyNewLimit: 20,
        ),
      ],
      days: days,
      generatedAt: DateTime(2026, 12, 26, 21),
    );

    expect(stats.answerCount, 20);
    expect(stats.correctCount, 14);
    expect(stats.pace.sampleAnswers, 20);
    // 20 次 × 5 秒 = 100 秒
    expect(stats.pace.secondsPerWord, 5);
    expect(stats.pace.wordsPerHour, 720);
    expect(stats.pace.enoughForPace, isTrue);
    // 3 个活跃日、6 个新词 → 每天 2 个新词 → 剩 60 词约 30 天
    expect(stats.pace.activeDays, 3);
    expect(stats.pace.recentNewPerDay, 2);
    expect(stats.pace.minutesFor(20), 2);
    expect(stats.remainingDays, 30);

    // 题型：12 次看词选义（11 对）、8 次拼写（3 对），平均每题 5 秒。
    final en2def = stats.types.firstWhere((type) => type.type == 'en2def');
    final spell = stats.types.firstWhere((type) => type.type == 'spell');
    expect(en2def.answers, 12);
    expect(en2def.correct, 11);
    expect(en2def.avgSeconds, 5);
    expect(en2def.enoughSample, isTrue);
    expect(spell.answers, 8);
    expect(spell.accuracy, 3 / 8);

    // 每词累计：同一个词跨天累加，按总用时倒序。
    final top = stats.words.first;
    expect(top.word, 's1');
    expect(top.answers, 5);
    expect(top.totalMs, 25000);

    // 每日时长：有整局的日期用整局 active_ms，没有的用逐题求和并标记估算。
    final day24 = stats.days.firstWhere((day) => day.day == '2026-12-24');
    final day26 = stats.days.firstWhere((day) => day.day == '2026-12-26');
    expect(day24.activeMs, 40000);
    expect(day24.durationEstimated, isTrue);
    expect(day24.newWords, 2);
    expect(day26.activeMs, 60000);
    expect(day26.durationEstimated, isFalse);
    expect(day26.runs, 1);

    // 计划进度：100 词已学 40，剩 60；按配额每天 20 需 3 天。
    final plan = stats.plans.single;
    expect(plan.remaining, 60);
    expect(plan.progress, 0.4);
    expect(plan.plannedDays, 3);
    expect(stats.recentActiveMs, 40000 + 30000 + 60000);
  });

  test('样本不足：少于 20 次作答只给原因，不出速度和天数结论', () {
    final answers = [
      for (var i = 0; i < 4; i++)
        _answer(
          id: 'w$i',
          type: 'cloze',
          day: '2026-12-26',
          correct: i.isEven,
          durationMs: 4000,
        ),
    ];
    final stats = LearningStats.build(
      answers: answers,
      runs: const [],
      plans: const [
        BookPlanSample(
          bookId: 'b1',
          name: '四级',
          total: 500,
          learned: 100,
          dailyNewLimit: 20,
        ),
      ],
      days: days,
      generatedAt: DateTime(2026, 12, 26),
    );

    expect(stats.pace.enoughForPace, isFalse);
    expect(stats.pace.insufficientReason, contains('数据还不够'));
    expect(stats.pace.minutesFor(20), isNull);
    expect(stats.remainingDays, isNull);
    // 题型样本也只有 5 次以内，未达门槛。
    final cloze = stats.types.single;
    expect(cloze.answers, 4);
    expect(cloze.enoughSample, isFalse);
    expect(cloze.sampleLabel, contains('数据还不够'));
  });

  test('活跃天数不足：有速度但不出「还剩几天」', () {
    final answers = [
      for (var i = 0; i < 30; i++)
        _answer(
          id: 'w${i % 10}',
          type: 'en2def',
          day: i < 20 ? '2026-12-25' : '2026-12-26',
          correct: true,
          durationMs: 3000,
        ),
    ];
    final stats = LearningStats.build(
      answers: answers,
      runs: const [],
      plans: const [
        BookPlanSample(
          bookId: 'b1',
          name: '四级',
          total: 100,
          learned: 0,
          dailyNewLimit: 20,
        ),
      ],
      days: days,
      generatedAt: DateTime(2026, 12, 26),
    );
    expect(stats.pace.enoughForPace, isTrue);
    expect(stats.pace.enoughForSchedule, isFalse);
    expect(stats.pace.recentNewPerDay, isNull);
    expect(stats.remainingDays, isNull);
    expect(stats.pace.insufficientReason, contains('学习日'));
  });

  test('计划完成：学完的词书剩余 0 天，不除以 0', () {
    final stats = LearningStats.build(
      answers: const [],
      runs: const [],
      plans: const [
        BookPlanSample(
          bookId: 'b1',
          name: '学完了',
          total: 50,
          learned: 50,
          dailyNewLimit: 0,
        ),
      ],
      days: days,
      generatedAt: DateTime(2026, 12, 26),
    );
    final plan = stats.plans.single;
    expect(plan.remaining, 0);
    expect(plan.plannedDays, 0);
    expect(stats.pace.daysFor(0), 0);
    expect(stats.pace.minutesFor(0), isNull);
  });
}
