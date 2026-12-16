import '../../domain/entities/word_definition.dart';
import '../../domain/study/study_session.dart';

enum QuizMode { today, wrong }

class QuizWrongEntry {
  const QuizWrongEntry({
    required this.word,
    required this.correctText,
    required this.chosen,
    required this.source,
  });

  final String word;
  final String correctText;
  final String chosen;
  final DefinitionSource? source;
}

class QuizResult {
  const QuizResult({
    required this.bookId,
    required this.bookName,
    required this.answers,
    required this.wrongEntries,
    required this.startedAt,
    required this.finishedAt,
  });

  final String bookId;
  final String bookName;
  final List<StudyAnswer> answers;
  final List<QuizWrongEntry> wrongEntries;
  final DateTime startedAt;
  final DateTime finishedAt;

  int get total => answers.length;
  int get correct => answers.where((answer) => answer.correct).length;
  double get accuracy => total == 0 ? 0 : correct / total;
  Duration get elapsed => finishedAt.difference(startedAt);
}
