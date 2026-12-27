/// 例句填空（cloze）的离线挖空规则。
///
/// 只做一件事：在英文例句里把目标单词（含 -s/-es/-ed/-ing/-d 这类常见词形）
/// 换成空格。找不到该词就返回 null，调用方据此「不给这个词排填空题」，
/// 而不是退化成一道没有空的题。
library;

/// 挖空占位符。
const String clozeBlank = '______';

/// 例句里能挖出空时返回挖空后的句子；否则返回 null。
String? buildClozeSentence(String sentence, String word) {
  final text = sentence.trim();
  final target = word.trim();
  if (text.isEmpty || target.isEmpty) return null;

  final pattern = RegExp(
    r'\b' + RegExp.escape(target) + r'(?:s|es|ed|ing|d)?\b',
    caseSensitive: false,
  );
  if (!pattern.hasMatch(text)) return null;

  final blanked = text.replaceAll(pattern, clozeBlank);
  // 整句只剩空白/标点，挖空后没有语境，同样视为不可用。
  final rest = blanked.replaceAll(clozeBlank, '').replaceAll(RegExp(r'[^A-Za-z]'), '');
  if (rest.isEmpty) return null;
  return blanked;
}
