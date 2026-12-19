import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/di/providers.dart';
import '../../domain/study/vocab_estimate.dart';

enum VocabPhase { loading, error, question, result }

/// 0.14 词汇量快速测评状态机。
///
/// 只读内置词库抽样，作答结果只写 `vocab_test`；不关联任何词书，
/// 不写 word_item / review_log，也不影响计划与调度。
class VocabTestController extends ChangeNotifier {
  VocabTestController({required WidgetRef ref}) : _ref = ref;

  final WidgetRef _ref;

  VocabPhase phase = VocabPhase.loading;
  String? errorMessage;
  String? saveError;

  List<VocabSampleWord> words = const [];
  List<int> populations = const [];
  int index = 0;

  final List<VocabAnswer> _answers = [];
  VocabEstimate? estimate;

  bool _saved = false;
  bool _saving = false;

  VocabSampleWord? get current =>
      index >= 0 && index < words.length ? words[index] : null;

  int get total => words.length;
  int get answered => _answers.length;
  int get progressIndex => total == 0 ? 1 : (index + 1).clamp(1, total).toInt();
  double get progress => total == 0 ? 0 : _answers.length / total;

  Future<void> load() async {
    phase = VocabPhase.loading;
    errorMessage = null;
    saveError = null;
    words = const [];
    populations = const [];
    index = 0;
    _answers.clear();
    estimate = null;
    _saved = false;
    notifyListeners();
    try {
      final repository = await _ref.read(vocabTestRepositoryProvider.future);
      final sample = await repository.sample();
      if (sample.words.isEmpty) {
        _fail('内置词库里没有可抽样的单词，请检查词库是否完整。');
        return;
      }
      words = sample.words;
      populations = sample.populations;
      phase = VocabPhase.question;
      notifyListeners();
    } on Object catch (error) {
      _fail('测评题加载失败：$error');
    }
  }

  Future<void> answer(VocabAnswer answer) async {
    if (phase != VocabPhase.question) return;
    _answers.add(answer);
    if (_answers.length >= words.length) {
      estimate = _computeEstimate();
      phase = VocabPhase.result;
      notifyListeners();
      await _save();
      return;
    }
    index++;
    notifyListeners();
  }

  /// 再测一次：重新抽样，之前的结果留在历史里。
  Future<void> retake() => load();

  VocabEstimate _computeEstimate() {
    final stats = <VocabBandStat>[];
    for (final band in vocabBands) {
      final bandWords = <int>[];
      for (var i = 0; i < words.length; i++) {
        if (words[i].bandIndex == band.index) bandWords.add(i);
      }
      var known = 0;
      var unsure = 0;
      for (final i in bandWords) {
        final answer = _answers[i];
        if (answer == VocabAnswer.known) known++;
        if (answer == VocabAnswer.unsure) unsure++;
      }
      stats.add(
        VocabBandStat(
          band: band,
          population: _populationOf(band.index),
          answered: bandWords.length,
          known: known,
          unsure: unsure,
        ),
      );
    }
    return estimateVocabulary(stats);
  }

  int _populationOf(int bandIndex) =>
      bandIndex >= 0 && bandIndex < populations.length
          ? populations[bandIndex]
          : 0;

  Future<void> _save() async {
    final current = estimate;
    if (current == null || _saved || _saving) return;
    _saving = true;
    try {
      final repository = await _ref.read(vocabTestRepositoryProvider.future);
      final now = _ref.read(clockProvider).now();
      await repository.save(
        VocabTestRecord(
          id: _ref.read(idGeneratorProvider).next(),
          takenAt: now,
          low: current.low,
          high: current.high,
          point: current.point,
          known: current.known,
          unsure: current.unsure,
          unknown: current.unknown,
          bands: current.bands,
        ),
      );
      _saved = true;
      _ref.invalidate(vocabHistoryProvider);
    } on Object catch (error) {
      saveError = '$error';
    } finally {
      _saving = false;
      notifyListeners();
    }
  }

  void _fail(String message) {
    errorMessage = message;
    phase = VocabPhase.error;
    notifyListeners();
  }
}
