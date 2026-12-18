import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' as charset;

import '../../domain/import/import_models.dart';

/// 编码探测：UTF-8 优先，严格失败后回退 GBK(GB18030 子集)。
///
/// 为什么不用 `gbk_codec`：其 0.4.0 的 decoder 逐字节查表，而 GBK 是双字节编码，
/// 实际会把中文解成乱码（已核对其源码 converter_gbk.dart）。这里用 `charset` 2.x，
/// 它对非法序列会抛 FormatException，正好可以拿来做「严格探测」。
///
/// 探测顺序：
///   1. BOM（UTF-8 / UTF-16LE / UTF-16BE）
///   2. 无 BOM 的 UTF-16 启发式（奇偶位置 0x00 占比）
///   3. UTF-8 严格解码
///   4. GBK 严格解码
///   5. 都失败 -> ImportDecodeException（给出出错行号）
///
/// 注意：UTF-8 合法但内容全是 Latin-1 补充字符时，很可能是 GBK 误判，
/// 只给出 suspiciousLatin1 提示，不擅自改编码；预览页提供手动切换。
class EncodingDetector {
  const EncodingDetector();

  static const List<int> _utf8Bom = [0xEF, 0xBB, 0xBF];
  static const List<int> _utf16LeBom = [0xFF, 0xFE];
  static const List<int> _utf16BeBom = [0xFE, 0xFF];

  DecodedText decode(Uint8List bytes, {TextEncodingKind? forced}) {
    if (bytes.isEmpty) {
      throw const ImportDecodeException(
        code: ImportIssueCode.emptyFile,
        message: '文件为空，没有可导入的内容。',
      );
    }

    if (forced != null && forced != TextEncodingKind.unknown) {
      return _decodeWith(bytes, forced);
    }

    if (_startsWith(bytes, _utf8Bom)) {
      return DecodedText(
        text: _stripBom(utf8.decode(bytes.sublist(3), allowMalformed: false)),
        encoding: TextEncodingKind.utf8Bom,
      );
    }
    // UTF-32 BOM 必须在 UTF-16LE 之前判断（FF FE 00 00 的前两字节相同）
    if (bytes.length >= 4 &&
        bytes[0] == 0xFF &&
        bytes[1] == 0xFE &&
        bytes[2] == 0x00 &&
        bytes[3] == 0x00) {
      throw const ImportDecodeException(
        code: ImportIssueCode.undecodable,
        message: '暂不支持 UTF-32 编码，请在编辑器中另存为 UTF-8 后重试。',
      );
    }
    if (_startsWith(bytes, _utf16LeBom)) {
      return DecodedText(
        text: _decodeUtf16(bytes.sublist(2), littleEndian: true),
        encoding: TextEncodingKind.utf16Le,
      );
    }
    if (_startsWith(bytes, _utf16BeBom)) {
      return DecodedText(
        text: _decodeUtf16(bytes.sublist(2), littleEndian: false),
        encoding: TextEncodingKind.utf16Be,
      );
    }

    final guessedUtf16 = _guessBomlessUtf16(bytes);
    if (guessedUtf16 != null) {
      return DecodedText(
        text: _decodeUtf16(bytes, littleEndian: guessedUtf16 == TextEncodingKind.utf16Le),
        encoding: guessedUtf16,
      );
    }

    try {
      final text = utf8.decode(bytes, allowMalformed: false);
      return DecodedText(
        text: _stripBom(text),
        encoding: TextEncodingKind.utf8,
        suspiciousLatin1: _looksLikeLatin1(text),
      );
    } on FormatException {
      // 继续尝试 GBK
    }

    try {
      final text = charset.gbk.decode(bytes, allowMalformed: false);
      if (_controlRatio(text) > 0.01) {
        throw const FormatException('too many control chars after gbk decode');
      }
      return DecodedText(text: _stripBom(text), encoding: TextEncodingKind.gbk);
    } on FormatException {
      // 落到统一错误
    } on ArgumentError {
      // 部分非法字节会以 ArgumentError 形式抛出
    }

    throw ImportDecodeException(
      code: ImportIssueCode.undecodable,
      message: '无法识别文件编码。请用记事本/VS Code 另存为 UTF-8 后重新导入，'
          '或在预览页手动选择 GBK 重试。',
      line: _firstBrokenLine(bytes),
    );
  }

  DecodedText _decodeWith(Uint8List bytes, TextEncodingKind kind) {
    try {
      return switch (kind) {
        TextEncodingKind.utf8 => DecodedText(
            text: _stripBom(utf8.decode(bytes, allowMalformed: false)),
            encoding: TextEncodingKind.utf8,
          ),
        TextEncodingKind.utf8Bom => DecodedText(
            text: _stripBom(utf8.decode(
              _startsWith(bytes, _utf8Bom) ? bytes.sublist(3) : bytes,
              allowMalformed: false,
            )),
            encoding: TextEncodingKind.utf8Bom,
          ),
        TextEncodingKind.utf16Le => DecodedText(
            text: _decodeUtf16(
              _startsWith(bytes, _utf16LeBom) ? bytes.sublist(2) : bytes,
              littleEndian: true,
            ),
            encoding: TextEncodingKind.utf16Le,
          ),
        TextEncodingKind.utf16Be => DecodedText(
            text: _decodeUtf16(
              _startsWith(bytes, _utf16BeBom) ? bytes.sublist(2) : bytes,
              littleEndian: false,
            ),
            encoding: TextEncodingKind.utf16Be,
          ),
        TextEncodingKind.gbk => DecodedText(
            text: charset.gbk.decode(bytes, allowMalformed: false),
            encoding: TextEncodingKind.gbk,
          ),
        TextEncodingKind.unknown => throw const FormatException('unknown encoding'),
        TextEncodingKind.pdf => throw const FormatException('pdf has no text encoding'),
      };
    } on FormatException {
      throw ImportDecodeException(
        code: ImportIssueCode.undecodable,
        message: '按 ${kind.label} 解码失败，请确认编码后重试。',
        line: _firstBrokenLine(bytes),
      );
    } on ArgumentError {
      throw ImportDecodeException(
        code: ImportIssueCode.undecodable,
        message: '按 ${kind.label} 解码失败，请确认编码后重试。',
        line: _firstBrokenLine(bytes),
      );
    }
  }

  static bool _startsWith(Uint8List bytes, List<int> prefix) {
    if (bytes.length < prefix.length) return false;
    for (var i = 0; i < prefix.length; i++) {
      if (bytes[i] != prefix[i]) return false;
    }
    return true;
  }

  static String _stripBom(String text) =>
      text.startsWith('\uFEFF') ? text.substring(1) : text;

  static String _decodeUtf16(Uint8List bytes, {required bool littleEndian}) {
    final units = <int>[];
    for (var i = 0; i + 1 < bytes.length; i += 2) {
      units.add(
        littleEndian ? bytes[i] | (bytes[i + 1] << 8) : (bytes[i] << 8) | bytes[i + 1],
      );
    }
    return String.fromCharCodes(units);
  }

  /// 无 BOM 的 UTF-16：ASCII 文本每隔一个字节就是 0x00。
  static TextEncodingKind? _guessBomlessUtf16(Uint8List bytes) {
    final sampleLength = bytes.length > 4096 ? 4096 : bytes.length;
    if (sampleLength < 16) return null;
    var evenZero = 0;
    var oddZero = 0;
    for (var i = 0; i < sampleLength; i++) {
      if (bytes[i] != 0) continue;
      if (i.isEven) {
        evenZero++;
      } else {
        oddZero++;
      }
    }
    final pairs = sampleLength / 2;
    if (oddZero / pairs > 0.4) return TextEncodingKind.utf16Le;
    if (evenZero / pairs > 0.4) return TextEncodingKind.utf16Be;
    return null;
  }

  static bool _looksLikeLatin1(String text) {
    final sample = text.length > 2000 ? text.substring(0, 2000) : text;
    var latin = 0;
    var cjk = 0;
    for (final rune in sample.runes) {
      if (rune >= 0x4E00 && rune <= 0x9FFF) {
        cjk++;
      } else if (rune >= 0x80 && rune <= 0xFF) {
        latin++;
      }
    }
    return cjk == 0 && latin >= 8;
  }

  static double _controlRatio(String text) {
    if (text.isEmpty) return 0;
    var bad = 0;
    for (final rune in text.runes) {
      final isAllowed = rune == 0x09 || rune == 0x0A || rune == 0x0D;
      final isControl = (rune < 0x20 && !isAllowed) || rune == 0x7F;
      if (isControl) bad++;
    }
    return bad / text.length;
  }

  /// 出错行号：用「宽松解码 + 首个替换字符」估算，足够给用户定位。
  static int? _firstBrokenLine(Uint8List bytes) {
    try {
      final lenient = utf8.decode(bytes, allowMalformed: true);
      final index = lenient.indexOf('\uFFFD');
      if (index < 0) return null;
      return '\n'.allMatches(lenient.substring(0, index)).length + 1;
    } on Object {
      return null;
    }
  }
}
