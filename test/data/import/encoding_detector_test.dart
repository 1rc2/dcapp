import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' as charset;
import 'package:flutter_test/flutter_test.dart';
import 'package:wordbook/data/import/encoding_detector.dart';
import 'package:wordbook/domain/import/import_models.dart';

void main() {
  const detector = EncodingDetector();

  test('UTF-8 中文', () {
    final result = detector.decode(Uint8List.fromList(utf8.encode('abandon|v.放弃\n')));
    expect(result.encoding, TextEncodingKind.utf8);
    expect(result.text, contains('放弃'));
    expect(result.suspiciousLatin1, isFalse);
  });

  test('UTF-8 BOM', () {
    final bytes = Uint8List.fromList([0xEF, 0xBB, 0xBF, ...utf8.encode('ability\n')]);
    final result = detector.decode(bytes);
    expect(result.encoding, TextEncodingKind.utf8Bom);
    expect(result.text, 'ability\n');
  });

  test('GBK 自动识别', () {
    final bytes = Uint8List.fromList(charset.gbk.encode('abandon|v.放弃；抛弃\n'));
    final result = detector.decode(bytes);
    expect(result.encoding, TextEncodingKind.gbk);
    expect(result.text, contains('抛弃'));
  });

  test('UTF-16LE BOM（Excel 另存为 Unicode 文本）', () {
    final text = 'abandon\tv.放弃\r\n';
    final units = text.codeUnits;
    final bytes = Uint8List.fromList([
      0xFF,
      0xFE,
      for (final unit in units) ...[unit & 0xFF, (unit >> 8) & 0xFF],
    ]);
    final result = detector.decode(bytes);
    expect(result.encoding, TextEncodingKind.utf16Le);
    expect(result.text, text);
  });

  test('手动指定 GBK 覆盖自动判断', () {
    final bytes = Uint8List.fromList(charset.gbk.encode('考研\n'));
    final result = detector.decode(bytes, forced: TextEncodingKind.gbk);
    expect(result.text.trim(), '考研');
  });

  test('空文件报 EMPTY_FILE', () {
    expect(
      () => detector.decode(Uint8List(0)),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.emptyFile)),
    );
  });

  test('非法字节给出明确错误', () {
    // 0x81 0x20 在 GBK 中不合法，也不是合法 UTF-8
    final bytes = Uint8List.fromList([0x81, 0x20, 0x0A, 0xFF, 0xFE, 0x01]);
    expect(
      () => detector.decode(bytes),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.undecodable)),
    );
  });

  test('解码失败的报错带物理行号', () {
    final bytes = Uint8List.fromList([...utf8.encode('abandon|v. 放弃\nabsorb|v. 吸收\n'), 0x81]);
    expect(
      () => detector.decode(bytes),
      throwsA(isA<ImportDecodeException>()
          .having((e) => e.code, 'code', ImportIssueCode.undecodable)
          .having((e) => e.line, 'line', 3)),
    );
  });
}
