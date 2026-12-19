import '../../domain/entities/word_definition.dart';
import '../../domain/study/test_quiz.dart';

/// 测试局结果（只用于展示与「加入错词重练」，不参与调度）。
class TestResultEntry {
  const TestResultEntry({
    required this.wordItemId,
    required this.word,
    required this.correctText,
    required this.chosen,
    required this.correct,
    required this.kind,
    this.source,
  });

  final String wordItemId;
  final String word;
  final String correctText;
  final String chosen;
  final bool correct;
  final TestQuestionKind kind;
  final DefinitionSource? source;
}

class TestResult {
  const TestResult({
    required this.bookId,
    required this.bookName,
    required this.entries,
    required this.requestedQuestions,
    required this.startedAt,
    required this.finishedAt,
    required this.saved,
    this.saveError,
  });

  final String bookId;
  final String bookName;
  final List<TestResultEntry> entries;
  final int requestedQuestions;
  final DateTime startedAt;
  final DateTime finishedAt;

  /// 是否已写入测试历史（失败不影响本次成绩展示）。
  final bool saved;
  final String? saveError;

  int get total => entries.length;
  int get correct => entries.where((entry) => entry.correct).length;
  double get accuracy => total == 0 ? 0 : correct / total;
  List<TestResultEntry> get wrongEntries =>
      entries.where((entry) => !entry.correct).toList(growable: false);

  Duration get elapsed => finishedAt.difference(startedAt);

  /// 词书可用词不足时，实际题量会少于选择值。
  bool get isShort => total < requestedQuestions;
}
