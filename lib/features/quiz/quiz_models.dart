import '../../domain/entities/word_definition.dart';
import '../../domain/settings/learning_preferences.dart';
import '../../domain/study/study_session.dart';

enum QuizMode { today, wrong }

class QuizWrongEntry {
  const QuizWrongEntry({
    required this.word,
    required this.correctText,
    required this.chosen,
    required this.source,
    this.isStubborn = false,
  });

  final String word;
  final String correctText;
  final String chosen;
  final DefinitionSource? source;

  /// 顽固词：这个词已经累计错了 4 次以上，光靠重复刷已经记不住了。
  final bool isStubborn;
}

class QuizResult {
  const QuizResult({
    required this.bookId,
    required this.bookName,
    required this.answers,
    required this.wrongEntries,
    required this.startedAt,
    required this.finishedAt,
    this.totalWords = 0,
    this.settledWords = 0,
    this.wrongBookIds = const [],
  });

  final String bookId;
  final String bookName;

  /// 跨书错词局带上的全部词书 id；单本局为空。
  /// 0.12 修复：小结页「再练错词」要回到同一跨书局，而不是退化成单本。
  final List<String> wrongBookIds;

  /// 本局全部作答（**按答题次数**，同一个词会重复出现，07 §4）。
  final List<StudyAnswer> answers;
  final List<QuizWrongEntry> wrongEntries;
  final DateTime startedAt;
  final DateTime finishedAt;

  /// 本局计划出现的词数（重复阶梯下题数约为词数的 2~3 倍）。
  final int totalWords;

  /// 已结算（写完 SM-2）的词数。
  final int settledWords;

  int get total => answers.length;
  int get correct => answers.where((answer) => answer.correct).length;
  double get accuracy => total == 0 ? 0 : correct / total;
  Duration get elapsed => finishedAt.difference(startedAt);

  /// 三档分布（按答题次数；0.6 起每次作答都有 rating）。
  Map<AnswerRating, int> get ratingCounts {
    final counts = {
      for (final rating in AnswerRating.values) rating: 0,
    };
    for (final answer in answers) {
      final rating = answer.rating;
      if (rating != null) counts[rating] = counts[rating]! + 1;
    }
    return counts;
  }
}
