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

/// 0.14 三档题型预设（只批量改现有开关，不引入隐藏行为）。
///
/// 用户改完任何一个单项后，五个开关不再完全匹配任一预设，
/// UI 显示「自定义」，下次仍按当前开关出题。
enum QuizPreset {
  light('light', '轻量', '只保留看词选义和义选词'),
  standard('standard', '标准', '默认：加听音选义与拼写'),
  strong('strong', '强化', '再加听音拼写；判断配对始终锁定开启');

  const QuizPreset(this.dbValue, this.label, this.description);

  final String dbValue;
  final String label;
  final String description;

  static QuizPreset? fromDb(String? value) => switch (value) {
        'light' => QuizPreset.light,
        'strong' => QuizPreset.strong,
        'standard' => QuizPreset.standard,
        _ => null,
      };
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
    this.cloze = true,
    this.sentenceMaking = false,
    this.translation = false,
    this.spellScope = SpellScope.all,
    this.spellHint = false,
    this.optionCount = 4,
    this.wordOrder = WordOrder.book,
    this.wrongStrategy = 'next_review',
    this.todayNewOverride,
    this.overrideDate,
    this.showExamples = true,
    this.showPhrases = true,
    this.showRoots = true,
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

  /// 0.15 例句填空：离线可判，缺例句的词不排这道题。
  final bool cloze;

  /// 0.15 造句 / 中译英：依赖 AI 判分，默认关；无可用 AI 配置时不可选。
  final bool sentenceMaking;
  final bool translation;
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

  /// 0.13 内容展示开关：例句 / 词组 / 词根，默认全开。
  final bool showExamples;
  final bool showPhrases;
  final bool showRoots;

  bool get hasAnyContentSwitch => showExamples || showPhrases || showRoots;

  static const LearningPreferences defaults = LearningPreferences();

  /// 判断题是保底题型，永远开启（10 §4.1）。
  bool isQuestionEnabled(QuestionType type) => switch (type) {
        QuestionType.wordToDefinition => en2def,
        QuestionType.definitionToWord => def2en,
        QuestionType.listenToDefinition => listen2def,
        QuestionType.spelling => spell,
        QuestionType.listenSpelling => listenSpell,
        QuestionType.cloze => cloze,
        QuestionType.sentenceMaking => sentenceMaking,
        QuestionType.translation => translation,
        QuestionType.judge => true,
        _ => false,
      };

  /// 依赖 AI 判分的题型（无可用配置时一律当作关闭）。
  static bool requiresAi(QuestionType type) =>
      type == QuestionType.sentenceMaking || type == QuestionType.translation;

  /// 无 AI 可用时把这些题型关掉：题库与回炉都不能悄悄出无法判分的题。
  LearningPreferences withoutAiQuestionTypes() => copyWith(
        sentenceMaking: false,
        translation: false,
      );

  /// 听音题是否真正可用：总开关 + 单题型开关。
  bool get effectiveListen2def => audioQuestions && listen2def;
  bool get effectiveListenSpell => audioQuestions && listenSpell;

  /// 当前五个题型开关完全匹配哪一档预设；都不匹配时为 null（自定义）。
  QuizPreset? get quizPreset {
    if (en2def && def2en && !listen2def && !spell && !listenSpell) {
      return QuizPreset.light;
    }
    if (en2def && def2en && listen2def && spell && !listenSpell) {
      return QuizPreset.standard;
    }
    if (en2def && def2en && listen2def && spell && listenSpell) {
      return QuizPreset.strong;
    }
    return null;
  }

  bool get isCustomQuizPreset => quizPreset == null;

  /// 应用三档预设：只改题型开关，发音 / 拼写范围 / 选项数等保持不动。
  LearningPreferences applyPreset(QuizPreset preset) => copyWith(
        en2def: true,
        def2en: true,
        listen2def: preset != QuizPreset.light,
        spell: preset != QuizPreset.light,
        listenSpell: preset == QuizPreset.strong,
      );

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
      cloze: type == QuestionType.cloze ? on : null,
      sentenceMaking: type == QuestionType.sentenceMaking ? on : null,
      translation: type == QuestionType.translation ? on : null,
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
    bool? cloze,
    bool? sentenceMaking,
    bool? translation,
    SpellScope? spellScope,
    bool? spellHint,
    int? optionCount,
    WordOrder? wordOrder,
    String? wrongStrategy,
    int? todayNewOverride,
    bool clearTodayNewOverride = false,
    String? overrideDate,
    bool clearOverrideDate = false,
    bool? showExamples,
    bool? showPhrases,
    bool? showRoots,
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
      cloze: cloze ?? this.cloze,
      sentenceMaking: sentenceMaking ?? this.sentenceMaking,
      translation: translation ?? this.translation,
      spellScope: spellScope ?? this.spellScope,
      spellHint: spellHint ?? this.spellHint,
      optionCount: optionCount ?? this.optionCount,
      wordOrder: wordOrder ?? this.wordOrder,
      wrongStrategy: wrongStrategy ?? this.wrongStrategy,
      todayNewOverride:
          clearTodayNewOverride ? null : (todayNewOverride ?? this.todayNewOverride),
      overrideDate: clearOverrideDate ? null : (overrideDate ?? this.overrideDate),
      showExamples: showExamples ?? this.showExamples,
      showPhrases: showPhrases ?? this.showPhrases,
      showRoots: showRoots ?? this.showRoots,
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
      cloze: _bool(row['q_cloze'], true),
      sentenceMaking: _bool(row['q_sentence'], false),
      translation: _bool(row['q_translate'], false),
      spellScope: SpellScope.fromDb(row['spell_scope'] as String?),
      spellHint: _bool(row['spell_hint'], false),
      optionCount: optionCount == 3 ? 3 : 4,
      wordOrder: WordOrder.fromDb(row['word_order'] as String?),
      wrongStrategy: 'next_review',
      todayNewOverride: (row['today_new_override'] as num?)?.toInt(),
      overrideDate: row['override_date'] as String?,
      showExamples: _bool(row['show_examples'], true),
      showPhrases: _bool(row['show_phrases'], true),
      showRoots: _bool(row['show_roots'], true),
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
        'q_cloze': cloze ? 1 : 0,
        'q_sentence': sentenceMaking ? 1 : 0,
        'q_translate': translation ? 1 : 0,
        'q_judge': 1,
        'spell_scope': spellScope.dbValue,
        'spell_hint': spellHint ? 1 : 0,
        'option_count': optionCount,
        'word_order': wordOrder.dbValue,
        'wrong_strategy': 'next_review',
        'today_new_override': todayNewOverride,
        'override_date': overrideDate,
        'show_examples': showExamples ? 1 : 0,
        'show_phrases': showPhrases ? 1 : 0,
        'show_roots': showRoots ? 1 : 0,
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
