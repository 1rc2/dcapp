/// 0.15 学习流水的来源标记。
///
/// 口径：
///   * [study] 正常学习（新词 / 到期复习），占用每天的复习名额；
///   * [wrongBook] 错词本重练：写流水、推进 SM-2，但**不占**当天复习名额；
///   * [test] 测试局（当前不发流水，只预留口径，统计时可单独区分）。
library;

enum ReviewSource {
  study('study', '正常学习'),
  wrongBook('wrong_book', '错词本重练'),
  test('test', '测试局');

  const ReviewSource(this.dbValue, this.label);

  final String dbValue;
  final String label;

  static ReviewSource fromDb(String? value) => switch (value) {
        'wrong_book' => ReviewSource.wrongBook,
        'test' => ReviewSource.test,
        _ => ReviewSource.study,
      };

  /// 是否计入「今日复习名额」（错词本重练与测试局不计）。
  bool get countsTowardReviewLimit => this == ReviewSource.study;
}
