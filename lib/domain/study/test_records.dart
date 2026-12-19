/// 0.14 测试局记录（独立于日常学习）。
///
/// 测试局只出题、判对错：不写 review_log、不改 word_item 的 SM-2 字段、
/// 不进错词本。只有用户在结果页显式点「加入错词重练」时才写错词标记。
library;

class TestAnswerDraft {
  const TestAnswerDraft({
    required this.wordItemId,
    required this.word,
    required this.questionType,
    required this.correct,
    required this.chosen,
    required this.correctText,
    this.source,
  });

  final String wordItemId;
  final String word;
  final String questionType;
  final bool correct;
  final String chosen;
  final String correctText;

  /// 正确释义的来源（用于结果页标注，不影响落库口径）。
  final String? source;
}

class TestAnswerRecord {
  const TestAnswerRecord({
    required this.id,
    required this.sessionId,
    required this.wordItemId,
    required this.word,
    required this.questionType,
    required this.correct,
    required this.chosen,
    required this.correctText,
    this.source,
    required this.createdAt,
  });

  final String id;
  final String sessionId;
  final String? wordItemId;
  final String word;
  final String questionType;
  final bool correct;
  final String chosen;
  final String correctText;
  final String? source;
  final DateTime createdAt;
}

class TestSessionRecord {
  const TestSessionRecord({
    required this.id,
    required this.bookId,
    required this.bookName,
    required this.questionCount,
    required this.correctCount,
    required this.wrongCount,
    required this.startedAt,
    this.finishedAt,
    required this.createdAt,
  });

  final String id;
  final String? bookId;
  final String bookName;
  final int questionCount;
  final int correctCount;
  final int wrongCount;
  final DateTime startedAt;
  final DateTime? finishedAt;
  final DateTime createdAt;

  double get accuracy =>
      questionCount == 0 ? 0 : correctCount / questionCount;

  Duration get elapsed =>
      finishedAt == null ? Duration.zero : finishedAt!.difference(startedAt);
}
