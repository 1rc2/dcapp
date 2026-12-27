import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wordbook/app/di/providers.dart';
import 'package:wordbook/domain/content/word_content.dart';
import 'package:wordbook/domain/settings/learning_preferences.dart';
import 'package:wordbook/features/common/word_content_panel.dart';

class _FakeContent implements WordContentRepository {
  _FakeContent(this.content);

  final WordContent content;

  @override
  Future<void> ensureSeeded() async {}

  @override
  Future<WordContent> forWord(String wordKey) async => content;

  @override
  Future<Map<String, WordExample>> firstExamplesFor(
    Iterable<String> wordKeys,
  ) async =>
      const {};

  @override
  Future<ContentStats> stats() async => ContentStats.empty;
}

class _FakePrefs implements LearningPreferencesRepository {
  _FakePrefs(this.preferences);

  LearningPreferences preferences;

  @override
  Future<LearningPreferences> load() async => preferences;

  @override
  Future<void> save(LearningPreferences value) async => preferences = value;
}

const _content = WordContent(
  examples: [
    ExampleSentence(
      wordKey: 'apple',
      textEn: 'I eat apples.',
      textZh: '我吃苹果。',
      source: 'Tatoeba',
      license: 'CC BY 2.0 FR',
    ),
  ],
  phrases: [
    WordPhrase(
      wordKey: 'apple',
      phrase: 'apple pie',
      meaning: '苹果派',
      source: 'ECDICT · MIT',
    ),
  ],
  roots: [
    WordRoot(
      root: 'ab-/abs-',
      meaning: '离开',
      examples: 'absent',
      variants: ['abs'],
    ),
  ],
);

const _empty = WordContent();

Future<void> _pump(
  WidgetTester tester, {
  required WordContent content,
  required LearningPreferences preferences,
  bool examplesOnly = false,
  String wordKey = 'apple',
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        wordContentRepositoryProvider.overrideWithValue(_FakeContent(content)),
        learningPreferencesRepositoryProvider.overrideWithValue(
          _FakePrefs(preferences),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: WordContentPanel(
            wordKey: wordKey,
            word: wordKey,
            examplesOnly: examplesOnly,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('三个开关都开：例句带许可、词组与词根都显示', (tester) async {
    await _pump(
      tester,
      content: _content,
      preferences: LearningPreferences.defaults,
    );
    expect(find.text('I eat apples.'), findsOneWidget);
    expect(find.text('Tatoeba · CC BY 2.0 FR'), findsOneWidget);
    expect(find.text('apple pie'), findsOneWidget);
    expect(find.text('ab-/abs-'), findsOneWidget);
  });

  testWidgets('关掉例句/词组/词根后不渲染内容', (tester) async {
    await _pump(
      tester,
      content: _content,
      preferences: LearningPreferences.defaults.copyWith(
        showExamples: false,
        showPhrases: false,
        showRoots: false,
      ),
    );
    expect(find.text('I eat apples.'), findsNothing);
    expect(find.text('apple pie'), findsNothing);
    expect(find.text('ab-/abs-'), findsNothing);
    expect(find.text('去打开'), findsOneWidget);
  });

  testWidgets('例句缺失：用词组兜底，不留空白', (tester) async {
    await _pump(
      tester,
      content: const WordContent(
        phrases: [
          WordPhrase(
            wordKey: 'apple',
            phrase: 'apple pie',
            meaning: '苹果派',
            source: 'ECDICT · MIT',
          ),
        ],
      ),
      preferences: LearningPreferences.defaults.copyWith(showRoots: false),
    );
    expect(find.textContaining('暂无例句，可先看词组'), findsOneWidget);
  });

  testWidgets('刷题反馈只出 1 条例句；没有例句时整块不占位', (tester) async {
    await _pump(
      tester,
      content: _content,
      preferences: LearningPreferences.defaults,
      examplesOnly: true,
    );
    expect(find.text('I eat apples.'), findsOneWidget);
    expect(find.text('apple pie'), findsNothing);
    expect(find.text('ab-/abs-'), findsNothing);

    await _pump(
      tester,
      content: _empty,
      preferences: LearningPreferences.defaults,
      examplesOnly: true,
      wordKey: 'banana',
    );
    expect(find.text('例句'), findsNothing);
  });
}
