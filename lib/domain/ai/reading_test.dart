/// AI 阅读测试的领域模型、JSON 解析与 6 项客户端校验。
///
/// 校验顺序对齐 06 文档 A3.2：
///   1. 全部给定词出现在文中（容忍 -s/-ed/-ing/-ly 等词形变化）
///   2. 文章词数在目标 ±20% 区间
///   3. 每题恰好 4 个选项、答案下标合法、选项互不相同
///   4. evidence 必须是原文子串
///   5. 题干不得包含正确选项的完整文本
///   6. JSON 可解析且字段齐全（含题量与题型）
///
/// 任何一项不通过都不能渲染给用户；调用方重试 1 次后仍不合格就整篇丢弃。
library;

import 'dart:convert';

enum ReadingDifficulty {
  easy('简单', 14),
  standard('标准', 20),
  challenge('挑战', 28);

  const ReadingDifficulty(this.label, this.sentenceWordLimit);

  final String label;

  /// 单句词数上限。
  final int sentenceWordLimit;

  static ReadingDifficulty fromDb(String? value) => switch (value) {
    'easy' => ReadingDifficulty.easy,
    'challenge' => ReadingDifficulty.challenge,
    _ => ReadingDifficulty.standard,
  };
}

const List<int> readingWordCountOptions = [5, 8, 10, 15, 20];
const int defaultReadingWordCount = 10;
const int readingPromptVersion = 1;

/// 文章总词数 = 词量 × 12（06 文档 A3.1）。
int targetPassageWords(int wordCount) => wordCount * 12;

enum ReadingQuestionType {
  mainIdea('main_idea', '主旨'),
  detail('detail', '细节'),
  wordMeaning('word_meaning', '词义猜测');

  const ReadingQuestionType(this.code, this.label);

  final String code;
  final String label;

  static ReadingQuestionType? fromRaw(String raw) {
    final value = raw.trim().toLowerCase().replaceAll(' ', '_');
    return switch (value) {
      'main_idea' || 'mainidea' || '主旨' || '主旨题' => mainIdea,
      'detail' || '细节' || '细节题' => detail,
      'word_meaning' || 'wordmeaning' || '词义猜测' || '词义猜测题' || 'vocabulary' =>
        wordMeaning,
      _ => null,
    };
  }
}

class ReadingQuestion {
  const ReadingQuestion({
    required this.type,
    required this.stem,
    required this.options,
    required this.answerIndex,
    required this.evidence,
  });

  final ReadingQuestionType type;
  final String stem;
  final List<String> options;
  final int answerIndex;
  final String evidence;

  String get answer => options[answerIndex];

  Map<String, Object?> toJson() => {
    'type': type.code,
    'stem': stem,
    'options': options,
    'answerIndex': answerIndex,
    'evidence': evidence,
  };

  static ReadingQuestion? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final map = raw.cast<Object?, Object?>();
    final type = ReadingQuestionType.fromRaw('${map['type'] ?? ''}');
    final stem = '${map['stem'] ?? ''}'.trim();
    final evidence = '${map['evidence'] ?? ''}'.trim();
    final optionsRaw = map['options'];
    final answerRaw = map['answerIndex'];

    if (type == null || stem.isEmpty) return null;
    if (optionsRaw is! List || optionsRaw.length != 4) return null;
    final options = optionsRaw
        .map((option) => '$option'.trim())
        .where((option) => option.isNotEmpty)
        .toList(growable: false);
    if (options.length != 4) return null;

    final answerIndex = answerRaw is num
        ? answerRaw.toInt()
        : int.tryParse('${answerRaw ?? ''}');
    if (answerIndex == null || answerIndex < 0 || answerIndex > 3) return null;
    if (evidence.isEmpty) return null;

    return ReadingQuestion(
      type: type,
      stem: stem,
      options: options,
      answerIndex: answerIndex,
      evidence: evidence,
    );
  }
}

class ReadingTestSet {
  const ReadingTestSet({required this.passage, required this.questions});

  final String passage;
  final List<ReadingQuestion> questions;

  String questionsJson() => jsonEncode(questions.map((q) => q.toJson()).toList());
}

class ReadingIssue {
  const ReadingIssue({required this.check, required this.reason});

  /// 1~6，对应 06 文档 A3.2 的校验项编号。
  final int check;
  final String reason;

  @override
  String toString() => '校验$check：$reason';
}

/// 两次都不过校验：整篇丢弃，UI 提示换一组词或减少词量。
class ReadingTestRejected implements Exception {
  const ReadingTestRejected({required this.issues, required this.attempts});

  final List<ReadingIssue> issues;
  final int attempts;

  static const String message = '这次生成的题目不合格，已丢弃。可以换一组词或减少词量再试。';

  @override
  String toString() => 'ReadingTestRejected(${issues.join('；')})';
}

class ReadingTestParseResult {
  const ReadingTestParseResult({this.set, required this.issues});

  final ReadingTestSet? set;
  final List<ReadingIssue> issues;

  bool get isValid => set != null && issues.isEmpty;
}

/// 第 6 项校验：JSON 结构是否完整、题量与题型是否符合规格。
class ReadingTestParser {
  const ReadingTestParser();

  ReadingTestParseResult parse(Object? json, {required int wordCount}) {
    ReadingIssue issue(String reason) =>
        ReadingIssue(check: 6, reason: reason);

    if (json is! Map) {
      return ReadingTestParseResult(
        issues: [issue('返回的不是 JSON 对象。')],
      );
    }
    final map = json.cast<Object?, Object?>();
    final passage = '${map['passage'] ?? ''}'.trim();
    final rawQuestions = map['questions'];
    if (passage.isEmpty) {
      return ReadingTestParseResult(issues: [issue('缺少 passage。')]);
    }
    if (rawQuestions is! List || rawQuestions.isEmpty) {
      return ReadingTestParseResult(issues: [issue('缺少 questions。')]);
    }

    final expected = wordCount <= 8 ? 3 : 5;
    if (rawQuestions.length != expected) {
      return ReadingTestParseResult(
        issues: [issue('题目数量应为 $expected 道，实际 ${rawQuestions.length} 道。')],
      );
    }

    final questions = <ReadingQuestion>[];
    for (var i = 0; i < rawQuestions.length; i++) {
      final question = ReadingQuestion.fromJson(rawQuestions[i]);
      if (question == null) {
        return ReadingTestParseResult(
          issues: [issue('第 ${i + 1} 题字段不完整（type/stem/options/answerIndex/evidence）。')],
        );
      }
      questions.add(question);
    }

    return ReadingTestParseResult(
      set: ReadingTestSet(passage: passage, questions: questions),
      issues: const [],
    );
  }
}

/// 第 1~5 项校验（第 6 项在 [ReadingTestParser] 里完成）。
class ReadingTestValidator {
  const ReadingTestValidator();

  List<ReadingIssue> validate({
    required ReadingTestSet set,
    required List<String> words,
    required int wordCount,
  }) {
    final issues = <ReadingIssue>[];
    final passage = set.passage;

    // 1. 给定词覆盖（容忍词形变化）
    for (final word in words) {
      if (!passageContainsWord(passage, word)) {
        issues.add(ReadingIssue(check: 1, reason: '文中没有出现「$word」。'));
      }
    }

    // 2. 词数区间：N × 12，±20%
    final target = targetPassageWords(wordCount);
    final lower = (target * 0.8).floor();
    final upper = (target * 1.2).ceil();
    final actual = countPassageWords(passage);
    if (actual < lower || actual > upper) {
      issues.add(
        ReadingIssue(check: 2, reason: '文章 $actual 词，应在 $lower~$upper 词之间。'),
      );
    }

    for (var i = 0; i < set.questions.length; i++) {
      final question = set.questions[i];
      final label = '第 ${i + 1} 题';

      // 3. 选项数量、下标与唯一性
      if (question.options.length != 4) {
        issues.add(
          ReadingIssue(check: 3, reason: '$label 选项不是 4 个。'),
        );
        continue;
      }
      if (question.answerIndex < 0 || question.answerIndex > 3) {
        issues.add(
          ReadingIssue(
            check: 3,
            reason: '$label 的 answerIndex=${question.answerIndex} 越界。',
          ),
        );
        continue;
      }
      final normalized = question.options
          .map((option) => option.trim().toLowerCase())
          .toSet();
      if (normalized.length != question.options.length) {
        issues.add(
          ReadingIssue(check: 3, reason: '$label 存在重复选项。'),
        );
      }

      // 4. evidence 必须是原文子串
      if (!passage.contains(question.evidence.trim())) {
        issues.add(
          ReadingIssue(check: 4, reason: '$label 的 evidence 不在原文中。'),
        );
      }

      // 5. 题干不得包含正确选项原文（防泄题）
      final correct = question.options[question.answerIndex].trim();
      if (correct.isNotEmpty &&
          question.stem.toLowerCase().contains(correct.toLowerCase())) {
        issues.add(
          ReadingIssue(check: 5, reason: '$label 的题干泄露了正确选项。'),
        );
      }
    }

    return issues;
  }
}

/// 统计文章词数：只数含字母的 token，标点不计。
int countPassageWords(String passage) => _tokenize(passage).length;

/// 文中是否出现该词（允许 -s/-ed/-ing/-ly 等常见词形变化）。
bool passageContainsWord(String passage, String word) {
  final base = word.trim().toLowerCase();
  if (base.isEmpty) return false;
  final tokens = _tokenize(passage).toSet();
  for (final form in _wordForms(base)) {
    if (tokens.contains(form)) return true;
  }
  // 词组/连字符词（ice cream、well-known）退化为整串包含。
  if (base.contains(' ') || base.contains('-')) {
    return passage.toLowerCase().contains(base);
  }
  return false;
}

Set<String> _wordForms(String base) {
  final forms = <String>{
    base,
    '${base}s',
    '${base}es',
    '${base}ed',
    '${base}d',
    '${base}ing',
    '${base}ly',
  };
  if (base.endsWith('e') && base.length > 2) {
    final stem = base.substring(0, base.length - 1);
    forms
      ..add('${stem}ing')
      ..add('${stem}ed')
      ..add('${stem}er')
      ..add('${stem}est');
  }
  if (base.endsWith('y') && base.length > 2) {
    final stem = base.substring(0, base.length - 1);
    forms
      ..add('${stem}ies')
      ..add('${stem}ied')
      ..add('${stem}ier')
      ..add('${stem}iest')
      ..add('${stem}ily');
  }
  // 双写尾辅音：stop → stopped / stopping
  if (base.length >= 3) {
    final last = base[base.length - 1];
    final prev = base[base.length - 2];
    const vowels = {'a', 'e', 'i', 'o', 'u'};
    if (!vowels.contains(last) && vowels.contains(prev) && !'wxy'.contains(last)) {
      forms
        ..add('$base$last')
        ..add('$base${last}ed')
        ..add('$base${last}ing');
    }
  }
  return forms;
}

final RegExp _tokenPattern = RegExp(r"[A-Za-z][A-Za-z'’-]*");

List<String> _tokenize(String text) => _tokenPattern
    .allMatches(text)
    .map((match) => match.group(0)!.toLowerCase())
    .toList(growable: false);

/// 阅读测试的词源候选（只读学习数据，不写回）。
class ReadingWordCandidate {
  const ReadingWordCandidate({
    required this.wordItemId,
    required this.word,
    required this.definition,
    this.halfKnown = false,
  });

  final String wordItemId;
  final String word;
  final String definition;

  /// 半熟（已学但未稳）：优先出题。
  final bool halfKnown;

  Map<String, Object?> toJson() => {
    'word': word,
    'definition': definition,
  };
}

/// 词源：已学或近 7 天有作答的词，优先半熟。
abstract interface class ReadingWordSource {
  Future<List<ReadingWordCandidate>> pick({required int count, int offset = 0});

  /// 已学词总数（不足 5 时不允许生成）。
  Future<int> learnedWordCount();
}

class ReadingRecordDraft {
  const ReadingRecordDraft({
    required this.wordIds,
    required this.set,
    required this.answers,
    required this.score,
    required this.model,
    required this.promptVersion,
    required this.durationMs,
    this.bookId,
  });

  final List<String> wordIds;
  final ReadingTestSet set;

  /// 题号 → 用户选择的下标。
  final Map<int, int> answers;
  final double score;
  final String model;
  final int promptVersion;
  final int durationMs;
  final String? bookId;
}

/// 阅读测试只写 `reading_test_record`。
abstract interface class ReadingTestRepository {
  Future<String> save(ReadingRecordDraft draft);
}
