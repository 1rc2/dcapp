/// 学习用时聚合与个人速度预估。
///
/// 输入是「作答流水样本 + 整局样本 + 词书计划样本」，这里是纯函数：
/// 不碰数据库、不读时钟，样本不足时一律返回 null 并给出「数据还不够」，
/// 绝不用 0 或猜测值糊弄用户。
library;

/// 样本门槛集中在这里，UI 与测试都不另写数字。
class LearningStatsThresholds {
  const LearningStatsThresholds._();

  /// 少于这个作答次数不出「个人速度」结论。
  static const int minAnswersForPace = 20;

  /// 单个题型的平均用时/正确率至少要有这么多次作答。
  static const int minAnswersPerType = 5;

  /// 少于这么多个「有作答的学习日」不推断节奏。
  static const int minActiveDaysForTrend = 3;

  /// 趋势窗口：近 7 个学习日。
  static const int trendDays = 7;

  /// 「最花时间的词」最多展示条数。
  static const int maxWordTimeEntries = 10;
}

/// 题型库值 → 界面文案。统计与导出共用一份映射，避免两页叫法不一致。
String questionTypeLabel(String dbValue) => switch (dbValue) {
  'en2def' => '单词选释义',
  'def2en' => '释义选单词',
  'listen2def' => '听音选释义',
  'spell' => '单词拼写',
  'listen_spell' => '听音拼写',
  'cloze' => '例句填空',
  'sentence' => '造句',
  'translate' => '中译英',
  'judge' => '判断词义',
  'listening' => '听音选词（旧）',
  'matching' => '配对',
  'flashcard' => '闪卡',
  _ => dbValue,
};

/// 一条作答流水（对应 review_log 的一次结算；同一词在一局里只结算一次）。
class StudyAnswerSample {
  const StudyAnswerSample({
    required this.wordItemId,
    required this.word,
    required this.questionType,
    required this.day,
    required this.correct,
    required this.durationMs,
    required this.isNew,
  });

  final String wordItemId;
  final String word;

  /// review_log.question_type 的原始值（如 spelling / definition_to_word）。
  final String questionType;

  /// 学习日键（yyyy-MM-dd，04:00 切日）。
  final String day;
  final bool correct;

  /// 该词本局累计用时（毫秒）；旧记录可能为 0。
  final int durationMs;
  final bool isNew;
}

/// 一整局的耗时样本（study_run 一行）。
class StudyRunSample {
  const StudyRunSample({
    required this.id,
    required this.bookId,
    required this.bookName,
    required this.mode,
    required this.day,
    required this.startedAt,
    required this.activeMs,
    required this.answered,
    required this.correct,
  });

  final String id;
  final String bookId;
  final String bookName;
  final String mode;

  /// 学习日键；非空时按它聚合。
  final String day;
  final DateTime startedAt;

  /// 实际作答用时（各题用时之和，不含中途退出/挂起的时间）。
  final int activeMs;
  final int answered;
  final int correct;

  double? get accuracy => answered == 0 ? null : correct / answered;
}

/// 词书计划样本：用于「计划完成进度 / 还剩几天」。
class BookPlanSample {
  const BookPlanSample({
    required this.bookId,
    required this.name,
    required this.total,
    required this.learned,
    required this.dailyNewLimit,
  });

  final String bookId;
  final String name;
  final int total;
  final int learned;
  final int dailyNewLimit;
}

class QuestionTypeStat {
  const QuestionTypeStat({
    required this.type,
    required this.answers,
    required this.correct,
    required this.totalMs,
  });

  final String type;
  final int answers;
  final int correct;
  final int totalMs;

  bool get enoughSample => answers >= LearningStatsThresholds.minAnswersPerType;

  double get accuracy => answers == 0 ? 0 : correct / answers;

  /// 平均每题用时（秒）；样本为 0 时返回 null。
  double? get avgSeconds =>
      answers == 0 ? null : (totalMs / 1000) / answers;

  /// 样本不足时的统一文案。
  String get sampleLabel =>
      enoughSample ? '' : '数据还不够（${LearningStatsThresholds.minAnswersPerType} 次作答起）';
}

class WordTimeStat {
  const WordTimeStat({
    required this.wordItemId,
    required this.word,
    required this.answers,
    required this.wrongAnswers,
    required this.totalMs,
  });

  final String wordItemId;
  final String word;
  final int answers;
  final int wrongAnswers;
  final int totalMs;

  double get seconds => totalMs / 1000;
}

class DailyStudyStat {
  const DailyStudyStat({
    required this.day,
    required this.answers,
    required this.correct,
    required this.newWords,
    required this.activeMs,
    required this.durationEstimated,
    this.runs = 0,
  });

  final String day;
  final int answers;
  final int correct;
  final int newWords;
  final int activeMs;

  /// true 表示该日没有整局记录，用逐题用时求和兜底（旧数据），数字偏小。
  final bool durationEstimated;
  final int runs;

  double? get accuracy => answers == 0 ? null : correct / answers;
}

class BookPlanProgress {
  const BookPlanProgress({
    required this.bookId,
    required this.name,
    required this.total,
    required this.learned,
    required this.dailyNewLimit,
  });

  final String bookId;
  final String name;
  final int total;
  final int learned;
  final int dailyNewLimit;

  int get remaining => total - learned < 0 ? 0 : total - learned;

  double get progress => total == 0 ? 0 : learned / total;

  /// 按词书自己的每日新词配额估算剩余天数；0 配额的词书返回 null。
  int? get plannedDays {
    if (remaining == 0) return 0;
    if (dailyNewLimit <= 0) return null;
    return (remaining / dailyNewLimit).ceil();
  }
}

/// 个人速度与节奏预估。
class PaceEstimate {
  const PaceEstimate({
    required this.sampleAnswers,
    required this.activeDays,
    required this.totalMs,
    this.recentNewPerDay,
  });

  final int sampleAnswers;

  /// 近 7 天内有作答的天数。
  final int activeDays;
  final int totalMs;

  /// 近 7 天平均每天学的新词数；活跃天数不足时为 null。
  final double? recentNewPerDay;

  /// 每次结算平均秒数；样本不足或无用时数据时返回 null。
  double? get secondsPerWord {
    if (sampleAnswers == 0 || totalMs <= 0) return null;
    return (totalMs / 1000) / sampleAnswers;
  }

  /// 每小时能过多少词（按结算词数算）；无数据时 null。
  double? get wordsPerHour {
    final seconds = secondsPerWord;
    if (seconds == null || seconds <= 0) return null;
    return 3600 / seconds;
  }

  bool get enoughForPace =>
      sampleAnswers >= LearningStatsThresholds.minAnswersForPace &&
      secondsPerWord != null;

  bool get enoughForSchedule =>
      enoughForPace && recentNewPerDay != null && recentNewPerDay! > 0;

  /// 「数据还不够」的原因；够用时为 null。
  String? get insufficientReason {
    if (!enoughForPace) {
      return '数据还不够：至少 ${LearningStatsThresholds.minAnswersForPace} 次作答后才估算个人速度'
          '（当前 $sampleAnswers 次）。';
    }
    if (!enoughForSchedule) {
      return '数据还不够：至少 ${LearningStatsThresholds.minActiveDaysForTrend} 个学习日后才估算节奏'
          '（当前 $activeDays 天）。';
    }
    return null;
  }

  /// 完成 [words] 个词预计要多少分钟；样本不足返回 null（不出结论）。
  int? minutesFor(int words) {
    if (!enoughForPace || words <= 0) return null;
    final seconds = secondsPerWord!;
    return (words * seconds / 60).ceil();
  }

  /// 按最近节奏，剩 [remainingWords] 个词还要几天；样本不足返回 null。
  int? daysFor(int remainingWords) {
    if (remainingWords <= 0) return 0;
    if (!enoughForSchedule) return null;
    final perDay = recentNewPerDay!;
    return (remainingWords / perDay).ceil();
  }
}

/// 一次加载的完整学习统计快照。
class LearningStats {
  const LearningStats({
    required this.answerCount,
    required this.correctCount,
    required this.totalDurationMs,
    required this.types,
    required this.words,
    required this.days,
    required this.runs,
    required this.plans,
    required this.pace,
    required this.windowDays,
    required this.generatedAt,
    this.dueToday = 0,
  });

  final int answerCount;
  final int correctCount;
  final int totalDurationMs;
  final List<QuestionTypeStat> types;
  final List<WordTimeStat> words;
  final List<DailyStudyStat> days;
  final List<StudyRunSample> runs;
  final List<BookPlanProgress> plans;
  final PaceEstimate pace;
  final int windowDays;
  final DateTime generatedAt;

  /// 今天到期待复习的词数（只统计计划中的词书）。
  final int dueToday;

  bool get hasData => answerCount > 0;

  /// 今日任务量 = 各词书每日新词配额 + 今天到期复习。
  int get dailyTaskWords =>
      plans.fold<int>(0, (sum, plan) => sum + plan.dailyNewLimit) + dueToday;

  double? get accuracy =>
      answerCount == 0 ? null : correctCount / answerCount;

  int get totalRemainingWords =>
      plans.fold<int>(0, (sum, plan) => sum + plan.remaining);

  /// 近 7 天合计学习时长（含整局耗时）。
  int get recentActiveMs => days.fold<int>(0, (sum, day) => sum + day.activeMs);

  /// 近 7 天每天平均学习分钟数；没有任何记录时 null。
  double? get avgDailyMinutes {
    final active = days.where((day) => day.answers > 0).length;
    if (active == 0 || days.isEmpty) return null;
    return recentActiveMs / 60000 / days.length;
  }

  /// 按当前节奏计划还剩几天；数据不足返回 null。
  int? get remainingDays => pace.daysFor(totalRemainingWords);

  /// 生成时的本地统计指纹：用于 AI 建议的幂等键（同一天同样数据不重复调 AI）。
  String get fingerprint {
    final typePart = types
        .map((type) => '${type.type}:${type.answers}:${type.correct}')
        .join(',');
    final wordPart = words
        .take(8)
        .map((word) => '${word.word}:${word.answers}')
        .join(',');
    final dayPart = days
        .map((day) => '${day.day}:${day.answers}:${day.newWords}')
        .join(',');
    return '$answerCount|$correctCount|$totalDurationMs|$typePart|$wordPart|$dayPart';
  }

  /// 纯函数聚合：样本进来，统计与预估出去。
  ///
  /// [days] 必须是从早到晚的连续学习日键；缺失的日子补 0，不用稀疏数据冒充趋势。
  factory LearningStats.build({
    required List<StudyAnswerSample> answers,
    required List<StudyRunSample> runs,
    required List<BookPlanSample> plans,
    required List<String> days,
    required DateTime generatedAt,
    int windowDays = 14,
    int dueToday = 0,
  }) {
    final totalMs = answers.fold<int>(
      0,
      (sum, answer) => sum + (answer.durationMs < 0 ? 0 : answer.durationMs),
    );
    final correct = answers.where((answer) => answer.correct).length;

    final typeBuckets = <String, _TypeAccumulator>{};
    final wordBuckets = <String, _WordAccumulator>{};
    for (final answer in answers) {
      typeBuckets
          .putIfAbsent(answer.questionType, _TypeAccumulator.new)
          .add(answer);
      wordBuckets
          .putIfAbsent(answer.wordItemId, () => _WordAccumulator(answer.word))
          .add(answer);
    }

    final types = typeBuckets.entries
        .map(
          (entry) => QuestionTypeStat(
            type: entry.key,
            answers: entry.value.answers,
            correct: entry.value.correct,
            totalMs: entry.value.totalMs,
          ),
        )
        .toList(growable: false)
      ..sort((a, b) => b.answers.compareTo(a.answers));

    final words = wordBuckets.values
        .map(
          (bucket) => WordTimeStat(
            wordItemId: bucket.wordItemId,
            word: bucket.word,
            answers: bucket.answers,
            wrongAnswers: bucket.wrong,
            totalMs: bucket.totalMs,
          ),
        )
        .where((word) => word.totalMs > 0)
        .toList(growable: false)
      ..sort((a, b) => b.totalMs.compareTo(a.totalMs));

    final runByDay = <String, List<StudyRunSample>>{};
    for (final run in runs) {
      runByDay.putIfAbsent(run.day, () => []).add(run);
    }
    final answersByDay = <String, List<StudyAnswerSample>>{};
    for (final answer in answers) {
      answersByDay.putIfAbsent(answer.day, () => []).add(answer);
    }

    final dailyStats = <DailyStudyStat>[];
    for (final day in days) {
      final dayAnswers = answersByDay[day] ?? const <StudyAnswerSample>[];
      final dayRuns = runByDay[day] ?? const <StudyRunSample>[];
      final runMs = dayRuns.fold<int>(0, (sum, run) => sum + run.activeMs);
      final answerMs = dayAnswers.fold<int>(
        0,
        (sum, answer) => sum + (answer.durationMs < 0 ? 0 : answer.durationMs),
      );
      final newWordIds = <String>{};
      for (final answer in dayAnswers) {
        if (answer.isNew) newWordIds.add(answer.wordItemId);
      }
      dailyStats.add(
        DailyStudyStat(
          day: day,
          answers: dayAnswers.length,
          correct: dayAnswers.where((answer) => answer.correct).length,
          newWords: newWordIds.length,
          activeMs: dayRuns.isEmpty ? answerMs : runMs,
          durationEstimated: dayRuns.isEmpty && dayAnswers.isNotEmpty,
          runs: dayRuns.length,
        ),
      );
    }

    final activeDays = dailyStats.where((day) => day.answers > 0).length;
    final recentNew = dailyStats.fold<int>(0, (sum, day) => sum + day.newWords);
    final recentNewPerDay =
        activeDays >= LearningStatsThresholds.minActiveDaysForTrend
        ? recentNew / activeDays
        : null;

    final planProgress = plans
        .map(
          (plan) => BookPlanProgress(
            bookId: plan.bookId,
            name: plan.name,
            total: plan.total,
            learned: plan.learned,
            dailyNewLimit: plan.dailyNewLimit,
          ),
        )
        .toList(growable: false);

    return LearningStats(
      answerCount: answers.length,
      correctCount: correct,
      totalDurationMs: totalMs,
      types: types,
      words: words.take(LearningStatsThresholds.maxWordTimeEntries).toList(),
      days: dailyStats,
      runs: runs,
      plans: planProgress,
      pace: PaceEstimate(
        sampleAnswers: answers.length,
        activeDays: activeDays,
        totalMs: totalMs,
        recentNewPerDay: recentNewPerDay,
      ),
      windowDays: windowDays,
      generatedAt: generatedAt,
      dueToday: dueToday,
    );
  }

  /// 导出 / 分析快照用：只带可复现的聚合数字。
  Map<String, Object?> toJson() => {
    'windowDays': windowDays,
    'answerCount': answerCount,
    'correctCount': correctCount,
    'accuracy': accuracy,
    'totalDurationMs': totalDurationMs,
    'secondsPerWord': pace.secondsPerWord,
    'wordsPerHour': pace.wordsPerHour,
    'enoughForPace': pace.enoughForPace,
    'enoughForSchedule': pace.enoughForSchedule,
    'recentNewPerDay': pace.recentNewPerDay,
    'remainingWords': totalRemainingWords,
    'remainingDays': remainingDays,
    'dueToday': dueToday,
    'dailyTaskWords': dailyTaskWords,
    'types': [
      for (final type in types)
        {
          'type': type.type,
          'answers': type.answers,
          'correct': type.correct,
          'accuracy': type.accuracy,
          'avgSeconds': type.avgSeconds,
          'enoughSample': type.enoughSample,
        },
    ],
    'days': [
      for (final day in days)
        {
          'day': day.day,
          'answers': day.answers,
          'newWords': day.newWords,
          'activeMs': day.activeMs,
          'durationEstimated': day.durationEstimated,
        },
    ],
    'plans': [
      for (final plan in plans)
        {
          'bookId': plan.bookId,
          'name': plan.name,
          'total': plan.total,
          'learned': plan.learned,
          'progress': plan.progress,
          'remaining': plan.remaining,
        },
    ],
  };
}

class _TypeAccumulator {
  int answers = 0;
  int correct = 0;
  int totalMs = 0;

  void add(StudyAnswerSample answer) {
    answers++;
    if (answer.correct) correct++;
    if (answer.durationMs > 0) totalMs += answer.durationMs;
  }
}

class _WordAccumulator {
  _WordAccumulator(this.word);

  final String word;
  int answers = 0;
  int wrong = 0;
  int totalMs = 0;
  String wordItemId = '';
  bool _hasId = false;

  void add(StudyAnswerSample answer) {
    answers++;
    if (!answer.correct) wrong++;
    if (answer.durationMs > 0) totalMs += answer.durationMs;
    if (!_hasId) {
      wordItemId = answer.wordItemId;
      _hasId = true;
    }
  }
}
