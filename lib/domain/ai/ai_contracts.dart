/// AI 输出契约：把「模型返回的自由 JSON」收窄成可渲染的强类型。
///
/// 设计原则：
///   * 契约校验在写库之前完成，坏数据绝不进入 word_item / ai_test_item；
///   * 单题不合法只丢该题（并记录原因），不因一道题废掉整次测验；
///   * word 必须在本次请求的词表内，防止模型「自由发挥」出无关单词。
library;

enum AiTaskKind {
  quiz('quiz'),
  mastery('mastery'),
  diagnosis('diagnose'),
  report('report'),
  fillDefinition('fill_definition');

  const AiTaskKind(this.code);
  final String code;
}

enum QuizType {
  choice('choice'),
  fill('fill'),
  dictation('dictation'),
  translation('translation'),
  sentence('sentence');

  const QuizType(this.code);
  final String code;
}

class ContractRejection {
  const ContractRejection({
    required this.index,
    required this.reason,
    this.raw,
  });

  final int index;
  final String reason;
  final Object? raw;

  @override
  String toString() => '#$index $reason';
}

class ContractResult<T> {
  const ContractResult({required this.items, required this.rejections});

  final List<T> items;
  final List<ContractRejection> rejections;

  bool get isEmpty => items.isEmpty;
}

class AiQuizQuestion {
  const AiQuizQuestion({
    required this.type,
    required this.question,
    required this.answer,
    this.options = const [],
    this.explain,
    this.word,
  });

  final QuizType type;
  final String question;
  final List<String> options;
  final String answer;
  final String? explain;
  final String? word;
}

class AiMasteryScore {
  const AiMasteryScore({
    required this.word,
    required this.score,
    required this.level,
    this.reason,
  });

  final String word;
  final int score;

  /// unseen / familiar / known / productive
  final String level;
  final String? reason;
}

class AiQuizContract {
  const AiQuizContract();

  static const Map<String, QuizType> _typeAliases = {
    'choice': QuizType.choice,
    'single_choice': QuizType.choice,
    '选择题': QuizType.choice,
    '单选': QuizType.choice,
    'fill': QuizType.fill,
    '填空': QuizType.fill,
    '填空题': QuizType.fill,
    'dictation': QuizType.dictation,
    '听写': QuizType.dictation,
    '听写题': QuizType.dictation,
    'translation': QuizType.translation,
    '翻译': QuizType.translation,
    '中英互译': QuizType.translation,
    'sentence': QuizType.sentence,
    '造句': QuizType.sentence,
    '造句题': QuizType.sentence,
  };

  ContractResult<AiQuizQuestion> parse(
    Object? json, {
    Set<String> allowedWords = const {},
  }) {
    final list = _asList(json);
    final items = <AiQuizQuestion>[];
    final rejections = <ContractRejection>[];

    for (var i = 0; i < list.length; i++) {
      final raw = list[i];
      if (raw is! Map) {
        rejections.add(ContractRejection(index: i, reason: '题目不是对象', raw: raw));
        continue;
      }
      final map = raw.cast<Object?, Object?>();
      final type =
          _typeAliases[(map['type'] ?? '').toString().trim().toLowerCase()];
      final question = (map['question'] ?? '').toString().trim();
      final answer = (map['answer'] ?? '').toString().trim();
      final options = _stringList(map['options']);
      final word = (map['word'] ?? '').toString().trim();

      if (type == null) {
        rejections.add(
          ContractRejection(index: i, reason: '未知题型 ${map['type']}', raw: raw),
        );
        continue;
      }
      if (question.isEmpty || question.length > 800) {
        rejections.add(
          ContractRejection(index: i, reason: '题干为空或过长', raw: raw),
        );
        continue;
      }
      if (answer.isEmpty || answer.length > 500) {
        rejections.add(
          ContractRejection(index: i, reason: '答案为空或过长', raw: raw),
        );
        continue;
      }
      if (type == QuizType.choice &&
          (options.length < 3 || options.length > 6)) {
        rejections.add(
          ContractRejection(index: i, reason: '选择题选项数应为 3~6', raw: raw),
        );
        continue;
      }
      if (allowedWords.isNotEmpty &&
          word.isNotEmpty &&
          !allowedWords.contains(word.toLowerCase())) {
        rejections.add(
          ContractRejection(index: i, reason: '单词 $word 不在本次词表内', raw: raw),
        );
        continue;
      }

      items.add(
        AiQuizQuestion(
          type: type,
          question: question,
          options: options,
          answer: answer,
          explain: _optionalText(map['explain'], 1000),
          word: word.isEmpty ? null : word,
        ),
      );
    }

    return ContractResult(items: items, rejections: rejections);
  }

  static List<Object?> _asList(Object? json) {
    if (json is List) return json;
    if (json is Map) {
      final questions = json['questions'] ?? json['data'];
      if (questions is List) return questions;
    }
    return const [];
  }
}

class AiMasteryContract {
  const AiMasteryContract();

  ContractResult<AiMasteryScore> parse(
    Object? json, {
    Set<String> allowedWords = const {},
  }) {
    final list = json is List ? json : const <Object?>[];
    final items = <AiMasteryScore>[];
    final rejections = <ContractRejection>[];

    for (var i = 0; i < list.length; i++) {
      final raw = list[i];
      if (raw is! Map) {
        rejections.add(ContractRejection(index: i, reason: '条目不是对象', raw: raw));
        continue;
      }
      final map = raw.cast<Object?, Object?>();
      final word = (map['word'] ?? '').toString().trim().toLowerCase();
      final scoreRaw = map['score'];
      final score = scoreRaw is num
          ? scoreRaw.round()
          : int.tryParse('${scoreRaw ?? ''}');

      if (word.isEmpty ||
          (allowedWords.isNotEmpty && !allowedWords.contains(word))) {
        rejections.add(
          ContractRejection(index: i, reason: '单词不在词表内：$word', raw: raw),
        );
        continue;
      }
      if (score == null || score < 0 || score > 100) {
        rejections.add(
          ContractRejection(index: i, reason: 'score 非法：$scoreRaw', raw: raw),
        );
        continue;
      }

      final level = _normalizeLevel((map['level'] ?? '').toString(), score);
      items.add(
        AiMasteryScore(
          word: word,
          score: score,
          level: level,
          reason: _optionalText(map['reason'], 300),
        ),
      );
    }

    return ContractResult(items: items, rejections: rejections);
  }

  static String _normalizeLevel(String raw, int score) {
    final value = raw.trim().toLowerCase();
    const mapping = {
      '未学': 'unseen',
      '眼熟': 'familiar',
      '认识': 'known',
      '会用': 'productive',
      'unseen': 'unseen',
      'familiar': 'familiar',
      'known': 'known',
      'productive': 'productive',
    };
    return mapping[value] ??
        (score >= 80
            ? 'productive'
            : score >= 60
            ? 'known'
            : score >= 40
            ? 'familiar'
            : 'unseen');
  }
}

String? _optionalText(Object? value, int maxLength) {
  final text = (value ?? '').toString().trim();
  if (text.isEmpty) return null;
  return text.length > maxLength ? text.substring(0, maxLength) : text;
}

List<String> _stringList(Object? value) {
  if (value is! List) return const [];
  return value
      .map((e) => e.toString().trim())
      .where((e) => e.isNotEmpty && e.length <= 300)
      .toList(growable: false);
}
