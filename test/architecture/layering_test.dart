import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 分层约束的自动化守门员。
///
/// 不引入额外 lint 插件，直接扫描 import，避免「慢慢就破了」。
void main() {
  List<File> dartFiles(String relative) {
    final dir = Directory('lib/$relative');
    if (!dir.existsSync()) return const [];
    return dir
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();
  }

  List<String> importsOf(File file) => file
      .readAsLinesSync()
      .where((line) => line.trimLeft().startsWith('import '))
      .toList();

  test('domain 层不得依赖 Flutter / sqflite / http / data 层', () {
    final violations = <String>[];
    for (final file in dartFiles('domain')) {
      for (final line in importsOf(file)) {
        final forbidden = line.contains('package:flutter') ||
            line.contains('package:sqflite') ||
            line.contains('package:http') ||
            line.contains("'/data/") ||
            line.contains("'../data/");
        if (forbidden) violations.add('${file.path}: $line');
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('features 层不得直接依赖 sqflite/http/data 实现', () {
    final violations = <String>[];
    for (final file in dartFiles('features')) {
      for (final line in importsOf(file)) {
        final forbidden = line.contains('package:sqflite') ||
            line.contains('package:http') ||
            line.contains('/data/');
        if (forbidden) violations.add('${file.path}: $line');
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('data 层不得反向依赖 features', () {
    final violations = <String>[];
    for (final file in dartFiles('data')) {
      for (final line in importsOf(file)) {
        if (line.contains('/features/')) violations.add('${file.path}: $line');
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
