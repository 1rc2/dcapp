// 导入管线基准：只用纯 Dart 部分（解码 + 解析 + 预览构建）。
// 运行：dart run tool/benchmark_import.dart
// 注意：这是桌面 Dart VM 的参考值，不代表手机端；数据库写入耗时需在真机测。
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:typed_data';

import 'package:charset/charset.dart' as charset;
import 'package:wordbook/data/import/encoding_detector.dart';
import 'package:wordbook/data/import/text_table_parser.dart';
import 'package:wordbook/domain/import/import_models.dart';
import 'package:wordbook/domain/import/import_preview_builder.dart';

void main() {
  const wordCount = 10000;
  final buffer = StringBuffer('单词|释义\n');
  for (var i = 0; i < wordCount; i++) {
    buffer.writeln('word${i.toString().padLeft(5, '0')}|n. 示例释义 $i；v. 演示');
  }
  final text = buffer.toString();
  final utf8Bytes = Uint8List.fromList(utf8.encode(text));
  final gbkBytes = Uint8List.fromList(charset.gbk.encode(text));

  const detector = EncodingDetector();
  const parser = TextTableParser();
  const builder = ImportPreviewBuilder();

  void run(String label, Uint8List bytes) {
    final total = Stopwatch()..start();

    final decodeWatch = Stopwatch()..start();
    final decoded = detector.decode(bytes);
    decodeWatch.stop();

    final parseWatch = Stopwatch()..start();
    final table = parser.parse(decoded.text);
    parseWatch.stop();

    final buildWatch = Stopwatch()..start();
    final preview = builder.build(
      table: table,
      mode: ImportMode.txt,
      encoding: decoded.encoding,
    );
    buildWatch.stop();
    total.stop();

    print('[$label] ${decoded.encoding.label}：'
        '解码 ${decodeWatch.elapsedMilliseconds}ms，'
        '解析 ${parseWatch.elapsedMilliseconds}ms，'
        '预览 ${buildWatch.elapsedMilliseconds}ms，'
        '合计 ${total.elapsedMilliseconds}ms，'
        '行数 ${preview.rows.length}，缺失释义 ${preview.stats.missingDefinitions}');
  }

  // 预热，避免 JIT 把第一轮算进来
  run('预热', utf8Bytes);
  run('UTF-8', utf8Bytes);
  run('GBK', gbkBytes);

  final bytes = utf8Bytes.length;
  print('样本大小：${(bytes / 1024 / 1024).toStringAsFixed(2)} MB，'
      '单词 $wordCount 条（含表头）');
}
