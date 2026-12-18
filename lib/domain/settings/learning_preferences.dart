/// 学习偏好 v1（10 文档 §5 / §8）。
///
/// 单行表 `app_settings(id = 1)` 的内存模型：领域层只认这个值对象，
/// 设置页、刷题队列、计划页都从它取口径，避免各处再读散落的 KV 键。
library;

import '../study/question_policy.dart';

/// 三档自评（10 文档 §2）。q 只由用户选择决定，作答时长只用于预选高亮。
enum AnswerRating {
  known('known', 4, '认识'),
  fuzzy('fuzzy', 3, '模糊'),
  forgot('forgot', 2, '忘记');

  const AnswerRating(this.dbValue, this.quality, this.label);

  final String dbValue;
  final int quality;
  final String label;

  static AnswerRating? fromDb(String? value) => switch (value) {
        'known' => AnswerRating.known,
        'fuzzy' => AnswerRating.fuzzy,
        'forgot' => AnswerRating.forgot,
        _ => null,
      };

  /// 同一词多次出现取最差档：q 越小越差。
  static AnswerRating worst(Iterable<AnswerRating> ratings) {
    var result = AnswerRating.known;
    for (final rating in ratings) {
      if (rating.quality < result.quality) result = rating;
    }
    return result;
  }
}

enum PronAccent {
  us('us', 'en-US', '美式'),
  uk('uk', 'en-GB', '英式');

  const PronAccent(this.dbValue, this.locale, this.label);
  final String dbValue;
  final String locale;
  final String label;

  static PronAccent fromDb(String? value) =>
      value == 'uk' ? PronAccent.uk : PronAccent.us;
}

enum AutoPron {
  off('off', '关'),
  newWords('new', '仅新词'),
  all('all', '全部');

  const AutoPron(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static AutoPron fromDb(String? value) => switch (value) {
        'off' => AutoPron.off,
        'all' => AutoPron.all,
        _ => AutoPron.newWords,
      };
}

enum SpellScope {
  off('off', '关'),
  newOnly('new', '仅新词'),
  all('all', '新词+复习');

  const SpellScope(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static SpellScope fromDb(String? value) => switch (value) {
        'off' => SpellScope.off,
        'new' => SpellScope.newOnly,
        _ => SpellScope.all,
      };
}

enum WordOrder {
  book('book', '词书原序'),
  random('random', '随机');

  const WordOrder(this.dbValue, this.label);
  final String dbValue;
  final String label;

  static WordOrder fromDb(String? value) =>
      value == 'random' ? WordOrder.random : WordOrder.book;
}

class LearningPreferences {
  const LearningPreferences({
    this.pronAccent = PronAccent.us,
    this.autoPron = AutoPron.newWords,
    this.speechRate = 1.0,
    this.audioQuestions = true,
    this.en2def = true,
    this.def2en = true,
    this.listen2def = true,
    this.spell = true,
    this.listenSpell = false,
    this.spellScope = SpellScope.all,
    this.spellHint = false,
    this.optionCount = 4,
    this.wordOrder = WordOrder.book,
    this.wrongStrategy = 'next_review',
    this.todayNewOverride,
    this.overrideDate,
  });

  final PronAccent pronAccent;
  final AutoPron autoPron;

  /// 1.0 = 标准，0.75 = 慢速（10 §5.1）。
  final double speechRate;

  /// 听音题型总开关：关掉后池内两类听音题全部禁用。
  final bool audioQuestions;

  final bool en2def;
  final bool def2en;
  final bool listen2def;
  final bool spell;
  final bool listenSpell;
  final SpellScope spellScope;
  final bool spellHint;
  final int optionCount;
  final WordOrder wordOrder;

  /// 预留：0.6 只允许 `next_review`（10 §5.2）。
  final String wrongStrategy;

  /// 当天新词覆盖值；NULL = 用计划值。
  final int? todayNewOverride;

  /// `today_new_override` 的日期键（YYYY-MM-DD），不是今天即失效。
  final String? overrideDate;

  static const LearningPreferences defaults = LearningPreferences();

  /// 判断题是保底题型，永远开启（10 §4.1）。
  bool isQuestionEnabled(QuestionType type) => switch (type) {
        QuestionType.wordToDefinition => en2def,
        QuestionType.definitionToWord => def2en,
        QuestionType.listenToDefinition => listen2def,
        QuestionType.spelling => spell,
        QuestionType.listenSpelling => listenSpell,
        QuestionType.judge => true,
        _ => false,
      };

  /// 听音题是否真正可用：总开关 + 单题型开关。
  bool get effectiveListen2def => audioQuestions && listen2def;
  bool get effectiveListenSpell => audioQuestions && listenSpell;

  /// 用户是否还能关掉这个题型（用于设置页置灰）。
  bool canDisable(QuestionType type) {
    if (type == QuestionType.judge || type == QuestionType.wordToDefinition) {
      return false;
    }
    if (type == QuestionType.definitionToWord && !listen2def) return false;
    if (type == QuestionType.listenToDefinition && !def2en) return false;
    return true;
  }

  /// 关闭某个题型；被保底规则拦住时原样返回。
  LearningPreferences withQuestion(QuestionType type, bool on) {
    if (!canDisable(type) && !on) return this;
    return copyWith(
      en2def: type == QuestionType.wordToDefinition ? on : null,
      def2en: type == QuestionType.definitionToWord ? on : null,
      listen2def: type == QuestionType.listenToDefinition ? on : null,
      spell: type == QuestionType.spelling ? on : null,
      listenSpell: type == QuestionType.listenSpelling ? on : null,
    );
  }

  /// 该词能不能出拼写（题型开关 + 拼写范围，10 §5.1）。
  bool spellingAllowed({required bool isNew}) {
    if (!spell && !listenSpell) return false;
    return switch (spellScope) {
      SpellScope.off => false,
      SpellScope.newOnly => isNew,
      SpellScope.all => true,
    };
  }

  /// 今天的有效新词覆盖值；过期返回 null（次日自动恢复）。
  int? activeNewOverride(String todayKey) =>
      overrideDate == todayKey ? todayNewOverride : null;

  LearningPreferences copyWith({
    PronAccent? pronAccent,
    AutoPron? autoPron,
    double? speechRate,
    bool? audioQuestions,
    bool? en2def,
    bool? def2en,
    bool? listen2def,
    bool? spell,
    bool? listenSpell,
    SpellScope? spellScope,
    bool? spellHint,
    int? optionCount,
    WordOrder? wordOrder,
    String? wrongStrategy,
    int? todayNewOverride,
    bool clearTodayNewOverride = false,
    String? overrideDate,
    bool clearOverrideDate = false,
  }) {
    return LearningPreferences(
      pronAccent: pronAccent ?? this.pronAccent,
      autoPron: autoPron ?? this.autoPron,
      speechRate: speechRate ?? this.speechRate,
      audioQuestions: audioQuestions ?? this.audioQuestions,
      en2def: en2def ?? this.en2def,
      def2en: def2en ?? this.def2en,
      listen2def: listen2def ?? this.listen2def,
      spell: spell ?? this.spell,
      listenSpell: listenSpell ?? this.listenSpell,
      spellScope: spellScope ?? this.spellScope,
      spellHint: spellHint ?? this.spellHint,
      optionCount: optionCount ?? this.optionCount,
      wordOrder: wordOrder ?? this.wordOrder,
      wrongStrategy: wrongStrategy ?? this.wrongStrategy,
      todayNewOverride:
          clearTodayNewOverride ? null : (todayNewOverride ?? this.todayNewOverride),
      overrideDate: clearOverrideDate ? null : (overrideDate ?? this.overrideDate),
    );
  }

  factory LearningPreferences.fromRow(Map<String, Object?> row) {
    final optionCount = (row['option_count'] as num?)?.toInt() ?? 4;
    final rate = (row['speech_rate'] as num?)?.toDouble() ?? 1.0;
    return LearningPreferences(
      pronAccent: PronAccent.fromDb(row['pron_accent'] as String?),
      autoPron: AutoPron.fromDb(row['auto_pron'] as String?),
      speechRate: rate == 0.75 ? 0.75 : 1.0,
      audioQuestions: _bool(row['audio_questions'], true),
      en2def: _bool(row['q_en2def'], true),
      def2en: _bool(row['q_def2en'], true),
      listen2def: _bool(row['q_listen2def'], true),
      spell: _bool(row['q_spell'], true),
      listenSpell: _bool(row['q_listen_spell'], false),
      spellScope: SpellScope.fromDb(row['spell_scope'] as String?),
      spellHint: _bool(row['spell_hint'], false),
      optionCount: optionCount == 3 ? 3 : 4,
      wordOrder: WordOrder.fromDb(row['word_order'] as String?),
      wrongStrategy: 'next_review',
      todayNewOverride: (row['today_new_override'] as num?)?.toInt(),
      overrideDate: row['override_date'] as String?,
    );
  }

  Map<String, Object?> toRow() => {
        'pron_accent': pronAccent.dbValue,
        'auto_pron': autoPron.dbValue,
        'speech_rate': speechRate,
        'audio_questions': audioQuestions ? 1 : 0,
        'q_en2def': en2def ? 1 : 0,
        'q_def2en': def2en ? 1 : 0,
        'q_listen2def': listen2def ? 1 : 0,
        'q_spell': spell ? 1 : 0,
        'q_listen_spell': listenSpell ? 1 : 0,
        'q_judge': 1,
        'spell_scope': spellScope.dbValue,
        'spell_hint': spellHint ? 1 : 0,
        'option_count': optionCount,
        'word_order': wordOrder.dbValue,
        'wrong_strategy': 'next_review',
        'today_new_override': todayNewOverride,
        'override_date': overrideDate,
      };

  static bool _bool(Object? value, bool fallback) {
    if (value == null) return fallback;
    if (value is num) return value != 0;
    return value == '1' || value == 'true';
  }
}

/// 学习偏好读写端口：单行表 `app_settings`，缺行时按默认值重建（AC-2339）。
abstract interface class LearningPreferencesRepository {
  Future<LearningPreferences> load();
  Future<void> save(LearningPreferences preferences);
}
