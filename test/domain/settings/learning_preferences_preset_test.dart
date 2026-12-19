import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';

void main() {
  test('默认偏好匹配「标准」预设', () {
    expect(LearningPreferences.defaults.quizPreset, QuizPreset.standard);
    expect(LearningPreferences.defaults.isCustomQuizPreset, isFalse);
  });

  test('轻量：只保留看词选义与看义选词，不影响其他偏好', () {
    final prefs = LearningPreferences.defaults.copyWith(
      speechRate: 0.75,
      optionCount: 3,
      spellScope: SpellScope.newOnly,
    );
    final light = prefs.applyPreset(QuizPreset.light);
    expect(light.en2def, isTrue);
    expect(light.def2en, isTrue);
    expect(light.listen2def, isFalse);
    expect(light.spell, isFalse);
    expect(light.listenSpell, isFalse);
    expect(light.quizPreset, QuizPreset.light);
    // 预设只改题型开关，发音/选项数/拼写范围保持原值。
    expect(light.speechRate, 0.75);
    expect(light.optionCount, 3);
    expect(light.spellScope, SpellScope.newOnly);
  });

  test('强化：听音、拼写、听音拼写全开', () {
    final strong = LearningPreferences.defaults.applyPreset(
      QuizPreset.strong,
    );
    expect(strong.listen2def, isTrue);
    expect(strong.spell, isTrue);
    expect(strong.listenSpell, isTrue);
    expect(strong.quizPreset, QuizPreset.strong);
  });

  test('从预设回到标准', () {
    final prefs = LearningPreferences.defaults
        .applyPreset(QuizPreset.strong)
        .applyPreset(QuizPreset.standard);
    expect(prefs.quizPreset, QuizPreset.standard);
    expect(prefs.listenSpell, isFalse);
  });

  test('改单项后显示自定义', () {
    final custom = LearningPreferences.defaults.withQuestion(
      QuestionType.definitionToWord,
      false,
    );
    expect(custom.quizPreset, isNull);
    expect(custom.isCustomQuizPreset, isTrue);
  });

  test('轻量下判断题仍锁定开启（保底题型）', () {
    final light = LearningPreferences.defaults.applyPreset(QuizPreset.light);
    expect(light.isQuestionEnabled(QuestionType.judge), isTrue);
  });

  test('预设值可回读（为未来持久化预留）', () {
    expect(QuizPreset.fromDb('light'), QuizPreset.light);
    expect(QuizPreset.fromDb('strong'), QuizPreset.strong);
    expect(QuizPreset.fromDb('standard'), QuizPreset.standard);
    expect(QuizPreset.fromDb('nope'), isNull);
  });
}
