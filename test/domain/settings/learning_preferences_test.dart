import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';

void main() {
  group('0.15 新题型开关', () {
    test('例句填空默认开、可关；读写一致', () {
      const prefs = LearningPreferences.defaults;
      expect(prefs.cloze, isTrue);
      expect(prefs.isQuestionEnabled(QuestionType.cloze), isTrue);
      final off = prefs.withQuestion(QuestionType.cloze, false);
      expect(off.cloze, isFalse);
      expect(off.isQuestionEnabled(QuestionType.cloze), isFalse);
      expect(LearningPreferences.fromRow({'id': 1, ...off.toRow()}).cloze,
          isFalse);
    });

    test('造句 / 中译英默认关，开启后 isQuestionEnabled 才为真', () {
      const prefs = LearningPreferences.defaults;
      expect(prefs.sentenceMaking, isFalse);
      expect(prefs.translation, isFalse);
      expect(prefs.isQuestionEnabled(QuestionType.sentenceMaking), isFalse);
      expect(prefs.isQuestionEnabled(QuestionType.translation), isFalse);
      final on = prefs
          .withQuestion(QuestionType.sentenceMaking, true)
          .withQuestion(QuestionType.translation, true);
      expect(on.isQuestionEnabled(QuestionType.sentenceMaking), isTrue);
      expect(on.isQuestionEnabled(QuestionType.translation), isTrue);
    });

    test('无 AI 配置时统一关掉两类 AI 题，其它开关不动', () {
      final withAi = LearningPreferences.defaults
          .withQuestion(QuestionType.sentenceMaking, true)
          .withQuestion(QuestionType.translation, true);
      final stripped = withAi.withoutAiQuestionTypes();
      expect(stripped.sentenceMaking, isFalse);
      expect(stripped.translation, isFalse);
      expect(stripped.cloze, withAi.cloze);
      expect(stripped.spell, withAi.spell);
      expect(LearningPreferences.requiresAi(QuestionType.translation), isTrue);
      expect(LearningPreferences.requiresAi(QuestionType.cloze), isFalse);
    });
  });

  group('默认值（10 §5.1）', () {
    test('口音美式、自动发音仅新词、标准语速、听音开、听音拼写关', () {
      const prefs = LearningPreferences.defaults;
      expect(prefs.pronAccent, PronAccent.us);
      expect(prefs.autoPron, AutoPron.newWords);
      expect(prefs.speechRate, 1.0);
      expect(prefs.audioQuestions, isTrue);
      expect(prefs.en2def, isTrue);
      expect(prefs.def2en, isTrue);
      expect(prefs.listen2def, isTrue);
      expect(prefs.spell, isTrue);
      expect(prefs.listenSpell, isFalse);
      expect(prefs.spellScope, SpellScope.all);
      expect(prefs.spellHint, isFalse);
      expect(prefs.optionCount, 4);
      expect(prefs.wordOrder, WordOrder.book);
      expect(prefs.todayNewOverride, isNull);
      expect(prefs.overrideDate, isNull);
    });

    test('判断题与看词选义锁定不可关（AC-2311）', () {
      const prefs = LearningPreferences.defaults;
      expect(prefs.canDisable(QuestionType.judge), isFalse);
      expect(prefs.canDisable(QuestionType.wordToDefinition), isFalse);
      expect(
        prefs.withQuestion(QuestionType.judge, false).isQuestionEnabled(
              QuestionType.judge,
            ),
        isTrue,
      );
      expect(
        prefs
            .withQuestion(QuestionType.wordToDefinition, false)
            .isQuestionEnabled(QuestionType.wordToDefinition),
        isTrue,
      );
    });

    test('「义→词」至少保留一种（AC-2312）', () {
      const prefs = LearningPreferences.defaults;
      final onlyListen = prefs.copyWith(def2en: false);
      // 已经只剩听音选义时，不能再关掉它。
      expect(onlyListen.canDisable(QuestionType.listenToDefinition), isFalse);
      expect(
        onlyListen
            .withQuestion(QuestionType.listenToDefinition, false)
            .listen2def,
        isTrue,
      );

      final onlyDef = prefs.copyWith(listen2def: false);
      expect(onlyDef.canDisable(QuestionType.definitionToWord), isFalse);
      expect(
        onlyDef
            .withQuestion(QuestionType.definitionToWord, false)
            .def2en,
        isTrue,
      );
    });
  });

  group('拼写范围与提示', () {
    test('范围关：任何词都不出拼写（AC-2314）', () {
      final prefs = LearningPreferences.defaults.copyWith(
        spellScope: SpellScope.off,
      );
      expect(prefs.spellingAllowed(isNew: true), isFalse);
      expect(prefs.spellingAllowed(isNew: false), isFalse);
    });

    test('仅新词：复习词不考拼写（AC-2318）', () {
      final prefs = LearningPreferences.defaults.copyWith(
        spellScope: SpellScope.newOnly,
      );
      expect(prefs.spellingAllowed(isNew: true), isTrue);
      expect(prefs.spellingAllowed(isNew: false), isFalse);
    });

    test('两类拼写都关时，范围设置不再起作用', () {
      final prefs = LearningPreferences.defaults.copyWith(
        spell: false,
        listenSpell: false,
      );
      expect(prefs.spellingAllowed(isNew: true), isFalse);
      expect(prefs.spellingAllowed(isNew: false), isFalse);
    });
  });

  group('今天只复习与持久化', () {
    test('override 只在当天生效，次日自动恢复（AC-2331/AC-2332）', () {
      final prefs = LearningPreferences.defaults.copyWith(
        todayNewOverride: 0,
        overrideDate: '2026-12-16',
      );
      expect(prefs.activeNewOverride('2026-12-16'), 0);
      expect(prefs.activeNewOverride('2026-12-17'), isNull);
    });

    test('保存后行值可来回还原（19 个字段）', () {
      final prefs = LearningPreferences.defaults.copyWith(
        pronAccent: PronAccent.uk,
        autoPron: AutoPron.off,
        speechRate: 0.75,
        audioQuestions: false,
        def2en: false,
        listen2def: false,
        spell: false,
        listenSpell: true,
        spellScope: SpellScope.newOnly,
        spellHint: true,
        optionCount: 3,
        wordOrder: WordOrder.random,
        todayNewOverride: 0,
        overrideDate: '2026-12-16',
      );
      final row = prefs.toRow();
      expect(row['q_judge'], 1);
      final restored = LearningPreferences.fromRow({
        'id': 1,
        ...row,
      });
      expect(restored.pronAccent, PronAccent.uk);
      expect(restored.autoPron, AutoPron.off);
      expect(restored.speechRate, 0.75);
      expect(restored.audioQuestions, isFalse);
      expect(restored.def2en, isFalse);
      expect(restored.listen2def, isFalse);
      expect(restored.spell, isFalse);
      expect(restored.listenSpell, isTrue);
      expect(restored.spellScope, SpellScope.newOnly);
      expect(restored.spellHint, isTrue);
      expect(restored.optionCount, 3);
      expect(restored.wordOrder, WordOrder.random);
      expect(restored.todayNewOverride, 0);
      expect(restored.overrideDate, '2026-12-16');
    });

    test('字段缺失或非法时回落到默认值', () {
      final prefs = LearningPreferences.fromRow(const {'id': 1});
      expect(prefs.pronAccent, PronAccent.us);
      expect(prefs.optionCount, 4);
      expect(prefs.spellScope, SpellScope.all);
      expect(prefs.speechRate, 1.0);
      // 0.15 新开关：旧库读出来是「填空开、两类 AI 题关」。
      expect(prefs.cloze, isTrue);
      expect(prefs.sentenceMaking, isFalse);
      expect(prefs.translation, isFalse);

      final illegal = LearningPreferences.fromRow(const {
        'option_count': 9,
        'speech_rate': 0.4,
        'spell_scope': 'unknown',
        'pron_accent': 'xx',
      });
      expect(illegal.optionCount, 4);
      expect(illegal.speechRate, 1.0);
      expect(illegal.spellScope, SpellScope.all);
      expect(illegal.pronAccent, PronAccent.us);
    });
  });
}
