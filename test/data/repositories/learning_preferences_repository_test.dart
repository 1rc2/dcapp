import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/core/clock.dart';
import 'package:wordbook/data/repositories/learning_preferences_repository_sqlite.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/domain/study/question_policy.dart';

import '../../helpers/test_database.dart';

void main() {
  late TestDatabase fixture;
  late SqliteLearningPreferencesRepository repository;

  setUp(() async {
    fixture = await TestDatabase.create();
    repository = SqliteLearningPreferencesRepository(
      database: fixture.database,
      clock: FixedClock(DateTime(2026, 12, 16, 10)),
    );
  });

  tearDown(() async {
    await fixture.dispose();
  });

  test('全新库读出默认值（19 个字段单行表）', () async {
    final prefs = await repository.load();
    expect(prefs.pronAccent, PronAccent.us);
    expect(prefs.autoPron, AutoPron.newWords);
    expect(prefs.audioQuestions, isTrue);
    expect(prefs.listenSpell, isFalse);
    expect(prefs.spellScope, SpellScope.all);
    expect(prefs.optionCount, 4);
    expect(prefs.wordOrder, WordOrder.book);
    expect(prefs.isQuestionEnabled(QuestionType.judge), isTrue);
    // v14：内容展示开关默认全开。
    expect(prefs.showExamples, isTrue);
    expect(prefs.showPhrases, isTrue);
    expect(prefs.showRoots, isTrue);

    final db = await fixture.database.database;
    final rows = await db.query('app_settings');
    expect(rows, hasLength(1));
    expect(rows.single['id'], 1);
  });

  test('保存后重新读取一致，且始终只有一行', () async {
    await repository.save(
      LearningPreferences.defaults.copyWith(
        pronAccent: PronAccent.uk,
        autoPron: AutoPron.all,
        speechRate: 0.75,
        audioQuestions: false,
        spell: false,
        listenSpell: true,
        spellScope: SpellScope.newOnly,
        spellHint: true,
        optionCount: 3,
        wordOrder: WordOrder.random,
        todayNewOverride: 0,
        overrideDate: '2026-12-16',
        showExamples: false,
        showRoots: false,
      ),
    );

    final prefs = await repository.load();
    expect(prefs.pronAccent, PronAccent.uk);
    expect(prefs.autoPron, AutoPron.all);
    expect(prefs.speechRate, 0.75);
    expect(prefs.audioQuestions, isFalse);
    expect(prefs.spell, isFalse);
    expect(prefs.listenSpell, isTrue);
    expect(prefs.spellScope, SpellScope.newOnly);
    expect(prefs.spellHint, isTrue);
    expect(prefs.optionCount, 3);
    expect(prefs.wordOrder, WordOrder.random);
    expect(prefs.activeNewOverride('2026-12-16'), 0);
    expect(prefs.activeNewOverride('2026-12-17'), isNull);
    expect(prefs.showExamples, isFalse);
    expect(prefs.showPhrases, isTrue);
    expect(prefs.showRoots, isFalse);

    final db = await fixture.database.database;
    final rows = await db.query('app_settings');
    expect(rows, hasLength(1));
  });

  test('偏好行被删掉后启动：自动按默认值重建（AC-2339）', () async {
    final db = await fixture.database.database;
    await db.delete('app_settings');

    final prefs = await repository.load();
    expect(prefs.optionCount, 4);

    final rows = await db.query('app_settings');
    expect(rows, hasLength(1));
    expect(rows.single['option_count'], 4);
  });

  test('清除今日覆盖：保存 NULL 后不再影响新词配额', () async {
    await repository.save(
      LearningPreferences.defaults.copyWith(
        todayNewOverride: 0,
        overrideDate: '2026-12-16',
      ),
    );
    expect((await repository.load()).activeNewOverride('2026-12-16'), 0);

    await repository.save(
      (await repository.load()).copyWith(
        clearTodayNewOverride: true,
        clearOverrideDate: true,
      ),
    );
    final cleared = await repository.load();
    expect(cleared.todayNewOverride, isNull);
    expect(cleared.overrideDate, isNull);
  });
}
