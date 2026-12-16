/// 词形/释义文本归一化。
///
/// 导入数据来自微信、Excel、WPS、网页，最常见的脏数据是：
/// 全角字母（ａｂａｎｄｏｎ）、零宽字符、NBSP、首尾空白、多个连续空格。
/// 这些都会让「同一本书内查重」失效，因此统一在入口归一化。
library;

final RegExp _invisible = RegExp('[\u200B-\u200D\uFEFF]');
final RegExp _whitespaceRun = RegExp(r'\s+');

/// 去掉零宽空格 / 零宽连字符 / BOM。
String stripInvisible(String input) => input.replaceAll(_invisible, '');

/// 中文标点不属于「全角 ASCII」，转半角会破坏用户录入的排版，因此原样保留。
const Set<int> _cjkPunctuation = {
  0xFF01, // ！
  0xFF08, // （
  0xFF09, // ）
  0xFF0C, // ，
  0xFF1A, // ：
  0xFF1B, // ；
  0xFF1F, // ？
};

/// 全角 ASCII（U+FF01..U+FF5E）与全角空格转半角；中文标点保持原样。
String toHalfWidth(String input) {
  final buffer = StringBuffer();
  for (final rune in input.runes) {
    if (rune == 0x3000) {
      buffer.writeCharCode(0x20);
    } else if (rune >= 0xFF01 && rune <= 0xFF5E && !_cjkPunctuation.contains(rune)) {
      buffer.writeCharCode(rune - 0xFEE0);
    } else {
      buffer.writeCharCode(rune);
    }
  }
  return buffer.toString();
}

/// 合并空白并 trim。
String collapseWhitespace(String input) => input.replaceAll(_whitespaceRun, ' ').trim();

/// 展示用词形：保留大小写与连字符，只做清洗。
String normalizeWordDisplay(String raw) => collapseWhitespace(toHalfWidth(stripInvisible(raw)));

/// 检索/查重键：在展示词形基础上小写。
String normalizeWordKey(String raw) => normalizeWordDisplay(raw).toLowerCase();

/// 释义展示文本：保留大小写与标点。
String normalizeDefinitionDisplay(String raw) => collapseWhitespace(toHalfWidth(stripInvisible(raw)));

/// 释义去重键：小写 + 合并空白。
String normalizeDefinitionKey(String raw) => normalizeDefinitionDisplay(raw).toLowerCase();

final RegExp _asciiLetter = RegExp('[A-Za-z]');
final RegExp _control = RegExp(r'[\u0000-\u0008\u000B\u000C\u000E-\u001F\u007F]');

/// 轻量合法性判断：不做「英文词典」级别的严格校验，只拦截明显脏数据。
/// 允许短语（take off）、连字符（well-known）、撇号（don't）、重音字母（café）。
bool isPlausibleWord(String word) {
  final value = normalizeWordDisplay(word);
  if (value.isEmpty || value.length > 64) return false;
  if (!_asciiLetter.hasMatch(value)) return false;
  if (_control.hasMatch(value)) return false;
  return true;
}
